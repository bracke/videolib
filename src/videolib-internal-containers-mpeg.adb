with Ada.Strings.Unbounded;
with Videolib.Internal.Audio_Lead;
with Videolib.Internal.MPEG_Layouts;
with Videolib.Internal.Packet_Bridge;

package body Videolib.Internal.Containers.MPEG is

   use type MPEG_Units.Stream_Form;
   use type Videolib.Tracks.Track_Kind;
   use Videolib.Diagnostics;

   package TS renames Videolib.Timestamps;
   package Walkers renames MPEG_Walkers;

   Clock_Rate : constant := 90_000;

   --  What Open reads at most to find the streams, and at least: streams may begin late.
   Probe_Bytes       : constant Byte_Count := 8 * 1024 * 1024;
   Least_Probe_Bytes : constant Byte_Count := 1024 * 1024;

   --  Bare pictures are indexed at once when the file is no larger.
   Small_File : constant Byte_Count := 16 * 1024 * 1024;

   --  The first and the last size of the piece at the end that is searched for times.
   First_Tail : constant Byte_Count := 1024 * 1024;
   Last_Tail  : constant Byte_Count := 16 * 1024 * 1024;

   --  Halving stops at this distance.
   Near : constant Byte_Count := 256 * 1024;

   --  Pictures are stored out of the order of their times by less than this.
   Disorder : constant Tick := 2 * Clock_Rate;

   --  What pictures wait for their sound at most.
   Most_Held_Bytes : constant Byte_Count := 16 * 1024 * 1024;
   Longest_Hold    : constant Tick := 2 * Clock_Rate;
   Most_Held       : constant := 512;

   Time_Base : constant TS.Time_Base := TS.Make (1, Clock_Rate);

   subtype Bare_Layout is MPEG_Layouts.Picture_Layout;

   function Is_Bare (D : MPEG_Demuxer) return Boolean is (D.Layout.Kind in MPEG_Layouts.Picture_Layout);

   ---------------------------------------------------------------------------------------------------------------

   --  Search what is left of the file for jumps of the clocks.
   procedure Read_Clocks (D : in out MPEG_Demuxer; Env : in out Environment; Status : out Status_Code) is
      Table : constant Walkers.Program_Table := Walkers.Table (D.Main);
      From  : Byte_Count := Byte_Count'Last;
      Start : Byte_Count;
   begin
      for P of Table.Programs loop
         From := Byte_Count'Min (From, P.Clock.Frontier);
      end loop;
      Start := Byte_Count'Max (D.Layout.First, Byte_Count'Max (From, 1) - 1);
      Walkers.Start (D.Scout, Env, D.Layout, Table, Start, Only => Walkers.No_Streams, Quiet => True);
      loop
         Walkers.Step (D.Scout, Env, Status);
         exit when Status /= Ok;
         if Walkers.Position (D.Scout) - Start > Env.Bounds.Max_Seek_Scan_Bytes then
            Status := Over_Limit;
            exit;
         end if;
      end loop;
      if Status = End_Of_Stream then
         Status := Ok;
         D.Clock_Read := True;
      end if;
      declare
         Found : constant Walkers.Program_Table := Walkers.Table (D.Scout);
      begin
         for I in 1 .. Natural (Table.Programs.Length) loop
            Walkers.Set_Clock (D.Main, I, Found.Programs (I).Clock);
         end loop;
      end;
      Walkers.Clear (D.Scout);
   end Read_Clocks;

   --  The time after the last picture or sound of each stream, from the end of the file.
   procedure Read_Ends
     (D : in out MPEG_Demuxer; Env : in out Environment; Owner : Positive; Ends : in out Tick_Vectors.Vector;
      Known : out Boolean; Status : out Status_Code)
   is
      Tail   : Byte_Count := First_Tail;
      Stream : Positive;
      Item   : MPEG_Units.Unit;
      Late   : TS.Timestamp;
   begin
      Known := False;
      loop
         Tail := Byte_Count'Min (Tail, D.Size - D.Layout.First);
         Walkers.Start (D.Scout, Env, D.Layout, Walkers.Table (D.Main), D.Size - Tail, Quiet => True);
         loop
            Walkers.Step (D.Scout, Env, Status);
            exit when Status /= Ok;
            while Walkers.Has_Unit (D.Scout) loop
               Walkers.Take (D.Scout, Stream, Item);
               if Item.PTS.Known then
                  Ends (Stream) := Tick'Max (Ends (Stream), Item.PTS.Value + Tick (Item.Duration));
               end if;
            end loop;
         end loop;
         if Status /= End_Of_Stream then
            exit;
         end if;
         Status := Ok;
         for I in 1 .. Natural (D.Tracks.Length) loop
            Late := Walkers.Latest (D.Scout, I);
            if Late.Known then
               Ends (I) := Tick'Max (Ends (I), Late.Value);
               Known := Known
                 or else (D.Tracks (I).Owner = Owner
                          and then D.Tracks (I).Kind in Videolib.Tracks.Video_Track | Videolib.Tracks.Audio_Track);
            end if;
         end loop;
         exit when Known or else Tail >= Last_Tail or else Tail >= D.Size - D.Layout.First;
         Tail := Tail * 4;
      end loop;
      Walkers.Clear (D.Scout);
   end Read_Ends;

   ---------------------------------------------------------------------------------------------------------------
   --  Files of bare pictures.

   function Time_Of (Item : MPEG_Units.Unit) return TS.Timestamp is
     (if Item.PTS.Known then Item.PTS else Item.DTS);

   --  Index pictures until one that decoding can start with is later than Target, or the file ends.
   procedure Extend_Index
     (D : in out MPEG_Demuxer; Env : in out Environment; Target : Tick; Status : out Status_Code)
   is
      From   : Byte_Count := D.Layout.First;
      Time   : Tick := 0;
      Leads  : TS.Timestamp;
      Stream : Positive;
      Item   : MPEG_Units.Unit;
      When_Shown : TS.Timestamp;
   begin
      Status := Ok;
      if D.Scan_Done
        or else (not Key_Indexes.Is_Empty (D.Keys) and then Key_Indexes.Last_Time (D.Keys) > Target)
      then
         return;
      end if;
      if not Key_Indexes.Is_Empty (D.Keys) then
         From := Key_Indexes.Point (D.Keys, Key_Indexes.Length (D.Keys)).Where.Offset;
         Leads := Key_Indexes.Point (D.Keys, Key_Indexes.Length (D.Keys)).Where.Leads;
         Time := Key_Indexes.Last_Time (D.Keys);
      end if;
      Walkers.Start
        (D.Scout, Env, D.Layout, Walkers.Table (D.Main), From, Quiet => True, Time => Time, Leads => Leads);
      Scan :
      loop
         Walkers.Step (D.Scout, Env, Status);
         exit Scan when Status /= Ok;
         while Walkers.Has_Unit (D.Scout) loop
            Walkers.Take (D.Scout, Stream, Item);
            When_Shown := Time_Of (Item);
            if When_Shown.Known then
               D.Scan_End := Tick'Max (D.Scan_End, When_Shown.Value + Tick (Item.Duration));
               if Item.Key and then (Key_Indexes.Is_Empty (D.Keys) or else Item.Offset > From) then
                  Key_Indexes.Append (D.Keys, When_Shown.Value, (Item.Offset, Item.Leads), Status);
                  if Status = Over_Limit then
                     Add (Env.Diagnostics, Index_Limit, Warning, "key frame index limit reached");
                     Status := Ok;
                     exit Scan;
                  end if;
                  exit Scan when Status /= Ok or else When_Shown.Value > Target;
               end if;
            end if;
         end loop;
         if Walkers.Position (D.Scout) - From > Env.Bounds.Max_Seek_Scan_Bytes then
            Add (Env.Diagnostics, Seek_No_Sync_Point, Warning, "seek scan limit reached");
            exit Scan;
         end if;
      end loop Scan;
      if Status = End_Of_Stream then
         Status := Ok;
         D.Scan_Done := True;
      end if;
      Walkers.Clear (D.Scout);
   end Extend_Index;

   ---------------------------------------------------------------------------------------------------------------

   --  The ticks before a seek target from which on a sound stream is decoded.
   function Lead_Ticks (Track : Videolib.Tracks.Track_Info) return Tick is
      use Videolib.Internal.Audio_Lead;
      Needs   : Lead;
      Samples : Natural_64;
   begin
      if Track.Kind /= Videolib.Tracks.Audio_Track or else Track.Audio.Sample_Rate = 0 then
         return 0;
      end if;
      Needs := Lead_Of (Track.Codec, Track.Audio.Sample_Rate, Track.Audio.Channels = 1, History => History (Track));
      Samples := (if Track.Codec in AAC | DTS | TrueHD | MLP then Natural_64 (Packet_Samples (Track)) else 1_536);
      --  One more for the packet that the target lies in, and some for the bytes an MP3 frame refers back to.
      return Tick
        ((Natural_64 (Needs.Packets) + 1 + (if Needs.Bytes > 0 then 9 else 0)) * Samples * Clock_Rate
         / Track.Audio.Sample_Rate + 1);
   end Lead_Ticks;

   function Reduced (Above, Below : Positive_64) return Ratio is
      A    : Long_Long_Integer := Long_Long_Integer (Above);
      B    : Long_Long_Integer := Long_Long_Integer (Below);
      Rest : Long_Long_Integer;
   begin
      while B > 0 loop
         Rest := A mod B;
         A := B;
         B := Rest;
      end loop;
      return (Above / Positive_64 (A), Below / Positive_64 (A));
   end Reduced;

   function Hexadecimal (Value : Natural) return String is
      Digit : constant String := "0123456789ABCDEF";
   begin
      return "0x" & Digit (Value / 16 mod 16 + 1) & Digit (Value mod 16 + 1);
   end Hexadecimal;

   procedure Describe
     (Track  : in out Videolib.Tracks.Track_Info;
      Stream : Walkers.Stream_Info;
      Shape  : MPEG_Units.Stream_Shape;
      Env    : in out Environment)
   is
      use Ada.Strings.Unbounded;
      use Videolib.Tracks;
   begin
      Track.Container_Number := Natural_64 (Stream.First_Id);
      Track.Kind := Stream.Kind;
      Track.Codec := (if Shape.Known then Shape.Codec else Stream.Codec);
      Track.Codec_Tag :=
        (if Length (Shape.Tag) > 0 then Shape.Tag
         elsif Stream.Stream_Type > 0 then To_Unbounded_String (Hexadecimal (Stream.Stream_Type))
         else Null_Unbounded_String);
      if Stream.Language /= "   " then
         Track.Language := To_Unbounded_String (Stream.Language);
      end if;
      Track.Time_Base := Time_Base;
      Track.Encrypted := Stream.Scrambled and then not Shape.Known;
      Track.Support := Ok;
      if Byte_Count (Shape.Setup.Length) > Env.Bounds.Max_Metadata_Field and then Shape.Codec in DTS | TrueHD | MLP then
         --  Its first frame, which the first packet brings again.
         Track.Codec_Private.Clear;
      elsif Byte_Count (Shape.Setup.Length) > Env.Bounds.Max_Metadata_Field then
         Track.Support := Over_Limit;
         Add (Env.Diagnostics, Metadata_Limit, Warning, "codec configuration beyond Max_Metadata_Field");
      else
         Track.Codec_Private := Shape.Setup;
      end if;
      if Stream.Codec in PGS_Subtitle | DVB_Subtitle then
         Track.Codec_Private := Stream.Setup;
      end if;
      if Stream.Form = MPEG_Units.Whole_Packets and then Stream.Codec not in Picture_Subtitle_Codec then
         Track.Support := Unsupported_Codec;
      elsif not Shape.Known and then not Track.Encrypted and then Stream.Codec not in Picture_Subtitle_Codec then
         --  The map names it, but nothing that can be decoded was found.
         Track.Support := Malformed;
      end if;
      case Track.Kind is
         when Video_Track =>
            if Shape.Width > 0 and then Shape.Height > 0 then
               Track.Video.Size_Known := True;
               Track.Video.Coded_Width := Shape.Width;
               Track.Video.Coded_Height := Shape.Height;
            end if;
            if Shape.Aspect_Width > 0 and then Shape.Aspect_Height > 0 then
               Track.Video.Aspect_Known := True;
               Track.Video.Sample_Aspect := (Positive_64 (Shape.Aspect_Width), Positive_64 (Shape.Aspect_Height));
            end if;
            if Shape.Rate_Above > 0 then
               Track.Video.Rate_Known := True;
               Track.Video.Frame_Rate := Reduced (Positive_64 (Shape.Rate_Above), Positive_64 (Shape.Rate_Below));
            end if;
            Track.Video.Scan := Shape.Scan;
            Track.Video.Colour := Shape.Colour;
         when Audio_Track =>
            Track.Audio.Rate_Known := Shape.Sample_Rate > 0;
            Track.Audio.Sample_Rate := Natural_64 (Shape.Sample_Rate);
            Track.Audio.Channels_Known := Shape.Channels > 0;
            Track.Audio.Channels := Shape.Channels;
            Track.Audio.Bits_Known := Shape.Bits > 0;
            Track.Audio.Bits_Per_Sample := Shape.Bits;
         when Subtitle_Track | Other_Track =>
            null;
      end case;
   end Describe;

   --  Read until every stream is known.
   procedure Probe (D : in out MPEG_Demuxer; Env : in out Environment; Status : out Status_Code) is
      Most : constant Byte_Count := Byte_Count'Min (Probe_Bytes, Env.Bounds.Max_Probe_Read_Bytes);

      function Is_Settled return Boolean is
         Table : constant Walkers.Program_Table := Walkers.Table (D.Main);
      begin
         if Table.Streams.Is_Empty
           or else (D.Layout.Kind in MPEG_Layouts.Transport and then (for some P of Table.Programs => not P.Mapped))
         then
            return False;
         end if;
         for I in 1 .. Natural (Table.Streams.Length) loop
            if Table.Streams (I).Form /= MPEG_Units.Whole_Packets and then not Table.Streams (I).Scrambled
              and then not Walkers.Shape (D.Main, I).Known
            then
               return False;
            end if;
         end loop;
         return True;
      end Is_Settled;

      Least : constant Byte_Count := (if Is_Bare (D) then 0 else Least_Probe_Bytes);
      Read  : Byte_Count;
   begin
      loop
         Walkers.Step (D.Main, Env, Status);
         if Status = End_Of_Stream then
            Status := Ok;
            return;
         end if;
         exit when Status /= Ok or else Walkers.Is_Ended (D.Main);
         Read := Walkers.Position (D.Main) - D.Layout.First;
         exit when Read >= Most or else (Read >= Least and then Is_Settled);
      end loop;
   end Probe;

   overriding procedure Open
     (D      : in out MPEG_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      use type MPEG_Layouts.Verdict;
      Head   : Byte_Array (0 .. 4_095);
      Last   : Byte_Offset;
      Answer : MPEG_Layouts.Verdict;
      Table  : Walkers.Program_Table;
      Chosen : Natural := 0;
      Ends   : Tick_Vectors.Vector;
      Firsts : array (1 .. Env.Bounds.Max_Tracks) of TS.Timestamp;
      Known  : Boolean := False;
      Length : TS.Timestamp;
   begin
      Info := (others => <>);
      Close (D);
      Read_Available (Env, 0, Head, Last, Status);
      if Status not in Ok | End_Of_Stream then
         return;
      end if;
      MPEG_Layouts.Find (Head (0 .. Last), D.Layout, Answer);
      if Answer /= MPEG_Layouts.Found then
         Add (Env.Diagnostics, Mpeg_Sync_Lost, Detail => "no packets at the start of the file");
         Status := Malformed;
         return;
      end if;
      D.Size := (if Videolib.Sources.Size_Known (Env.Source.all) and then Videolib.Sources.Can_Seek (Env.Source.all)
                 then Videolib.Sources.Size (Env.Source.all) else 0);
      if Is_Bare (D) then
         Table.Programs.Append (Walkers.Program'(others => <>));
         Table.Streams.Append
           (Walkers.Stream_Info'
              (Id     => 1,
               First_Id => 1,
               Kind   => Videolib.Tracks.Video_Track,
               Codec  => (case Bare_Layout (D.Layout.Kind) is
                             when MPEG_Layouts.AVC_Pictures  => AVC,
                             when MPEG_Layouts.MPEG_Pictures => MPEG2_Video,
                             when MPEG_Layouts.VC1_Pictures  => VC1),
               Form   => (case Bare_Layout (D.Layout.Kind) is
                             when MPEG_Layouts.AVC_Pictures  => MPEG_Units.AVC_Video,
                             when MPEG_Layouts.MPEG_Pictures => MPEG_Units.MPEG_Video,
                             when MPEG_Layouts.VC1_Pictures  => MPEG_Units.VC1_Video),
               others => <>));
         Key_Indexes.Start (D.Keys, Env.Account, Env.Bounds.Max_Index_Entries);
      end if;
      Walkers.Start (D.Main, Env, D.Layout, Table, D.Layout.First, Discover => not Is_Bare (D));
      Probe (D, Env, Status);
      if Status /= Ok then
         return;
      end if;
      if Walkers.Missed_Data (D.Main) and then D.Size > 0 then
         --  The tables came late: read the beginning again, now that its streams are known.
         Table := Walkers.Table (D.Main);
         for P of Table.Programs loop
            P.Clock := (others => <>);
            P.Check := 0;
         end loop;
         for S of Table.Streams loop
            S.Id := S.First_Id;
         end loop;
         Walkers.Start (D.Main, Env, D.Layout, Table, D.Layout.First, Discover => True);
         Probe (D, Env, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      Walkers.Stop_Discovery (D.Main);
      Table := Walkers.Table (D.Main);
      if Table.Streams.Is_Empty then
         Add (Env.Diagnostics, Mpeg_Bad_Table, Detail => "no streams found");
         Status := Malformed;
         return;
      end if;

      --  When the programs begin.
      for P in 1 .. Natural (Table.Programs.Length) loop
         D.Starts.Append (0);
      end loop;
      declare
         Begun : array (1 .. Natural (Table.Programs.Length)) of Boolean := [others => False];
         Stop  : TS.Timestamp;
      begin
         for I in 1 .. Natural (Table.Streams.Length) loop
            Walkers.Span (D.Main, I, Firsts (I), Stop);
            Ends.Append (if Stop.Known then Stop.Value else Tick'First);
            if Firsts (I).Known and then Table.Streams (I).Form /= MPEG_Units.Whole_Packets then
               declare
                  Owner : constant Positive := Table.Streams (I).Owner;
               begin
                  if not Begun (Owner) or else Firsts (I).Value < D.Starts (Owner) then
                     D.Starts (Owner) := Firsts (I).Value;
                     Begun (Owner) := True;
                  end if;
               end;
            end if;
         end loop;
      end;

      --  The first program with pictures that can be decoded, or else with pictures.
      for Playable in reverse Boolean loop
         for I in 1 .. Natural (Table.Streams.Length) loop
            if Chosen = 0 and then Table.Streams (I).Kind = Videolib.Tracks.Video_Track
              and then (not Playable or else Walkers.Shape (D.Main, I).Known)
            then
               Chosen := Table.Streams (I).Owner;
            end if;
         end loop;
      end loop;
      if Chosen = 0 then
         Chosen := Table.Streams (1).Owner;
      end if;

      declare
         Seen : array (Videolib.Tracks.Track_Kind) of Boolean := [others => False];
      begin
         for I in 1 .. Natural (Table.Streams.Length) loop
            declare
               Track  : Videolib.Tracks.Track_Info;
               Stream : Walkers.Stream_Info renames Table.Streams (I);
            begin
               Track.Id := Track_Id (I);
               Describe (Track, Stream, Walkers.Shape (D.Main, I), Env);
               Track.Enabled := Stream.Owner = Chosen;
               Track.Default := Track.Enabled and then Track.Support = Ok and then not Seen (Track.Kind);
               Seen (Track.Kind) := Seen (Track.Kind) or else Track.Default;
               if Firsts (I).Known then
                  Track.Start := TS.At_Tick (Firsts (I).Value - D.Starts (Stream.Owner));
               elsif Is_Bare (D) then
                  Track.Start := TS.At_Tick (0);
               end if;
               D.Tracks.Append
                 (Track_State'(Owner => Stream.Owner, Kind => Track.Kind, Lead => Lead_Ticks (Track), others => <>));
               Info.Tracks.Append (Track);
            end;
         end loop;
      end;

      --  How long it lasts.
      if Is_Bare (D) then
         if D.Size in 1 .. Small_File then
            Extend_Index (D, Env, Tick'Last, Status);
            if Status /= Ok then
               return;
            elsif D.Scan_Done then
               Known := True;
               Length := TS.At_Tick (D.Scan_End);
               Info.Tracks (1).Duration := Length;
            end if;
         end if;
      elsif Walkers.Is_Ended (D.Main) then
         Known := True;
         D.Clock_Read := True;
      elsif D.Size > D.Layout.First then
         declare
            Early : constant Tick_Vectors.Vector := Ends;

            --  Whether the times at the end fit the ones read so far.
            function Fits return Boolean is
               Read : constant Long_Long_Float := Long_Long_Float (Walkers.Position (D.Main) - D.Layout.First);
               All_Of_It : constant Long_Long_Float := Long_Long_Float (D.Size - D.Layout.First);
               Shown, Total : Tick := 0;
            begin
               for I in 1 .. Natural (D.Tracks.Length) loop
                  if D.Tracks (I).Owner = Chosen and then Early (I) > Tick'First then
                     Shown := Tick'Max (Shown, Early (I) - D.Starts (Chosen));
                     Total := Tick'Max (Total, Ends (I) - D.Starts (Chosen));
                  end if;
               end loop;
               return Shown = 0
                 or else (Total > Shown
                          and then Long_Long_Float (Total) / Long_Long_Float (Shown)
                                   in All_Of_It / Read / 8.0 .. All_Of_It / Read * 8.0);
            end Fits;
         begin
            Read_Ends (D, Env, Chosen, Ends, Known, Status);
            if Status = Ok and then (not Known or else not Fits) then
               --  The clock jumped somewhere.
               Read_Clocks (D, Env, Status);
               Ends := Early;
               if Status = Ok then
                  Read_Ends (D, Env, Chosen, Ends, Known, Status);
               elsif Status = Over_Limit then
                  Known := False;
                  Status := Ok;
               end if;
            end if;
            if Status /= Ok then
               return;
            end if;
         end;
      end if;
      if Known and then not Is_Bare (D) then
         for I in 1 .. Natural (D.Tracks.Length) loop
            declare
               Owner : constant Positive := D.Tracks (I).Owner;
            begin
               if Ends (I) > D.Starts (Owner) then
                  Info.Tracks (I).Duration := TS.At_Tick (Ends (I) - D.Starts (Owner));
                  if Owner = Chosen
                    and then D.Tracks (I).Kind in Videolib.Tracks.Video_Track | Videolib.Tracks.Audio_Track
                    and then (not Length.Known or else Length.Value < Ends (I) - D.Starts (Owner))
                  then
                     Length := Info.Tracks (I).Duration;
                  end if;
               end if;
            end;
         end loop;
      end if;
      if Length.Known then
         declare
            Converted : Tick;
            Outcome   : Status_Code;
         begin
            TS.Rescale (Length.Value, Time_Base, TS.Nanoseconds, Converted, Outcome);
            if Outcome = Ok then
               Info.Duration := TS.At_Tick (Converted);
            end if;
         end;
      end if;
      Walkers.Keep_Setups (D.Main);
      Info.Seekable := D.Size > 0;
      Info.Brand := Ada.Strings.Unbounded.To_Unbounded_String
        (case D.Layout.Kind is
            when MPEG_Layouts.Transport     => "MPEG-2 TS," & D.Layout.Stride'Image,
            when MPEG_Layouts.Packs         => "MPEG PS",
            when MPEG_Layouts.AVC_Pictures  => "H.264",
            when MPEG_Layouts.MPEG_Pictures => "MPEG video",
            when MPEG_Layouts.VC1_Pictures  => "VC-1");
      Status := Ok;
   end Open;

   --  Whether the sound has come as far as the first picture that waits.
   function Is_Due (D : MPEG_Demuxer) return Boolean is
      First : Held_Unit renames D.Held.Constant_Reference (D.Held.First);
   begin
      return (for all T of D.Tracks =>
                T.Kind /= Videolib.Tracks.Audio_Track or else T.Absent
                or else T.Owner /= D.Tracks (First.Stream).Owner or else T.Reached >= First.Due);
   end Is_Due;

   --  Let a picture wait. When too much waits, the sound that is behind is taken for absent.
   procedure Hold (D : in out MPEG_Demuxer; Env : Environment; Stream : Positive; Unit : MPEG_Units.Unit) is
      Due : constant Tick :=
        (if Unit.DTS.Known then Unit.DTS.Value
         elsif Unit.PTS.Known then Unit.PTS.Value
         elsif D.Held.Is_Empty then Tick'First
         else D.Held.Last_Element.Due);
   begin
      D.Held.Append (Held_Unit'(Stream, Unit, Due));
      D.Held_Bytes := D.Held_Bytes + Unit.Size;
      if D.Held_Bytes > Byte_Count'Min (Most_Held_Bytes, Env.Bounds.Max_Session_Memory / 8)
        or else (D.Held.First_Element.Due > Tick'First and then Due - D.Held.First_Element.Due > Longest_Hold)
        or else Natural (D.Held.Length) > Most_Held
      then
         for T of D.Tracks loop
            T.Absent := T.Absent
              or else (T.Kind = Videolib.Tracks.Audio_Track and then T.Reached < D.Held.First_Element.Due);
         end loop;
      end if;
   end Hold;

   overriding procedure Next_Packet
     (D      : in out MPEG_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      Stream : Positive;
      Unit   : MPEG_Units.Unit;
      Info   : Videolib.Packets.Packet_Info;
      Failed : Boolean := False;
   begin
      Item := Videolib.Packets.Null_Packet;
      loop
         if not D.Held.Is_Empty and then (Failed or else Is_Due (D)) then
            Stream := D.Held.First_Element.Stream;
            Unit := D.Held.First_Element.Item;
            D.Held.Delete_First;
            D.Held_Bytes := D.Held_Bytes - Unit.Size;
            exit;
         end if;
         if Walkers.Has_Unit (D.Main) then
            Walkers.Take (D.Main, Stream, Unit);
            if Stream <= Natural (D.Tracks.Length) and then Unit.Offset >= D.Tracks (Stream).From then
               exit when D.Tracks (Stream).Kind /= Videolib.Tracks.Video_Track;
               Hold (D, Env, Stream, Unit);
            end if;
         else
            Walkers.Step (D.Main, Env, Status);
            if Status in Need_Input | Would_Block | Cancelled or else (Status /= Ok and then D.Held.Is_Empty) then
               return;
            end if;
            --  What waits comes before the end; the next call meets the same status again.
            Failed := Status /= Ok;
         end if;
      end loop;
      if D.Tracks (Stream).Kind = Videolib.Tracks.Audio_Track and then Unit.PTS.Known then
         D.Tracks (Stream).Reached := Unit.PTS.Value + Tick (Unit.Duration);
         D.Tracks (Stream).Absent := False;
      end if;
      declare
         Start : constant Tick := D.Starts (D.Tracks (Stream).Owner);

         function Shifted (Time : TS.Timestamp) return TS.Timestamp is
           (if Time.Known then TS.At_Tick (Time.Value - Start) else Time);
      begin
         Info.Track := Track_Id (Stream);
         Info.Time_Base := Time_Base;
         Info.PTS := Shifted (Unit.PTS);
         Info.DTS := Shifted (Unit.DTS);
         if Unit.Duration > 0 then
            Info.Duration := TS.At_Tick (Tick (Unit.Duration));
         end if;
         Info.Keyframe := Unit.Key;
         Info.Random_Access := Unit.Key;
         Info.Discontinuity := Unit.Broken;
         Info.Offset_Known := True;
         Info.Source_Offset := Unit.Offset;
         Item := Packet_Bridge.Make (Info, Unit.Storage, 1, Byte_Offset (Unit.Size));
         Status := Ok;
      end;
   end Next_Packet;

   ---------------------------------------------------------------------------------------------------------------
   --  Seeking.

   --  The time that the first packet of a stream at or after Offset tells; unknown when there is none near.
   procedure Time_At
     (D : in out MPEG_Demuxer; Env : in out Environment; Stream : Positive; Offset : Byte_Count;
      Time : out TS.Timestamp; Status : out Status_Code) is
   begin
      Walkers.Start (D.Scout, Env, D.Layout, Walkers.Table (D.Main), Offset, Only => Stream, Quiet => True);
      loop
         Walkers.Step (D.Scout, Env, Status);
         Time := Walkers.Latest (D.Scout, Stream);
         exit when Status /= Ok or else Time.Known or else Walkers.Is_Ended (D.Scout)
           or else Walkers.Position (D.Scout) - Offset > Last_Tail;
      end loop;
      if Status = End_Of_Stream then
         Status := Ok;
      end if;
   end Time_At;

   --  Halve the file: Low is a place whose times are not after Target, as far as can be told.
   procedure Approach
     (D : in out MPEG_Demuxer; Env : in out Environment; Stream : Positive; Target : Tick; Low : out Byte_Count;
      Status : out Status_Code)
   is
      High, Middle : Byte_Count;
      Low_Time, High_Time : Tick;
      Time     : TS.Timestamp;
      Restart  : Boolean;
   begin
      loop
         Low := D.Layout.First;
         High := D.Size;
         Low_Time := Tick'First / 2;
         High_Time := Tick'Last / 2;
         Restart := False;
         Status := Ok;
         while High - Low > Near loop
            Middle := Low + (High - Low) / 2;
            Time_At (D, Env, Stream, Middle, Time, Status);
            if Status /= Ok then
               return;
            elsif not Time.Known then
               High := Middle;
            elsif not D.Clock_Read
              and then (Time.Value < Low_Time - Disorder or else Time.Value > High_Time + Disorder)
            then
               --  The clock jumps between them.
               Read_Clocks (D, Env, Status);
               if Status = Over_Limit then
                  Status := Ok;
                  D.Clock_Read := True;
               elsif Status /= Ok then
                  return;
               end if;
               Restart := True;
               exit;
            elsif Time.Value <= Target then
               Low := Middle;
               Low_Time := Time.Value;
            else
               High := Middle;
               High_Time := Time.Value;
            end if;
         end loop;
         exit when not Restart;
      end loop;
   end Approach;

   --  Look for the access point; Found.Offset and Begin_At tell where it is and where to start reading.
   procedure Find_Key
     (D        : in out MPEG_Demuxer;
      Env      : in out Environment;
      Wanted   : Positive;
      Target   : Tick;
      Choice   : Sync_Choice;
      Near_By  : Byte_Count;
      Time     : out TS.Timestamp;
      Offset   : out Byte_Count;
      Begin_At : out Byte_Count;
      Status   : out Status_Code)
   is
      --  A sound frame, and where it lies.
      type Sound is record
         Stream : Positive := 1;
         Time   : Tick := 0;
         Offset : Byte_Count := 0;
      end record;
      package Sound_Vectors is new Ada.Containers.Vectors (Positive, Sound);

      Sounds  : Sound_Vectors.Vector;
      Window  : Byte_Count := 1024 * 1024;
      From    : Byte_Count;
      Scanned : Byte_Count := 0;
      Stream  : Positive;
      Item    : MPEG_Units.Unit;
      Past    : Boolean;

      procedure Accept_Key is
      begin
         Time := Item.PTS;
         Offset := Item.Offset;
         Begin_At := Item.Offset;
         for S of Sounds loop
            if D.Tracks (S.Stream).Owner = D.Tracks (Wanted).Owner
              and then S.Time >= Item.PTS.Value - D.Tracks (S.Stream).Lead
            then
               Begin_At := Byte_Count'Min (Begin_At, S.Offset);
            end if;
         end loop;
      end Accept_Key;
   begin
      Time := TS.Unknown;
      Offset := 0;
      Begin_At := 0;
      loop
         From := (if Near_By - D.Layout.First > Window then Near_By - Window else D.Layout.First);
         Sounds.Clear;
         Past := False;
         Walkers.Start (D.Scout, Env, D.Layout, Walkers.Table (D.Main), From, Quiet => True);
         Scan :
         loop
            Walkers.Step (D.Scout, Env, Status);
            exit Scan when Status /= Ok;
            while Walkers.Has_Unit (D.Scout) loop
               Walkers.Take (D.Scout, Stream, Item);
               if Item.PTS.Known then
                  if D.Tracks (Stream).Kind = Videolib.Tracks.Audio_Track then
                     Sounds.Append (Sound'(Stream, Item.PTS.Value, Item.Offset));
                  end if;
                  if Stream = Wanted then
                     if Item.Key then
                        if Choice = At_Or_After then
                           if Item.PTS.Value >= Target then
                              Accept_Key;
                              return;
                           end if;
                        elsif Item.PTS.Value <= Target then
                           Accept_Key;
                        elsif Time.Known then
                           return;
                        elsif From = D.Layout.First then
                           --  The target lies before every access point.
                           Accept_Key;
                           return;
                        else
                           Past := True;
                        end if;
                     end if;
                     Past := Past or else Item.PTS.Value > Target + Disorder;
                  end if;
               end if;
            end loop;
            if Choice = At_Or_Before and then Past then
               if Time.Known then
                  return;
               end if;
               exit Scan when From > D.Layout.First;
            end if;
            exit Scan when Scanned + Walkers.Position (D.Scout) - From > Env.Bounds.Max_Seek_Scan_Bytes;
         end loop Scan;
         Scanned := Scanned + Walkers.Position (D.Scout) - From;
         if Status not in Ok | End_Of_Stream then
            return;
         elsif Time.Known then
            Status := Ok;
            return;
         elsif Scanned > Env.Bounds.Max_Seek_Scan_Bytes then
            Add (Env.Diagnostics, Seek_No_Sync_Point, Warning, "seek scan limit reached");
            Status := Timestamp_Unavailable;
            return;
         elsif Choice = At_Or_After or else From = D.Layout.First then
            Add (Env.Diagnostics, Seek_No_Sync_Point, Warning, "no access point on that side of the target");
            Status := End_Of_Stream;
            return;
         end if;
         Window := Window * 4;
      end loop;
   end Find_Key;

   overriding procedure Seek
     (D      : in out MPEG_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code)
   is
      Stream   : Positive;
      Time     : TS.Timestamp;
      Offset   : Byte_Count;
      Begin_At : Byte_Count;
   begin
      Landed := TS.Unknown;
      if Track = No_Track or else Natural (Track) > Natural (D.Tracks.Length) then
         Status := Invalid_Argument;
         return;
      elsif D.Size = 0 then
         Status := Not_Seekable;
         return;
      end if;
      Walkers.Keep_Setups (D.Main);
      Stream := Positive (Track);
      if Is_Bare (D) then
         Extend_Index (D, Env, Target, Status);
         if Status /= Ok then
            return;
         end if;
         declare
            Found : Natural := Key_Indexes.Locate
              (D.Keys, Target, (if Choice = At_Or_Before then Key_Indexes.At_Or_Before else Key_Indexes.At_Or_After));
         begin
            if Found = 0 and then Choice = At_Or_Before and then not Key_Indexes.Is_Empty (D.Keys) then
               Found := 1;
            end if;
            if Found = 0 then
               Add (Env.Diagnostics, Seek_No_Sync_Point, Warning, "no key frame at or after the target");
               Status := End_Of_Stream;
               return;
            end if;
            Offset := Key_Indexes.Point (D.Keys, Found).Where.Offset;
            Time := TS.At_Tick (Key_Indexes.Point (D.Keys, Found).Time);
            Walkers.Start
              (D.Main, Env, D.Layout, Walkers.Table (D.Main), Offset, Time => Time.Value,
               Leads => Key_Indexes.Point (D.Keys, Found).Where.Leads);
            Landed := Time;
         end;
         return;
      end if;
      Approach (D, Env, Stream, Target + D.Starts (D.Tracks (Stream).Owner), Begin_At, Status);
      if Status = Ok then
         Find_Key
           (D, Env, Stream, Target + D.Starts (D.Tracks (Stream).Owner), Choice, Begin_At, Time, Offset, Begin_At,
            Status);
      end if;
      Walkers.Clear (D.Scout);
      if Status /= Ok then
         return;
      end if;
      for T of D.Tracks loop
         T.From := 0;
         T.Reached := Tick'First;
         T.Absent := False;
      end loop;
      D.Held.Clear;
      D.Held_Bytes := 0;
      D.Tracks (Stream).From := Offset;
      Walkers.Start (D.Main, Env, D.Layout, Walkers.Table (D.Main), Begin_At);
      Landed := TS.At_Tick (Time.Value - D.Starts (D.Tracks (Stream).Owner));
   end Seek;

   overriding procedure Close (D : in out MPEG_Demuxer) is
   begin
      D.Held.Clear;
      D.Held_Bytes := 0;
      Walkers.Clear (D.Main);
      Walkers.Clear (D.Scout);
      Key_Indexes.Clear (D.Keys);
      D.Tracks.Clear;
      D.Starts.Clear;
      D.Clock_Read := False;
      D.Scan_Done := False;
      D.Scan_End := 0;
   end Close;

end Videolib.Internal.Containers.MPEG;
