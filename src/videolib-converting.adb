with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;
with Videolib.Decoders;
with Videolib.Formats;
with Videolib.Frames;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Muxing;
with Videolib.Internal.Sound_Coding;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Readers;

package body Videolib.Converting is

   use Ada.Strings.Unbounded;
   use Videolib.Timestamps;
   use type Videolib.Audio.Channel_Output;
   use type Videolib.Filters.Deinterlace_Method;
   use type Videolib.Filters.Deinterlace_Rate;
   use type Videolib.Tracks.Track_Kind;

   package Frame_Bridge renames Videolib.Internal.Frame_Bridge;
   package Sound_Coding renames Videolib.Internal.Sound_Coding;
   package Packet_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Packets.Packet, Videolib.Packets."=");

   Second : constant Tick := 1_000_000_000;

   No_Limit : constant Tick := Tick'Last / 4;

   --  Sound that a decoder gets before the sound that is to be heard, where the container can say so.
   Warm_Up : constant Tick := Second / 10;

   --  How far past the end is read, for tracks that lie behind the others in the file.
   Read_On : constant Tick := 10 * Second;

   --  How long the new file waits for a track to begin before it is written without knowing more of it.
   Most_Wait : constant Tick := 5 * Second;

   type Lane_Kind is (Copied, Pictured, Sounded);

   --  A track under way.
   --  @field Place Its place in the report.
   --  @field Ready Whether Result, the description for the writer, is there.
   --  @field Refused Why it will not be in the new file, once that is known.
   --  @field Number Its number in the new file.
   --  @field Waiting Its packets, until the new file is begun.
   --  @field Fit Brings pictures to the size that the encoder was made for: Width by Height. It was made for pictures
   --  of Fit_Width by Fit_Height.
   --  @field Held The first picture, while the rate is looked for.
   --  @field Base The time base of the pictures that are encoded. Filters that make several pictures of one count the
   --  time of these in smaller units than that of the others.
   --  @field Out_End Where it ends in the new file.
   type Lane is limited record
      Kind       : Lane_Kind := Copied;
      Info       : Videolib.Tracks.Track_Info;
      Place      : Positive := 1;
      Ready      : Boolean := False;
      Refused    : Status_Code := Ok;
      Result     : Videolib.Tracks.Track_Info;
      Number     : Track_Id := No_Track;
      Waiting    : Packet_Vectors.Vector;
      Done       : Boolean := False;
      Decoder    : Videolib.Decoders.Decoder;
      Filters    : Videolib.Filters.Chain;
      Fit        : Videolib.Filters.Chain;
      Fit_Width  : Natural := 0;
      Fit_Height : Natural := 0;
      Width      : Positive := 1;
      Height     : Positive := 1;
      Encoder    : Videolib.Encoders.Encoder;
      Interlaced : Boolean := False;
      Seen       : Boolean := False;
      Held       : Videolib.Frames.Frame;
      Last_Time  : Tick := Tick'First;
      Base       : Time_Base := Nanoseconds;
      Sound      : Sound_Coding.Coder;
      Sound_Open : Boolean := False;
      Out_End    : Tick := 0;
   end record;

   type Lane_Access is access Lane;
   procedure Free is new Ada.Unchecked_Deallocation (Lane, Lane_Access);
   package Lane_Vectors is new Ada.Containers.Vectors (Positive, Lane_Access);

   function In_Nanoseconds (Value : Tick; Base : Time_Base) return Tick renames
     Videolib.Internal.Muxing.Nanoseconds;

   function Convert (Value : Tick; From, To : Time_Base) return Tick renames Videolib.Internal.Muxing.Convert;

   --  How much later than they are heard the packets of a track are timed.
   function Lead_Of (Track : Videolib.Tracks.Track_Info) return Tick is
     (if Track.Audio.Delay_Known then In_Nanoseconds (Track.Audio.Codec_Delay, Track.Time_Base) else 0);

   function Start_Of (Track : Videolib.Tracks.Track_Info; Info : Videolib.Packets.Packet_Info) return Tick is
     (In_Nanoseconds ((if Info.PTS.Known then Info.PTS.Value elsif Info.DTS.Known then Info.DTS.Value else 0),
                      Info.Time_Base) - Lead_Of (Track));

   function Length_Of (Info : Videolib.Packets.Packet_Info) return Tick is
     (if Info.Duration.Known then In_Nanoseconds (Info.Duration.Value, Info.Time_Base) else 0);

   --  Whether the packets of a sound codec stand alone.
   function Stands_Alone (Codec : Codec_Id) return Boolean is
     (Codec in PCM_Audio | FLAC | ALAC | ADPCM | WavPack | TTA);

   function Usual_Video (Container : Container_Kind) return Codec_Id is
     (case Container is
         when WebM | IVF => (if Videolib.Encoders.Can_Encode (VP9) then VP9 else VP8),
         when Y4M        => Raw_Video,
         when GIF        => GIF_Animation,
         when others     =>
           (if Videolib.Encoders.Can_Encode (AVC) then AVC
            elsif Container in QuickTime | AVI then MJPEG else VP8));

   function Usual_Sound (Container : Container_Kind) return Sound_Coding.Codec_List is
     (case Container is
         when WebM      => [Opus, Vorbis],
         when Matroska  => [Opus, AAC, Vorbis, FLAC, PCM_Audio],
         when MP4       => [AAC, Opus, FLAC, ALAC],
         when QuickTime => [AAC, ALAC, PCM_Audio],
         when AVI       => [AAC, PCM_Audio],
         when MPEG_TS   => [AAC],
         when others    => [1 .. 0 => Unknown_Codec]);

   --  Whether a tag counts what encoding changes, as mkvmerge's do.
   function Is_Count (Name : String) return Boolean is
     (Name in "BPS" | "DURATION" | "NUMBER_OF_FRAMES" | "NUMBER_OF_BYTES" | "ENCODER" | "ENCODER_SETTINGS"
      or else Ada.Strings.Fixed.Index (Name, "BPS-") = 1
      or else Ada.Strings.Fixed.Index (Name, "DURATION-") = 1
      or else Ada.Strings.Fixed.Index (Name, "NUMBER_OF_") = 1
      or else Ada.Strings.Fixed.Index (Name, "_STATISTICS_") = 1);

   procedure Convert
     (Source    : aliased in out Videolib.Sources.Source;
      Target    : not null access Videolib.Outputs.Output;
      Container : Container_Kind;
      Report    : out Convert_Report;
      Status    : out Status_Code;
      Options   : Convert_Options := (others => <>))
   is
      --  Whether the container can say that the beginning of the sound is not to be heard.
      Trims : constant Boolean := Container in Matroska | WebM | MP4 | QuickTime;

      First : constant Tick := (if Options.First.Known then Options.First.Value else 0);
      Last  : constant Tick := (if Options.Last.Known then Tick'Min (Options.Last.Value, No_Limit) else No_Limit);

      Reader  : Videolib.Readers.Reader;
      Writer  : Videolib.Writers.Writer;
      Media   : Videolib.Metadata.Media_Info;
      Lanes   : Lane_Vectors.Vector;
      About   : Videolib.Writers.Writer_Options := Options.About;
      Begun   : Boolean := False;     --  the new file is
      Waiting : Byte_Count := 0;      --  the bytes of packets that wait for that
      Total   : Tick := 0;
      Told    : Tick := -1;

      --  Remember which track a failure is about.
      procedure Blame (L : Lane; Status : Status_Code) is
      begin
         if Status /= Ok and then Report.Failed = No_Track then
            Report.Failed := L.Info.Id;
         end if;
      end Blame;

      --  What everything holds.
      procedure Measure is
         Sum, Live, Peak : Byte_Count;
      begin
         Videolib.Readers.Accounting (Reader, Sum, Peak);
         Sum := Sum + Waiting;
         for L of Lanes loop
            if L.Kind = Pictured then
               Videolib.Decoders.Accounting (L.Decoder, Live, Peak);
               Sum := Sum + Live;
               Videolib.Filters.Accounting (L.Filters, Live, Peak);
               Sum := Sum + Live;
               Videolib.Filters.Accounting (L.Fit, Live, Peak);
               Sum := Sum + Live;
               Videolib.Encoders.Accounting (L.Encoder, Live, Peak);
               Sum := Sum + Live;
            end if;
         end loop;
         Report.Peak_Memory := Byte_Count'Max (Report.Peak_Memory, Sum);
      end Measure;

      procedure Write (L : in out Lane; Packet : Videolib.Packets.Packet; Status : out Status_Code) is
         Info : Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
         Copy : Videolib.Packets.Packet := Packet;
      begin
         if L.Refused /= Ok then
            Status := Ok;
            return;
         end if;
         Info.Track := L.Number;
         Videolib.Packets.Set_Info (Copy, Info);
         Videolib.Writers.Write (Writer, Copy, Status);
         if Status = Ok then
            Report.Packets := Report.Packets + 1;
            L.Out_End :=
              Tick'Max (L.Out_End, Start_Of (L.Result, Info) + Length_Of (Info) - Tick'Max (0, Info.Discard_Padding));
         end if;
      end Write;

      --  A packet of the new file.
      procedure Emit (L : in out Lane; Packet : Videolib.Packets.Packet; Status : out Status_Code) is
      begin
         if Begun then
            Write (L, Packet, Status);
         elsif Waiting > Options.About.Max_Waiting then
            Status := Over_Limit;
         else
            Waiting := Waiting + Videolib.Packets.Size (Packet);
            L.Waiting.Append (Packet);
            Status := Ok;
         end if;
      end Emit;

      ----------------
      --  Pictures  --
      ----------------

      --  Write the packets that the encoder has.
      procedure Collect (L : in out Lane; Status : out Status_Code) is
         Packet : Videolib.Packets.Packet;
      begin
         loop
            Videolib.Encoders.Receive (L.Encoder, Packet, Status);
            exit when Status /= Ok;
            Emit (L, Packet, Status);
            exit when Status /= Ok;
         end loop;
         if Status in Need_Input | End_Of_Stream then
            Status := Ok;
         end if;
      end Collect;

      --  How the filters change a rate.
      function Rate_After (L : Lane; Rate : Ratio) return Ratio is
         Result     : Ratio := Rate;
         Interlaced : Boolean := L.Interlaced;
      begin
         for F of Options.Filters loop
            case F.Kind is
               when Videolib.Filters.Deinterlace =>
                  if Interlaced and then F.Rate = Videolib.Filters.Field_Rate
                    and then F.Method /= Videolib.Filters.Blend and then Result.Numerator < Positive_64'Last / 2
                  then
                     Result.Numerator := 2 * Result.Numerator;
                  end if;
                  Interlaced := False;
               when Videolib.Filters.Restore_Film =>
                  --  Of film the pictures are made four fifths; others only seem to come faster than they do.
                  if Interlaced and then Result.Numerator < Positive_64'Last / 4
                    and then Result.Denominator < Positive_64'Last / 5
                  then
                     Result := (4 * Result.Numerator, 5 * Result.Denominator);
                  end if;
               when Videolib.Filters.Change_Rate =>
                  Result := (Positive_64 (F.Frames_Per), Positive_64 (F.Seconds));
               when others =>
                  null;
            end case;
         end loop;
         return Result;
      end Rate_After;

      --  The finest time base that the filters make of one.
      function Base_After (Base : Time_Base) return Time_Base is
         Most   : constant := 2 ** 56;
         Result : Time_Base := Base;
      begin
         for F of Options.Filters loop
            case F.Kind is
               when Videolib.Filters.Deinterlace =>
                  if F.Rate = Videolib.Filters.Field_Rate and then F.Method /= Videolib.Filters.Blend
                    and then Result.Denominator <= Most
                  then
                     Result := Make (Result.Numerator, 2 * Result.Denominator);
                  end if;
               when Videolib.Filters.Restore_Film =>
                  if Result.Denominator <= Most then
                     Result := Make (Result.Numerator, 4 * Result.Denominator);
                  end if;
               when Videolib.Filters.Change_Rate =>
                  Result := Nanoseconds;
               when others =>
                  null;
            end case;
         end loop;
         return Result;
      end Base_After;

      --  Make the encoder with the first picture. Step is the time to the next one, or 0.
      procedure Start_Encoder
        (L : in out Lane; Like : Videolib.Frames.Frame_Info; Step : Tick; Status : out Status_Code)
      is
         Want  : Videolib.Encoders.Encoder_Settings := Options.Video;
         Shape : Videolib.Frames.Frame_Info := Like;
      begin
         if Want.Codec = Unknown_Codec then
            Want.Codec := Usual_Video (Container);
         end if;
         if not Want.Rate_Known then
            if L.Info.Video.Rate_Known
              or else (for some F of Options.Filters => Videolib.Filters."=" (F.Kind, Videolib.Filters.Change_Rate))
            then
               Want.Rate_Known := True;
               Want.Frame_Rate := Rate_After (L, L.Info.Video.Frame_Rate);
            elsif Step > 0 and then Step <= Tick (Positive_64'Last) / Tick (Like.Time_Base.Numerator) then
               Want.Rate_Known := True;
               Want.Frame_Rate :=
                 (Like.Time_Base.Denominator, Positive_64 (Step * Tick (Like.Time_Base.Numerator)));
            elsif Want.Bit_Rate > 0 then
               --  A single picture.
               Want.Rate_Known := True;
               Want.Frame_Rate := (25, 1);
            end if;
         end if;
         --  AVI can't tell the order of display: players would show the pictures later than their sound.
         Want.Between := Want.Between and then not (Container = AVI and then Want.Codec = AVC);
         L.Width := Like.Visible_Width;
         L.Height := Like.Visible_Height;
         if Want.Codec = AVC then
            --  It has even sizes only.
            L.Width := Positive'Max (1, L.Width - L.Width mod 2);
            L.Height := Positive'Max (1, L.Height - L.Height mod 2);
         end if;
         Shape.Visible_Width := L.Width;
         Shape.Visible_Height := L.Height;
         Videolib.Encoders.Configure
           (L.Encoder, Shape, Want, Options.Bounds, Status, Options.Token, Options.Workers,
            Options.Encoding_Card);
         if Status = Ok then
            L.Result := Videolib.Encoders.Track (L.Encoder);
            L.Result.Language := L.Info.Language;
            L.Result.Name := L.Info.Name;
            L.Result.Enabled := L.Info.Enabled;
            L.Result.Default := L.Info.Default;
            L.Result.Forced := L.Info.Forced;
            Status := Videolib.Writers.Can_Store (Container, L.Result);
            L.Ready := Status = Ok;
         end if;
      end Start_Encoder;

      --  Encode a picture that has the right size.
      procedure Encode_Picture (L : in out Lane; Frame : Videolib.Frames.Frame; Status : out Status_Code) is
      begin
         loop
            Videolib.Encoders.Submit (L.Encoder, Frame, Status);
            exit when Status /= Need_Output;
            Collect (L, Status);
            exit when Status /= Ok;
         end loop;
         if Status = Ok then
            Report.Pictures := Report.Pictures + 1;
            Collect (L, Status);
         end if;
      end Encode_Picture;

      --  Bring a picture to the size of the first one and encode it.
      procedure Fit_Picture (L : in out Lane; Frame : Videolib.Frames.Frame; Status : out Status_Code) is
         Info   : constant Videolib.Frames.Frame_Info := Frame.Info;
         Fitted : Videolib.Frames.Frame;
      begin
         if Info.Visible_Width = L.Width and then Info.Visible_Height = L.Height then
            Encode_Picture (L, Frame, Status);
            return;
         end if;
         if Info.Visible_Width /= L.Fit_Width or else Info.Visible_Height /= L.Fit_Height then
            L.Fit_Width := Info.Visible_Width;
            L.Fit_Height := Info.Visible_Height;
            Videolib.Filters.Close (L.Fit);
            Videolib.Filters.Configure
              (L.Fit,
               [(if Info.Visible_Width - L.Width in 0 .. 1 and then Info.Visible_Height - L.Height in 0 .. 1
                 then Videolib.Filters.Filter'
                   (Kind => Videolib.Filters.Crop, Width => L.Width, Height => L.Height, others => <>)
                 else Videolib.Filters.Filter'
                   (Kind => Videolib.Filters.Scale, Width => L.Width, Height => L.Height, others => <>))],
               Status, Options.Bounds, Options.Token, Options.Workers);
            if Status /= Ok then
               return;
            end if;
         end if;
         Videolib.Filters.Push (L.Fit, Frame, Status);
         if Status = Ok then
            Videolib.Filters.Pull (L.Fit, Fitted, Status);
         end if;
         if Status = Ok then
            Encode_Picture (L, Fitted, Status);
         end if;
      end Fit_Picture;

      --  Encode a picture that comes from the filters.
      procedure Take_Filtered (L : in out Lane; Frame : Videolib.Frames.Frame; Status : out Status_Code) is
         Info  : Videolib.Frames.Frame_Info := Frame.Info;
         Timed : Videolib.Frames.Frame := Frame;
         Step  : Tick := 0;
      begin
         Status := Ok;
         if Info.Time_Base /= L.Base then
            if Info.PTS.Known then
               Info.PTS.Value := Convert (Info.PTS.Value, Info.Time_Base, L.Base);
            end if;
            if Info.Duration.Known then
               Info.Duration.Value := Convert (Info.Duration.Value, Info.Time_Base, L.Base);
            end if;
            Info.Time_Base := L.Base;
            Frame_Bridge.Update (Timed, Info);
         end if;
         if Info.PTS.Known then
            if L.Last_Time > Tick'First and then Info.PTS.Value <= L.Last_Time then
               Report.Pictures_Left_Out := Report.Pictures_Left_Out + 1;
               return;
            end if;
            Step := (if L.Last_Time > Tick'First then Info.PTS.Value - L.Last_Time else 0);
            L.Last_Time := Info.PTS.Value;
         end if;
         if not L.Ready then
            if L.Held.Is_Null then
               if L.Info.Video.Rate_Known or else Options.Video.Rate_Known then
                  Start_Encoder (L, Info, 0, Status);
               elsif Info.Duration.Known and then Info.Duration.Value > 0 then
                  Start_Encoder (L, Info, Info.Duration.Value, Status);
               else
                  --  The next picture shows the rate.
                  L.Held := Timed;
                  return;
               end if;
            else
               Start_Encoder (L, L.Held.Info, Step, Status);
               if Status = Ok then
                  Fit_Picture (L, L.Held, Status);
               end if;
               L.Held := Videolib.Frames.Null_Frame;
            end if;
         end if;
         if Status = Ok then
            Fit_Picture (L, Timed, Status);
         end if;
      end Take_Filtered;

      procedure Pull_Filtered (L : in out Lane; Status : out Status_Code) is
         Frame : Videolib.Frames.Frame;
      begin
         loop
            Videolib.Filters.Pull (L.Filters, Frame, Status);
            exit when Status /= Ok;
            Take_Filtered (L, Frame, Status);
            exit when Status /= Ok;
         end loop;
         if Status in Need_Input | End_Of_Stream then
            Status := Ok;
         end if;
      end Pull_Filtered;

      --  Give the filters a decoded picture, at its new time.
      procedure Take_Picture (L : in out Lane; Frame : Videolib.Frames.Frame; Status : out Status_Code) is
         Info  : Videolib.Frames.Frame_Info := Frame.Info;
         Moved : Videolib.Frames.Frame := Frame;
         Begins, Stops : Tick;
      begin
         Status := Ok;
         if not L.Seen then
            L.Seen := True;
            L.Interlaced := Info.Interlaced;
            L.Base := Base_After (Info.Time_Base);
         end if;
         if Info.PTS.Known then
            Begins := In_Nanoseconds (Info.PTS.Value, Info.Time_Base);
            Stops := Begins + (if Info.Duration.Known then In_Nanoseconds (Info.Duration.Value, Info.Time_Base)
                               else 0);
            if Begins >= Last then
               L.Done := True;
               return;
            elsif Begins < First and then Stops <= First then
               return;
            end if;
            if First > 0 then
               declare
                  Origin : constant Tick := Convert (First, Nanoseconds, Info.Time_Base);
                  Ends   : constant Tick :=
                    Info.PTS.Value + (if Info.Duration.Known then Info.Duration.Value else 0) - Origin;
               begin
                  --  The picture that is shown at the beginning loses what lies before.
                  Info.PTS.Value := Tick'Max (0, Info.PTS.Value - Origin);
                  if Info.Duration.Known then
                     Info.Duration.Value := Ends - Info.PTS.Value;
                     if Info.Duration.Value <= 0 then
                        return;
                     end if;
                  end if;
               end;
            end if;
            if Info.Duration.Known and then Stops > Last then
               Info.Duration.Value :=
                 Tick'Max (1, Info.Duration.Value - Convert (Stops - Last, Nanoseconds, Info.Time_Base));
            end if;
            Frame_Bridge.Update (Moved, Info);
         end if;
         loop
            Videolib.Filters.Push (L.Filters, Moved, Status);
            exit when Status /= Need_Output;
            Pull_Filtered (L, Status);
            exit when Status /= Ok;
         end loop;
         if Status = Ok then
            Pull_Filtered (L, Status);
         end if;
      end Take_Picture;

      procedure Receive_Pictures (L : in out Lane; Status : out Status_Code) is
         Frame : Videolib.Frames.Frame;
      begin
         loop
            Videolib.Decoders.Receive (L.Decoder, Frame, Status);
            exit when Status /= Ok;
            if not L.Done then
               Take_Picture (L, Frame, Status);
               exit when Status /= Ok;
            end if;
         end loop;
         if Status in Need_Input | End_Of_Stream then
            Status := Ok;
         end if;
      end Receive_Pictures;

      procedure Put_Picture (L : in out Lane; Packet : Videolib.Packets.Packet; Status : out Status_Code) is
      begin
         loop
            Videolib.Decoders.Submit (L.Decoder, Packet, Status);
            exit when Status /= Need_Output;
            Receive_Pictures (L, Status);
            exit when Status /= Ok;
         end loop;
         if Status = Ok then
            Receive_Pictures (L, Status);
         end if;
      end Put_Picture;

      procedure Finish_Pictures (L : in out Lane; Status : out Status_Code) is
      begin
         Videolib.Decoders.Drain (L.Decoder, Status);
         if Status = Ok then
            Receive_Pictures (L, Status);
         end if;
         if Status = Ok then
            Videolib.Filters.Finish (L.Filters, Status);
         end if;
         if Status = Ok then
            Pull_Filtered (L, Status);
         end if;
         if Status = Ok and then not L.Held.Is_Null then
            Start_Encoder (L, L.Held.Info, 0, Status);
            if Status = Ok then
               Fit_Picture (L, L.Held, Status);
            end if;
            L.Held := Videolib.Frames.Null_Frame;
         end if;
         if Status = Ok and then L.Ready then
            Videolib.Encoders.Drain (L.Encoder, Status);
            if Status = Ok then
               Collect (L, Status);
            end if;
         end if;
         Report.Pictures_Left_Out :=
           Report.Pictures_Left_Out + Videolib.Decoders.Damaged_Pictures (L.Decoder);
      end Finish_Pictures;

      -------------
      --  Sound  --
      -------------

      --  Whether a track is to be there whatever happens.
      function Asked_For (Track : Track_Id) return Boolean is (Options.Tracks.Contains (Track));

      procedure Open_Sound (L : in out Lane; Packet : Videolib.Packets.Packet; Status : out Status_Code) is
         Wanted : constant Sound_Coding.Codec_List :=
           (if Options.Sound_Codec = Unknown_Codec then Usual_Sound (Container) else [Options.Sound_Codec]);
      begin
         Sound_Coding.Open
           (L.Sound, L.Info, Packet, Wanted,
            (Container  => Container,
             Bit_Rate   => Options.Sound_Bit_Rate,
             Effort     => Options.Sound_Effort,
             Output     => Options.Channels,
             First      => First,
             Last       => (if Last < No_Limit then Last else Tick'Last),
             Max_Packet => Options.About.Max_Packet,
             Token      => Options.Token), Status);
         if Status = Ok then
            L.Sound_Open := True;
            L.Ready := True;
            L.Result := Sound_Coding.Track (L.Sound);
         elsif not Asked_For (L.Info.Id) and then Options.Sound /= Encode_Sound
           and then Status not in Out_Of_Memory | Cancelled
         then
            --  The others can do without it.
            L.Refused := Status;
            L.Ready := True;
            L.Done := True;
            Status := Ok;
         end if;
      end Open_Sound;

      procedure Put_Sound (L : in out Lane; Packet : Videolib.Packets.Packet; Status : out Status_Code) is
         Worst : Status_Code := Ok;

         procedure Sink (Coded : Videolib.Packets.Packet) is
         begin
            if Worst = Ok then
               Emit (L, Coded, Worst);
            end if;
         end Sink;
      begin
         Status := Ok;
         if not L.Sound_Open and then L.Refused = Ok then
            Open_Sound (L, Packet, Status);
         end if;
         if Status = Ok and then L.Refused = Ok then
            Sound_Coding.Put (L.Sound, Packet, Sink'Access, Status);
            L.Done := Sound_Coding.Ended (L.Sound);
         end if;
         if Status = Ok then
            Status := Worst;
         end if;
      end Put_Sound;

      procedure Finish_Sound (L : in out Lane; Status : out Status_Code) is
         Worst : Status_Code := Ok;

         procedure Sink (Coded : Videolib.Packets.Packet) is
         begin
            if Worst = Ok then
               Emit (L, Coded, Worst);
            end if;
         end Sink;
      begin
         Status := Ok;
         if L.Sound_Open then
            Sound_Coding.Finish (L.Sound, Sink'Access, Status);
            if Status = Ok then
               Status := Worst;
            end if;
            Report.Damaged_Sound := Report.Damaged_Sound + Sound_Coding.Damaged (L.Sound);
         elsif L.Refused = Ok then
            Open_Sound (L, Videolib.Packets.Null_Packet, Status);
         end if;
      end Finish_Sound;

      ---------------
      --  Copying  --
      ---------------

      procedure Put_Copy (L : in out Lane; Packet : Videolib.Packets.Packet; Status : out Status_Code) is
         Info   : Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
         Copy   : Videolib.Packets.Packet := Packet;
         Begins : Tick := Start_Of (L.Info, Info);
         Lasts  : Tick := Length_Of (Info);
         Shift  : Tick;
      begin
         Status := Ok;
         if First > 0 or else Last < No_Limit then
            if L.Info.Kind = Videolib.Tracks.Audio_Track then
               if Begins + Lasts / 2 >= Last then
                  L.Done := True;
                  return;
               elsif (if Trims
                      then Begins + Lasts <= First - (if Stands_Alone (L.Info.Codec) then 0 else Warm_Up)
                      else Begins + Lasts / 2 < First)
               then
                  return;
               end if;
            else
               if Begins >= Last then
                  L.Done := True;
                  return;
               elsif Begins < First then
                  if Begins + Lasts <= First then
                     return;
                  end if;
                  Lasts := Lasts - (First - Begins);
                  Begins := First;
               end if;
               Lasts := Tick'Min (Lasts, Last - Begins);
               Info.PTS := At_Tick (Convert (Begins, Nanoseconds, Info.Time_Base));
               Info.DTS := Info.PTS;
               if Info.Duration.Known then
                  Info.Duration := At_Tick (Convert (Lasts, Nanoseconds, Info.Time_Base));
               end if;
            end if;
            Shift := Convert (First, Nanoseconds, Info.Time_Base);
            if Info.PTS.Known then
               Info.PTS.Value := Info.PTS.Value - Shift;
            end if;
            if Info.DTS.Known then
               Info.DTS.Value := Info.DTS.Value - Shift;
            end if;
            Videolib.Packets.Set_Info (Copy, Info);
         end if;
         Emit (L, Copy, Status);
      end Put_Copy;

      ----------------
      --  The file  --
      ----------------

      --  Choose the tracks.
      procedure Plan (Status : out Status_Code) is
         Chosen : Videolib.Tracks.Track_Id_Vectors.Vector;
         Choice : Videolib.Readers.Reader_Options := Videolib.Readers.Default_Options;
         Why    : Status_Code;

         procedure Consider (T : Videolib.Tracks.Track_Info) is
            L    : Lane_Access := new Lane;
            Skip : Boolean := False;       --  the options leave it out
         begin
            L.Info := T;
            Why := Ok;
            case T.Kind is
               when Videolib.Tracks.Video_Track =>
                  case Options.Pictures is
                     when No_Pictures     => Skip := True;
                     when Copy_Pictures   => Why := Videolib.Writers.Can_Store (Container, T);
                     when Encode_Pictures =>
                        L.Kind := Pictured;
                        Videolib.Decoders.Configure
                          (L.Decoder, T, Media.Container, Options.Bounds, Why, Options.Token, Options.Workers,
                           Options.Card);
                        if Why = Ok then
                           --  Impossible filters are the caller's mistake, not the track's.
                           Videolib.Filters.Configure
                             (L.Filters, Options.Filters, Status, Options.Bounds, Options.Token, Options.Workers);
                        end if;
                  end case;
               when Videolib.Tracks.Audio_Track =>
                  if Options.Sound = No_Sound then
                     Skip := True;
                  else
                     Why := Videolib.Writers.Can_Store (Container, T);
                     if Options.Sound = Encode_Sound
                       or else
                         (Options.Sound = Copy_Or_Encode
                          and then (Why /= Ok or else (Options.Sound_Codec not in Unknown_Codec | T.Codec)
                                    or else Options.Channels not in Videolib.Audio.As_Coded
                                                                  | Videolib.Audio.Mask_Order))
                     then
                        L.Kind := Sounded;
                        Why := (if Container in IVF | Y4M | GIF then Unsupported_Feature
                                else Videolib.Audio.Decodable (T));
                     end if;
                  end if;
               when Videolib.Tracks.Subtitle_Track =>
                  if Options.Subtitles then
                     Why := Videolib.Writers.Can_Store (Container, T);
                  else
                     Skip := True;
                  end if;
               when others =>
                  Why := Unsupported_Codec;
            end case;
            if Why = Ok and then not Skip and then Container in IVF | Y4M | GIF and then not Lanes.Is_Empty then
               --  They hold a single track.
               Why := Unsupported_Feature;
            end if;
            if Status = Ok and then Why = Ok and then not Skip then
               Report.Tracks.Append
                 (Track_Report'(Track => T.Id, Codec => T.Codec, Encoded => L.Kind /= Copied, others => <>));
               L.Place := Report.Tracks.Last_Index;
               if L.Kind = Copied then
                  L.Ready := True;
                  L.Result := T;
               end if;
               Lanes.Append (L);
               Chosen.Append (T.Id);
            else
               if Status = Ok then
                  Report.Tracks.Append (Track_Report'(Track => T.Id, Codec => T.Codec, Reason => Why, others => <>));
               end if;
               Free (L);
            end if;
         end Consider;
      begin
         if not Videolib.Writers.Can_Write (Container) then
            Status := Unsupported_Container;
            return;
         elsif First < 0 or else Last <= First then
            Status := Invalid_Argument;
            return;
         elsif Options.Pictures = Copy_Pictures and then (First > 0 or else Last < No_Limit) then
            Status := Unsupported_Feature;
            return;
         end if;
         Choice.Require_Video := False;
         Choice.Token := Options.Token;
         Videolib.Readers.Open (Reader, Source, Choice, Options.Bounds, Status);
         if Status /= Ok then
            return;
         end if;
         Media := Videolib.Readers.Inspect (Reader);
         for Id of Options.Tracks loop
            if (for all T of Media.Tracks => T.Id /= Id) then
               Report.Failed := Id;
               Status := Invalid_Argument;
               return;
            end if;
         end loop;
         for T of Media.Tracks loop
            if Options.Tracks.Is_Empty or else Asked_For (T.Id) then
               Consider (T);
               if Status = Ok and then Asked_For (T.Id) then
                  Status := Why;
               end if;
               if Status /= Ok then
                  Report.Failed := T.Id;
                  return;
               end if;
            end if;
         end loop;
         if Lanes.Is_Empty then
            Status := Unsupported_Codec;
            for T of Report.Tracks loop
               if T.Reason /= Ok then
                  Status := T.Reason;
                  Report.Failed := T.Track;
                  exit;
               end if;
            end loop;
            return;
         end if;
         Videolib.Readers.Select_Tracks (Reader, Chosen, Status);
         if Status = Ok and then First > 0 then
            declare
               Lead   : Positive := 1;
               Sought : Videolib.Readers.Seek_Result;
            begin
               for K in reverse 1 .. Lanes.Last_Index loop
                  if Lanes (K).Info.Kind <= Lanes (Lead).Info.Kind then
                     Lead := K;
                  end if;
               end loop;
               Videolib.Readers.Seek
                 (Reader, Lanes (Lead).Info.Id, First + Lead_Of (Lanes (Lead).Info),
                  Videolib.Readers.Previous_Sync, Sought, Status);
            end;
         end if;
         if Media.Duration.Known then
            Total := Tick'Min (Media.Duration.Value, Last) - First;
         elsif Last < No_Limit then
            Total := Last - First;
         end if;
         Total := Tick'Max (Total, 0);
      end Plan;

      --  What the source says about itself.
      procedure Describe is
         Why : Status_Code;
      begin
         if Options.Keep_Title and then About.Title = Null_Unbounded_String then
            About.Title := Media.Title;
         end if;
         if Options.Keep_Chapters and then About.Chapters.Is_Empty then
            for C of Media.Chapters loop
               if C.Start.Known and then C.Start.Value < Last
                 and then (C.Start.Value >= First or else (C.Finish.Known and then C.Finish.Value > First))
               then
                  About.Chapters.Append
                    (Videolib.Metadata.Chapter'
                       (Start  => At_Tick (Tick'Max (C.Start.Value, First) - First),
                        Finish =>
                          (if C.Finish.Known then At_Tick (Tick'Min (C.Finish.Value, Last) - First) else Unknown),
                        Title  => C.Title));
               end if;
            end loop;
         end if;
         if Options.Keep_Tags then
            for G of Media.Tags loop
               if G.Track = No_Track then
                  About.Tags.Append (G);
               else
                  for L of Lanes loop
                     if L.Info.Id = G.Track and then L.Number /= No_Track
                       and then (L.Kind = Copied or else not Is_Count (To_String (G.Name)))
                     then
                        About.Tags.Append (Videolib.Metadata.Tag'(L.Number, G.Name, G.Value));
                     end if;
                  end loop;
               end if;
            end loop;
         end if;
         if Options.Keep_Files then
            for K in 1 .. Media.Attachments.Last_Index loop
               declare
                  File : constant Videolib.Metadata.Attachment := Media.Attachments (K);
                  Copy : Videolib.Writers.Attached_File;
               begin
                  if Container = Matroska then
                     Videolib.Readers.Read_Attachment (Reader, K, Options.Max_Attachment, Copy.Data, Why);
                  else
                     Why := Unsupported_Feature;
                  end if;
                  if Why = Ok then
                     Copy.Name := File.Name;
                     Copy.Media_Type := File.Media_Type;
                     About.Files.Append (Copy);
                  else
                     Report.Files_Left_Out := Report.Files_Left_Out + 1;
                  end if;
               end;
            end loop;
         end if;
      end Describe;

      --  Begin the new file, and write the packets that waited for it.
      procedure Begin_File (Status : out Status_Code) is
         Next  : Track_Id := No_Track;
         Given : Track_Id;
      begin
         for L of Lanes loop
            if L.Ready and then L.Refused = Ok then
               Next := Next + 1;
               L.Number := Next;
            elsif L.Refused = Ok then
               L.Refused := End_Of_Stream;
               L.Done := True;
            end if;
            Report.Tracks (L.Place).Reason := L.Refused;
            Report.Tracks (L.Place).Number := L.Number;
            Report.Tracks (L.Place).Became := (if L.Number = No_Track then Unknown_Codec else L.Result.Codec);
            Report.Tracks (L.Place).Encoded := L.Number /= No_Track and then L.Kind /= Copied;
         end loop;
         if Next = No_Track then
            Status := Unsupported_Codec;
            for L of Lanes loop
               if L.Refused not in Ok | End_Of_Stream then
                  Status := L.Refused;
                  Report.Failed := L.Info.Id;
               end if;
            end loop;
            return;
         end if;
         Describe;
         Videolib.Writers.Open (Writer, Target, Container, Status, About);
         for L of Lanes loop
            exit when Status /= Ok;
            if L.Number /= No_Track then
               Videolib.Writers.Add_Track (Writer, L.Result, Given, Status);
               Blame (L.all, Status);
               pragma Assert (Status /= Ok or else Given = L.Number);
            end if;
         end loop;
         Begun := True;
         for L of Lanes loop
            for P of L.Waiting loop
               exit when Status /= Ok;
               Write (L.all, P, Status);
            end loop;
            L.Waiting.Clear;
         end loop;
         Waiting := 0;
      end Begin_File;

      procedure Tell (Now : Tick) is
      begin
         if Options.Watcher /= null and then (Told < 0 or else Now - Told >= Tick'Max (Total / 200, Second / 1_000))
         then
            Told := Now;
            Options.Watcher.Report
              (Duration (Long_Long_Float (Now) / 1.0E9),
               Duration (Long_Long_Float (if Total > 0 then Tick'Max (Total, Now) else 0) / 1.0E9));
         end if;
      end Tell;

      procedure Run (Status : out Status_Code) is
         Packet  : Videolib.Packets.Packet;
         Begins  : Tick;
         Reached : Tick := 0;
         Most    : Tick := 0;
      begin
         Plan (Status);
         if Status /= Ok then
            return;
         end if;
         loop
            if Videolib.Limits.Is_Cancelled (Options.Token) then
               Status := Cancelled;
               return;
            end if;
            exit when (for all L of Lanes => L.Done or else L.Info.Kind = Videolib.Tracks.Subtitle_Track)
              and then (for some L of Lanes => L.Info.Kind /= Videolib.Tracks.Subtitle_Track);
            exit when Reached >= Last + Read_On or else (for all L of Lanes => L.Done);
            Videolib.Readers.Next_Packet (Reader, Packet, Status);
            exit when Status = End_Of_Stream;
            if Status /= Ok then
               return;
            end if;
            for L of Lanes loop
               if L.Info.Id = Videolib.Packets.Info (Packet).Track then
                  Begins := Start_Of (L.Info, Videolib.Packets.Info (Packet));
                  if L.Info.Kind /= Videolib.Tracks.Subtitle_Track then
                     Reached := Tick'Max (Reached, Begins);
                  end if;
                  if not L.Done then
                     case L.Kind is
                        when Copied   => Put_Copy (L.all, Packet, Status);
                        when Pictured => Put_Picture (L.all, Packet, Status);
                        when Sounded  => Put_Sound (L.all, Packet, Status);
                     end case;
                     if Status /= Ok then
                        Blame (L.all, Status);
                        return;
                     end if;
                  end if;
               end if;
            end loop;
            if not Begun then
               if Reached > First + Most_Wait then
                  --  Sound that begins late is opened without a packet.
                  for L of Lanes loop
                     if L.Kind = Sounded and then not L.Ready then
                        Open_Sound (L.all, Videolib.Packets.Null_Packet, Status);
                        if Status /= Ok then
                           Blame (L.all, Status);
                           return;
                        end if;
                     end if;
                  end loop;
               end if;
               if (for all L of Lanes => L.Ready) then
                  Begin_File (Status);
                  if Status /= Ok then
                     return;
                  end if;
               end if;
            end if;
            Measure;
            Tell (Tick'Max (0, Tick'Min (Reached, Last) - First));
         end loop;
         Status := Ok;
         for L of Lanes loop
            case L.Kind is
               when Copied   => null;
               when Pictured => Finish_Pictures (L.all, Status);
               when Sounded  => Finish_Sound (L.all, Status);
            end case;
            if Status /= Ok then
               Blame (L.all, Status);
               return;
            end if;
         end loop;
         Measure;
         if not Begun then
            Begin_File (Status);
         end if;
         if Status = Ok then
            Videolib.Readers.Close (Reader);
            Videolib.Writers.Finish (Writer, Status);
         end if;
         if Status = Ok then
            for L of Lanes loop
               Most := Tick'Max (Most, L.Out_End);
            end loop;
            Report.Length := At_Tick (Most);
            Total := Most;
            Told := -1;
            Tell (Most);
         end if;
      end Run;

      procedure Clean is
      begin
         Videolib.Readers.Close (Reader);
         for L of Lanes loop
            Free (L);
         end loop;
         Lanes.Clear;
      end Clean;
   begin
      Report := (others => <>);
      if not Videolib.Outputs.Is_Open (Target.all) then
         Status := Invalid_State;
         return;
      end if;
      begin
         Run (Status);
      exception
         when Storage_Error =>
            Status := Out_Of_Memory;
         when others =>
            Clean;
            Videolib.Writers.Abandon (Writer);
            Videolib.Outputs.Discard (Target.all);
            raise;
      end;
      Clean;
      if Status /= Ok then
         Videolib.Writers.Abandon (Writer);
         Videolib.Outputs.Discard (Target.all);
      end if;
   end Convert;

   procedure Convert_File
     (Path        : String;
      Target_Path : String;
      Report      : out Convert_Report;
      Status      : out Status_Code;
      Options     : Convert_Options := (others => <>);
      Replace     : Boolean := False)
   is
      Source    : aliased Videolib.Sources.Source;
      Target    : aliased Videolib.Outputs.Output;
      Dot       : Natural := 0;
      Container : Container_Kind := Unknown_Container;
   begin
      Report := (others => <>);
      for K in Target_Path'Range loop
         if Target_Path (K) = '.' then
            Dot := K;
         elsif Target_Path (K) in '/' | '\' then
            Dot := 0;
         end if;
      end loop;
      if Dot > 0 then
         Container := Videolib.Formats.Extension_Hint (Target_Path (Dot .. Target_Path'Last));
      end if;
      if not Videolib.Writers.Can_Write (Container) then
         Status := Unsupported_Container;
         return;
      end if;
      Videolib.Sources.Open_File (Source, Path, Options.Bounds, Status);
      if Status = Ok then
         Videolib.Outputs.Open_File (Target, Target_Path, Status, Replace => Replace);
      end if;
      if Status = Ok then
         Convert (Source, Target'Access, Container, Report, Status, Options);
      end if;
   end Convert_File;

end Videolib.Converting;
