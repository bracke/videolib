with Ada.Characters.Handling;
with Ada.Containers;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Videolib.Internal.Ogg_Pages;
with Videolib.Internal.Packet_Bridge;

package body Videolib.Internal.Containers.Ogg is

   use Ada.Strings.Unbounded;
   use Ogg_Streams;
   use Videolib.Diagnostics;
   use type Ada.Containers.Count_Type;
   use type Byte;
   use type Byte_Array;
   use type Byte_Offset;
   use type Ogg_Pages.Outcome;
   use type Videolib.Timestamps.Time_Base;

   package TS renames Videolib.Timestamps;

   Cache_Bytes : constant := 4 * Ogg_Pages.Max_Page_Bytes;
   Read_Ahead  : constant := 32 * 1024;

   --  Below this distance pages are read one after the other instead of halving it.
   Window : constant := 64 * 1024;

   --  How far the first picture or sound of every stream is looked for.
   Start_Scan : constant := 4 * 1024 * 1024;

   Max_Parts : constant := 4_096;

   ---------------------------------------------------------------------------------------------------------------
   --  Pages.

   --  Have the bytes at Offset in the cache, from Index on: Need of them, or as many as there are.
   procedure Ensure
     (D      : in out Ogg_Demuxer;
      Env    : in out Environment;
      Offset : Byte_Count;
      Need   : Byte_Offset;
      Index  : out Byte_Offset;
      Have   : out Byte_Offset;
      Status : out Status_Code)
   is
      Last : Byte_Offset;
   begin
      Index := 1;
      Have := 0;
      if D.Cache.Is_Null then
         Buffers.Allocate (D.Cache, D.Account, Cache_Bytes, Status);
         if Status /= Ok then
            return;
         end if;
         D.Cache_Length := 0;
      end if;
      Status := Ok;
      if Offset not in D.Cache_Start .. D.Cache_Start + Byte_Count (D.Cache_Length) then
         D.Cache_Start := Offset;
         D.Cache_Length := 0;
      end if;
      Index := 1 + Byte_Offset (Offset - D.Cache_Start);
      Have := D.Cache_Length - Index + 1;
      if Have >= Need then
         return;
      end if;
      if Index + Byte_Offset'Max (Need, Read_Ahead) - 1 > Cache_Bytes then
         D.Cache.Data (1 .. Have) := D.Cache.Data (Index .. D.Cache_Length);
         D.Cache_Start := Offset;
         D.Cache_Length := Have;
         Index := 1;
      end if;
      loop
         Read_Available
           (Env, D.Cache_Start + Byte_Count (D.Cache_Length),
            D.Cache.Data (D.Cache_Length + 1 .. Index + Byte_Offset'Max (Need, Read_Ahead) - 1), Last, Status);
         exit when Status /= Ok or else Last <= D.Cache_Length;
         D.Cache_Length := Last;
         Have := Last - Index + 1;
         exit when Have >= Need;
      end loop;
   end Ensure;

   --  The next page from D.Position on that begins before Limit, and where in the cache it is; D.Position is then after
   --  it. End_Of_Stream when there is none. What is skipped is told unless Quiet.
   procedure Next_Page
     (D      : in out Ogg_Demuxer;
      Env    : in out Environment;
      Limit  : Byte_Count;
      Quiet  : Boolean;
      Item   : out Ogg_Pages.Page;
      Start  : out Byte_Count;
      Index  : out Byte_Offset;
      Status : out Status_Code)
   is
      Have    : Byte_Offset;
      Result  : Ogg_Pages.Outcome;
      Told    : Boolean := Quiet;
      Scan    : Byte_Offset;
   begin
      Item := (others => <>);
      Index := 1;
      Start := D.Position;
      loop
         Start := D.Position;
         if D.Position >= Limit then
            Status := End_Of_Stream;
            return;
         end if;
         Ensure (D, Env, D.Position, Ogg_Pages.Fixed_Bytes + 255, Index, Have, Status);
         if Status not in Ok | Need_Input | Would_Block or else (Status /= Ok and then Have < Ogg_Pages.Fixed_Bytes)
         then
            return;
         elsif Have = 0 then
            Status := End_Of_Stream;
            return;
         end if;
         Ogg_Pages.Parse (D.Cache.Data (Index .. Index + Have - 1), Index, Item, Result);
         if Result = Ogg_Pages.Short and then Item.Segments > 0
           and then (for all K in 0 .. Item.Segments - 1 =>
                       Index + Ogg_Pages.Fixed_Bytes + Byte_Offset (K) <= Index + Have - 1)
         then
            Ensure (D, Env, D.Position, Ogg_Pages.Length (Item), Index, Have, Status);
            if Status /= Ok then
               return;
            end if;
            Ogg_Pages.Parse (D.Cache.Data (Index .. Index + Have - 1), Index, Item, Result);
         end if;
         if Result = Ogg_Pages.Good then
            D.Position := D.Position + Byte_Count (Ogg_Pages.Length (Item));
            Status := Ok;
            return;
         elsif Result = Ogg_Pages.Short and then Status /= Ok then
            --  The rest of the page has not come yet.
            return;
         end if;
         if not Told then
            Told := True;
            Add (Env.Diagnostics, (if Result = Ogg_Pages.Short then Generic_Truncated else Ogg_Sync_Lost), Warning,
                 "Ogg: " & (case Result is
                               when Ogg_Pages.Short   => "the file ends within a page",
                               when Ogg_Pages.Damaged => "a page with a wrong checksum",
                               when others            => "data that is no page"),
                 Offset => Long_Long_Integer (D.Position));
         end if;
         --  Look for the next one.
         Scan := Index + 1;
         while Scan <= Index + Have - 4 and then not Ogg_Pages.Starts_Page (D.Cache.Data.all, Scan) loop
            Scan := Scan + 1;
         end loop;
         if Scan > Index + Have - 4 and then Have < Ogg_Pages.Fixed_Bytes then
            Status := End_Of_Stream;
            return;
         end if;
         D.Position := D.Position + Byte_Count (Scan - Index);
      end loop;
   end Next_Page;

   ---------------------------------------------------------------------------------------------------------------
   --  Times.

   function To_Ns (S : Reading; Value : Integer_64) return Tick is
      Result : Tick;
      Status : Status_Code;
   begin
      TS.To_Nanoseconds (Tick (Value), S.Setup.Track.Time_Base, Result, Status);
      return (if Status = Ok then Result else (if Value < 0 then Tick'First / 4 else Tick'Last / 4));
   end To_Ns;

   function From_Ns (Value : Tick; Base : TS.Time_Base; Rounding : TS.Rounding_Mode := TS.Nearest_Half_Down)
      return Tick
   is
      Result : Tick;
      Status : Status_Code;
   begin
      TS.Rescale (Value, TS.Nanoseconds, Base, Result, Status, Rounding);
      return (if Status = Ok then Result else 0);
   end From_Ns;

   --  What a decoder of the stream takes off its times.
   function Skipped (S : Reading) return Integer_64 is
     (if S.Setup.Track.Audio.Delay_Known then Integer_64 (S.Setup.Track.Audio.Codec_Delay) else 0);

   --  A time of the stream in the time base of its track.
   function To_Track (D : Ogg_Demuxer; S : Reading; Value : Integer_64) return Tick is
      Base   : constant TS.Time_Base := D.Tracks (Positive (S.Track)).Time_Base;
      Result : Tick := Tick (Value);
      Status : Status_Code;
   begin
      if Base /= S.Setup.Track.Time_Base then
         TS.Rescale (Tick (Value), S.Setup.Track.Time_Base, Base, Result, Status, TS.Nearest_Half_Down);
         if Status /= Ok then
            return 0;
         end if;
      end if;
      return Result + S.Shift;
   end To_Track;

   --  The time of a stream at a time of the file.
   function To_Stream (D : Ogg_Demuxer; S : Reading; Time : Tick; Rounding : TS.Rounding_Mode) return Integer_64 is
      P      : constant Part := D.Parts (D.Current);
      Inside : constant Tick := Time - P.Base + P.Origin;
      Result : constant Integer_64 := Integer_64 (From_Ns (Inside, S.Setup.Track.Time_Base, Rounding));
   begin
      --  A time in nanoseconds that was rounded from one of the stream's own is that one.
      return (case Rounding is
                 when TS.Toward_Negative => (if To_Ns (S, Result + 1) <= Inside then Result + 1 else Result),
                 when TS.Toward_Positive => (if To_Ns (S, Result - 1) >= Inside then Result - 1 else Result),
                 when others             => Result);
   end To_Stream;

   ---------------------------------------------------------------------------------------------------------------
   --  Packets.

   procedure Clear_Queue (D : in out Ogg_Demuxer) is
   begin
      D.Queue.Clear;
      D.Queue_First := 1;
      D.Queue_Bytes := 0;
   end Clear_Queue;

   procedure Look_At (D : in out Ogg_Demuxer; W : Waiting; Whole : Boolean) is
   begin
      if W.Stream /= D.Search_For or else D.Passed then
         return;
      end if;
      if W.Key and then Whole then
         if D.Search_After then
            if W.Start >= D.Search_Goal then
               D.Found := True;
               D.Found_Start := W.Start;
            end if;
         elsif W.Start <= D.Search_Goal or else not D.Found then
            D.Found := True;
            D.Found_Start := W.Start;
         end if;
      end if;
      D.Passed := D.Found and then (D.Search_After or else W.Start >= D.Search_Goal);
   end Look_At;

   --  Have a packet wait, or look at it, or drop it.
   procedure Push
     (D      : in out Ogg_Demuxer;
      Env    : in out Environment;
      S      : in out Reading;
      Given  : Waiting;
      Whole  : Boolean;
      Status : out Status_Code)
   is
      W : Waiting := Given;
   begin
      Status := Ok;
      if D.Searching then
         Look_At (D, W, Whole);
         return;
      elsif not Whole then
         S.Lost := True;
         S.Wait_Key := True;
         return;
      elsif S.Setup.Kind in Video_Kind then
         if W.Start < S.From or else (S.Wait_Key and then not W.Key) then
            return;
         end if;
         S.Wait_Key := False;
      elsif W.Start + Integer_64 (W.Duration) <= S.From then
         return;
      end if;
      W.Lost := S.Lost;
      S.Lost := False;
      if D.Queue_Bytes + Byte_Count (W.Size) > Env.Bounds.Max_Compressed_Queue_Bytes then
         Add (Env.Diagnostics, Packet_Limit, Detail => "Ogg: a page or the start of the streams holds too much");
         Status := Over_Limit;
         return;
      end if;
      D.Queue_Bytes := D.Queue_Bytes + Byte_Count (W.Size);
      D.Queue.Append (W);
   end Push;

   --  Add bytes to the packet that a stream is in the middle of.
   procedure Append
     (D : in out Ogg_Demuxer; Env : in out Environment; S : in out Reading; First, Last : Byte_Offset;
      Status : out Status_Code)
   is
      Need : constant Byte_Offset := S.Pending_Length + (Last - First + 1);
   begin
      Status := Ok;
      if S.Broken then
         return;
      elsif Byte_Count (Need) > Env.Bounds.Max_Packet_Bytes then
         Add (Env.Diagnostics, Packet_Limit, Warning, "Ogg: a packet larger than Max_Packet_Bytes is left out",
              Offset => Long_Long_Integer (S.Pending_At));
         S.Broken := True;
         S.Pending.Clear;
         S.Pending_Length := 0;
         return;
      end if;
      if S.Pending.Is_Null or else S.Pending.Length < Byte_Count (Need) then
         declare
            Grown : Buffers.Shared_Buffer;
         begin
            Buffers.Allocate
              (Grown, D.Account,
               (if S.Pending.Is_Null then Byte_Count (Need)
                else Byte_Count'Min (Byte_Count'Max (Byte_Count (Need), 2 * S.Pending.Length),
                                     Env.Bounds.Max_Packet_Bytes)),
               Status);
            if Status /= Ok then
               return;
            end if;
            if S.Pending_Length > 0 then
               Grown.Data (1 .. S.Pending_Length) := S.Pending.Data (1 .. S.Pending_Length);
            end if;
            S.Pending := Grown;
         end;
      end if;
      S.Pending.Data (S.Pending_Length + 1 .. Need) := D.Cache.Data (First .. Last);
      S.Pending_Length := Need;
   end Append;

   --  A Skeleton packet describes a stream with lines like those of an e-mail.
   procedure Read_Description (D : in out Ogg_Demuxer; Env : in out Environment; Data : Byte_Array) is
      function Number (Offset : Byte_Offset) return Unsigned_32 is
        (Unsigned_32 (Data (Data'First + Offset)) or Shift_Left (Unsigned_32 (Data (Data'First + Offset + 1)), 8)
         or Shift_Left (Unsigned_32 (Data (Data'First + Offset + 2)), 16)
         or Shift_Left (Unsigned_32 (Data (Data'First + Offset + 3)), 24));
      Mark : constant String := "fisbone";
      At_K : Byte_Offset;
      Line : Unbounded_String;

      procedure Take_Line (Serial : Unsigned_32) is
         Text  : constant String := To_String (Line);
         Colon : constant Natural := Ada.Strings.Fixed.Index (Text, ":");
      begin
         Line := Null_Unbounded_String;
         if Colon <= Text'First then
            return;
         end if;
         declare
            Name  : constant String := Ada.Characters.Handling.To_Lower (Text (Text'First .. Colon - 1));
            Value : constant Unbounded_String :=
              To_Unbounded_String
                (Clean_Text (Env, Ada.Strings.Fixed.Trim (Text (Colon + 1 .. Text'Last), Ada.Strings.Both)));
         begin
            for S of D.Streams loop
               if S.Serial = Serial then
                  if Name = "language" then
                     S.Setup.Track.Language := Value;
                  elsif Name = "title" or else (Name = "name" and then S.Setup.Track.Name = Null_Unbounded_String) then
                     S.Setup.Track.Name := Value;
                  end if;
               end if;
            end loop;
         end;
      end Take_Line;
   begin
      if Data'Length < 52 or else Byte_Count (Data'Length) > Env.Bounds.Max_Metadata_Field
        or else (for some K in Mark'Range => Data (Data'First + Byte_Offset (K - 1)) /= Character'Pos (Mark (K)))
        or else Number (8) > 65_535
      then
         return;
      end if;
      At_K := Data'First + 8 + Byte_Offset (Number (8));
      while At_K <= Data'Last loop
         if Data (At_K) = 10 then
            Take_Line (Number (12));
         elsif Data (At_K) /= 13 then
            Append (Line, Character'Val (Data (At_K)));
         end if;
         At_K := At_K + 1;
      end loop;
      Take_Line (Number (12));
   end Read_Description;

   --  How far a position may be off before sound is taken to have a gap: a fifth of a second.
   function Slack (S : Reading) return Integer_64 is (Integer_64 (S.Setup.Track.Audio.Sample_Rate) / 5);

   --  Time the packets that end on a page.
   procedure Settle_Times
     (S : in out Reading; Page : Ogg_Pages.Page; Ended : in out Waiting_Vectors.Vector; In_Order : Boolean)
   is
      Sum   : Integer_64 := 0;
      Start : Integer_64;
   begin
      for W of Ended loop
         Sum := Sum + Integer_64 (W.Duration);
      end loop;
      if Page.Granule < 0 then
         --  The page should have told.
         Start := S.Next;
      else
         declare
            Finish : constant Integer_64 := End_Of (S.Setup, Page.Granule);
            Sound  : constant Boolean := S.Setup.Kind in Sound_Kind;
         begin
            Start := Finish - Sum;
            --  Sound without a gap goes on where it was: some files tell the position of the packet before.
            if S.Timed and then ((Sound and then abs (Finish - S.Next - Sum) <= Slack (S))
                                 or else (Page.Last and then Finish < S.Next + Sum))
            then
               Start := S.Next;
            elsif Page.Last and then Sound and then In_Order and then not S.Has_First and then Start < 0
              and then S.Setup.Kind /= Speex
            then
               --  All of it is on one page, whose position tells where it is cut.
               Start := 0;
            end if;
            if Sound then
               --  What lies before the start is not heard.
               declare
                  Place : Integer_64 := Start;
               begin
                  for W of Ended loop
                     exit when Place >= Skipped (S);
                     W.Early := Natural (Integer_64'Min (Skipped (S) - Place, Integer_64 (W.Duration)));
                     Place := Place + Integer_64 (W.Duration);
                  end loop;
               end;
            end if;
            if Page.Last and then Sound then
               declare
                  Left : Integer_64 := Start + Sum - Finish;
               begin
                  for W of reverse Ended loop
                     exit when Left <= 0;
                     W.Cut := Natural (Integer_64'Min (Left, Integer_64 (W.Duration)));
                     Left := Left - Integer_64 (W.Cut);
                  end loop;
               end;
            end if;
         end;
      end if;
      if not S.Has_First then
         S.Has_First := True;
         S.First := Start;
      end if;
      for W of Ended loop
         W.Start := Start;
         Start := Start + Integer_64 (W.Duration);
      end loop;
      S.Next := Start;
      S.Timed := True;
   end Settle_Times;

   --  Take what a page holds of its stream.
   procedure Take_Page
     (D      : in out Ogg_Demuxer;
      Env    : in out Environment;
      Page   : Ogg_Pages.Page;
      Start  : Byte_Count;
      Index  : Byte_Offset;
      Status : out Status_Code)
   is
      Number : Natural := 0;
      Ended  : Waiting_Vectors.Vector;
      Whole  : array (0 .. 255) of Boolean := [others => False];

      --  A packet of S has ended.
      procedure Finish (S : in out Reading) is
         Broken : constant Boolean := S.Broken;
         W      : Waiting := (Stream => Number, Storage => S.Pending, Size => S.Pending_Length,
                              Offset => S.Pending_At, others => <>);
      begin
         if not Broken and then S.Pending.Is_Null then
            Buffers.Allocate (W.Storage, D.Account, 0, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
         S.Pending.Clear;
         S.Pending_Length := 0;
         S.Within := False;
         S.Broken := False;
         if S.Setup.Headers.Is_Empty or else S.Setup.Wanted > 0 then
            if Broken then
               S.Setup.Kind := Unknown;
               S.Setup.Wanted := 0;
               S.Setup.Track.Support := Malformed;
               return;
            end if;
            --  A header is kept in a buffer of its own size.
            if W.Storage.Length /= Byte_Count (W.Size) then
               declare
                  Exact : Buffers.Shared_Buffer;
               begin
                  Buffers.Allocate_Copy (Exact, D.Account, W.Storage.Data (1 .. W.Size), Status);
                  if Status /= Ok then
                     return;
                  end if;
                  W.Storage := Exact;
               end;
            end if;
            if S.Setup.Headers.Is_Empty then
               Begin_Stream (S.Setup, W.Storage, Env.Diagnostics);
            else
               Take_Header (S.Setup, W.Storage, Env.Bounds, Env.Diagnostics);
            end if;
            return;
         elsif S.Setup.Kind = Skeleton then
            if not Broken then
               Read_Description (D, Env, W.Storage.Data (1 .. W.Size));
            end if;
            return;
         elsif S.Setup.Kind not in Played_Kind or else S.Setup.Track.Support /= Ok then
            return;
         end if;
         if Broken then
            W.Duration := (if S.Setup.Kind in Video_Kind then 1 else 0);
            S.Previous := 0;
         else
            declare
               Data : Byte_Array renames W.Storage.Data (1 .. W.Size);
            begin
               if Is_Header (S.Setup, Data) then
                  return;
               end if;
               W.Duration := Length (S.Setup, Data);
               W.Key := Is_Key (S.Setup, Data);
            end;
            if S.Setup.Kind = Vorbis then
               declare
                  Half : constant Natural := W.Duration;
               begin
                  W.Duration := (if S.Previous = 0 or else Half = 0 then 0 else (S.Previous + Half) / 2);
                  S.Previous := Half;
               end;
            end if;
         end if;
         Whole (Natural (Ended.Length)) := not Broken;
         Ended.Append (W);
      end Finish;

      procedure Take (S : in out Reading) is
         From     : Byte_Offset := Index + Page.Header_Length;
         To       : Byte_Offset := From - 1;
         In_Order : constant Boolean := S.Sequence_Known and then S.Sequence = Page.Sequence;
      begin
         if (S.Sequence_Known and then not In_Order) or else S.Within /= Page.Continued then
            if S.Sequence_Known then
               Add (Env.Diagnostics, Ogg_Bad_Packet, Warning, "Ogg: pages of a stream are missing",
                    Offset => Long_Long_Integer (Start), Track => S.Track);
               S.Lost := True;
               S.Wait_Key := True;
            end if;
            S.Pending.Clear;
            S.Pending_Length := 0;
            S.Previous := 0;
            S.Timed := False;
            S.Within := Page.Continued;
            S.Broken := Page.Continued;
         end if;
         S.Sequence_Known := True;
         S.Sequence := Page.Sequence + 1;
         for K in 0 .. Page.Segments - 1 loop
            if not S.Within then
               S.Within := True;
               S.Pending_At := Start;
            end if;
            To := To + Page.Lacing (K);
            if Page.Lacing (K) < 255 or else K = Page.Segments - 1 then
               if To >= From then
                  Append (D, Env, S, From, To, Status);
                  if Status /= Ok then
                     return;
                  end if;
               end if;
               From := To + 1;
               if Page.Lacing (K) < 255 then
                  Finish (S);
                  if Status /= Ok then
                     return;
                  end if;
               end if;
            end if;
         end loop;
         if Ended.Is_Empty then
            return;
         end if;
         Settle_Times (S, Page, Ended, In_Order);
         for K in 1 .. Ended.Last_Index loop
            Push (D, Env, S, Ended (K), Whole (K - 1), Status);
            exit when Status /= Ok;
         end loop;
      end Take;
   begin
      Status := Ok;
      for K in 1 .. D.Streams.Last_Index loop
         if D.Streams (K).Serial = Page.Serial then
            Number := K;
         end if;
      end loop;
      if Number > 0 then
         declare
            --  Read_Description reaches other streams, so this one is worked on apart.
            S : Reading := D.Streams (Number);
         begin
            Take (S);
            D.Streams.Replace_Element (Number, S);
         end;
      end if;
   end Take_Page;

   ---------------------------------------------------------------------------------------------------------------
   --  Parts.

   procedure Clear_Streams (D : in out Ogg_Demuxer) is
   begin
      for S of D.Streams loop
         Free (S.Setup);
      end loop;
      D.Streams.Clear;
      Clear_Queue (D);
   end Clear_Streams;

   function Same_Track (T : Videolib.Tracks.Track_Info; S : Reading) return Boolean is
     (T.Codec = S.Setup.Track.Codec
      and then (S.Setup.Kind in Video_Kind
                or else (T.Audio.Sample_Rate = S.Setup.Track.Audio.Sample_Rate
                         and then T.Audio.Channels = S.Setup.Track.Audio.Channels)));

   --  Give the streams of the part their tracks.
   procedure Assign_Tracks (D : in out Ogg_Demuxer; Env : in out Environment) is
      use type Videolib.Tracks.Track_Kind;
   begin
      for S of D.Streams loop
         S.Track := No_Track;
         if S.Setup.Kind in Played_Kind and then S.Setup.Track.Support = Ok then
            for T of D.Tracks loop
               if S.Track = No_Track and then T.Support = Ok and then Same_Track (T, S)
                 and then (for all Other of D.Streams => Other.Track /= T.Id)
               then
                  S.Track := T.Id;
                  if T.Time_Base /= S.Setup.Track.Time_Base and then not D.Mapped then
                     T.Time_Base := TS.Nanoseconds;
                  end if;
               end if;
            end loop;
         end if;
         if S.Track = No_Track and then S.Setup.Kind /= Skeleton then
            if D.Mapped then
               Add (Env.Diagnostics, Ogg_Stream_Ignored, Warning,
                    "Ogg: a stream of a later part fits none of the tracks",
                    Offset => Long_Long_Integer (D.Parts (D.Current).Start));
            elsif S.Setup.Track.Support = Ok or else D.Current = 1 then
               declare
                  T : Videolib.Tracks.Track_Info := S.Setup.Track;
               begin
                  T.Id := Track_Id (Natural (D.Tracks.Length) + 1);
                  T.Container_Number := Natural_64 (S.Serial);
                  T.Default := (for all Other of D.Tracks => Other.Kind /= T.Kind);
                  D.Tracks.Append (T);
                  S.Track := T.Id;
               end;
            end if;
         end if;
      end loop;
   end Assign_Tracks;

   --  Where the times of the part's streams lie in the file.
   procedure Settle_Shifts (D : in out Ogg_Demuxer) is
      P : Part renames D.Parts (D.Current);
      Origin : Tick := Tick'Last;
   begin
      if D.Current > 1 then
         P.Base := D.Parts (D.Current - 1).Base + D.Parts (D.Current - 1).Length;
      end if;
      for S of D.Streams loop
         if S.Track /= No_Track and then S.Has_First then
            Origin := Tick'Min (Origin, To_Ns (S, Integer_64'Max (0, S.First - Skipped (S))));
         end if;
      end loop;
      P.Origin := (if Origin = Tick'Last then 0 else Origin);
      for S of D.Streams loop
         if S.Track /= No_Track and then D.Tracks (Positive (S.Track)).Support = Ok then
            declare
               T : Videolib.Tracks.Track_Info renames D.Tracks (Positive (S.Track));
            begin
               S.Shift := From_Ns (P.Base - P.Origin, T.Time_Base);
               if T.Audio.Delay_Known then
                  S.Shift := S.Shift + T.Audio.Codec_Delay - Tick (Skipped (S));
               end if;
            end;
         end if;
         S.Announce := D.Current > 1 or else D.Parts.Length > 1;
      end loop;
   end Settle_Shifts;

   --  Add the part after the current one.
   procedure Append_Part (D : in out Ogg_Demuxer) is
      Start : constant Byte_Count := D.Parts (D.Current).Stop;
   begin
      D.Parts.Append (Part'(Start => Start, Stop => D.Size, others => <>));
   end Append_Part;

   procedure Begin_Part (D : in out Ogg_Demuxer; Number : Positive) is
   begin
      Clear_Streams (D);
      D.Current := Number;
      D.Entering := True;
      D.Position := D.Parts (Number).Start;
      D.Parts (Number).Data := 0;
      D.Searching := False;
   end Begin_Part;

   --  Read the headers of the part and the first packets of its streams, which then wait. Can be called again after
   --  Need_Input.
   procedure Continue_Part (D : in out Ogg_Demuxer; Env : in out Environment; Status : out Status_Code) is
      P      : Part renames D.Parts (D.Current);
      Page   : Ogg_Pages.Page;
      Start  : Byte_Count;
      Index  : Byte_Offset;
   begin
      loop
         exit when P.Data > 0
           and then ((for all S of D.Streams =>
                        S.Has_First or else S.Setup.Kind not in Played_Kind or else S.Setup.Track.Support /= Ok)
                     or else D.Position - P.Data > Start_Scan);
         Next_Page (D, Env, P.Stop, False, Page, Start, Index, Status);
         if Status = End_Of_Stream then
            exit when not D.Streams.Is_Empty;
            Add (Env.Diagnostics, Generic_Malformed, Detail => "Ogg: no stream begins",
                 Offset => Long_Long_Integer (P.Start));
            Status := Malformed;
            return;
         elsif Status /= Ok then
            return;
         end if;
         if Page.First then
            if P.Data > 0 or else (for some S of D.Streams => S.Serial = Page.Serial) then
               --  The next part begins.
               P.Stop := Start;
               D.Position := Start;
               exit;
            elsif Natural (D.Streams.Length) >= Env.Bounds.Max_Tracks then
               Add (Env.Diagnostics, Track_Limit, Detail => "Ogg: more streams than Max_Tracks");
               Status := Over_Limit;
               return;
            end if;
            D.Streams.Append (Reading'(Serial => Page.Serial, others => <>));
         elsif D.Streams.Is_Empty then
            Add (Env.Diagnostics, Generic_Malformed, Detail => "Ogg: the file does not begin with a stream",
                 Offset => Long_Long_Integer (Start));
            Status := Malformed;
            return;
         end if;
         Take_Page (D, Env, Page, Start, Index, Status);
         if Status /= Ok then
            return;
         end if;
         if P.Data = 0 then
            if not D.Queue.Is_Empty then
               P.Data := Start;
            elsif not Page.First and then (for all S of D.Streams => S.Setup.Wanted = 0) then
               P.Data := D.Position;
            end if;
         end if;
      end loop;
      if P.Data = 0 then
         P.Data := D.Position;
      end if;
      for S of D.Streams loop
         if S.Setup.Wanted > 0 then
            Add (Env.Diagnostics, Generic_Truncated, Warning, "Ogg: the headers of a stream are incomplete");
            S.Setup.Wanted := 0;
            S.Setup.Track.Support := Truncated;
         end if;
      end loop;
      Assign_Tracks (D, Env);
      Settle_Shifts (D);
      --  Those without a track wait in vain.
      for K in reverse 1 .. D.Queue.Last_Index loop
         if D.Streams (D.Queue (K).Stream).Track = No_Track then
            D.Queue_Bytes := D.Queue_Bytes - Byte_Count (D.Queue (K).Size);
            D.Queue.Delete (K);
         end if;
      end loop;
      D.Entering := False;
      Status := Ok;
   end Continue_Part;

   --  Measure the part by the last positions in it.
   procedure Measure (D : in out Ogg_Demuxer; Env : in out Environment; Status : out Status_Code) is
      P       : Part renames D.Parts (D.Current);
      Span    : Byte_Count := Window;
      Finish  : Tick := P.Origin;
      Page    : Ogg_Pages.Page;
      Start   : Byte_Count;
      Index   : Byte_Offset;
      Missing : Boolean;
      Ends    : array (1 .. D.Streams.Last_Index) of Integer_64 := [others => -1];
   begin
      loop
         D.Position := Byte_Count'Max (P.Data, P.Stop - Span);
         loop
            Next_Page (D, Env, P.Stop, True, Page, Start, Index, Status);
            exit when Status /= Ok;
            if Page.Granule >= 0 then
               for K in Ends'Range loop
                  if D.Streams (K).Serial = Page.Serial and then D.Streams (K).Track /= No_Track
                    and then D.Streams (K).Setup.Track.Support = Ok
                  then
                     Ends (K) := End_Of (D.Streams (K).Setup, Page.Granule);
                  end if;
               end loop;
            end if;
         end loop;
         exit when Status /= End_Of_Stream;
         Status := Ok;
         Missing := (for some K in Ends'Range => Ends (K) < 0 and then D.Streams (K).Has_First);
         exit when not Missing or else P.Stop - Span <= P.Data or else Span > Env.Bounds.Max_Seek_Scan_Bytes / 4;
         Span := 4 * Span;
      end loop;
      if Status /= Ok then
         return;
      end if;
      for K in Ends'Range loop
         if Ends (K) >= 0 then
            Finish := Tick'Max (Finish, To_Ns (D.Streams (K), Ends (K) - Skipped (D.Streams (K))));
            if D.Parts.Length = 1 then
               D.Tracks (Positive (D.Streams (K).Track)).Duration :=
                 TS.At_Tick (Tick (Integer_64'Max (0, Ends (K) - Integer_64'Max (0, D.Streams (K).First))));
            end if;
         end if;
      end loop;
      P.Length := Finish - P.Origin;
      P.Measured := True;
   end Measure;

   --  Where the part ends when it is not the last one: pages of its streams end there.
   procedure Find_End (D : in out Ogg_Demuxer; Env : in out Environment; Status : out Status_Code) is
      P     : Part renames D.Parts (D.Current);
      Low   : Byte_Count := P.Data;
      High  : Byte_Count := D.Size;
      Page  : Ogg_Pages.Page;
      Start : Byte_Count;
      Index : Byte_Offset;

      function Mine return Boolean is (for some S of D.Streams => S.Serial = Page.Serial);
   begin
      --  The last page tells whether there is another part at all.
      declare
         Span : Byte_Count := Window;
         Own  : Boolean := True;
         Any  : Boolean := False;
      begin
         loop
            D.Position := Byte_Count'Max (P.Data, D.Size - Span);
            loop
               Next_Page (D, Env, D.Size, True, Page, Start, Index, Status);
               exit when Status /= Ok;
               Any := True;
               Own := Mine;
            end loop;
            if Status /= End_Of_Stream then
               return;
            end if;
            exit when Any or else D.Size - Span <= P.Data or else Span > Env.Bounds.Max_Seek_Scan_Bytes / 4;
            Span := 4 * Span;
         end loop;
         Status := Ok;
         if Own then
            return;
         end if;
      end;
      while High - Low > Window loop
         D.Position := Low + (High - Low) / 2;
         declare
            Middle : constant Byte_Count := D.Position;
         begin
            Next_Page (D, Env, High, True, Page, Start, Index, Status);
            if Status not in Ok | End_Of_Stream then
               return;
            elsif Status = Ok and then Mine then
               Low := D.Position;
            else
               High := Middle;
            end if;
         end;
      end loop;
      D.Position := Low;
      loop
         Next_Page (D, Env, D.Size, True, Page, Start, Index, Status);
         if Status = Ok and then not Mine then
            P.Stop := Start;
            return;
         elsif Status = End_Of_Stream then
            Status := Ok;
            return;
         end if;
         exit when Status /= Ok;
      end loop;
   end Find_End;

   ---------------------------------------------------------------------------------------------------------------

   --  The comments of a stream: a vendor, a number, and so many NAME=value (Vorbis I section 5).
   procedure Read_Comments
     (Env : in out Environment; S : Reading; Info : in out Videolib.Metadata.Media_Info)
   is
      Packet : Buffers.Shared_Buffer;
      First  : Byte_Offset;
   begin
      Find_Comments (S.Setup, Packet, First);
      if Packet.Is_Null then
         return;
      end if;
      declare
         Data  : Byte_Array renames Packet.Data.all;
         Place : Byte_Offset := First;

         --  A length that lies within the packet, or -1.
         function Next_Length return Byte_Offset is
            Value : Natural_64;
         begin
            if Place > Data'Last - 3 then
               return -1;
            end if;
            Value := Natural_64 (Data (Place)) + 256 * Natural_64 (Data (Place + 1))
              + 65_536 * Natural_64 (Data (Place + 2)) + 16_777_216 * Natural_64 (Data (Place + 3));
            Place := Place + 4;
            return (if Value > Natural_64 (Data'Length) then -1 else Byte_Offset (Value));
         end Next_Length;

         Count  : Byte_Offset;
         Length : Byte_Offset := Next_Length;
      begin
         if Length < 0 or else Length > Data'Last - Place then
            return;
         end if;
         Place := Place + Length;
         Count := Next_Length;
         for K in 1 .. Count loop
            Length := Next_Length;
            exit when Length < 0 or else Length > Data'Last - Place + 1;
            if Info.Tags.Length >= 1_000 then
               Add (Env.Diagnostics, Metadata_Limit, Warning, "Ogg: more than 1000 comments");
               exit;
            end if;
            if Byte_Count (Length) <= Env.Bounds.Max_Metadata_Field then
               declare
                  Text  : String (1 .. Natural (Length));
                  Equal : Natural;
               begin
                  for I in Text'Range loop
                     Text (I) := Character'Val (Data (Place + Byte_Offset (I) - 1));
                  end loop;
                  Equal := Ada.Strings.Fixed.Index (Text, "=");
                  if Equal > 1 then
                     declare
                        Name  : constant String :=
                          Ada.Characters.Handling.To_Lower (Clean_Text (Env, Text (1 .. Equal - 1)));
                        Value : constant Unbounded_String :=
                          To_Unbounded_String (Clean_Text (Env, Text (Equal + 1 .. Text'Last)));
                     begin
                        Info.Tags.Append
                          (Videolib.Metadata.Tag'(Track => S.Track, Name => To_Unbounded_String (Name),
                                                  Value => Value));
                        if Name = "title" and then Info.Title = Null_Unbounded_String then
                           Info.Title := Value;
                        end if;
                     end;
                  end if;
               end;
            end if;
            Place := Place + Length;
         end loop;
      end;
   end Read_Comments;

   overriding procedure Open
     (D      : in out Ogg_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      Can_Seek : constant Boolean := Videolib.Sources.Can_Seek (Env.Source.all);
   begin
      Info := (others => <>);
      Close (D);
      D.Account := Env.Account;
      D.Size_Known := Can_Seek and then Videolib.Sources.Size_Known (Env.Source.all);
      D.Size := (if D.Size_Known then Videolib.Sources.Size (Env.Source.all) else Byte_Count'Last);
      D.Parts.Append (Part'(Stop => D.Size, others => <>));
      Begin_Part (D, 1);
      Continue_Part (D, Env, Status);
      if Status /= Ok then
         return;
      end if;
      for S of D.Streams loop
         Read_Comments (Env, S, Info);
      end loop;
      if D.Size_Known then
         loop
            if D.Parts (D.Current).Stop = D.Size then
               Find_End (D, Env, Status);
               if Status /= Ok then
                  return;
               end if;
            end if;
            Measure (D, Env, Status);
            if Status /= Ok then
               return;
            end if;
            exit when D.Parts (D.Current).Stop >= D.Size;
            if D.Parts.Length = Max_Parts then
               Add (Env.Diagnostics, Generic_Limit, Detail => "Ogg: more than 4096 parts");
               Status := Over_Limit;
               return;
            end if;
            Append_Part (D);
            Begin_Part (D, D.Parts.Last_Index);
            Continue_Part (D, Env, Status);
            if Status /= Ok then
               --  What follows the last whole part is left out.
               exit when Status = Malformed;
               return;
            end if;
         end loop;
         if Status = Malformed then
            D.Parts.Delete_Last;
         end if;
         Info.Duration := TS.At_Tick (D.Parts.Last_Element.Base + D.Parts.Last_Element.Length);
         D.Mapped := True;
         --  Once more from the front.
         Begin_Part (D, 1);
         Continue_Part (D, Env, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      D.Mapped := True;
      Info.Tracks := D.Tracks;
      Info.Brand := To_Unbounded_String ("OggS");
      Info.Seekable := D.Size_Known;
      Status := Ok;
   end Open;

   --  Make the packet that waits first.
   procedure Deliver
     (D : in out Ogg_Demuxer; Env : in out Environment; Item : out Videolib.Packets.Packet; Status : out Status_Code)
   is
      W     : constant Waiting := D.Queue (D.Queue_First);
      S     : Reading renames D.Streams (W.Stream);
      Info  : Videolib.Packets.Packet_Info;
      Side  : Buffers.Shared_Buffer;
      Begun : constant Tick := To_Track (D, S, W.Start);
   begin
      Status := Ok;
      Info.Track := S.Track;
      Info.PTS := TS.At_Tick (Begun);
      Info.DTS := Info.PTS;
      Info.Duration := TS.At_Tick (To_Track (D, S, W.Start + Integer_64 (W.Duration)) - Begun);
      Info.Time_Base := D.Tracks (Positive (S.Track)).Time_Base;
      Info.Keyframe := W.Key;
      Info.Random_Access := W.Key;
      Info.Offset_Known := True;
      Info.Source_Offset := W.Offset;
      --  In the first part the decoder finds that by itself.
      Info.Discard_Padding :=
        (if W.Cut > 0 then To_Ns (S, Integer_64 (W.Cut))
         elsif D.Current > 1 then -To_Ns (S, Integer_64 (W.Early)) else 0);
      Info.Discontinuity := W.Lost;
      Info.Config_Generation := D.Current - 1;
      if S.Announce then
         Buffers.Allocate (Side, D.Account, Byte_Count (S.Setup.Track.Codec_Private.Length), Status);
         if Status /= Ok then
            return;
         end if;
         for K in 1 .. Byte_Offset (S.Setup.Track.Codec_Private.Length) loop
            Side.Data (K) := S.Setup.Track.Codec_Private (Natural (K) - 1);
         end loop;
         S.Announce := False;
      end if;
      Item := Packet_Bridge.Make (Info, W.Storage, 1, W.Size);
      if not Side.Is_Null and then Side.Length > 0 then
         Packet_Bridge.Attach_Side (Item, Videolib.Packets.New_Headers, Side);
      end if;
      D.Queue_Bytes := D.Queue_Bytes - Byte_Count (W.Size);
      if D.Queue_First = D.Queue.Last_Index then
         Clear_Queue (D);
      else
         D.Queue (D.Queue_First).Storage.Clear;
         D.Queue_First := D.Queue_First + 1;
      end if;
      pragma Unreferenced (Env);
   end Deliver;

   --  Go on with the part after the current one. End_Of_Stream when there is none.
   procedure Next_Part (D : in out Ogg_Demuxer; Env : in out Environment; Status : out Status_Code) is
   begin
      if D.Current = D.Parts.Last_Index then
         if D.Size_Known then
            Status := End_Of_Stream;
            return;
         elsif D.Parts.Length = Max_Parts then
            Add (Env.Diagnostics, Generic_Limit, Detail => "Ogg: more than 4096 parts");
            Status := Over_Limit;
            return;
         end if;
         --  A page that begins a stream was met, or the end.
         if D.Parts (D.Current).Stop = D.Size then
            Status := End_Of_Stream;
            return;
         end if;
         declare
            Finish : Tick := D.Parts (D.Current).Origin;
         begin
            for S of D.Streams loop
               if S.Track /= No_Track and then S.Timed then
                  Finish := Tick'Max (Finish, To_Ns (S, S.Next - Skipped (S)));
               end if;
            end loop;
            D.Parts (D.Current).Length := Finish - D.Parts (D.Current).Origin;
         end;
         Append_Part (D);
      end if;
      Begin_Part (D, D.Current + 1);
      Status := Ok;
   end Next_Part;

   overriding procedure Next_Packet
     (D      : in out Ogg_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      Page  : Ogg_Pages.Page;
      Start : Byte_Count;
      Index : Byte_Offset;
   begin
      Item := Videolib.Packets.Null_Packet;
      loop
         if D.Entering then
            Continue_Part (D, Env, Status);
            if Status = Malformed and then D.Current > 1 then
               Status := End_Of_Stream;
            end if;
            if Status /= Ok then
               return;
            end if;
         end if;
         if D.Queue_First <= D.Queue.Last_Index then
            Deliver (D, Env, Item, Status);
            return;
         end if;
         Next_Page (D, Env, D.Parts (D.Current).Stop, False, Page, Start, Index, Status);
         if Status = Ok and then Page.First then
            D.Parts (D.Current).Stop := Start;
            Status := End_Of_Stream;
         end if;
         if Status = End_Of_Stream then
            Next_Part (D, Env, Status);
         elsif Status = Ok then
            Take_Page (D, Env, Page, Start, Index, Status);
         end if;
         if Status /= Ok then
            return;
         end if;
      end loop;
   end Next_Packet;

   ---------------------------------------------------------------------------------------------------------------
   --  Seeking.

   --  Read on from Offset, a page of the current part, as if nothing had been read.
   procedure Restart (D : in out Ogg_Demuxer; Offset : Byte_Count) is
   begin
      Clear_Queue (D);
      D.Position := Offset;
      for S of D.Streams loop
         S.Pending.Clear;
         S.Pending_Length := 0;
         S.Within := False;
         S.Broken := False;
         S.Sequence_Known := False;
         S.Timed := False;
         S.Previous := 0;
         S.From := Integer_64'First;
         S.Wait_Key := True;
         S.Lost := False;
         S.Announce := D.Parts.Length > 1;
      end loop;
   end Restart;

   --  The last page of a stream on which a packet ends and none after Value, by halving; the first page with data when
   --  there is none. Granule is its position, -1 when there is none. Some encoders repeat the last position on pages
   --  within a packet; those are passed over.
   procedure Locate
     (D       : in out Ogg_Demuxer;
      Env     : in out Environment;
      Stream  : Positive;
      Value   : Integer_64;
      Offset  : out Byte_Count;
      Granule : out Integer_64;
      Status  : out Status_Code)
   is
      P     : constant Part := D.Parts (D.Current);
      S     : Reading renames D.Streams (Stream);
      High  : Byte_Count := P.Stop;
      Page  : Ogg_Pages.Page;
      Start : Byte_Count;
      Index : Byte_Offset;

      --  The next page of the stream that has a position.
      procedure Next_Position is
      begin
         loop
            Next_Page (D, Env, High, True, Page, Start, Index, Status);
            exit when Status /= Ok
              or else (Page.Serial = S.Serial and then Page.Granule >= 0
                       and then (for some K in 0 .. Page.Segments - 1 => Page.Lacing (K) < 255));
         end loop;
      end Next_Position;
   begin
      Offset := P.Data;
      Granule := -1;
      while High - Offset > Window loop
         declare
            Middle : constant Byte_Count := Offset + (High - Offset) / 2;
         begin
            D.Position := Middle;
            Next_Position;
            if Status not in Ok | End_Of_Stream then
               return;
            elsif Status = Ok and then End_Of (S.Setup, Page.Granule) <= Value then
               Offset := Start;
               Granule := Page.Granule;
            else
               High := Middle;
            end if;
         end;
      end loop;
      High := P.Stop;
      D.Position := Offset;
      loop
         Next_Position;
         exit when Status /= Ok or else End_Of (S.Setup, Page.Granule) > Value;
         Offset := Start;
         Granule := Page.Granule;
      end loop;
      if Status = End_Of_Stream then
         Status := Ok;
      end if;
   end Locate;

   --  Read on from Offset, only looking at the packets of Stream, until D.Passed or the part ends. Found_Before is
   --  what is known already, -1 for nothing.
   procedure Look
     (D            : in out Ogg_Demuxer;
      Env          : in out Environment;
      Stream       : Positive;
      Goal         : Integer_64;
      After        : Boolean;
      Offset       : Byte_Count;
      Found_Before : Integer_64;
      Status       : out Status_Code)
   is
      Page  : Ogg_Pages.Page;
      Start : Byte_Count;
      Index : Byte_Offset;
   begin
      Restart (D, Offset);
      D.Search_For := Stream;
      D.Search_Goal := Goal;
      D.Search_After := After;
      D.Passed := False;
      D.Found := Found_Before >= 0;
      D.Found_Start := Integer_64'Max (0, Found_Before);
      D.Searching := True;
      Status := Ok;
      while not D.Passed loop
         Next_Page (D, Env, D.Parts (D.Current).Stop, True, Page, Start, Index, Status);
         exit when Status /= Ok;
         Take_Page (D, Env, Page, Start, Index, Status);
         exit when Status /= Ok;
         if D.Position - Offset > Env.Bounds.Max_Seek_Scan_Bytes and then not D.Found then
            Add (Env.Diagnostics, Seek_No_Sync_Point, Detail => "Ogg: no key picture within Max_Seek_Scan_Bytes");
            Status := Over_Limit;
            exit;
         end if;
      end loop;
      D.Searching := False;
      if Status = End_Of_Stream then
         Status := Ok;
      end if;
   end Look;

   --  Find the packet to begin with: D.Found and D.Found_Start.
   procedure Search
     (D      : in out Ogg_Demuxer;
      Env    : in out Environment;
      Stream : Positive;
      Goal   : Integer_64;
      After  : Boolean;
      Status : out Status_Code)
   is
      S       : constant Reading := D.Streams (Stream);
      Offset  : Byte_Count;
      Granule : Integer_64;
      Key     : Integer_64 := -1;
      Before  : Byte_Count;
      Ignored : Integer_64;
      Span    : Byte_Count := Window;
   begin
      Locate (D, Env, Stream, (if After then Goal - 1 else Goal), Offset, Granule, Status);
      if Status /= Ok then
         return;
      end if;
      if not After and then Granule >= 0 and then S.Setup.Kind in Video_Kind
        and then Key_Of (S.Setup, Granule) >= S.First
      then
         --  The position tells of the key picture before. Not every encoder tells the truth.
         Key := Key_Of (S.Setup, Granule);
         Locate (D, Env, Stream, Key, Before, Ignored, Status);
         if Status = Ok then
            Look (D, Env, Stream, Key, True, Before, -1, Status);
         end if;
         if Status /= Ok then
            return;
         elsif not D.Found or else D.Found_Start /= Key then
            Key := -1;
         end if;
      end if;
      Look (D, Env, Stream, Goal, After, Offset, Key, Status);
      --  Otherwise from ever further before.
      while Status = Ok and then not After and then not (D.Found and then D.Found_Start <= Goal)
        and then Offset > D.Parts (D.Current).Data
      loop
         if Span > Env.Bounds.Max_Seek_Scan_Bytes then
            Add (Env.Diagnostics, Seek_No_Sync_Point, Detail => "Ogg: no key picture within Max_Seek_Scan_Bytes");
            Status := Over_Limit;
            return;
         end if;
         Offset := (if Offset - D.Parts (D.Current).Data <= Span then D.Parts (D.Current).Data else Offset - Span);
         Span := 2 * Span;
         Look (D, Env, Stream, Goal, False, Offset, -1, Status);
      end loop;
   end Search;

   overriding procedure Seek
     (D      : in out Ogg_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code)
   is
      After  : constant Boolean := Choice = At_Or_After;
      Number : Natural;
      Stream : Natural;
      Base   : TS.Time_Base;
      Time   : Tick;
      Place  : Integer_64;
      Whole  : Boolean := False;

      --  Read the headers of part Number unless it is the current one; the number of the track's stream there.
      procedure Enter is
      begin
         if D.Current /= Number or else D.Entering then
            Begin_Part (D, Number);
            Continue_Part (D, Env, Status);
         else
            Status := Ok;
         end if;
         Stream := 0;
         if Status = Ok then
            for K in 1 .. D.Streams.Last_Index loop
               if D.Streams (K).Track = Track and then D.Streams (K).Has_First then
                  Stream := K;
               end if;
            end loop;
         end if;
      end Enter;
   begin
      Landed := TS.Unknown;
      if Track = No_Track or else Natural (Track) > Natural (D.Tracks.Length)
        or else D.Tracks (Positive (Track)).Support /= Ok
      then
         Status := Invalid_Argument;
         return;
      elsif not D.Size_Known then
         Status := Not_Seekable;
         return;
      end if;
      Base := D.Tracks (Positive (Track)).Time_Base;
      TS.To_Nanoseconds (Target, Base, Time, Status);
      if Status /= Ok then
         Status := Invalid_Argument;
         return;
      end if;
      Number := 1;
      for K in 2 .. D.Parts.Last_Index loop
         if From_Ns (D.Parts (K).Base, Base) <= Target then
            Number := K;
         end if;
      end loop;
      loop
         Enter;
         if Status /= Ok then
            return;
         end if;
         D.Found := False;
         if Stream > 0 then
            declare
               S    : constant Reading := D.Streams (Stream);
               Goal : constant Integer_64 :=
                 (if Whole then (if After then Integer_64'First / 4 else Integer_64'Last / 4)
                  elsif Base = S.Setup.Track.Time_Base then Integer_64 (Target - S.Shift)
                  else To_Stream (D, S, Time, (if After then TS.Toward_Positive else TS.Toward_Negative)));
            begin
               Search (D, Env, Stream, Goal, After, Status);
               if Status /= Ok then
                  return;
               end if;
            end;
         end if;
         exit when D.Found;
         --  Not in this part: the next one has it at its start, or the one before at its end.
         Whole := True;
         if (After and then Number = D.Parts.Last_Index) or else (not After and then Number = 1) then
            Add (Env.Diagnostics, Seek_No_Sync_Point, Warning, "Ogg: no place to begin on that side of the target");
            Status := End_Of_Stream;
            return;
         end if;
         Number := (if After then Number + 1 else Number - 1);
      end loop;
      Place := D.Found_Start;
      Landed := TS.At_Tick (To_Track (D, D.Streams (Stream), Place));
      TS.To_Nanoseconds (Landed.Value, Base, Time, Status);
      if Status /= Ok then
         return;
      end if;
      declare
         Begin_At : Byte_Count := Byte_Count'Last;
         Offset   : Byte_Count;
         Granule  : Integer_64;
         Froms    : array (1 .. D.Streams.Last_Index) of Integer_64 := [others => Integer_64'First];
      begin
         for K in Froms'Range loop
            if D.Streams (K).Track /= No_Track and then D.Streams (K).Has_First then
               Froms (K) :=
                 (if K = Stream then Place
                  else To_Stream (D, D.Streams (K), Time, TS.Toward_Negative) + Skipped (D.Streams (K))
                       - Lead (D.Streams (K).Setup));
               Locate (D, Env, K, Froms (K), Offset, Granule, Status);
               if Status /= Ok then
                  return;
               end if;
               Begin_At := Byte_Count'Min (Begin_At, Offset);
            end if;
         end loop;
         Restart (D, Begin_At);
         for K in Froms'Range loop
            D.Streams (K).From := Froms (K);
         end loop;
      end;
   end Seek;

   overriding procedure Close (D : in out Ogg_Demuxer) is
   begin
      Clear_Streams (D);
      D.Parts.Clear;
      D.Tracks.Clear;
      D.Cache.Clear;
      D.Cache_Start := 0;
      D.Cache_Length := 0;
      D.Current := 0;
      D.Position := 0;
      D.Mapped := False;
      D.Entering := False;
      D.Searching := False;
   end Close;

end Videolib.Internal.Containers.Ogg;
