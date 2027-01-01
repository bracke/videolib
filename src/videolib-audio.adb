with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Audiolib;
with Videolib.Internal.Audio_Lead;
with Videolib.Timestamps;

package body Videolib.Audio is

   use type Byte;
   use type Byte_Offset;
   use type Audiolib.Descriptions.Sample_Kind;
   use type Videolib.Tracks.Track_Kind;

   Second : constant Wide := 1_000_000_000;

   --  audiolib's statuses carry the names of videolib's.
   function To_Status (Status : Audiolib.Status_Code) return Status_Code is
     (Status_Code'Value (Audiolib.Status_Code'Image (Status)));

   function Starts_With (Text, Prefix : String) return Boolean is
     (Text'Length >= Prefix'Length and then Text (Text'First .. Text'First + Prefix'Length - 1) = Prefix);

   --  Whether a track comes from a QuickTime sample entry that names a WAVE format: "ms" and the two bytes of the
   --  format tag, of which Codec_Tag shows those that cannot be printed as question marks.
   function Names_Wave_Format (Tag : String) return Boolean is (Tag'Length = 4 and then Starts_With (Tag, "ms"));

   function Identifier (Track : Videolib.Tracks.Track_Info) return String is
      Tag : constant String := Ada.Strings.Fixed.Trim (Ada.Strings.Unbounded.To_String (Track.Codec_Tag),
                                                       Ada.Strings.Right);
      Raw : constant String := Ada.Strings.Unbounded.To_String (Track.Codec_Tag);
   begin
      if Starts_With (Tag, "wFormatTag") then
         --  AVI: the stream format is a WAVEFORMATEX, kept whole as the codec private data.
         return "A_MS/ACM";
      elsif Starts_With (Tag, "A_") or else (Track.Codec = Speex and then Tag = "speex") then
         return Tag;
      elsif Names_Wave_Format (Raw) and then Track.Codec = ADPCM then
         --  The codec private data is the WAVEFORMATEX of the entry's wave atom.
         return "A_MS/ACM";
      elsif Starts_With (Tag, "FLV ") then
         --  Flash video: a format number, or four characters.
         return
           (case Track.Codec is
               when PCM_Audio  => (if Tag = "FLV 7" then "alaw" elsif Tag = "FLV 8" then "ulaw" else "A_PCM/INT/LIT"),
               when ADPCM      => "adpcm_swf",
               when Nellymoser => "nellymoser",
               when MP3        => ".mp3",
               when AAC        => "A_AAC",
               when Speex      => "speex",
               when Opus       => "A_OPUS",
               when FLAC       => "A_FLAC",
               when AC3        => "A_AC3",
               when EAC3       => "A_EAC3",
               when others     => "");
      elsif Raw'Length = 4 then
         --  An ISO BMFF or QuickTime sample entry; "raw " keeps its space.
         return Raw;
      else
         return "";
      end if;
   end Identifier;

   function Private_Bytes (Track : Videolib.Tracks.Track_Info) return Byte_Array is
      Result : Byte_Array (0 .. Byte_Offset (Track.Codec_Private.Length) - 1);
   begin
      for K in Result'Range loop
         Result (K) := Track.Codec_Private.Element (Natural (K));
      end loop;
      return Result;
   end Private_Bytes;

   --  The audiolib configuration of a track.
   procedure Configuration_Of
     (Track  : Videolib.Tracks.Track_Info;
      Config : out Audiolib.Decoders.Configuration;
      Diags  : out Audiolib.Diagnostics.Diagnostic_List;
      Status : out Status_Code)
   is
      Id     : constant String := Identifier (Track);
      Result : Audiolib.Status_Code;
   begin
      Diags := Audiolib.Diagnostics.Empty;
      if Track.Kind /= Videolib.Tracks.Audio_Track then
         Status := Invalid_Argument;
         return;
      elsif Id = "" or else (Id = "mp4a" and then Track.Codec not in AAC | MP3 | DTS) then
         --  "mp4a" covers every MPEG-4 elementary stream; the container found out which it is.
         Status := Unsupported_Codec;
         return;
      end if;
      Audiolib.Decoders.From_Container
        --  Every layer of MPEG audio is decoded under one name.
        (Identifier   => (if (Id = "mp4a" and then Track.Codec = MP3) or else Id = ".mp2"
                             or else (Names_Wave_Format (Id) and then Track.Codec = MP3)
                          then ".mp3" elsif Id = "mp4a" and then Track.Codec = DTS then "dtsc" else Id),
         Private_Data => (if Id = "mp4a" and then Track.Codec /= DTS
                          then Videolib.Internal.Audio_Lead.Specific_Configuration (Private_Bytes (Track))
                          else Private_Bytes (Track)),
         Sample_Rate  => (if Track.Audio.Rate_Known and then Track.Audio.Sample_Rate <= Natural_64 (Natural'Last)
                          then Natural (Track.Audio.Sample_Rate) else 0),
         Channels     => (if Track.Audio.Channels_Known then Track.Audio.Channels else 0),
         Bits         => (if Track.Audio.Bits_Known then Track.Audio.Bits_Per_Sample else 0),
         Result       => Config,
         Diags        => Diags,
         Status       => Result);
      Status := To_Status (Result);
   end Configuration_Of;

   function Decodable (Track : Videolib.Tracks.Track_Info) return Status_Code is
      Config : Audiolib.Decoders.Configuration;
      Diags  : Audiolib.Diagnostics.Diagnostic_List;
      Status : Status_Code;
   begin
      Configuration_Of (Track, Config, Diags, Status);
      if Status = Ok then
         declare
            Probe  : Audiolib.Decoders.Decoder;
            Result : Audiolib.Status_Code;
         begin
            Probe.Configure (Config, Result);
            Status := To_Status (Result);
         end;
      end if;
      return Status;
   end Decodable;

   procedure Configure
     (Item   : in out Audio_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Status : out Status_Code)
   is
      None : Videolib.Packets.Packet;
   begin
      Item.Configure (Track, None, Status);
   end Configure;

   procedure Configure
     (Item   : in out Audio_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      First  : Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      Config : Audiolib.Decoders.Configuration;
      Result : Audiolib.Status_Code;
      Delay_Status : Status_Code;
   begin
      Item.Configured := False;
      Item.Track := No_Track;
      Configuration_Of (Track, Config, Item.Diags, Status);
      if Status /= Ok then
         return;
      end if;
      if not Videolib.Packets.Is_Null (First) then
         Audiolib.Decoders.Examine (Config, Videolib.Packets.Payload (First));
      end if;
      Item.Core.Configure (Config, Result);
      Item.Diags := Item.Core.Diagnostics;
      Status := To_Status (Result);
      if Status /= Ok then
         return;
      end if;
      Item.Rate := Item.Core.Description.Sample_Rate;
      if Item.Rate = 0 then
         Status := Malformed;
         return;
      end if;
      Item.Delay_Ns := 0;
      if Track.Audio.Delay_Known and then Track.Audio.Codec_Delay > 0 then
         Videolib.Timestamps.To_Nanoseconds (Track.Audio.Codec_Delay, Track.Time_Base, Item.Delay_Ns, Delay_Status);
         if Delay_Status /= Ok then
            Status := Delay_Status;
            return;
         end if;
      end if;
      Item.Latency := Audiolib.Decoders.Latency (Config);
      if Item.Delay_Ns > Tick'Last - Tick (Second) then
         Status := Over_Limit;
         return;
      end if;
      Item.Delay_Ns := Item.Delay_Ns + Tick ((Wide (Item.Latency) * Second + Wide (Item.Rate) / 2) / Wide (Item.Rate));
      Item.Track := Track.Id;
      Item.Described := Track;
      Item.Given_Known := Track.Audio.Positions_Known and then Track.Audio.Channels in Audiolib.Channel_Count;
      Item.Given_Channels := (if Item.Given_Known then Track.Audio.Channels else 0);
      Item.Given := Track.Audio.Positions;
      Item.Anchor_Ns := 0;
      Item.Anchor_Frames := 0;
      Item.Continuing := False;
      Item.Lead_In := 0;
      Item.Streamed := Config.Byte_Stream;
      --  Frames of Windows Media Audio continue in the next packet; its decoder leaves out what is not whole by itself.
      Item.Carried := Track.Codec in WMA .. WMA_Voice;
      Item.Rough := Starts_With (Ada.Strings.Unbounded.To_String (Track.Codec_Tag), "FLV ");
      Item.Lead_Packets :=
        (if Item.Carried then 0
         else Videolib.Internal.Audio_Lead.Lead_Of
           (Track.Codec, Natural_64 (Item.Rate), Item.Core.Description.Channels = 1).Packets);
      Item.Predicts := Videolib.Internal.Audio_Lead.History (Track) > 1;
      Item.Configured := True;
   end Configure;

   function Is_Configured (Item : Audio_Decoder) return Boolean is (Item.Configured);

   function Track (Item : Audio_Decoder) return Track_Id is (Item.Track);

   procedure Set_Output (Item : in out Audio_Decoder; Output : Channel_Output) is
   begin
      Item.Wanted := Output;
   end Set_Output;

   function Output (Item : Audio_Decoder) return Channel_Output is (Item.Wanted);

   --  The positions of the coded channels: the codec's, or where it has none the container's.
   function Positions (Item : Audio_Decoder) return Audiolib.Descriptions.Position_Array is
      use type Audiolib.Descriptions.Speaker_Position;
      Coded : constant Audiolib.Descriptions.Description := Item.Core.Description;
   begin
      return
        (if Item.Given_Known and then Coded.Channels = Item.Given_Channels
           and then (for all K in 1 .. Coded.Channels => Coded.Positions (K) = Audiolib.Descriptions.Unassigned)
         then Item.Given else Coded.Positions);
   end Positions;

   function Description (Item : Audio_Decoder) return Audiolib.Descriptions.Description is
      use Audiolib.Descriptions;
      Coded  : constant Audiolib.Descriptions.Description :=
        (Item.Core.Description with delta Positions => Positions (Item));
      Result : Audiolib.Descriptions.Description := Coded;
   begin
      case Item.Wanted is
         when As_Coded =>
            null;
         when Mask_Order =>
            declare
               Places : constant Audiolib.Mixing.Channel_Order :=
                 Audiolib.Mixing.Order (Coded.Positions, Coded.Channels);
            begin
               for K in 1 .. Coded.Channels loop
                  Result.Positions (K) := Coded.Positions (Places (K));
               end loop;
            end;
         when Stereo_Mix | Mono_Mix =>
            Result.Channels := Audiolib.Mixing.Mixed_Channels (Coded.Channels, Targets (Item.Wanted));
            if Result.Channels < Coded.Channels then
               Result.Positions := Default_Positions (Result.Channels);
            end if;
      end case;
      return Result;
   end Description;

   --  Keep Count frames of Samples from frame First.
   procedure Keep (Samples : in out Audiolib.Buffers.Buffer; First, Count : Natural) is
      Total : constant Natural := Samples.Frames;
   begin
      if First = 0 and then Count = Total then
         return;
      end if;
      for C in 1 .. Samples.Channels loop
         if Samples.Kind = Audiolib.Descriptions.Integer_Samples then
            declare
               All_Of : Audiolib.Buffers.Integer_Samples (0 .. Total - 1);
            begin
               Samples.Get (C, All_Of);
               Samples.Put (C, 0, All_Of (First .. First + Count - 1));
            end;
         else
            declare
               All_Of : Audiolib.Buffers.Float_Samples (0 .. Total - 1);
            begin
               Samples.Get (C, All_Of);
               Samples.Put (C, 0, All_Of (First .. First + Count - 1));
            end;
         end if;
      end loop;
      Samples.Set_Frames (Count);
   end Keep;

   --  Go on with other headers. The same ones again change nothing. What is decoded keeps its rate and channels: other
   --  ones are refused, and the decoder stays as it was.
   procedure Renew (Item : in out Audio_Decoder; Packet : Videolib.Packets.Packet; Status : out Status_Code) is
      Headers : constant Byte_Array := Videolib.Packets.Side_Data (Packet);
      Old     : constant Videolib.Tracks.Track_Info := Item.Described;
      Track   : Videolib.Tracks.Track_Info := Old;
      Before  : constant Audiolib.Descriptions.Description := Item.Core.Description;
      Anchor  : constant Tick := Item.Anchor_Ns;
      Frames  : constant Wide := Item.Anchor_Frames;
      Going   : constant Boolean := Item.Continuing;
      Lead_In : constant Natural := Item.Lead_In;
   begin
      Status := Ok;
      if Natural (Track.Codec_Private.Length) = Headers'Length
        and then (for all K in 0 .. Headers'Length - 1 =>
                    Track.Codec_Private (K) = Headers (Headers'First + Byte_Offset (K)))
      then
         return;
      end if;
      Track.Codec_Private.Clear;
      for B of Headers loop
         Track.Codec_Private.Append (B);
      end loop;
      Item.Configure (Track, Packet, Status);
      if Status = Ok
        and then (Item.Core.Description.Sample_Rate /= Before.Sample_Rate
                  or else Item.Core.Description.Channels /= Before.Channels)
      then
         Status := Unsupported_Feature;
      end if;
      if Status /= Ok then
         --  As before: later packets of the old kind can be decoded.
         declare
            Again : Status_Code;
         begin
            --  Configure has replaced Item.Described.
            Item.Configure (Old, Again);
            if Again /= Ok then
               Status := Again;
               return;
            end if;
         end;
      end if;
      Item.Anchor_Ns := Anchor;
      Item.Anchor_Frames := Frames;
      Item.Continuing := Going;
      Item.Lead_In := Lead_In;
   end Renew;

   --  Decode a packet to all channels in the codec's order; a null packet drains the decoder.
   procedure Decode_All
     (Item    : in out Audio_Decoder;
      Packet  : Videolib.Packets.Packet;
      Samples : in out Audiolib.Buffers.Buffer;
      Start   : out Tick;
      Status  : out Status_Code)
   is
      Draining : constant Boolean := Videolib.Packets.Is_Null (Packet);
      Info   : constant Videolib.Packets.Packet_Info :=
        (if Draining then (others => <>) else Videolib.Packets.Info (Packet));
      Rate   : constant Wide := Wide (Item.Rate);
      Result : Audiolib.Status_Code;
      Begin_Ns : Tick;
      Total    : Natural;
      Front    : Natural := 0;
      Back     : Natural := 0;
      Unsettled : Natural := 0;
      First_Ns  : Wide := 0;
      Timed     : Boolean := True;
      Strays    : Boolean := False;

      --  Frames in a span of nanoseconds, to the nearest frame.
      function Frames_In (Span : Tick) return Wide is ((Wide (Span) * Rate + Second / 2) / Second);

      --  The time of frame Count after the anchor, to the nearest nanosecond.
      function Time_Of (Count : Wide) return Wide is (Wide (Item.Anchor_Ns) + (Count * Second + Rate / 2) / Rate);

      --  Where the samples decoded so far end.
      Expected : constant Wide := Time_Of (Item.Anchor_Frames);

      --  Container timestamps are rounded (Matroska: to its TimestampScale, 1 ms by default): a packet within
      --  1 ms and one frame of where the previous samples end continues them.
      --  The bytes of an AVI stream are timed by its average bit rate, which strays by parts of a frame, and the tags
      --  of Flash video by whatever clock a recorder had. The packets of Windows Media Audio have times in whole
      --  milliseconds, or those of an average bit rate, which stray far when the decoder knows that none is missing.
      function Slack return Wide is
        (if Strays then Second
         elsif Item.Streamed or else Item.Rough then 40_000_000
         elsif Item.Carried then 3_000_000
         else 1_000_000 + Second / Rate + 1);

      Begin_Frame : Wide;
   begin
      Start := Tick (Wide'Min (Expected, Wide (Tick'Last)));
      if Draining then
         null;
      elsif Info.Track /= Item.Track then
         Status := Invalid_Argument;
         return;
      elsif Videolib.Packets.Has_Side_Data (Packet)
        and then Videolib.Packets.Side_Data_Id (Packet) = Videolib.Packets.New_Headers
      then
         Renew (Item, Packet, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      if Draining then
         Item.Core.Drain (Samples, Result);
      else
         if Info.Discontinuity then
            --  The bits and overlaps that are kept belong to packets that did not come.
            Item.Core.Reset;
         end if;
         Item.Core.Decode (Videolib.Packets.Payload (Packet), Samples, Result);
      end if;
      Item.Diags := Item.Core.Diagnostics;
      Status := To_Status (Result);
      if Status /= Ok then
         return;
      end if;
      Total := Samples.Frames;
      if Draining and then Total = 0 then
         return;
      elsif Item.Carried and then not Draining then
         declare
            Place : constant Audiolib.Decoders.Placement := Item.Core.Last_Placement;
         begin
            Timed := Place.Timed;
            Strays := Place.Strays;
            First_Ns := -(Wide (Place.Early) * Second / Rate);
         end;
         if Total = 0 and then not (Timed and then not Item.Continuing) then
            --  The first packet can hold the beginning of a frame only, and yet its time is that of the first sample.
            return;
         end if;
      elsif Item.Streamed and then not Draining then
         if Total = 0 then
            --  The packet completed no frame; what it holds comes with the next one.
            return;
         end if;
         declare
            Place : constant Audiolib.Decoders.Placement := Item.Core.Last_Placement;
         begin
            Unsettled := Place.Unsettled;
            --  The first frame may start inside the packet, or have started in the one before.
            if Info.Duration.Known and then Videolib.Packets.Size (Packet) > 0 then
               declare
                  Duration_Ns : Tick;
                  Time_Status : Status_Code;
               begin
                  Videolib.Timestamps.To_Nanoseconds
                    (Info.Duration.Value, Info.Time_Base, Duration_Ns, Time_Status);
                  if Time_Status = Ok then
                     First_Ns := Wide (Duration_Ns) * Wide (Place.First_Byte) / Wide (Videolib.Packets.Size (Packet));
                  end if;
               end;
            end if;
         end;
      end if;

      --  The media time of the first decoded sample: the packet's, unless it continues the previous samples.
      if Info.PTS.Known and then Timed then
         declare
            Pts_Ns      : Tick;
            Time_Status : Status_Code;
         begin
            Videolib.Timestamps.To_Nanoseconds (Info.PTS.Value, Info.Time_Base, Pts_Ns, Time_Status);
            if Time_Status /= Ok or else Pts_Ns < Tick'First + Item.Delay_Ns then
               Samples.Set_Frames (0);
               Status := Over_Limit;
               return;
            end if;
            if Wide (Pts_Ns) - Wide (Item.Delay_Ns) + First_Ns not in Wide (Tick'First) .. Wide (Tick'Last) then
               Samples.Set_Frames (0);
               Status := Over_Limit;
               return;
            end if;
            Begin_Ns := Tick (Wide (Pts_Ns) - Wide (Item.Delay_Ns) + First_Ns);
         end;
         if not Item.Continuing or else abs (Wide (Begin_Ns) - Expected) > Slack then
            Item.Anchor_Ns := Begin_Ns;
            Item.Anchor_Frames := 0;
         end if;
      elsif not Item.Continuing then
         Item.Anchor_Ns := 0;
         Item.Anchor_Frames := 0;
      end if;
      Begin_Frame := Item.Anchor_Frames;
      if Time_Of (Begin_Frame + Wide (Total)) > Wide (Tick'Last) then
         Samples.Set_Frames (0);
         Status := Over_Limit;
         return;
      end if;
      Begin_Ns := Tick (Time_Of (Begin_Frame));
      Item.Anchor_Frames := Begin_Frame + Wide (Total);
      Item.Continuing := True;
      if Item.Lead_In > 0 and then Item.Streamed then
         --  The decoder tells which samples came without the frames before them.
         if Begin_Ns <= 0 then
            Unsettled := 0;
         end if;
         if Unsettled < Total then
            Item.Lead_In := 0;
         end if;
      elsif Item.Lead_In > 0 then
         if Begin_Ns > 0 then
            --  A frame whose data started before the lead is not a complete one.
            if not Audiolib.Diagnostics.Contains (Item.Diags, Audiolib.Diagnostics.Mpeg_Missing_Data) then
               Item.Lead_In := Item.Lead_In - 1;
            end if;
            Samples.Set_Frames (0);
            return;
         end if;
         Item.Lead_In := 0;
         Unsettled := 0;
      else
         Unsettled := 0;
      end if;
      if Item.Predicts and then Info.Lead_In then
         --  Not yet exact, and before the time sought.
         Samples.Set_Frames (0);
         return;
      end if;

      --  Discard_Padding, then everything before time 0.
      if Info.Discard_Padding < 0 then
         --  A decoder that lags gives frames of the packet before first.
         Front := Natural (Wide'Min (Frames_In (-Info.Discard_Padding) + Wide (Item.Latency), Wide (Total)));
      elsif Info.Discard_Padding > 0 then
         --  The last frames of a packet are still in the decoder when it lags.
         Back := Natural
           (Wide'Min (Wide'Max (Frames_In (Info.Discard_Padding) - Wide (Item.Latency), 0), Wide (Total)));
      end if;
      if Begin_Ns < 0 then
         declare
            --  The first frame at time 0, to the nearest frame: times are whole nanoseconds, so the frame at 0 may
            --  come out a nanosecond before it.
            Half   : constant Wide := Second / (2 * Rate);
            Before : Wide := 0;
         begin
            while Before < Wide (Total) and then Time_Of (Begin_Frame + Before) < -Half loop
               Before := Before + 1;
            end loop;
            Front := Natural (Wide'Max (Wide (Front), Before));
         end;
      end if;
      if Item.Start_Known then
         declare
            Early : constant Wide := Wide (Item.Start_Time) - Time_Of (Begin_Frame);
         begin
            if Early > 0 then
               Front := Natural'Max (Front, Natural (Wide'Min (Early * Rate / Second, Wide (Total))));
            end if;
            Item.Start_Known := Front = Total;
         end;
      end if;
      Front := Natural'Max (Front, Unsettled);
      Back := Natural'Min (Back, Total - Front);
      Keep (Samples, Front, Total - Front - Back);
      Start := Tick (Wide'Max (0, Time_Of (Begin_Frame + Wide (Front))));
   end Decode_All;

   --  Decode_All, and the channels wanted.
   procedure Decode_Wanted
     (Item    : in out Audio_Decoder;
      Packet  : Videolib.Packets.Packet;
      Samples : in out Audiolib.Buffers.Buffer;
      Start   : out Tick;
      Status  : out Status_Code)
   is
      Result : Audiolib.Status_Code;
   begin
      if Item.Wanted = As_Coded then
         Decode_All (Item, Packet, Samples, Start, Status);
         return;
      end if;
      Decode_All (Item, Packet, Item.Coded, Start, Status);
      if Status /= Ok then
         Samples.Clear;
         return;
      end if;
      declare
         Places : constant Audiolib.Descriptions.Position_Array := Positions (Item);
      begin
         if Item.Wanted = Mask_Order then
            Audiolib.Mixing.Arrange
              (Item.Coded, Audiolib.Mixing.Order (Places, Item.Coded.Channels), Samples, Result);
         else
            Audiolib.Mixing.Mix_Down
              (Item.Coded, Places, Targets (Item.Wanted), Audiolib.Mixing.Safe, Samples, Result);
         end if;
      end;
      Status := To_Status (Result);
   end Decode_Wanted;

   procedure Decode
     (Item    : in out Audio_Decoder;
      Packet  : Videolib.Packets.Packet;
      Samples : in out Audiolib.Buffers.Buffer;
      Start   : out Tick;
      Status  : out Status_Code) is
   begin
      Decode_Wanted (Item, Packet, Samples, Start, Status);
   end Decode;

   procedure Drain
     (Item    : in out Audio_Decoder;
      Samples : in out Audiolib.Buffers.Buffer;
      Start   : out Tick;
      Status  : out Status_Code)
   is
      None : Videolib.Packets.Packet;
   begin
      Decode_Wanted (Item, None, Samples, Start, Status);
   end Drain;

   procedure Reset (Item : in out Audio_Decoder) is
   begin
      if Item.Configured then
         Item.Core.Reset;
         Item.Lead_In := (if Item.Streamed then 1 else Item.Lead_Packets);
      end if;
      Item.Anchor_Ns := 0;
      Item.Anchor_Frames := 0;
      Item.Continuing := False;
      Item.Start_Known := False;
   end Reset;

   procedure Start_At (Item : in out Audio_Decoder; Time : Tick) is
   begin
      Item.Start_Known := True;
      Item.Start_Time := Time;
   end Start_At;

   function Diagnostics (Item : Audio_Decoder) return Audiolib.Diagnostics.Diagnostic_List is (Item.Diags);

end Videolib.Audio;
