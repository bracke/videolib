with Ada.Unchecked_Deallocation;
with Videolib.Formats;
with Videolib.Internal.Byte_Lists;
with Videolib.Internal.Muxing;
with Videolib.Internal.Packet_Timing;
with Videolib.Internal.Stream_Forms;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Readers;

package body Videolib.Copying is

   use Ada.Strings.Unbounded;
   use Videolib.Timestamps;
   use type Byte;
   use type Byte_Offset;
   use type Videolib.Tracks.Track_Kind;

   package Forms renames Videolib.Internal.Stream_Forms;
   package Timing renames Videolib.Internal.Packet_Timing;
   package Packet_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Packets.Packet, Videolib.Packets."=");
   package Info_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Metadata.Media_Info, Videolib.Metadata."=");

   Milliseconds_In : constant := 1_000_000;

   --  Sound that a decoder gets before the sound that is to be heard, where the container can say so.
   Warm_Up : constant Tick := 100 * Milliseconds_In;

   --  Sound may outlast the pictures of a piece by so much; the next piece's sound then begins later. Otherwise the
   --  next piece waits for its end.
   Overhang : constant Tick := 100 * Milliseconds_In;

   --  Pictures shown after the end of a piece that are looked at for earlier ones behind them, when no time of
   --  decoding tells: H.264 reorders no more.
   Most_Late : constant := 16;

   --  How far other tracks are read past the end of the pictures.
   Read_On : constant Tick := 2_000 * Milliseconds_In;

   --  Packets that may come before the first picture of a piece.
   Most_Early : constant := 4_096;

   No_Limit : constant Tick := Tick'Last / 4;

   type Form_Access is access Forms.Form;
   procedure Free is new Ada.Unchecked_Deallocation (Forms.Form, Form_Access);

   --  A track that is copied. Times are in nanoseconds; those that begin with Out_ in the new file.
   --  @field In_Id Its number in the piece under way; No_Track when the piece has none.
   --  @field In_Info What that piece says about it.
   --  @field Number Its number in the new file.
   --  @field First_Info What the first piece says about it.
   --  @field Form How the first piece codes it, once a packet was seen.
   --  @field Now_Form How the piece under way does.
   --  @field Order Finds the time of presentation or of decoding when the packets of a cut lack one; Ordered says
   --  that they pass it.
   --  @field Seen Whether a packet of the piece came, while its beginning is looked for.
   --  @field Begun Whether a packet of the piece was written.
   --  @field Done Whether the piece needs no more.
   --  @field Shift What is added to the times of the piece's packets.
   --  @field Out_End Where the last packet ends.
   --  @field Step The time of a picture, when packets do not say how long they last.
   --  @field Last_Start When the last packet began.
   --  @field Late Packets behind the end of the piece, which may still be needed.
   type Track_State is limited record
      In_Id      : Track_Id := No_Track;
      In_Info    : Videolib.Tracks.Track_Info;
      Number     : Track_Id := No_Track;
      First_Info : Videolib.Tracks.Track_Info;
      Form       : Form_Access;
      Now_Form   : Form_Access;
      Order      : Timing.Sequencer;
      Ordered    : Boolean := False;
      Seen       : Boolean := False;
      Begun      : Boolean := False;
      Ever       : Boolean := False;
      Done       : Boolean := False;
      Shift      : Tick := 0;
      Out_End    : Tick := 0;
      Step       : Tick := 0;
      Last_Start : Tick := 0;
      Late       : Packet_Vectors.Vector;
   end record;

   type Track_Access is access Track_State;
   procedure Free is new Ada.Unchecked_Deallocation (Track_State, Track_Access);
   package State_Vectors is new Ada.Containers.Vectors (Positive, Track_Access);

   --  A strand under way.
   --  @field Files What its pieces say about themselves.
   --  @field Tracks Its tracks; Lead is the place of the one that pieces begin and end with.
   --  @field Whole Whether the piece is copied as it is: a first one without a beginning.
   --  @field Asked Where the piece is to begin, in its own time.
   --  @field Start Where it begins.
   --  @field Limit Where it ends.
   --  @field Placed Where Start is in the new file.
   --  @field Early Packets that came before Start was known.
   --  @field Progress How far the new file has got.
   type Strand_State is limited record
      Reader   : Videolib.Readers.Reader;
      Files    : Info_Vectors.Vector;
      Tracks   : State_Vectors.Vector;
      Lead     : Natural := 0;
      Piece    : Natural := 0;
      Whole    : Boolean := False;
      Asked    : Tick := 0;
      Start    : Tick := 0;
      Limit    : Tick := No_Limit;
      Placed   : Tick := 0;
      Early    : Packet_Vectors.Vector;
      Next     : Positive := 1;
      Drained  : Boolean := False;
      Progress : Tick := 0;
      Ended    : Boolean := False;
   end record;

   type Strand_Access is access Strand_State;
   procedure Free is new Ada.Unchecked_Deallocation (Strand_State, Strand_Access);
   package Work_Vectors is new Ada.Containers.Vectors (Positive, Strand_Access);

   function In_Nanoseconds (Value : Tick; Base : Time_Base) return Tick renames
     Videolib.Internal.Muxing.Nanoseconds;

   function Convert (Value : Tick; From, To : Time_Base) return Tick renames Videolib.Internal.Muxing.Convert;

   --  How much later than they are heard the packets of a track are timed.
   function Lead_Of (Track : Videolib.Tracks.Track_Info) return Tick is
     (if Track.Audio.Delay_Known then In_Nanoseconds (Track.Audio.Codec_Delay, Track.Time_Base) else 0);

   --  When a packet is shown or heard.
   function Start_Of (Track : Track_State; Info : Videolib.Packets.Packet_Info) return Tick is
     (In_Nanoseconds ((if Info.PTS.Known then Info.PTS.Value else Info.DTS.Value), Info.Time_Base)
      - Lead_Of (Track.In_Info));

   --  How long it lasts.
   function Length_Of (Track : Track_State; Info : Videolib.Packets.Packet_Info) return Tick is
     (if Info.Duration.Known then In_Nanoseconds (Info.Duration.Value, Info.Time_Base)
      elsif Track.In_Info.Kind = Videolib.Tracks.Video_Track and then Track.In_Info.Video.Rate_Known
      then Convert (1, (Track.In_Info.Video.Frame_Rate.Denominator, Track.In_Info.Video.Frame_Rate.Numerator),
                    Nanoseconds)
      else Track.Step);

   --  Whether the packets of a sound codec stand alone.
   function Stands_Alone (Codec : Codec_Id) return Boolean is
     (Codec in PCM_Audio | FLAC | ALAC | ADPCM | WavPack | TTA);

   --  Whether a piece of a strand may be copied as the first piece's tracks are.
   function Alike (Left, Right : Videolib.Tracks.Track_Info) return Boolean is
     (Left.Codec = Right.Codec
      and then (case Left.Kind is
                   when Videolib.Tracks.Video_Track =>
                      Left.Video.Coded_Width = Right.Video.Coded_Width
                        and then Left.Video.Coded_Height = Right.Video.Coded_Height,
                   when Videolib.Tracks.Audio_Track =>
                      Left.Audio.Channels = Right.Audio.Channels
                        and then Left.Audio.Sample_Rate = Right.Audio.Sample_Rate,
                   when others => True));

   --  The track of Info that corresponds to Wanted, one of First.
   function Partner
     (First, Info : Videolib.Metadata.Media_Info; Wanted : Track_Id) return Videolib.Tracks.Track_Info
   is
      Kind  : Videolib.Tracks.Track_Kind := Videolib.Tracks.Other_Track;
      Place : Natural := 0;
   begin
      for T of First.Tracks loop
         if T.Id = Wanted then
            Kind := T.Kind;
         end if;
      end loop;
      for T of First.Tracks loop
         if T.Kind = Kind then
            Place := Place + 1;
            exit when T.Id = Wanted;
         end if;
      end loop;
      for T of Info.Tracks loop
         if T.Kind = Kind then
            Place := Place - 1;
            if Place = 0 then
               return T;
            end if;
         end if;
      end loop;
      return (others => <>);
   end Partner;

   procedure Copy
     (Strands   : Strand_Vectors.Vector;
      Target    : not null access Videolib.Outputs.Output;
      Container : Container_Kind;
      Report    : out Copy_Report;
      Status    : out Status_Code;
      Options   : Copy_Options := (others => <>))
   is
      --  Whether the container can say that the beginning of the sound is not to be heard.
      Trims : constant Boolean := Container in Matroska | WebM | MP4 | QuickTime;

      Works  : Work_Vectors.Vector;
      Writer : Videolib.Writers.Writer;
      About  : Videolib.Writers.Writer_Options := Options.About;
      Delta_All : Tick := 0;     --  how much later than asked for all strands are
      Total  : Tick := 0;        --  the expected length
      Told   : Tick := -1;       --  the time that the watcher knows
      Next_Cue : array (1 .. Natural (Options.Captions.Length)) of Positive := [others => 1];
      Cue_Track : array (Next_Cue'Range) of Track_Id := [others => No_Track];

      procedure Open_Piece
        (Work : in out Strand_State; Item : Strand; Number : Positive; Status : out Status_Code)
      is
         P       : Piece renames Item.Pieces (Number);
         Choice  : Videolib.Readers.Reader_Options := Videolib.Readers.Default_Options;
      begin
         Videolib.Readers.Close (Work.Reader);
         Choice.Include_Audio := True;
         Choice.Include_Subtitles := True;
         Choice.Require_Video := False;
         Choice.Token := Options.Token;
         if P.Source /= null then
            Videolib.Readers.Open (Work.Reader, P.Source.all, Choice, Options.Bounds, Status);
         else
            Videolib.Readers.Open_File (Work.Reader, To_String (P.Path), Choice, Options.Bounds, Status);
         end if;
      end Open_Piece;

      function Begin_Of (P : Piece) return Tick is (if P.First.Known then P.First.Value else 0);

      --  Where a piece will end, as far as its file says; 0 when it does not.
      function Expected_End (P : Piece; Info : Videolib.Metadata.Media_Info) return Tick is
         Stop : Tick := (if Info.Duration.Known then Info.Duration.Value else 0);
      begin
         if P.Last.Known and then (Stop = 0 or else P.Last.Value < Stop) then
            Stop := P.Last.Value;
         end if;
         return Stop;
      end Expected_End;

      --  Look at all inputs, before anything is written, and choose the tracks.
      procedure Plan (Status : out Status_Code) is
         Length : Tick;
      begin
         Status := (if Strands.Is_Empty then Invalid_Argument else Ok);
         for S in 1 .. Strands.Last_Index loop
            exit when Status /= Ok;
            declare
               Item : constant Strand := Strands (S);
               Work : constant Strand_Access := new Strand_State;
               Wish : Videolib.Tracks.Track_Id_Vectors.Vector := Item.Tracks;
               Why  : Status_Code;
            begin
               Works.Append (Work);
               Report.Strand := S;
               Length := 0;
               if Item.Pieces.Is_Empty then
                  Status := Invalid_Argument;
                  return;
               end if;
               for P in 1 .. Item.Pieces.Last_Index loop
                  Report.Piece := P;
                  if Item.Pieces (P).Last.Known
                    and then Item.Pieces (P).Last.Value <= Begin_Of (Item.Pieces (P))
                  then
                     Status := Invalid_Argument;
                     return;
                  end if;
                  Open_Piece (Work.all, Item, P, Status);
                  if Status /= Ok then
                     return;
                  elsif Item.Pieces (P).First.Known and then Item.Pieces (P).First.Value > 0
                    and then not Videolib.Readers.Can_Seek (Work.Reader)
                  then
                     Status := Not_Seekable;
                     return;
                  end if;
                  Work.Files.Append (Videolib.Readers.Inspect (Work.Reader));
                  Length := Length
                    + Tick'Max (0, Expected_End (Item.Pieces (P), Work.Files (P)) - Begin_Of (Item.Pieces (P)));
                  if P = 1 and then S = 1 and then Options.Keep_Files then
                     for K in 1 .. Work.Files (1).Attachments.Last_Index loop
                        declare
                           File : constant Videolib.Metadata.Attachment := Work.Files (1).Attachments (K);
                           Copy : Videolib.Writers.Attached_File;
                        begin
                           if Container = Matroska then
                              Videolib.Readers.Read_Attachment
                                (Work.Reader, K, Options.Max_Attachment, Copy.Data, Why);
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
               end loop;
               Total := Tick'Max (Total, Length);
               Report.Piece := 1;
               if Wish.Is_Empty then
                  for T of Work.Files (1).Tracks loop
                     if T.Kind /= Videolib.Tracks.Other_Track then
                        Wish.Append (T.Id);
                     end if;
                  end loop;
               end if;
               for Id of Wish loop
                  Why := Invalid_Argument;
                  for T of Work.Files (1).Tracks loop
                     if T.Id = Id then
                        Why := Videolib.Writers.Can_Store (Container, T);
                        if Why = Ok then
                           Work.Tracks.Append
                             (new Track_State'(First_Info => T, others => <>));
                        elsif Item.Tracks.Is_Empty then
                           Report.Tracks.Append (Track_Report'(S, Id, No_Track, T.Codec, Why));
                           Why := Ok;
                        end if;
                     end if;
                  end loop;
                  if Why /= Ok then
                     Status := Why;
                     return;
                  end if;
               end loop;
               for P in 2 .. Item.Pieces.Last_Index loop
                  Report.Piece := P;
                  for T of Work.Tracks loop
                     declare
                        Other : constant Videolib.Tracks.Track_Info :=
                          Partner (Work.Files (1), Work.Files (P), T.First_Info.Id);
                     begin
                        if (Other.Id = No_Track and then T.First_Info.Kind /= Videolib.Tracks.Subtitle_Track)
                          or else (Other.Id /= No_Track and then not Alike (T.First_Info, Other))
                        then
                           Status := Unsupported_Feature;
                           return;
                        end if;
                     end;
                  end loop;
               end loop;
               --  Pieces begin and end with the first track of pictures, else with the first of sound.
               for Kind in Videolib.Tracks.Video_Track .. Videolib.Tracks.Subtitle_Track loop
                  for K in 1 .. Work.Tracks.Last_Index loop
                     if Work.Lead = 0 and then Work.Tracks (K).First_Info.Kind = Kind then
                        Work.Lead := K;
                     end if;
                  end loop;
               end loop;
               Work.Ended := Work.Tracks.Is_Empty;
            end;
         end loop;
         Report.Strand := 0;
         Report.Piece := 0;
         if Status = Ok and then (for all W of Works => W.Tracks.Is_Empty) and then Options.Captions.Is_Empty then
            Status := (if Report.Tracks.Is_Empty then Invalid_Argument else Unsupported_Codec);
         end if;
      end Plan;

      --  Write a packet at its new time.
      procedure Emit
        (Work : in out Strand_State; T : in out Track_State; Packet : Videolib.Packets.Packet; Status : out Status_Code)
      is
         Info   : Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
         Begins : Tick := Start_Of (T, Info);
         Lasts  : Tick := Length_Of (T, Info);
         Sound  : constant Boolean := T.In_Info.Kind = Videolib.Tracks.Audio_Track;
         Words  : constant Boolean := T.In_Info.Kind = Videolib.Tracks.Subtitle_Track;
         Copy   : Videolib.Packets.Packet := Packet;
         Moved  : Boolean := False;

         function Shifted (Value : Timestamp) return Timestamp is
           (if not Value.Known then Unknown
            else At_Tick (Convert (Value.Value, Info.Time_Base, T.First_Info.Time_Base)
                          + Convert (T.Shift - Lead_Of (T.In_Info) + Lead_Of (T.First_Info), Nanoseconds,
                                     T.First_Info.Time_Base)));

         --  Give H.264 the framing of the first piece.
         procedure Reframe (Data : Byte_Array) is
            List : Videolib.Internal.Byte_Lists.Byte_List;
         begin
            if T.Form.Unit_Length = 0 then
               Forms.With_Start_Codes (T.Now_Form.all, Data, Info.Random_Access, List, Status);
               Info.Framing := Videolib.Packets.Annex_B;
            elsif T.Form.Unit_Length = 4 then
               Forms.With_Lengths (T.Now_Form.all, Data, List, Status);
               Info.Framing := Videolib.Packets.Length_Prefixed_4;
            else
               Status := Unsupported_Feature;
            end if;
            if Status = Ok then
               Videolib.Packets.Create (Copy, Info, List.Data, Options.About.Max_Packet, Status);
            end if;
         end Reframe;
      begin
         Status := Ok;
         if not T.Begun then
            T.Shift := (if Work.Whole then Delta_All else Work.Placed - Work.Start);
            if Sound and then T.Ever then
               --  The sound goes on where it ended.
               declare
                  Apart : constant Tick := T.Out_End - (Begins + T.Shift);
               begin
                  if abs Apart <= Lasts / 2 + 2 * Milliseconds_In then
                     T.Shift := T.Shift + Apart;
                  end if;
               end;
            end if;
            Info.Discontinuity := Info.Discontinuity or else T.Ever;
            Moved := True;
         end if;
         T.Begun := True;
         T.Ever := True;
         if Words and then not Work.Whole and then Begins < Work.Start then
            Lasts := Lasts - (Work.Start - Begins);
            if Info.PTS.Known then
               Info.PTS.Value := Info.PTS.Value + Convert (Work.Start - Begins, Nanoseconds, Info.Time_Base);
            end if;
            Info.DTS := Info.PTS;
            Begins := Work.Start;
            Moved := True;
         end if;
         if Words and then Begins + Lasts > Work.Limit then
            Lasts := Work.Limit - Begins;
            Moved := True;
         end if;
         if Moved and then Words and then Info.Duration.Known then
            Info.Duration.Value := Convert (Lasts, Nanoseconds, Info.Time_Base);
         end if;
         if T.Shift /= 0 or else Info.Time_Base /= T.First_Info.Time_Base
           or else Lead_Of (T.In_Info) /= Lead_Of (T.First_Info)
         then
            Info.PTS := Shifted (Info.PTS);
            Info.DTS := Shifted (Info.DTS);
            if Info.Duration.Known then
               Info.Duration.Value := Convert (Info.Duration.Value, Info.Time_Base, T.First_Info.Time_Base);
            end if;
            Info.Discard_Padding := Convert (Info.Discard_Padding, Info.Time_Base, T.First_Info.Time_Base);
            Info.Time_Base := T.First_Info.Time_Base;
         end if;
         if Work.Piece < Work.Files.Last_Index then
            Info.Discard_Padding := 0;
         end if;
         Info.Track := T.Number;
         if T.Form /= null and then T.Now_Form /= null and then T.Form.Unit_Length /= T.Now_Form.Unit_Length then
            Videolib.Packets.Read_Payload (Packet, Reframe'Access);
         else
            Videolib.Packets.Set_Info (Copy, Info);
         end if;
         if Status = Ok then
            Videolib.Writers.Write (Writer, Copy, Status);
         end if;
         if Status /= Ok then
            return;
         end if;
         Report.Packets := Report.Packets + 1;
         if T.In_Info.Kind = Videolib.Tracks.Video_Track then
            if Begins > T.Last_Start and then (T.Step = 0 or else Begins - T.Last_Start < T.Step) then
               T.Step := Begins - T.Last_Start;
            end if;
            T.Last_Start := Begins;
         end if;
         T.Out_End := Tick'Max (T.Out_End, Begins + Lasts + T.Shift);
         Work.Progress := Tick'Max (Work.Progress, Begins + T.Shift);
      end Emit;

      --  Settle how a piece codes a track, with its first packet.
      procedure Settle (T : in out Track_State; Packet : Videolib.Packets.Packet; Status : out Status_Code) is
         Data : constant Byte_Array := Videolib.Packets.Payload (Packet);
      begin
         T.Now_Form := new Forms.Form;
         Forms.Describe (T.In_Info, Data, T.Now_Form.all, Status);
         if Status /= Ok then
            return;
         elsif T.Form = null then
            T.Form := T.Now_Form;
         elsif not Forms.Same (T.Form.all, T.Now_Form.all)
           and then not (T.In_Info.Codec in MPEG1_Video | MPEG2_Video | MPEG4_Part2 | VC1
                         and then Forms.Leading_Headers (T.In_Info.Codec, Data)'Length > 0)
         then
            Status := Unsupported_Feature;
         end if;
      end Settle;

      --  Whether decoding can start at a packet although other pictures came before it. Pictures of H.264 count from
      --  the last IDR picture, and those of an open group of pictures would be mixed with the ones before the join.
      function Joins (T : Track_State; Packet : Videolib.Packets.Packet) return Boolean is
         Found, Good : Boolean := False;

         procedure Look (Unit : Byte_Array) is
         begin
            Found := Found or else Unit (Unit'First) mod 32 = 5;
         end Look;
      begin
         if T.In_Info.Codec /= AVC then
            return True;
         end if;
         Forms.For_Units (Videolib.Packets.Payload (Packet), T.Now_Form.Unit_Length, Look'Access, Good);
         return Found and then Good;
      end Joins;

      --  The next packet of the piece under way. Those of a cut have both times.
      procedure Fetch (Work : in out Strand_State; Packet : out Videolib.Packets.Packet; Status : out Status_Code) is
         Found : Boolean;
      begin
         loop
            for T of Work.Tracks loop
               if T.Ordered then
                  Timing.Take (T.Order, Packet, Found);
                  if Found then
                     Status := Ok;
                     return;
                  end if;
               end if;
            end loop;
            if Work.Drained then
               Status := End_Of_Stream;
               return;
            end if;
            Videolib.Readers.Next_Packet (Work.Reader, Packet, Status);
            if Status = End_Of_Stream then
               Work.Drained := True;
               for T of Work.Tracks loop
                  if T.Ordered then
                     Timing.Finish (T.Order);
                  end if;
               end loop;
            elsif Status /= Ok then
               return;
            else
               Found := False;
               for T of Work.Tracks loop
                  if T.In_Id = Videolib.Packets.Info (Packet).Track then
                     if T.Now_Form = null then
                        Settle (T.all, Packet, Status);
                        if Status /= Ok then
                           return;
                        end if;
                        declare
                           Info : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
                        begin
                           T.Ordered := T.In_Info.Kind = Videolib.Tracks.Video_Track
                             and then not (Work.Whole and then Work.Limit = No_Limit)
                             and then (not Info.PTS.Known or else not Info.DTS.Known);
                        end;
                        if T.Ordered then
                           Timing.Start (T.Order, T.Now_Form.all, Options.About.Max_Packet);
                        end if;
                     end if;
                     if T.Ordered then
                        Timing.Put (T.Order, Packet, Status);
                        if Status /= Ok then
                           return;
                        end if;
                        Found := True;
                     end if;
                  end if;
               end loop;
               if not Found then
                  return;
               end if;
            end if;
         end loop;
      end Fetch;

      --  Take a packet of the piece whose beginning is known.
      procedure Take (Work : in out Strand_State; Packet : Videolib.Packets.Packet; Status : out Status_Code) is
         Info  : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
         Place : Natural := 0;
      begin
         Status := Ok;
         for K in 1 .. Work.Tracks.Last_Index loop
            if Work.Tracks (K).In_Id = Info.Track then
               Place := K;
            end if;
         end loop;
         if Place = 0 or else Work.Tracks (Place).Done then
            return;
         end if;
         declare
            T      : Track_State renames Work.Tracks (Place).all;
            Begins : constant Tick := Start_Of (T, Info);
            Lasts  : constant Tick := Length_Of (T, Info);
         begin
            case T.In_Info.Kind is
               when Videolib.Tracks.Video_Track =>
                  if not Work.Whole then
                     if (not T.Begun and then T.Late.Is_Empty and then not Info.Random_Access)
                       or else (Info.PTS.Known and then Begins < Work.Start)
                     then
                        --  Not decodable without what came before, or shown before the beginning.
                        return;
                     end if;
                  end if;
                  if Info.DTS.Known
                    and then In_Nanoseconds (Info.DTS.Value, Info.Time_Base) - Lead_Of (T.In_Info) >= Work.Limit
                  then
                     T.Done := True;
                  elsif Begins >= Work.Limit then
                     T.Late.Append (Packet);
                     T.Done := not Info.DTS.Known
                       and then (Info.Random_Access or else Natural (T.Late.Length) > Most_Late);
                  else
                     --  The late ones before it are needed for it, and then all that are shown before those.
                     for Other of T.Late loop
                        Work.Limit := Tick'Max (Work.Limit, Start_Of (T, Videolib.Packets.Info (Other)) + 1);
                        Emit (Work, T, Other, Status);
                        exit when Status /= Ok;
                     end loop;
                     T.Late.Clear;
                     if Status = Ok then
                        Emit (Work, T, Packet, Status);
                     end if;
                  end if;
                  if T.Done then
                     T.Late.Clear;
                  end if;
               when Videolib.Tracks.Audio_Track =>
                  if Work.Whole then
                     null;
                  elsif Trims and then not T.Ever and then Work.Placed = 0 then
                     if Begins + Lasts <= Work.Start - (if Stands_Alone (T.In_Info.Codec) then 0 else Warm_Up) then
                        return;
                     end if;
                  elsif T.Ever and then not T.Begun then
                     --  The packet that joins best, which may begin a little before the pictures.
                     if Begins + Lasts <= Work.Start
                       or else Begins + Lasts / 2 - Work.Start + Work.Placed < T.Out_End
                     then
                        return;
                     end if;
                  elsif not T.Begun and then Begins + Lasts / 2 < Work.Start then
                     return;
                  end if;
                  if Begins >= Work.Limit + Read_On then
                     T.Done := True;
                  elsif Begins + Lasts / 2 >= Work.Limit then
                     --  The end may still move a little.
                     T.Late.Append (Packet);
                  else
                     Emit (Work, T, Packet, Status);
                  end if;
               when others =>
                  if Begins >= Work.Limit then
                     T.Done := True;
                  elsif Work.Whole or else Begins >= Work.Start
                    or else (Info.Duration.Known and then Begins + Lasts > Work.Start)
                  then
                     Emit (Work, T, Packet, Status);
                  end if;
            end case;
            if Work.Limit < No_Limit and then Begins >= Work.Limit + Read_On
              and then Work.Tracks (Work.Lead).Done
            then
               for Other of Work.Tracks loop
                  Other.Done := True;
               end loop;
            end if;
         end;
      end Take;

      --  Open the next piece of a strand, go to its beginning and find out where that is.
      procedure Begin_Piece (S : Positive; Status : out Status_Code) is
         Work   : Strand_State renames Works (S).all;
         Item   : constant Strand := Strands (S);
         Wanted : Videolib.Tracks.Track_Id_Vectors.Vector;
         Packet : Videolib.Packets.Packet;
         Found  : Boolean := False;
         First  : Tick := Tick'Last;
         Earlier : Boolean := False;       --  decoding can't start at the picture found
         Before  : Tick := Tick'Last;      --  where that was

         --  Go to the last point of random access at or before a time.
         procedure Go_To (Time : Tick) is
            Main   : Track_State renames Work.Tracks (Work.Lead).all;
            Sought : Videolib.Readers.Seek_Result;
         begin
            Videolib.Readers.Seek (Work.Reader, Main.In_Id, Time + Lead_Of (Main.In_Info),
                                   Videolib.Readers.Previous_Sync, Sought, Status);
            Work.Drained := False;
            for T of Work.Tracks loop
               if T.Ordered then
                  Timing.Start (T.Order, T.Now_Form.all, Options.About.Max_Packet);
               end if;
            end loop;
         end Go_To;
      begin
         Work.Piece := Work.Piece + 1;
         Report.Strand := S;
         Report.Piece := Work.Piece;
         Work.Early.Clear;
         Work.Next := 1;
         Work.Drained := False;
         Open_Piece (Work, Item, Work.Piece, Status);
         if Status /= Ok then
            return;
         end if;
         for T of Work.Tracks loop
            T.In_Info :=
              (if Work.Piece = 1 then T.First_Info
               else Partner (Work.Files (1), Work.Files (Work.Piece), T.First_Info.Id));
            T.In_Id := T.In_Info.Id;
            if T.Now_Form /= T.Form then
               Free (T.Now_Form);
            end if;
            T.Now_Form := null;
            T.Ordered := False;
            T.Seen := False;
            T.Begun := False;
            T.Done := T.In_Id = No_Track;
            T.Step := 0;
            T.Last_Start := 0;
            T.Late.Clear;
            if T.In_Id /= No_Track then
               Wanted.Append (T.In_Id);
            end if;
         end loop;
         Videolib.Readers.Select_Tracks (Work.Reader, Wanted, Status);
         if Status /= Ok then
            return;
         end if;
         declare
            P    : constant Piece := Item.Pieces (Work.Piece);
            Main : Track_State renames Work.Tracks (Work.Lead).all;
            Kind : constant Videolib.Tracks.Track_Kind := Main.In_Info.Kind;
         begin
            Work.Asked := Begin_Of (P);
            Work.Limit := (if P.Last.Known then P.Last.Value else No_Limit);
            if Work.Piece = 1 and then Kind /= Videolib.Tracks.Video_Track then
               --  It begins with the pictures of the others.
               Work.Asked := Tick'Max (0, Work.Asked - Delta_All);
            end if;
            Work.Whole := Work.Piece = 1 and then Work.Asked = 0;
            if Work.Asked > 0 then
               Go_To (Work.Asked);
               if Status /= Ok then
                  return;
               end if;
            end if;
            if Work.Whole then
               Work.Start := 0;
               return;
            end if;
            --  Read up to the first picture, or, in a piece from the beginning of its file, up to all tracks.
            loop
               Fetch (Work, Packet, Status);
               if Status = End_Of_Stream then
                  Status := Ok;
                  exit;
               elsif Status /= Ok then
                  return;
               end if;
               Work.Early.Append (Packet);
               for T of Work.Tracks loop
                  if T.In_Id = Videolib.Packets.Info (Packet).Track then
                     declare
                        Info   : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
                        Begins : constant Tick := Start_Of (T.all, Info);
                     begin
                        if T.In_Id /= Main.In_Id then
                           if T.In_Info.Kind = Videolib.Tracks.Audio_Track and then Begins >= 0 then
                              First := Tick'Min (First, Begins);
                           end if;
                        elsif not Found
                          and then (if Kind = Videolib.Tracks.Video_Track then Info.Random_Access
                                    else Begins + Length_Of (T.all, Info) > Work.Asked)
                          and then Work.Piece > 1 and then not Joins (T.all, Packet)
                        then
                           --  Look for an earlier one, and at last from the beginning.
                           Earlier := True;
                           Work.Start := Begins;
                        elsif not Found
                          and then (if Kind = Videolib.Tracks.Video_Track then Info.Random_Access
                                    else Begins + Length_Of (T.all, Info) > Work.Asked)
                        then
                           Found := True;
                           Work.Start :=
                             (if Kind = Videolib.Tracks.Video_Track or else not Trims then Begins
                              else Tick'Max (Work.Asked, Begins));
                        end if;
                        T.Seen := True;
                     end;
                  end if;
               end loop;
               if Earlier and then not Found then
                  if Work.Start <= 0 or else Work.Start >= Before then
                     Status := Unsupported_Feature;
                     return;
                  end if;
                  Earlier := False;
                  Before := Work.Start;
                  Work.Early.Clear;
                  Go_To (Before - 1);
                  if Status /= Ok then
                     return;
                  end if;
               end if;
               exit when Found
                 and then (Work.Asked > 0
                           or else (for all T of Work.Tracks =>
                                      T.Seen or else T.Done
                                      or else T.In_Info.Kind = Videolib.Tracks.Subtitle_Track));
               exit when Natural (Work.Early.Length) >= Most_Early;
            end loop;
            for T of Work.Tracks loop
               T.Seen := False;
            end loop;
            if not Found then
               --  Nothing is there that decoding can start at.
               Work.Start := Work.Asked;
            elsif Work.Asked = 0 and then First < Work.Start - Overhang then
               Work.Start := First;
            end if;
         end;
      end Begin_Piece;

      --  What the report says about a piece, once it has its place.
      procedure Note (S : Positive) is
         Work : Strand_State renames Works (S).all;
      begin
         Report.Pieces.Append
           (Piece_Report'(S, Work.Piece, At_Tick (Work.Start),
                          At_Tick (if Work.Whole then Delta_All else Work.Placed)));
         Report.Strand := 0;
         Report.Piece := 0;
      end Note;

      --  End a piece and begin the next one.
      procedure End_Piece (S : Positive; Status : out Status_Code) is
         Work : Strand_State renames Works (S).all;
         Main : Tick;
         Most : Tick := 0;
      begin
         Status := Ok;
         if Work.Limit < No_Limit and then Work.Tracks (Work.Lead).In_Info.Kind = Videolib.Tracks.Video_Track then
            --  The sound lasts as long as the last picture.
            Work.Limit := Tick'Max (Work.Limit, Work.Tracks (Work.Lead).Out_End - Work.Tracks (Work.Lead).Shift);
         end if;
         for T of Work.Tracks loop
            if T.In_Info.Kind = Videolib.Tracks.Audio_Track then
               for P of T.Late loop
                  declare
                     Info : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
                  begin
                     if Start_Of (T.all, Info) + Length_Of (T.all, Info) / 2 < Work.Limit then
                        Emit (Work, T.all, P, Status);
                        if Status /= Ok then
                           return;
                        end if;
                     end if;
                  end;
               end loop;
            end if;
            T.Late.Clear;
            if T.In_Info.Kind /= Videolib.Tracks.Subtitle_Track then
               Most := Tick'Max (Most, T.Out_End);
            end if;
         end loop;
         if Work.Piece >= Strands (S).Pieces.Last_Index then
            Work.Ended := True;
            Videolib.Readers.Close (Work.Reader);
            return;
         end if;
         Main := Work.Tracks (Work.Lead).Out_End;
         Begin_Piece (S, Status);
         Work.Placed := (if Most > Main + Overhang then Most else Main);
         if Status = Ok then
            Note (S);
         end if;
      end End_Piece;

      --  Go on with a strand by one packet.
      procedure Advance (S : Positive; Status : out Status_Code) is
         Work   : Strand_State renames Works (S).all;
         Packet : Videolib.Packets.Packet;
      begin
         if Work.Next <= Work.Early.Last_Index then
            Packet := Work.Early (Work.Next);
            Work.Next := Work.Next + 1;
            Status := Ok;
         elsif (for all T of Work.Tracks => T.Done) then
            Status := End_Of_Stream;
         else
            Fetch (Work, Packet, Status);
         end if;
         if Status = Ok then
            Take (Work, Packet, Status);
         elsif Status = End_Of_Stream then
            End_Piece (S, Status);
         end if;
         if Status /= Ok then
            Report.Strand := S;
            Report.Piece := Work.Piece;
         end if;
      end Advance;

      --  The chapters of the first strand at their new times. The real length of a piece is known only later, so
      --  those behind a cut may be off by the few pictures that a piece is longer than asked for.
      procedure Move_Chapters is
         Work  : Strand_State renames Works (1).all;
         Place : Tick := Delta_All;
         Stop  : Tick;
         From  : Tick;
         Begun : Tick;
      begin
         for P in 1 .. Work.Files.Last_Index loop
            From := Begin_Of (Strands (1).Pieces (P));
            Stop := Expected_End (Strands (1).Pieces (P), Work.Files (P));
            for C of Work.Files (P).Chapters loop
               if C.Start.Known and then (Stop = 0 or else C.Start.Value < Stop)
                 and then (C.Start.Value >= From
                           or else (C.Finish.Known and then C.Finish.Value > From))
               then
                  Begun := Tick'Max (C.Start.Value, From);
                  About.Chapters.Append
                    (Videolib.Metadata.Chapter'
                       (Start  => At_Tick (Begun - From + Place),
                        Finish =>
                          (if not C.Finish.Known then Unknown
                           else At_Tick ((if Stop > 0 then Tick'Min (C.Finish.Value, Stop) else C.Finish.Value)
                                         - From + Place)),
                        Title  => C.Title));
               end if;
            end loop;
            Place := Place + Tick'Max (0, Stop - From);
         end loop;
      end Move_Chapters;

      --  The tracks and what the file says about itself.
      procedure Begin_File (Status : out Status_Code) is
         Number : Track_Id := 0;
      begin
         if Options.Keep_Title and then About.Title = Null_Unbounded_String then
            About.Title := Works (1).Files (1).Title;
         end if;
         if Options.Keep_Tags then
            for G of Works (1).Files (1).Tags loop
               if G.Track = No_Track then
                  About.Tags.Append (G);
               else
                  --  The writer numbers its tracks in the order in which they are added.
                  for K in 1 .. Works (1).Tracks.Last_Index loop
                     if Works (1).Tracks (K).First_Info.Id = G.Track then
                        About.Tags.Append (Videolib.Metadata.Tag'(Track_Id (K), G.Name, G.Value));
                     end if;
                  end loop;
               end if;
            end loop;
         end if;
         if Options.Keep_Chapters and then About.Chapters.Is_Empty then
            Move_Chapters;
         end if;
         Videolib.Writers.Open (Writer, Target, Container, Status, About);
         for S in 1 .. Works.Last_Index loop
            for T of Works (S).Tracks loop
               exit when Status /= Ok;
               Videolib.Writers.Add_Track (Writer, T.First_Info, Number, Status);
               T.Number := Number;
               Report.Tracks.Append (Track_Report'(S, T.First_Info.Id, Number, T.First_Info.Codec, Status));
            end loop;
         end loop;
         for C in Cue_Track'Range loop
            exit when Status /= Ok;
            declare
               Words : Videolib.Tracks.Track_Info;
            begin
               Words.Id := 1;
               Words.Kind := Videolib.Tracks.Subtitle_Track;
               Words.Codec := Text_UTF8;
               Words.Language := Options.Captions (C).Language;
               Words.Name := Options.Captions (C).Name;
               Words.Default := Options.Captions (C).Default;
               Words.Time_Base := Nanoseconds;
               Videolib.Writers.Add_Track (Writer, Words, Cue_Track (C), Status);
               Report.Tracks.Append (Track_Report'(0, Track_Id (C), Cue_Track (C), Text_UTF8, Status));
            end;
         end loop;
      end Begin_File;

      --  Write the added subtitles that begin before a time.
      procedure Put_Cues (Before : Tick; Status : out Status_Code) is
         Packet : Videolib.Packets.Packet;
         Info   : Videolib.Packets.Packet_Info;
      begin
         Status := Ok;
         for C in Next_Cue'Range loop
            while Next_Cue (C) <= Videolib.Subtitles.Length (Options.Captions (C).Cues) loop
               declare
                  Cue  : constant Videolib.Subtitles.Cue :=
                    Videolib.Subtitles.Element (Options.Captions (C).Cues, Next_Cue (C));
                  Text : constant String := To_String (Cue.Text);
                  Data : Byte_Array (1 .. Text'Length);
               begin
                  exit when Cue.Start + Delta_All >= Before;
                  for K in Data'Range loop
                     Data (K) := Character'Pos (Text (Text'First + Natural (K) - 1));
                  end loop;
                  Info := (Track     => Cue_Track (C), PTS => At_Tick (Cue.Start + Delta_All),
                           DTS       => At_Tick (Cue.Start + Delta_All),
                           Duration  => At_Tick (Cue.Finish - Cue.Start), Time_Base => Nanoseconds,
                           Keyframe  => True, Random_Access => True, others => <>);
                  Videolib.Packets.Create (Packet, Info, Data, Options.About.Max_Packet, Status);
                  if Status = Ok then
                     Videolib.Writers.Write (Writer, Packet, Status);
                  end if;
                  if Status /= Ok then
                     return;
                  end if;
                  Report.Packets := Report.Packets + 1;
                  Next_Cue (C) := Next_Cue (C) + 1;
               end;
            end loop;
         end loop;
      end Put_Cues;

      procedure Tell (Now : Tick) is
      begin
         if Options.Watcher /= null and then (Told < 0 or else Now - Told >= Tick'Max (Total / 200, Milliseconds_In))
         then
            Told := Now;
            Options.Watcher.Report
              (Duration (Long_Long_Float (Now) / 1.0E9),
               Duration (Long_Long_Float (if Total > 0 then Tick'Max (Total, Now) else 0) / 1.0E9));
         end if;
      end Tell;

      procedure Run (Status : out Status_Code) is
         Best : Natural;
         Most : Tick := 0;
      begin
         Plan (Status);
         if Status /= Ok then
            return;
         end if;
         --  Pictures first: they decide where everything begins.
         for Pictures in reverse Boolean loop
            for S in 1 .. Works.Last_Index loop
               if not Works (S).Ended
                 and then Pictures =
                   (Works (S).Tracks (Works (S).Lead).First_Info.Kind = Videolib.Tracks.Video_Track)
               then
                  Begin_Piece (S, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  if Pictures and then not Works (S).Whole then
                     Delta_All := Tick'Max (Delta_All, Works (S).Asked - Works (S).Start);
                  end if;
               end if;
            end loop;
         end loop;
         for S in 1 .. Works.Last_Index loop
            if not Works (S).Ended then
               Works (S).Placed :=
                 Tick'Max (0, Delta_All + Works (S).Start - Begin_Of (Strands (S).Pieces (1)));
               Works (S).Progress := Works (S).Placed;
               Note (S);
            end if;
         end loop;
         Total := (if Total > 0 then Total + Delta_All else 0);
         Begin_File (Status);
         while Status = Ok loop
            if Videolib.Limits.Is_Cancelled (Options.Token) then
               Status := Cancelled;
               return;
            end if;
            Best := 0;
            for S in 1 .. Works.Last_Index loop
               if not Works (S).Ended and then (Best = 0 or else Works (S).Progress < Works (Best).Progress) then
                  Best := S;
               end if;
            end loop;
            Put_Cues ((if Best = 0 then No_Limit else Works (Best).Progress), Status);
            exit when Best = 0 or else Status /= Ok;
            Advance (Best, Status);
            Tell (Works (Best).Progress);
         end loop;
         if Status = Ok then
            for W of Works loop
               Videolib.Readers.Close (W.Reader);
               for T of W.Tracks loop
                  Most := Tick'Max (Most, T.Out_End);
               end loop;
            end loop;
            Videolib.Writers.Finish (Writer, Status);
            Report.Length := At_Tick (Most);
            if Status = Ok and then Options.Watcher /= null then
               Total := Most;
               Told := -1;
               Tell (Most);
            end if;
         end if;
      end Run;

      procedure Clean is
      begin
         for W of Works loop
            for T of W.Tracks loop
               if T.Now_Form /= T.Form then
                  Free (T.Now_Form);
               end if;
               Free (T.Form);
               Free (T);
            end loop;
            Free (W);
         end loop;
         Works.Clear;
      end Clean;
   begin
      Report := (others => <>);
      if not Videolib.Writers.Can_Write (Container) then
         Status := Unsupported_Container;
      elsif not Videolib.Outputs.Is_Open (Target.all) then
         Status := Invalid_State;
         return;
      else
         begin
            Run (Status);
         exception
            when others =>
               Clean;
               Videolib.Writers.Abandon (Writer);
               Videolib.Outputs.Discard (Target.all);
               raise;
         end;
         Clean;
      end if;
      if Status /= Ok then
         Videolib.Writers.Abandon (Writer);
         Videolib.Outputs.Discard (Target.all);
      end if;
   end Copy;

   procedure Copy_File
     (Path        : String;
      Target_Path : String;
      Report      : out Copy_Report;
      Status      : out Status_Code;
      First       : Videolib.Timestamps.Timestamp := Videolib.Timestamps.Unknown;
      Last        : Videolib.Timestamps.Timestamp := Videolib.Timestamps.Unknown;
      Replace     : Boolean := False;
      Options     : Copy_Options := (others => <>))
   is
      Target    : aliased Videolib.Outputs.Output;
      Dot       : Natural := 0;
      Container : Container_Kind := Unknown_Container;
      Item      : Strand;
      Strands   : Strand_Vectors.Vector;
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
      Videolib.Outputs.Open_File (Target, Target_Path, Status, Replace => Replace);
      if Status = Ok then
         Item.Pieces.Append
           (Piece'(Path => To_Unbounded_String (Path), Source => null, First => First, Last => Last));
         Strands.Append (Item);
         Copy (Strands, Target'Access, Container, Report, Status, Options);
      end if;
   end Copy_File;

end Videolib.Copying;
