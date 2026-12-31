with Videolib.Internal.MPEG_Audio_Frames;
with Ada.Unchecked_Deallocation;

package body Videolib.Internal.Containers.MPEG_Walkers is

   use type Ada.Streams.Stream_Element;
   use type Interfaces.Unsigned_32;
   use type MPEG_Layouts.Layout_Kind;
   use type MPEG_Units.Stream_Form;
   use type Videolib.Tracks.Track_Kind;
   use Videolib.Diagnostics;

   package TS renames Videolib.Timestamps;

   procedure Free is new Ada.Unchecked_Deallocation (Stream_State, State_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Section_State, Section_Access);

   Sync_Byte    : constant := 16#47#;
   Packet_Bytes : constant := 188;
   No_PID       : constant := 16#1FFF#;

   --  Times have 33 bits.
   Wrap : constant Tick := 2 ** 33;

   Second : constant := 90_000;

   --  How far a time may lie before the first one that was seen.
   Margin : constant Tick := 600 * Second;

   --  A clock comes at least every 0.7 s (0.1 s in transport streams): a longer step is a jump.
   Longest_Step : constant Tick := 10 * Second;

   --  Presentation times lie at most this far before and after the clock.
   Behind : constant Tick := 2 * Second;
   Ahead  : constant Tick := 12 * Second;

   Private_1 : constant := 16#BD#;

   --  A stream that a second number, the stream_id_extension, tells apart.
   Extended : constant := 16#FD#;

   --  The pseudo-substream of AC-3 that has no substream header.
   Plain_AC3 : constant := 16#BD0B#;

   --  Bytes read in one step.
   Step_Bytes : constant := 65_536;

   function Has_Unit (W : Walker) return Boolean is (not W.Waiting.Is_Empty);
   function Position (W : Walker) return Byte_Count is (W.Position);
   function Table (W : Walker) return Program_Table is (W.Table);
   function Shape (W : Walker; Stream : Positive) return MPEG_Units.Stream_Shape is
     (MPEG_Units.Shape (W.States (Stream).Cut));

   procedure Keep_Setups (W : in out Walker) is
   begin
      for I in 1 .. Natural (W.Table.Streams.Length) loop
         if I <= Natural (W.States.Length) and then MPEG_Units.Shape (W.States (I).Cut).Known then
            W.Table.Streams (I).Setup := MPEG_Units.Shape (W.States (I).Cut).Setup;
         end if;
      end loop;
   end Keep_Setups;

   procedure Set_Clock (W : in out Walker; Owner : Positive; Clock : Program_Clock) is
   begin
      W.Table.Programs (Owner).Clock := Clock;
   end Set_Clock;

   procedure Take (W : in out Walker; Stream : out Positive; Item : out MPEG_Units.Unit) is
   begin
      Stream := W.Waiting.First_Element.Stream;
      Item := W.Waiting.First_Element.Item;
      W.Waiting.Delete_First;
   end Take;

   procedure Span (W : Walker; Stream : Positive; First, Last : out Videolib.Timestamps.Timestamp) is
      Stop : Tick;
   begin
      First := TS.Unknown;
      Last := TS.Unknown;
      for U of W.Waiting loop
         if U.Stream = Stream and then U.Item.PTS.Known then
            Stop := U.Item.PTS.Value + Tick (U.Item.Duration);
            if not First.Known or else U.Item.PTS.Value < First.Value then
               First := U.Item.PTS;
            end if;
            if not Last.Known or else Stop > Last.Value then
               Last := TS.At_Tick (Stop);
            end if;
         end if;
      end loop;
   end Span;

   function Latest (W : Walker; Stream : Positive) return Videolib.Timestamps.Timestamp is
     (W.States (Stream).Latest);

   function Is_Ended (W : Walker) return Boolean is (W.Ended);

   function Missed_Data (W : Walker) return Boolean is (W.Missed);

   procedure Stop_Discovery (W : in out Walker) is
   begin
      W.Discover := False;
   end Stop_Discovery;

   procedure Clear (W : in out Walker) is
   begin
      for S of W.States loop
         MPEG_Units.Clear (S.Cut);
         Free (S);
      end loop;
      W.States.Clear;
      for S of W.Sections loop
         Free (S);
      end loop;
      W.Sections.Clear;
      W.Clocks.Clear;
      W.Waiting.Clear;
      W.Chunk := Buffers.Null_Buffer;
      if W.Charged > 0 then
         Memory_Budget.Release (W.Account, W.Charged);
         W.Charged := 0;
      end if;
   end Clear;

   ---------------------------------------------------------------------------------------------------------------
   --  Streams and programs.

   procedure Charge (W : in out Walker; Bytes : Byte_Count; Status : out Status_Code) is
   begin
      Memory_Budget.Reserve (W.Account, Bytes, Status);
      if Status = Ok then
         W.Charged := W.Charged + Bytes;
      end if;
   end Charge;

   procedure Add_State (W : in out Walker; Status : out Status_Code) is
   begin
      Charge (W, Byte_Count (Stream_State'Max_Size_In_Storage_Elements), Status);
      if Status = Ok then
         W.States.Append (new Stream_State);
      end if;
   end Add_State;

   procedure Add_Section (W : in out Walker; Status : out Status_Code) is
   begin
      Charge (W, Byte_Count (Section_State'Max_Size_In_Storage_Elements), Status);
      if Status = Ok then
         W.Sections.Append (new Section_State);
      end if;
   end Add_Section;

   --  Add a stream to the table; Index is 0 when there are too many.
   procedure Add_Stream
     (W : in out Walker; Env : in out Environment; Info : Stream_Info; Index : out Natural; Status : out Status_Code)
   is
   begin
      Index := 0;
      Status := Ok;
      if Natural (W.Table.Streams.Length) >= Env.Bounds.Max_Tracks then
         if not Contains (Env.Diagnostics, Track_Limit) then
            Add (Env.Diagnostics, Track_Limit, Warning, "more streams than Max_Tracks");
         end if;
         return;
      end if;
      Add_State (W, Status);
      if Status = Ok then
         W.Table.Streams.Append (Stream_Info'(Info with delta First_Id => Info.Id));
         Index := Natural (W.Table.Streams.Length);
      end if;
   end Add_Stream;

   function Is_Wanted (W : Walker; Stream : Positive) return Boolean is
     (W.Only = All_Streams or else W.Only = Stream);

   procedure Start
     (W        : in out Walker;
      Env      : in out Environment;
      Layout   : File_Layout;
      Table    : Program_Table;
      Offset   : Byte_Count;
      Discover : Boolean := False;
      Only     : Integer := All_Streams;
      Quiet    : Boolean := False;
      Time     : Tick := 0;
      Leads    : Videolib.Timestamps.Timestamp := Videolib.Timestamps.Unknown)
   is
      --  Whatever goes wrong here goes wrong again in Step.
      Status : Status_Code;
   begin
      Clear (W);
      W.Layout := Layout;
      W.Table := Table;
      W.Discover := Discover;
      W.Only := Only;
      W.Quiet := Quiet;
      W.Position := Offset;
      W.Lost := Offset > Layout.First;
      W.Ended := False;
      W.Map := [others => 0];
      W.Types := [others => 0];
      W.Strange := [others => False];
      W.Missed := False;
      W.Chunk_At := 0;
      W.Chunk_Fill := 0;
      W.Time := Time;
      W.Leads := Leads;
      W.Fresh := True;
      W.Account := Env.Account;
      if W.Layout.Kind /= MPEG_Layouts.Transport and then W.Table.Programs.Is_Empty then
         W.Table.Programs.Append (Program'(others => <>));
      end if;
      Add_Section (W, Status);
      for I in 1 .. Natural (W.Table.Programs.Length) loop
         declare
            Clock : Program_Clock renames W.Table.Programs (I).Clock;
            Shift : Tick := 0;
         begin
            for S of Clock.Segments loop
               exit when S.Offset > Offset;
               Shift := S.Shift;
            end loop;
            W.Clocks.Append
              (Clock_State'(Follows => Offset <= Byte_Count'Max (Clock.Frontier, Layout.First), Current => Shift,
                            others => <>));
         end;
         if Layout.Kind = MPEG_Layouts.Transport and then Status = Ok then
            Add_Section (W, Status);
            W.Map (W.Table.Programs (I).Table_PID) := -(I + 1);
         end if;
      end loop;
      W.Map (0) := -1;
      for I in 1 .. Natural (W.Table.Streams.Length) loop
         exit when Status /= Ok;
         Add_State (W, Status);
         if Layout.Kind = MPEG_Layouts.Transport then
            W.Map (W.Table.Streams (I).Id) := I;
         end if;
      end loop;
      if Status = Ok then
         Buffers.Allocate (W.Chunk, Env.Account, Chunk_Bytes, Status);
      end if;
      if Status /= Ok then
         W.Chunk := Buffers.Null_Buffer;
      end if;
   end Start;

   ---------------------------------------------------------------------------------------------------------------
   --  Time.

   --  The difference of two 33-bit values, the short way round.
   function Apart (Later, Earlier : Tick) return Tick is
      D : constant Tick := (Later - Earlier) mod Wrap;
   begin
      return (if D >= Wrap / 2 then D - Wrap else D);
   end Apart;

   --  A 33-bit value as a time of the program.
   function Time_Of (W : in out Walker; Owner : Positive; Raw : Tick) return Tick is
      C      : Clock_State renames W.Clocks (Owner);
      P      : Program_Clock renames W.Table.Programs (Owner).Clock;
      Shift  : Tick := C.Current;
      Result : Tick;
   begin
      if C.Has_Older and then C.Known and then Apart (Raw, C.Last) not in -Behind .. Ahead
        and then Apart (Raw, C.Older_Last) in -Behind .. Ahead
      then
         --  Data from before the jump.
         Shift := C.Older;
      end if;
      if not P.Zero_Known then
         P.Zero_Known := True;
         P.Zero := Raw + Shift;
      end if;
      Result := (Raw + Shift - P.Zero) mod Wrap;
      if Result >= Wrap - Margin then
         Result := Result - Wrap;
      end if;
      if C.Follows then
         --  A recording longer than the clock counts.
         if C.Now_Known then
            while Result < C.Now - Wrap / 2 loop
               Result := Result + Wrap;
            end loop;
         end if;
         C.Now_Known := True;
         C.Now := Result;
      end if;
      return Result;
   end Time_Of;

   --  A clock value was read at Offset. Sudden tells that the stream announces a jump.
   procedure Note_Clock
     (W : in out Walker; Env : in out Environment; Owner : Positive; Raw : Tick; Offset : Byte_Count; Sudden : Boolean)
   is
      C : Clock_State renames W.Clocks (Owner);
      P : Program_Clock renames W.Table.Programs (Owner).Clock;

      procedure Turn (Shift : Tick) is
      begin
         if Shift /= C.Current then
            C.Has_Older := C.Known;
            C.Older := C.Current;
            C.Older_Last := C.Last;
            C.Current := Shift;
         end if;
      end Turn;
   begin
      if Offset < P.Frontier or else not C.Known then
         declare
            Shift : Tick := 0;
         begin
            for S of P.Segments loop
               exit when S.Offset > Offset;
               Shift := S.Shift;
            end loop;
            Turn (Shift);
         end;
      else
         declare
            D : constant Tick := Apart (Raw, C.Last);
         begin
            if D not in -Second / 10 .. Longest_Step or else (Sudden and then D not in 0 .. Second) then
               if Natural (P.Segments.Length) < 10_000 then
                  Turn (C.Last + C.Current + C.Step - Raw);
                  if C.Follows then
                     P.Segments.Append (Segment'(Offset => Offset, Shift => C.Current));
                  end if;
                  if not W.Quiet and then not Contains (Env.Diagnostics, Mpeg_Clock_Jump) then
                     Add (Env.Diagnostics, Mpeg_Clock_Jump, Information, "the program clock jumped",
                          Offset => Long_Long_Integer (Offset));
                  end if;
               end if;
            elsif D > 0 then
               C.Step := D;
            end if;
         end;
      end if;
      if C.Follows then
         P.Frontier := Byte_Count'Max (P.Frontier, Offset + 1);
      end if;
      C.Known := True;
      C.Last := Raw;
   end Note_Clock;

   ---------------------------------------------------------------------------------------------------------------
   --  Units.

   --  The stream that adds to the pictures of Stream, or whose pictures Stream adds to; 0 if there is none.
   function Partner (W : Walker; Stream : Positive) return Natural is
      Own : Stream_Info renames W.Table.Streams (Stream);
   begin
      if W.Quiet or else W.Only /= All_Streams then
         return 0;
      end if;
      for I in 1 .. Natural (W.Table.Streams.Length) loop
         if I /= Stream and then W.Table.Streams (I).Owner = Own.Owner
           and then (if Own.Joins then W.Table.Streams (I).Form = MPEG_Units.AVC_Video
                     else W.Table.Streams (I).Joins)
         then
            return
              (if Own.Joins or else Own.Form = MPEG_Units.AVC_Video then I else 0);
         end if;
      end loop;
      return 0;
   end Partner;

   --  Add the units of the stream Added to the pictures of Main that they belong to, and hand those over. Final: no
   --  more come.
   procedure Join
     (W : in out Walker; Env : in out Environment; Main, Added : Positive; Final : Boolean; Status : out Status_Code)
   is
      --  Pictures that wait at most.
      Most : constant := 32;

      --  Times that are at most this far apart are the same.
      Near : constant Tick := 90;

      Pictures : Unit_Lists.List renames W.States (Main).Units;
      Extras   : Unit_Lists.List renames W.States (Added).Units;

      function Order_Of (Item : MPEG_Units.Unit) return TS.Timestamp is
        (if Item.DTS.Known then Item.DTS else Item.PTS);

      function Is_Same (Left, Right : MPEG_Units.Unit) return Boolean is
        (not Left.PTS.Known or else not Right.PTS.Known or else abs (Left.PTS.Value - Right.PTS.Value) <= Near);

      procedure Send (Item : MPEG_Units.Unit) is
      begin
         W.Waiting.Append (Waiting_Unit'(Stream => Main, Item => Item));
      end Send;
   begin
      Status := Ok;
      while not Pictures.Is_Empty loop
         declare
            Picture : MPEG_Units.Unit := Pictures.First_Element;
            Storage : Buffers.Shared_Buffer;
         begin
            if Extras.Is_Empty then
               exit when not Final and then Natural (Pictures.Length) <= Most;
               Send (Picture);
               Pictures.Delete_First;
            elsif Is_Same (Picture, Extras.First_Element) then
               declare
                  Extra : constant MPEG_Units.Unit := Extras.First_Element;
                  Both  : constant Byte_Count := Picture.Size + Extra.Size;
               begin
                  if Both > Env.Bounds.Max_Packet_Bytes then
                     Status := Over_Limit;
                     return;
                  end if;
                  Buffers.Allocate (Storage, W.Account, Both, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  Storage.Data (1 .. Byte_Offset (Picture.Size)) :=
                    Picture.Storage.Data (1 .. Byte_Offset (Picture.Size));
                  Storage.Data (Byte_Offset (Picture.Size) + 1 .. Byte_Offset (Both)) :=
                    Extra.Storage.Data (1 .. Byte_Offset (Extra.Size));
                  Picture.Storage := Storage;
                  Picture.Size := Both;
               end;
               Send (Picture);
               Pictures.Delete_First;
               Extras.Delete_First;
            elsif Order_Of (Extras.First_Element).Value < Order_Of (Picture).Value then
               --  Its picture is missing.
               Extras.Delete_First;
            else
               Send (Picture);
               Pictures.Delete_First;
            end if;
         end;
      end loop;
      while Natural (Extras.Length) > Most loop
         Extras.Delete_First;
      end loop;
   end Join;

   --  Hand over what the cutter has ready.
   procedure Drain
     (W : in out Walker; Env : in out Environment; Stream : Positive; Final : Boolean; Status : out Status_Code)
   is
      Item    : MPEG_Units.Unit;
      Found   : Boolean;
      Damaged : Boolean;
      Other   : constant Natural := Partner (W, Stream);
   begin
      Status := Ok;
      if not W.States (Stream).Started then
         return;
      end if;
      loop
         MPEG_Units.Take (W.States (Stream).Cut, Final, Item, Found, Status);
         if Status = Over_Limit and then not Contains (Env.Diagnostics, Packet_Limit) then
            Add (Env.Diagnostics, Packet_Limit, Detail => "picture or sound frame beyond Max_Packet_Bytes",
                 Offset => Long_Long_Integer (W.Position));
         end if;
         exit when Status /= Ok or else not Found;
         if Other > 0 then
            W.States (Stream).Units.Append (Item);
         elsif not W.Table.Streams (Stream).Joins then
            W.Waiting.Append (Waiting_Unit'(Stream => Stream, Item => Item));
         end if;
      end loop;
      if Other > 0 and then Status = Ok then
         declare
            Joins : constant Boolean := W.Table.Streams (Stream).Joins;
         begin
            Join (W, Env, (if Joins then Other else Stream), (if Joins then Stream else Other), False, Status);
         end;
      end if;
      MPEG_Units.Take_Damage (W.States (Stream).Cut, Damaged);
      if Damaged and then not W.Quiet and then not Contains (Env.Diagnostics, Mpeg_Bad_Unit) then
         Add (Env.Diagnostics, Mpeg_Bad_Unit, Warning, "data that is no unit of its stream was dropped",
              Offset => Long_Long_Integer (W.Position));
      end if;
   end Drain;

   procedure Prepare (W : in out Walker; Env : in out Environment; Stream : Positive) is
      S       : Stream_State renames W.States (Stream).all;
      Ignored : Status_Code;
   begin
      if not S.Started then
         MPEG_Units.Start
           (S.Cut, W.Table.Streams (Stream).Form, Env.Account, Env.Bounds.Max_Packet_Bytes,
            Counted => W.Layout.Kind in MPEG_Layouts.Picture_Layout, Quiet => W.Quiet);
         S.Started := True;
         if W.Table.Streams (Stream).Codec /= DVB_Subtitle and then not W.Table.Streams (Stream).Setup.Is_Empty
         then
            --  Without the memory for it, Take fails in its turn.
            MPEG_Units.Prepare (S.Cut, W.Table.Streams (Stream).Setup, Ignored);
         end if;
      end if;
   end Prepare;

   --  Data of a stream is missing.
   procedure Interrupt (W : in out Walker; Stream : Positive) is
      S : Stream_State renames W.States (Stream).all;
   begin
      S.In_Packet := False;
      S.In_Head := False;
      if S.Started then
         MPEG_Units.Interrupt (S.Cut);
      end if;
   end Interrupt;

   --  Find out from the first bytes how a video stream is coded, when nothing tells it.
   procedure Settle_Form (Info : in out Stream_Info; Data : Byte_Array) is
      Code : Natural;
   begin
      for I in Data'First .. Data'Last - 3 loop
         if Data (I) = 0 and then Data (I + 1) = 0 and then Data (I + 2) = 1 then
            Code := Natural (Data (I + 3));
            if Code = 16#B3# then
               Info.Form := MPEG_Units.MPEG_Video;
               Info.Form_Known := True;
            elsif Code in 16#B0# | 16#B5# | 16#20# .. 16#26# | 16#28# .. 16#2F# then
               Info.Form := MPEG_Units.MPEG4_Video;
               Info.Form_Known := True;
            elsif Code = 16#0F# then
               Info.Form := MPEG_Units.VC1_Video;
               Info.Form_Known := True;
            elsif Code < 128 and then Code mod 32 in 7 | 9 then
               Info.Form := MPEG_Units.AVC_Video;
               Info.Form_Known := True;
            end if;
            exit when Info.Form_Known;
         end if;
      end loop;
   end Settle_Form;

   --  Payload bytes of a stream.
   procedure Give
     (W : in out Walker; Env : in out Environment; Stream : Positive; Data : Byte_Array; Status : out Status_Code) is
   begin
      MPEG_Units.Feed (W.States (Stream).Cut, Data, Status);
      if Status = Over_Limit and then not Contains (Env.Diagnostics, Packet_Limit) then
         Add (Env.Diagnostics, Packet_Limit, Detail => "picture or sound frame beyond Max_Packet_Bytes",
              Offset => Long_Long_Integer (W.Position));
      end if;
      if Status = Ok then
         Drain (W, Env, Stream, False, Status);
      end if;
   end Give;

   ---------------------------------------------------------------------------------------------------------------
   --  PES packet headers (table 2-21).

   type PES_Header is record
      Good       : Boolean := False;
      Size       : Natural := 0;            --  bytes before the payload
      PTS, DTS   : TS.Timestamp;            --  of 33 bits
      Scrambled  : Boolean := False;
      Extension  : Natural := 0;
   end record;

   function Number (Data : Byte_Array; Index : Natural) return Natural is
     (Natural (Data (Data'First + Byte_Offset (Index))));

   --  A 33-bit time in 5 bytes with marker bits.
   function Read_Time (Data : Byte_Array; Index : Natural) return TS.Timestamp is
     (if Number (Data, Index) mod 2 = 0 or else Number (Data, Index + 2) mod 2 = 0
        or else Number (Data, Index + 4) mod 2 = 0
      then TS.Unknown
      else TS.At_Tick
        (Tick (Number (Data, Index) / 2 mod 8) * 2 ** 30
         + Tick (Number (Data, Index + 1) * 128 + Number (Data, Index + 2) / 2) * 2 ** 15
         + Tick (Number (Data, Index + 3) * 128 + Number (Data, Index + 4) / 2)));

   --  Whether packets of a stream_id have no more header than its length.
   function Is_Plain (Id : Natural) return Boolean is
     (Id in 16#BC# | 16#BE# | 16#BF# | 16#F0# | 16#F1# | 16#FF# | 16#F2# | 16#F8#);

   --  The bytes of header that Read_Header needs, as far as Data tells.
   function Header_Need (Data : Byte_Array) return Natural is
     (if Data'Length < 6 then 6
      elsif Is_Plain (Number (Data, 3)) then 6
      elsif Data'Length < 9 then 9
      else 9 + Number (Data, 8));

   function Read_Header (Data : Byte_Array) return PES_Header is
      Result : PES_Header;
      Flags  : Natural;
      Place  : Natural := 9;
   begin
      if Data'Length < 6 or else Number (Data, 0) /= 0 or else Number (Data, 1) /= 0 or else Number (Data, 2) /= 1
      then
         return Result;
      elsif Is_Plain (Number (Data, 3)) then
         return (Good => True, Size => 6, others => <>);
      elsif Data'Length < 9 or else Number (Data, 6) / 64 /= 2 or else Data'Length < 9 + Number (Data, 8) then
         return Result;
      end if;
      Result.Good := True;
      Result.Size := 9 + Number (Data, 8);
      Result.Scrambled := Number (Data, 6) / 16 mod 4 /= 0;
      Flags := Number (Data, 7);
      if Flags >= 128 and then Place + 5 <= Result.Size then
         Result.PTS := Read_Time (Data, Place);
         Place := Place + 5;
         if Flags / 64 = 3 and then Place + 5 <= Result.Size then
            Result.DTS := Read_Time (Data, Place);
            Place := Place + 5;
         end if;
      end if;
      if Flags mod 2 = 1 then
         --  ESCR, ES_rate, trick mode, copy information and check sum come before the extension.
         Place := Place + (if Flags / 32 mod 2 = 1 then 6 else 0) + (if Flags / 16 mod 2 = 1 then 3 else 0)
           + (if Flags / 8 mod 2 = 1 then 1 else 0) + (if Flags / 4 mod 2 = 1 then 1 else 0)
           + (if Flags / 2 mod 2 = 1 then 2 else 0);
         if Place < Result.Size then
            Flags := Number (Data, Place);
            Place := Place + 1 + (if Flags >= 128 then 16 else 0);
            if Flags / 64 mod 2 = 1 and then Place < Result.Size then
               Place := Place + 1 + Number (Data, Place);
            end if;
            Place := Place + (if Flags / 32 mod 2 = 1 then 2 else 0) + (if Flags / 16 mod 2 = 1 then 2 else 0);
            if Flags mod 2 = 1 and then Place + 1 < Result.Size and then Number (Data, Place + 1) < 128 then
               Result.Extension := Number (Data, Place + 1);
            end if;
         end if;
      end if;
      return Result;
   end Read_Header;

   function Mapped (W : in out Walker; Owner : Positive; Raw : TS.Timestamp) return TS.Timestamp is
     (if Raw.Known then TS.At_Tick (Time_Of (W, Owner, Raw.Value)) else TS.Unknown);

   --  Bytes of a Blu-ray PCM packet before the samples.
   Blu_Ray_Header : constant := 4;

   --  Channels by channel_assignment.
   Blu_Ray_Channels : constant array (Natural range 0 .. 15) of Natural range 0 .. 8 :=
     [0, 1, 0, 2, 3, 3, 4, 4, 5, 6, 7, 8, others => 0];

   --  A PES packet begins: its times and format. Data is its payload so far.
   procedure Begin_Packet
     (W      : in out Walker;
      Env    : in out Environment;
      Stream : Positive;
      Header : PES_Header;
      Offset : Byte_Count;
      Data   : Byte_Array;
      Ahead  : Natural := 0)
   is
      S        : Stream_State renames W.States (Stream).all;
      Info     : Stream_Info renames W.Table.Streams (Stream);
      PTS, DTS : TS.Timestamp;
   begin
      if not Info.Form_Known then
         Settle_Form (Info, Data);
         if not Info.Form_Known then
            S.Skipped := True;
            return;
         end if;
      end if;
      if Info.Form in MPEG_Units.ADTS_Sound | MPEG_Units.LATM_Sound and then not S.Started and then Data'Length >= 2
      then
         --  Stream types for AAC are mixed up in practice.
         if Number (Data, 0) = 16#56# and then Number (Data, 1) / 32 = 7 then
            Info.Form := MPEG_Units.LATM_Sound;
         elsif Number (Data, 0) = 16#FF# and then Number (Data, 1) / 16 = 15 then
            Info.Form := MPEG_Units.ADTS_Sound;
         end if;
      end if;
      if Info.Form = MPEG_Units.MPEG_Sound and then not S.Started
        and then MPEG_Audio_Frames.Read_Frame (MPEG_Audio_Frames.ADTS, Data).Valid
      then
         --  A program stream without a map: stream_id says MPEG audio, the header AAC.
         Info.Codec := AAC;
         Info.Form := MPEG_Units.ADTS_Sound;
      end if;
      if Info.Kind = Videolib.Tracks.Other_Track and then not S.Started and then Data'Length >= 4 then
         --  Private streams that nothing describes: DTS, AC-3 and TrueHD show by their sync words.
         if (Number (Data, 0) = 16#7F# and then Number (Data, 1) = 16#FE# and then Number (Data, 2) = 16#80#
             and then Number (Data, 3) = 1)
           or else (Number (Data, 0) = 16#64# and then Number (Data, 1) = 16#58# and then Number (Data, 2) = 16#20#
                    and then Number (Data, 3) = 16#25#)
         then
            Info.Kind := Videolib.Tracks.Audio_Track;
            Info.Codec := Videolib.DTS;
            Info.Form := MPEG_Units.DTS_Sound;
         elsif Number (Data, 0) = 16#0B# and then Number (Data, 1) = 16#77# then
            Info.Kind := Videolib.Tracks.Audio_Track;
            Info.Codec := AC3;
            Info.Form := MPEG_Units.AC3_Sound;
         elsif MPEG_Audio_Frames.Read_Frame (MPEG_Audio_Frames.MLP_Units, Data).Valid then
            Info.Kind := Videolib.Tracks.Audio_Track;
            Info.Codec := TrueHD;
            Info.Form := MPEG_Units.MLP_Sound;
         end if;
      end if;
      Prepare (W, Env, Stream);
      DTS := Mapped (W, Info.Owner, Header.DTS);
      PTS := Mapped (W, Info.Owner, Header.PTS);
      if PTS.Known and then (not S.Latest.Known or else PTS.Value > S.Latest.Value) then
         S.Latest := PTS;
      end if;
      if Info.Form = MPEG_Units.Blu_Ray_PCM and then Data'Length >= Blu_Ray_Header then
         MPEG_Units.Set_PCM
           (S.Cut,
            (Bits     => (case Number (Data, 3) / 64 is when 2 => 20, when 3 => 24, when others => 16),
             Rate     => (case Number (Data, 2) mod 16 is
                             when 1 => 48_000, when 4 => 96_000, when 5 => 192_000, when others => 0),
             Channels => Blu_Ray_Channels (Number (Data, 2) / 16),
             Layout   => Number (Data, 2) / 16));
      end if;
      MPEG_Units.Mark (S.Cut, PTS, DTS, Offset, Ahead);
   end Begin_Packet;

   ---------------------------------------------------------------------------------------------------------------
   --  Program tables of transport streams.

   --  The check sum over a whole section, which is 0 when it is intact (Annex A).
   function Check_Sum (Data : Byte_Array) return Interfaces.Unsigned_32 is
      use Interfaces;
      Sum : Unsigned_32 := 16#FFFF_FFFF#;
   begin
      for B of Data loop
         Sum := Sum xor Shift_Left (Unsigned_32 (B), 24);
         for Bit in 1 .. 8 loop
            Sum := (if Sum >= 16#8000_0000# then Shift_Left (Sum, 1) xor 16#04C1_1DB7# else Shift_Left (Sum, 1));
         end loop;
      end loop;
      return Sum;
   end Check_Sum;

   --  Settle what a stream is from its type and descriptors.
   procedure Classify (Info : in out Stream_Info; Descriptors : Byte_Array; Is_Disc : Boolean) is
      use MPEG_Units;

      procedure Set (Kind : Videolib.Tracks.Track_Kind; Codec : Codec_Id; Form : Stream_Form) is
      begin
         Info.Kind := Kind;
         Info.Codec := Codec;
         Info.Form := Form;
      end Set;

      Place  : Natural := 0;
      Tag    : Natural;
      Length : Natural;

      function Text (From, Count : Natural) return String is
        ([for I in 1 .. Count => Character'Val (Number (Descriptors, From + I - 1))]);

      use Videolib.Tracks;
   begin
      case Info.Stream_Type is
         when 1 | 2              => Set (Video_Track, MPEG2_Video, MPEG_Video);
         when 3 | 4              => Set (Audio_Track, MP2, MPEG_Sound);
         when 16#0F#             => Set (Audio_Track, AAC, ADTS_Sound);
         when 16#10#             => Set (Video_Track, MPEG4_Part2, MPEG4_Video);
         when 16#11#             => Set (Audio_Track, AAC, LATM_Sound);
         when 16#1B#             => Set (Video_Track, AVC, AVC_Video);
         when 16#1F# | 16#20#    =>
            --  Layers of scalable video or other views (Rec. ITU-T H.222.0 table 2-34), which go with the pictures of
            --  the stream they extend.
            Set (Other_Track, AVC, AVC_Views);
            Info.Joins := True;
         when 16#24# | 16#25#    => Set (Video_Track, HEVC, Whole_Packets);
         when 16#33# | 16#42#    => Set (Video_Track, Other_Video, Whole_Packets);
         when 16#EA#             => Set (Video_Track, VC1, VC1_Video);
         when 16#80#             =>
            if Is_Disc then
               Set (Audio_Track, PCM_Audio, Blu_Ray_PCM);
            else
               --  Cable systems.
               Set (Video_Track, MPEG2_Video, MPEG_Video);
            end if;
         when 16#81#             => Set (Audio_Track, AC3, AC3_Sound);
         when 16#83#             =>
            --  Dolby TrueHD, with an AC-3 stream for other decoders between its packets.
            Info.Left_Out := 16#76#;
            if Is_Disc then
               Set (Audio_Track, TrueHD, MLP_Sound);
            end if;
         when 16#84# | 16#87#    => Set (Audio_Track, EAC3, AC3_Sound);
         when 16#A1#             => Set (Audio_Track, EAC3, AC3_Sound);
         when 16#82# | 16#85# | 16#86# | 16#8A# | 16#A2# =>
            --  The core, DTS-HD High Resolution, Master Audio, and DTS Express as a second sound.
            if Is_Disc or else Info.Stream_Type = 16#8A# then
               Set (Audio_Track, DTS, DTS_Sound);
            end if;
         when 16#90#             =>
            if Is_Disc then
               Set (Subtitle_Track, PGS_Subtitle, Whole_Packets);
            end if;
         when others             => null;
      end case;
      while Place + 2 <= Descriptors'Length loop
         Tag := Number (Descriptors, Place);
         Length := Number (Descriptors, Place + 1);
         Place := Place + 2;
         exit when Place + Length > Descriptors'Length;
         case Tag is
            when 16#05# =>
               if Length >= 4 and then Info.Stream_Type in 6 | 16#80# .. 16#FF# then
                  declare
                     Format : constant String := Text (Place, 4);
                  begin
                     if Format = "AC-3" then
                        Set (Audio_Track, AC3, AC3_Sound);
                     elsif Format = "EAC3" then
                        Set (Audio_Track, EAC3, AC3_Sound);
                     elsif Format in "DTS1" | "DTS2" | "DTS3" then
                        Set (Audio_Track, DTS, DTS_Sound);
                     elsif Format = "HEVC" then
                        Set (Video_Track, HEVC, Whole_Packets);
                     elsif Format = "AV01" then
                        Set (Video_Track, AV1, Whole_Packets);
                     elsif Format = "VC-1" then
                        Set (Video_Track, VC1, VC1_Video);
                     elsif Format = "Opus" then
                        Set (Audio_Track, Other_Audio, Whole_Packets);
                     end if;
                  end;
               end if;
            when 16#0A# =>
               if Length >= 3 then
                  Info.Language := Text (Place, 3);
                  if (for some C of Info.Language => C not in 'a' .. 'z' | 'A' .. 'Z') then
                     Info.Language := "   ";
                  end if;
               end if;
            --  Descriptors of ETSI EN 300 468.
            when 16#56# | 16#59# =>
               if Info.Stream_Type = 6 then
                  Set (Subtitle_Track, (if Tag = 16#59# then DVB_Subtitle else Other_Subtitle), Whole_Packets);
                  if Length >= 3 then
                     Info.Language := Text (Place, 3);
                  end if;
                  if Tag = 16#59# then
                     --  Each service: the language and its type, then the two pages, which are kept as Matroska
                     --  keeps them, with the type behind them.
                     Info.Setup.Clear;
                     for Service in 0 .. Length / 8 - 1 loop
                        for K in 4 .. 7 loop
                           Info.Setup.Append (Byte (Number (Descriptors, Place + 8 * Service + K)));
                        end loop;
                        Info.Setup.Append (Byte (Number (Descriptors, Place + 8 * Service + 3)));
                     end loop;
                  end if;
               end if;
            when 16#6A# =>
               if Info.Stream_Type = 6 then
                  Set (Audio_Track, AC3, AC3_Sound);
               end if;
            when 16#7A# =>
               if Info.Stream_Type = 6 then
                  Set (Audio_Track, EAC3, AC3_Sound);
               end if;
            when 16#7B# =>
               if Info.Stream_Type = 6 then
                  Set (Audio_Track, DTS, DTS_Sound);
               end if;
            when others => null;
         end case;
         Place := Place + Length;
      end loop;
   end Classify;

   --  A program map (table 2-33): Data is the whole section.
   procedure Read_Map
     (W : in out Walker; Env : in out Environment; Owner : Positive; Data : Byte_Array; Status : out Status_Code)
   is
      P     : Program renames W.Table.Programs (Owner);
      First : constant Boolean := not P.Mapped;
      Check : constant Interfaces.Unsigned_32 :=
        Interfaces.Unsigned_32 (Number (Data, Data'Length - 4) * 256 + Number (Data, Data'Length - 3)) * 65_536
        + Interfaces.Unsigned_32 (Number (Data, Data'Length - 2) * 256 + Number (Data, Data'Length - 1));
      Stop  : constant Natural := Data'Length - 4;
      Place : Natural;
      Listed : array (1 .. Natural (W.Table.Streams.Length)) of Boolean := [others => False];

      --  Whether the program lost the stream.
      function Is_Free (I : Positive) return Boolean is
        (I in Listed'Range and then not Listed (I) and then W.Table.Streams (I).Owner = Owner);

      procedure Take_Entry (Id : Natural; Info : Stream_Info) is
         Match : Natural := 0;
         Index : Natural;
      begin
         if W.Map (Id) > 0 and then W.Table.Streams (W.Map (Id)).Owner = Owner then
            return;
         elsif W.Map (Id) /= 0 or else Id = No_PID then
            --  The PID of a table, or a stream that several programs share: it belongs to the first.
            return;
         end if;
         for Same_Language in reverse Boolean loop
            for I in Listed'Range loop
               if Is_Free (I) and then W.Table.Streams (I).Kind = Info.Kind
                 and then W.Table.Streams (I).Form = Info.Form and then W.Table.Streams (I).Codec = Info.Codec
                 and then (not Same_Language or else W.Table.Streams (I).Language = Info.Language)
               then
                  Match := I;
                  exit;
               end if;
            end loop;
            exit when Match > 0;
         end loop;
         if Match > 0 and then not First then
            --  It takes the place of one that is gone.
            Drain (W, Env, Match, True, Status);
            Interrupt (W, Match);
            W.Map (W.Table.Streams (Match).Id) := 0;
            W.Table.Streams (Match).Id := Id;
            W.States (Match).Counter := -1;
            W.Map (Id) := Match;
            Listed (Match) := True;
         elsif W.Discover then
            Add_Stream (W, Env, Info, Index, Status);
            if Index > 0 then
               W.Map (Id) := Index;
               W.Missed := W.Missed or else W.Strange (Id);
            end if;
         end if;
      end Take_Entry;
   begin
      Status := Ok;
      if Stop < 12 or else Number (Data, 3) * 256 + Number (Data, 4) /= P.Number or else Number (Data, 5) mod 2 = 0
        or else (P.Mapped and then P.Check = Check)
      then
         return;
      end if;
      P.Clock_PID := Number (Data, 8) mod 32 * 256 + Number (Data, 9);
      Place := 12;
      declare
         Length : constant Natural := Number (Data, 10) mod 16 * 256 + Number (Data, 11);
         Tag    : Natural;
      begin
         if Place + Length > Stop then
            Add (Env.Diagnostics, Mpeg_Bad_Table, Warning, "program map cut short",
                 Offset => Long_Long_Integer (W.Position));
            return;
         end if;
         Tag := Place;
         while Tag + 2 <= Place + Length loop
            exit when Tag + 2 + Number (Data, Tag + 1) > Place + Length;
            if Number (Data, Tag) = 5 and then Number (Data, Tag + 1) >= 4
              and then [for I in 1 .. 4 => Character'Val (Number (Data, Tag + 1 + I))] = String'("HDMV")
            then
               P.Is_Disc := True;
            end if;
            Tag := Tag + 2 + Number (Data, Tag + 1);
         end loop;
         Place := Place + Length;
      end;
      --  Which streams stay.
      for Pass in 1 .. 2 loop
         declare
            Next : Natural := Place;
            Id   : Natural;
            Size : Natural;
            Info : Stream_Info;
         begin
            while Next + 5 <= Stop and then Status = Ok loop
               Id := Number (Data, Next + 1) mod 32 * 256 + Number (Data, Next + 2);
               Size := Number (Data, Next + 3) mod 16 * 256 + Number (Data, Next + 4);
               exit when Next + 5 + Size > Stop;
               if Pass = 1 then
                  if W.Map (Id) in Listed'Range then
                     Listed (W.Map (Id)) := True;
                  end if;
               else
                  Info := (Owner => Owner, Id => Id, Stream_Type => Number (Data, Next), others => <>);
                  Classify
                    (Info, Data (Data'First + Byte_Offset (Next + 5) .. Data'First + Byte_Offset (Next + 4 + Size)),
                     P.Is_Disc);
                  Take_Entry (Id, Info);
               end if;
               Next := Next + 5 + Size;
            end loop;
         end;
      end loop;
      if not First and then P.Check /= 0 and then not W.Quiet
        and then not Contains (Env.Diagnostics, Mpeg_Streams_Changed)
      then
         Add (Env.Diagnostics, Mpeg_Streams_Changed, Information, "a program has another map",
              Offset => Long_Long_Integer (W.Position));
      end if;
      P.Mapped := True;
      P.Check := Check;
   end Read_Map;

   --  The program association table (table 2-30).
   procedure Read_Programs (W : in out Walker; Env : in out Environment; Data : Byte_Array; Status : out Status_Code)
   is
      Stop : constant Natural := Data'Length - 4;

      --  Whether the table names a program.
      function Is_Named (Wanted : Natural) return Boolean is
        (for some I in 0 .. (Stop - 8) / 4 - 1 =>
           Number (Data, 8 + 4 * I) * 256 + Number (Data, 9 + 4 * I) = Wanted);

      procedure Move (Index : Positive; PID : Natural) is
         P : Program renames W.Table.Programs (Index);
      begin
         if P.Table_PID /= PID then
            if W.Map (P.Table_PID) = -(Index + 1) then
               W.Map (P.Table_PID) := 0;
            end if;
            P.Table_PID := PID;
         end if;
         if W.Map (PID) = 0 then
            W.Map (PID) := -(Index + 1);
         end if;
      end Move;

      Wanted, PID : Natural;
      Index       : Natural;
   begin
      Status := Ok;
      if Stop < 12 or else Number (Data, 5) mod 2 = 0 then
         return;
      end if;
      for I in 0 .. (Stop - 8) / 4 - 1 loop
         Wanted := Number (Data, 8 + 4 * I) * 256 + Number (Data, 9 + 4 * I);
         PID := Number (Data, 10 + 4 * I) mod 32 * 256 + Number (Data, 11 + 4 * I);
         if Wanted /= 0 and then PID not in 0 | No_PID then
            Index := 0;
            for J in 1 .. Natural (W.Table.Programs.Length) loop
               if W.Table.Programs (J).Number = Wanted then
                  Index := J;
               end if;
            end loop;
            if Index = 0 then
               --  A new one takes the place of one that is gone.
               for J in 1 .. Natural (W.Table.Programs.Length) loop
                  if not Is_Named (W.Table.Programs (J).Number) then
                     Index := J;
                     exit;
                  end if;
               end loop;
               if Index > 0 then
                  W.Table.Programs (Index).Number := Wanted;
               elsif W.Discover and then Natural (W.Table.Programs.Length) < Env.Bounds.Max_Tracks then
                  Add_Section (W, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  W.Table.Programs.Append (Program'(Number => Wanted, Table_PID => PID, others => <>));
                  W.Clocks.Append (Clock_State'(Follows => True, others => <>));
                  Index := Natural (W.Table.Programs.Length);
               end if;
            end if;
            if Index > 0 then
               Move (Index, PID);
            end if;
         end if;
      end loop;
   end Read_Programs;

   --  The payload of a packet that carries sections (2.4.4).
   procedure Read_Sections
     (W : in out Walker; Env : in out Environment; Index : Positive; Data : Byte_Array; Starts : Boolean;
      Status : out Status_Code)
   is
      --  Tables may add sections: hold the state, not its place.
      S     : constant Section_Access := W.Sections (Index);
      Place : Byte_Offset := Data'First;

      --  Take bytes up to Last into the section; true when it is complete.
      procedure Collect (Last : Byte_Offset) is
         Need : Natural;
         Part : Natural;
      begin
         while S.Active and then Place <= Last loop
            Need := (if S.Fill < 3 then 3 else 3 + Number (S.Data, 1) mod 16 * 256 + Number (S.Data, 2));
            if Need > S.Data'Length or else (S.Fill >= 1 and then S.Data (0) = 16#FF#) then
               S.Active := False;
               return;
            end if;
            Part := Natural'Min (Need - S.Fill, Natural (Last - Place + 1));
            S.Data (Byte_Offset (S.Fill) .. Byte_Offset (S.Fill + Part) - 1) :=
              Data (Place .. Place + Byte_Offset (Part) - 1);
            S.Fill := S.Fill + Part;
            Place := Place + Byte_Offset (Part);
            if S.Fill >= 3 and then S.Fill = 3 + Number (S.Data, 1) mod 16 * 256 + Number (S.Data, 2) then
               --  Another section may follow at once.
               declare
                  Whole : constant Byte_Array := S.Data (0 .. Byte_Offset (S.Fill) - 1);
               begin
                  S.Fill := 0;
                  if Whole (0) = (if Index = 1 then 0 else 2) and then Whole'Length >= 12 then
                     if Check_Sum (Whole) /= 0 then
                        if not Contains (Env.Diagnostics, Mpeg_Bad_Table) then
                           Add (Env.Diagnostics, Mpeg_Bad_Table, Warning, "check sum of a program table is wrong",
                                Offset => Long_Long_Integer (W.Position));
                        end if;
                     elsif Index = 1 then
                        Read_Programs (W, Env, Whole, Status);
                     else
                        Read_Map (W, Env, Index - 1, Whole, Status);
                     end if;
                     if Status /= Ok then
                        return;
                     end if;
                  end if;
               end;
            end if;
         end loop;
      end Collect;
   begin
      Status := Ok;
      if Data'Length = 0 then
         return;
      end if;
      if Starts then
         declare
            Pointer : constant Byte_Offset := Byte_Offset (Data (Place));
         begin
            Place := Place + 1;
            if Pointer > Data'Last - Place + 1 then
               S.Active := False;
               return;
            end if;
            Collect (Place + Pointer - 1);
            if Status /= Ok then
               return;
            end if;
            Place := Data'First + 1 + Pointer;
            S.Active := True;
            S.Fill := 0;
         end;
      end if;
      Collect (Data'Last);
   end Read_Sections;

   ---------------------------------------------------------------------------------------------------------------
   --  Transport packets (table 2-2).

   procedure Read_Stream_Data
     (W : in out Walker; Env : in out Environment; Stream : Positive; Data : Byte_Array; Starts : Boolean;
      Offset : Byte_Count; Status : out Status_Code)
   is
      S     : Stream_State renames W.States (Stream).all;
      Info  : Stream_Info renames W.Table.Streams (Stream);
      Place : Byte_Offset := Data'First;

      procedure Give_Rest is
         Last : Byte_Offset := Data'Last;
      begin
         if S.Left >= 0 and then Long_Long_Integer (Data'Last - Place + 1) > S.Left then
            Last := Place + Byte_Offset (S.Left) - 1;
         end if;
         if S.Left >= 0 then
            S.Left := S.Left - Long_Long_Integer (Last - Place + 1);
         end if;
         if S.Skipped then
            return;
         end if;
         MPEG_Units.Feed (S.Cut, Data (Place .. Last), Status);
         if S.Left = 0 then
            MPEG_Units.End_Packet (S.Cut);
            S.In_Packet := False;
         end if;
         if Status = Over_Limit and then not Contains (Env.Diagnostics, Packet_Limit) then
            Add (Env.Diagnostics, Packet_Limit, Detail => "picture or sound frame beyond Max_Packet_Bytes",
                 Offset => Long_Long_Integer (W.Position));
         end if;
         if Status = Ok then
            Drain (W, Env, Stream, False, Status);
         end if;
      end Give_Rest;

      Extra : constant Natural := (if Info.Form = MPEG_Units.Blu_Ray_PCM then Blu_Ray_Header else 0);
      Need  : Natural;
      Part  : Natural;
   begin
      Status := Ok;
      if Starts then
         if S.Started and then S.In_Packet then
            MPEG_Units.End_Packet (S.Cut);
            Drain (W, Env, Stream, False, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
         S.In_Packet := True;
         S.In_Head := True;
         S.Head_Fill := 0;
         S.Offset := Offset;
      elsif not S.In_Packet then
         return;
      end if;
      while S.In_Head and then Place <= Data'Last loop
         Need := Header_Need (S.Head (0 .. Byte_Offset (S.Head_Fill) - 1));
         if S.Head_Fill >= 9 and then Need > 6 then
            Need := Need + Extra;
         end if;
         if S.Head_Fill < Need then
            Part := Natural'Min (Need - S.Head_Fill, Natural (Data'Last - Place + 1));
            S.Head (Byte_Offset (S.Head_Fill) .. Byte_Offset (S.Head_Fill + Part) - 1) :=
              Data (Place .. Place + Byte_Offset (Part) - 1);
            S.Head_Fill := S.Head_Fill + Part;
            Place := Place + Byte_Offset (Part);
         end if;
         Need := Header_Need (S.Head (0 .. Byte_Offset (S.Head_Fill) - 1));
         if S.Head_Fill = 6 and then Need = 9
           and then (S.Head (0) /= 0 or else S.Head (1) /= 0 or else S.Head (2) /= 1)
         then
            S.In_Packet := False;
            S.In_Head := False;
            if not Contains (Env.Diagnostics, Mpeg_Bad_Packet) then
               Add (Env.Diagnostics, Mpeg_Bad_Packet, Warning, "PES packet without its start code",
                    Offset => Long_Long_Integer (Offset));
            end if;
            return;
         end if;
         if (S.Head_Fill >= 9 and then S.Head_Fill = Need + Extra) or else (Need = 6 and then S.Head_Fill = 6) then
            declare
               Head   : constant Byte_Array := S.Head (0 .. Byte_Offset (S.Head_Fill) - 1);
               Header : constant PES_Header := Read_Header (Head);
               Length : constant Natural := Number (Head, 4) * 256 + Number (Head, 5);
            begin
               S.In_Head := False;
               if not Header.Good then
                  S.In_Packet := False;
                  return;
               end if;
               S.Left := (if Length = 0 then -1
                          else Long_Long_Integer'Max (0, Long_Long_Integer (Length + 6 - S.Head_Fill)));
               S.Skipped := Header.Scrambled or else Is_Plain (Number (Head, 3))
                 or else (Info.Extension /= 0 and then Header.Extension /= Info.Extension)
                 or else (Info.Left_Out /= 0 and then Header.Extension = Info.Left_Out);
               if Header.Scrambled then
                  Info.Scrambled := True;
                  Interrupt (W, Stream);
                  S.In_Packet := True;
                  if not Contains (Env.Diagnostics, Mpeg_Scrambled) then
                     Add (Env.Diagnostics, Mpeg_Scrambled, Warning, "scrambled PES packets were dropped",
                          Offset => Long_Long_Integer (Offset));
                  end if;
               end if;
               if not S.Skipped then
                  Begin_Packet
                    (W, Env, Stream, Header, S.Offset,
                     (if Extra > 0 then Head (Byte_Offset (Header.Size) .. Head'Last) else Data (Place .. Data'Last)));
               end if;
            end;
         end if;
      end loop;
      if not S.In_Head and then S.In_Packet and then Place <= Data'Last then
         Give_Rest;
      end if;
   end Read_Stream_Data;

   --  One packet of 188 bytes.
   procedure Read_Transport
     (W : in out Walker; Env : in out Environment; Data : Byte_Array; Offset : Byte_Count; Status : out Status_Code)
   is
      PID       : constant Natural := Number (Data, 1) mod 32 * 256 + Number (Data, 2);
      Faulty    : constant Boolean := Number (Data, 1) >= 128;
      Starts    : constant Boolean := Number (Data, 1) / 64 mod 2 = 1;
      Scrambled : constant Boolean := Number (Data, 3) / 64 /= 0;
      Control   : constant Natural := Number (Data, 3) / 16 mod 4;
      Counter   : constant Natural := Number (Data, 3) mod 16;
      Place     : Natural := 4;
      Sudden    : Boolean := False;
      Target    : constant Integer := W.Map (PID);
   begin
      Status := Ok;
      if Faulty or else PID = No_PID then
         --  A faulty packet shows as a missing one.
         return;
      end if;
      if Control >= 2 then
         declare
            Length : constant Natural := Number (Data, 4);
            Flags  : constant Natural := (if Length > 0 then Number (Data, 5) else 0);
         begin
            Place := 5 + Length;
            if Place > Packet_Bytes then
               return;
            end if;
            Sudden := Flags >= 128;
            if Flags / 16 mod 2 = 1 and then Length >= 7 then
               declare
                  Clock : constant Tick :=
                    Tick (Number (Data, 6)) * 2 ** 25 + Tick (Number (Data, 7)) * 2 ** 17
                    + Tick (Number (Data, 8)) * 2 ** 9 + Tick (Number (Data, 9)) * 2
                    + Tick (Number (Data, 10) / 128);
               begin
                  for I in 1 .. Natural (W.Table.Programs.Length) loop
                     if W.Table.Programs (I).Clock_PID = PID then
                        Note_Clock (W, Env, I, Clock, Offset, Sudden);
                     end if;
                  end loop;
               end;
            end if;
         end;
      end if;
      if Target = 0 or else Control mod 2 = 0 then
         W.Strange (PID) := W.Strange (PID) or else Target = 0;
         return;
      elsif Target < 0 then
         if not Scrambled then
            Read_Sections (W, Env, -Target, Data (Data'First + Byte_Offset (Place) .. Data'Last), Starts, Status);
         end if;
         return;
      elsif not Is_Wanted (W, Target) then
         return;
      end if;
      declare
         S : Stream_State renames W.States (Target).all;
      begin
         if S.Counter = Counter and then not Sudden then
            --  Sent twice.
            return;
         elsif S.Counter >= 0 and then not Sudden and then Counter /= (S.Counter + 1) mod 16 then
            Interrupt (W, Target);
            if not W.Quiet and then not Contains (Env.Diagnostics, Mpeg_Packets_Lost) then
               Add (Env.Diagnostics, Mpeg_Packets_Lost, Warning, "transport packets are missing",
                    Offset => Long_Long_Integer (Offset));
            end if;
         end if;
         S.Counter := Counter;
         if Scrambled then
            W.Table.Streams (Target).Scrambled := True;
            Interrupt (W, Target);
            if not W.Quiet and then not Contains (Env.Diagnostics, Mpeg_Scrambled) then
               Add (Env.Diagnostics, Mpeg_Scrambled, Warning, "scrambled packets were dropped",
                    Offset => Long_Long_Integer (Offset));
            end if;
            return;
         end if;
      end;
      Read_Stream_Data (W, Env, Target, Data (Data'First + Byte_Offset (Place) .. Data'Last), Starts, Offset, Status);
   end Read_Transport;

   ---------------------------------------------------------------------------------------------------------------
   --  Program streams (2.5).

   --  The stream with an identifier; 0 when it is unknown and not to be added.
   procedure Find_Stream
     (W : in out Walker; Env : in out Environment; Id : Natural; Index : out Natural; Status : out Status_Code)
   is
      use MPEG_Units;
      use Videolib.Tracks;
      Info : Stream_Info := (Id => Id, others => <>);
      Sub  : constant Natural := Id mod 256;
   begin
      Status := Ok;
      Index := 0;
      for I in 1 .. Natural (W.Table.Streams.Length) loop
         if W.Table.Streams (I).Id = Id then
            Index := I;
            return;
         end if;
      end loop;
      if not W.Discover then
         return;
      end if;
      if Id = Plain_AC3 then
         Info.Kind := Audio_Track;
         Info.Codec := AC3;
         Info.Form := AC3_Sound;
      elsif Id in Extended * 256 .. Extended * 256 + 127 then
         Info.Kind := Video_Track;
         Info.Codec := VC1;
         Info.Form := VC1_Video;
      elsif Id >= Private_1 * 256 then
         case Sub is
            when 16#20# .. 16#3F# =>
               Info.Kind := Subtitle_Track;
               Info.Codec := DVD_Subtitle;
            when 16#80# .. 16#87# | 16#C0# .. 16#CF# =>
               Info.Kind := Audio_Track;
               Info.Codec := AC3;
               Info.Form := AC3_Sound;
            when 16#88# .. 16#8F# | 16#98# .. 16#9F# =>
               Info.Kind := Audio_Track;
               Info.Codec := DTS;
               Info.Form := DTS_Sound;
            when 16#A0# .. 16#AF# =>
               Info.Kind := Audio_Track;
               Info.Codec := PCM_Audio;
               Info.Form := Disc_PCM;
            when 16#B0# .. 16#BF# =>
               --  HD DVD.
               Info.Kind := Audio_Track;
               Info.Codec := TrueHD;
               Info.Form := MLP_Sound;
            when others =>
               return;
         end case;
      else
         Info.Stream_Type := W.Types (Id);
         Classify (Info, [1 .. 0 => 0], False);
         if Info.Kind = Other_Track then
            if Id in 16#C0# .. 16#DF# then
               Info.Kind := Audio_Track;
               Info.Codec := MP2;
               Info.Form := MPEG_Sound;
            elsif Id in 16#E0# .. 16#EF# then
               Info.Kind := Video_Track;
               Info.Form_Known := False;
            end if;
         elsif Info.Form = MPEG_Video then
            --  The map of a program stream is not always right about it.
            Info.Form_Known := False;
         end if;
      end if;
      Add_Stream (W, Env, Info, Index, Status);
   end Find_Stream;

   --  A program stream map (table 2-41): Data starts after its length.
   procedure Read_Stream_Map (W : in out Walker; Data : Byte_Array) is
      Place, Stop : Natural;
   begin
      if Data'Length < 10 then
         return;
      end if;
      Place := 4 + Number (Data, 2) * 256 + Number (Data, 3);
      if Place + 2 > Data'Length then
         return;
      end if;
      Stop := Natural'Min (Data'Length, Place + 2 + Number (Data, Place) * 256 + Number (Data, Place + 1));
      Place := Place + 2;
      while Place + 4 <= Stop loop
         if Number (Data, Place + 1) in W.Types'Range then
            W.Types (Number (Data, Place + 1)) := Number (Data, Place);
         end if;
         Place := Place + 4 + Number (Data, Place + 2) * 256 + Number (Data, Place + 3);
      end loop;
   end Read_Stream_Map;

   --  A PES packet of a program stream, complete but for a cut end of the file.
   procedure Read_Pack_Data
     (W : in out Walker; Env : in out Environment; Data : Byte_Array; Offset : Byte_Count; Status : out Status_Code)
   is
      Id     : constant Natural := Number (Data, 3);
      Full   : Natural := Id;
      Header : PES_Header;
      Place  : Natural := 6;
      Skip   : Natural := 0;
      Before : Natural := 0;
      Stream : Natural;
      Layout : MPEG_Units.PCM_Shape;
      Has_Layout : Boolean := False;
   begin
      Status := Ok;
      if Id = 16#BC# then
         Read_Stream_Map (W, Data (Data'First + 6 .. Data'Last));
         return;
      elsif Id not in Private_1 | Extended | 16#C0# .. 16#EF# then
         return;
      end if;
      if Data'Length >= 9 and then Number (Data, 6) / 64 = 2 then
         Header := Read_Header (Data);
      else
         --  A packet of MPEG-1 (ISO/IEC 11172-1 section 2.4.3.3): stuffing, buffer size and times.
         while Place < Data'Length and then Place < 22 and then Number (Data, Place) = 16#FF# loop
            Place := Place + 1;
         end loop;
         if Place + 1 < Data'Length and then Number (Data, Place) / 64 = 1 then
            Place := Place + 2;
         end if;
         if Place < Data'Length then
            case Number (Data, Place) / 16 is
               when 2 =>
                  if Place + 5 <= Data'Length then
                     Header := (Good => True, Size => Place + 5, PTS => Read_Time (Data, Place), others => <>);
                  end if;
               when 3 =>
                  if Place + 10 <= Data'Length then
                     Header := (Good => True, Size => Place + 10, PTS => Read_Time (Data, Place),
                                DTS => Read_Time (Data, Place + 5), others => <>);
                  end if;
               when others =>
                  Header := (Good => Number (Data, Place) = 16#0F#, Size => Place + 1, others => <>);
            end case;
         end if;
      end if;
      if not Header.Good then
         if not Contains (Env.Diagnostics, Mpeg_Bad_Packet) then
            Add (Env.Diagnostics, Mpeg_Bad_Packet, Warning, "invalid packet header",
                 Offset => Long_Long_Integer (Offset));
         end if;
         return;
      end if;
      Place := Header.Size;
      if Place >= Data'Length then
         return;
      end if;
      if Id = Private_1 then
         if (for some S of W.Table.Streams => S.Id = Plain_AC3)
           or else (Place + 1 < Data'Length and then Number (Data, Place) = 16#0B#
                    and then Number (Data, Place + 1) = 16#77#)
         then
            Full := Plain_AC3;
         else
            Full := Private_1 * 256 + Number (Data, Place);
            case Number (Data, Place) is
               when 16#80# .. 16#9F# | 16#C0# .. 16#CF# =>
                  Skip := 4;
               when 16#B0# .. 16#BF# =>
                  Skip := 5;
               when 16#A0# .. 16#AF# =>
                  Skip := 7;
                  if Place + 7 <= Data'Length then
                     declare
                        --  Counted from its last byte; three bytes of format come between.
                        Pointer : constant Natural := Number (Data, Place + 2) * 256 + Number (Data, Place + 3);
                        Format  : constant Natural := Number (Data, Place + 5);
                     begin
                        Before := (if Pointer > 4 and then Pointer - 4 < Data'Length - Place - 7 then Pointer - 4
                                   else 0);
                        Has_Layout := True;
                        Layout :=
                          (Bits     => (case Format / 64 is when 1 => 20, when 2 => 24, when others => 16),
                           Rate     => (case Format / 16 mod 4 is
                                           when 0 => 48_000, when 1 => 96_000, when 2 => 44_100, when others => 32_000),
                           Channels => Format mod 8 + 1,
                           Layout   => 0);
                     end;
                  end if;
               when others =>
                  Skip := 1;
            end case;
         end if;
      end if;
      if Id = Extended then
         --  SMPTE RP 227 sections 5.2.6 and 6: only VC-1 is known here.
         if Header.Extension not in 16#55# .. 16#5F# then
            return;
         end if;
         Full := Extended * 256 + Header.Extension;
      end if;
      Find_Stream (W, Env, Full, Stream, Status);
      if Status /= Ok or else Stream = 0 or else not Is_Wanted (W, Stream) or else Place + Skip >= Data'Length then
         return;
      end if;
      declare
         S       : Stream_State renames W.States (Stream).all;
         Payload : Byte_Array renames Data (Data'First + Byte_Offset (Place + Skip) .. Data'Last);
      begin
         if Header.Scrambled then
            W.Table.Streams (Stream).Scrambled := True;
            Interrupt (W, Stream);
            if not W.Quiet and then not Contains (Env.Diagnostics, Mpeg_Scrambled) then
               Add (Env.Diagnostics, Mpeg_Scrambled, Warning, "scrambled packets were dropped",
                    Offset => Long_Long_Integer (Offset));
            end if;
            return;
         end if;
         S.Skipped := False;
         Begin_Packet (W, Env, Stream, Header, Offset, Payload, Before);
         if S.Skipped then
            return;
         end if;
         if Has_Layout then
            MPEG_Units.Set_PCM (S.Cut, Layout);
         end if;
         MPEG_Units.Feed (S.Cut, Payload, Status);
         MPEG_Units.End_Packet (S.Cut);
         if Status = Ok then
            Drain (W, Env, Stream, False, Status);
         elsif Status = Over_Limit then
            Add (Env.Diagnostics, Packet_Limit, Detail => "picture or sound frame beyond Max_Packet_Bytes",
                 Offset => Long_Long_Integer (Offset));
         end if;
      end;
   end Read_Pack_Data;

   ---------------------------------------------------------------------------------------------------------------

   --  Have at least Wanted bytes from Position on in the chunk, or all there are. Got tells how many.
   procedure Refill
     (W : in out Walker; Env : in out Environment; Wanted : Byte_Count; Got : out Byte_Count; Status : out Status_Code)
   is
      Last : Byte_Offset;
      Data : constant Buffers.Byte_Array_Access := W.Chunk.Data;
      Keep : Byte_Count;
   begin
      Status := Ok;
      if W.Position in W.Chunk_At .. W.Chunk_At + W.Chunk_Fill then
         Got := W.Chunk_At + W.Chunk_Fill - W.Position;
         if Got >= Wanted then
            return;
         end if;
         Keep := Got;
         Data (1 .. Byte_Offset (Keep)) :=
           Data (1 + Byte_Offset (W.Position - W.Chunk_At) .. Byte_Offset (W.Chunk_Fill));
      else
         Keep := 0;
      end if;
      W.Chunk_At := W.Position;
      W.Chunk_Fill := Keep;
      Got := Keep;
      Read_Available
        (Env, W.Chunk_At + Keep,
         Data (Byte_Offset (Keep) + 1 .. Byte_Offset (Byte_Count'Max (Wanted, Step_Bytes))), Last, Status);
      if Last > Byte_Offset (Keep) then
         W.Chunk_Fill := Byte_Count (Last);
         Got := W.Chunk_Fill;
      end if;
      if Status = End_Of_Stream or else (Status in Need_Input | Would_Block and then Got >= Wanted) then
         Status := Ok;
      end if;
   end Refill;

   --  Everything was read: hand over the last units.
   procedure Finish (W : in out Walker; Env : in out Environment; Status : out Status_Code) is
   begin
      Status := Ok;
      if not W.Ended then
         W.Ended := True;
         for I in 1 .. Natural (W.States.Length) loop
            Drain (W, Env, I, True, Status);
            exit when Status /= Ok;
         end loop;
         for I in 1 .. Natural (W.States.Length) loop
            exit when Status /= Ok;
            if W.Table.Streams (I).Joins and then Partner (W, I) > 0 then
               Join (W, Env, Partner (W, I), I, True, Status);
            end if;
         end loop;
      end if;
      if Status = Ok and then W.Waiting.Is_Empty then
         Status := End_Of_Stream;
      end if;
   end Finish;

   procedure Note_Lost_Sync (W : in out Walker; Env : in out Environment) is
   begin
      if not W.Lost then
         W.Lost := True;
         for I in 1 .. Natural (W.States.Length) loop
            Interrupt (W, I);
         end loop;
         if not W.Quiet and then not W.Fresh and then not Contains (Env.Diagnostics, Mpeg_Sync_Lost) then
            Add (Env.Diagnostics, Mpeg_Sync_Lost, Warning, "bytes between packets were skipped",
                 Offset => Long_Long_Integer (W.Position));
         end if;
      end if;
   end Note_Lost_Sync;

   procedure Step_Transport (W : in out Walker; Env : in out Environment; Status : out Status_Code) is
      Stride : constant Byte_Count := Byte_Count (W.Layout.Stride);
      Lead   : constant Byte_Count := Byte_Count (W.Layout.Lead);
      Got    : Byte_Count;
      Data   : constant Buffers.Byte_Array_Access := W.Chunk.Data;

      function Index (Offset : Byte_Count) return Byte_Offset is (1 + Byte_Offset (Offset - W.Chunk_At));

      Read_Status : Status_Code;
      Stop        : Byte_Count;
      Packet      : Byte_Array (0 .. Packet_Bytes - 1);
   begin
      Refill (W, Env, Lead + Packet_Bytes, Got, Read_Status);
      if Read_Status not in Ok | Need_Input | Would_Block then
         Status := Read_Status;
         return;
      elsif Got < Lead + Packet_Bytes then
         if Read_Status = Ok then
            Finish (W, Env, Status);
         else
            Status := Read_Status;
         end if;
         return;
      end if;
      Status := Ok;
      Stop := W.Chunk_At + W.Chunk_Fill;
      while Status = Ok and then W.Position + Lead + Packet_Bytes <= Stop loop
         if Data (Index (W.Position + Lead)) /= Sync_Byte then
            Note_Lost_Sync (W, Env);
         end if;
         if W.Lost then
            declare
               Matches : Boolean := True;
            begin
               for K in Byte_Count range 0 .. 2 loop
                  exit when W.Position + Lead + K * Stride >= Stop;
                  Matches := Matches and then Data (Index (W.Position + Lead + K * Stride)) = Sync_Byte;
               end loop;
               if Matches then
                  W.Lost := False;
               else
                  W.Position := W.Position + 1;
               end if;
            end;
         end if;
         if not W.Lost then
            Packet := Data (Index (W.Position + Lead) .. Index (W.Position + Lead) + Packet_Bytes - 1);
            W.Fresh := False;
            Read_Transport (W, Env, Packet, W.Position, Status);
            W.Position := W.Position + Stride;
         end if;
      end loop;
   end Step_Transport;

   procedure Step_Packs (W : in out Walker; Env : in out Environment; Status : out Status_Code) is
      Data : constant Buffers.Byte_Array_Access := W.Chunk.Data;
      Got  : Byte_Count;
      Read_Status : Status_Code;

      function B (Index : Natural) return Natural is
        (Natural (Data (1 + Byte_Offset (W.Position - W.Chunk_At) + Byte_Offset (Index))));

      --  Whether the bytes for a decision are missing: Status tells what to do.
      function Lacks (Count : Byte_Count) return Boolean is
      begin
         Refill (W, Env, Count, Got, Read_Status);
         if Got >= Count then
            return False;
         end if;
         if Read_Status /= Ok then
            Status := Read_Status;
         else
            Finish (W, Env, Status);
         end if;
         return True;
      end Lacks;

      Length : Natural;
   begin
      Status := Ok;
      if Lacks (4) then
         return;
      end if;
      if B (0) /= 0 or else B (1) /= 0 or else B (2) /= 1 or else B (3) < 16#B9# then
         Note_Lost_Sync (W, Env);
         --  To the next pack, or a packet of a stream.
         declare
            Moved : Byte_Count := 1;
            At_0  : constant Byte_Offset := 1 + Byte_Offset (W.Position - W.Chunk_At);
         begin
            while Moved + 4 <= Got loop
               declare
                  I : constant Byte_Offset := At_0 + Byte_Offset (Moved);
               begin
                  exit when Data (I) = 0 and then Data (I + 1) = 0 and then Data (I + 2) = 1
                    and then Data (I + 3) in 16#BA# | 16#BD# | 16#C0# .. 16#EF#;
               end;
               Moved := Moved + 1;
            end loop;
            W.Position := W.Position + Moved;
         end;
         return;
      end if;
      W.Lost := False;
      W.Fresh := False;
      case B (3) is
         when 16#B9# =>
            W.Position := W.Position + 4;
         when 16#BA# =>
            if Lacks (12) then
               return;
            end if;
            if B (4) / 64 = 1 then
               if Lacks (14) then
                  return;
               end if;
               Note_Clock
                 (W, Env, 1,
                  Tick (B (4) / 8 mod 8) * 2 ** 30
                  + Tick (B (4) mod 4) * 2 ** 28 + Tick (B (5)) * 2 ** 20 + Tick (B (6) / 8) * 2 ** 15
                  + Tick (B (6) mod 4) * 2 ** 13 + Tick (B (7)) * 2 ** 5 + Tick (B (8) / 8),
                  W.Position, False);
               W.Position := W.Position + 14 + Byte_Count (B (13) mod 8);
            elsif B (4) / 16 = 2 then
               declare
                  Clock : constant TS.Timestamp := Read_Time
                    (Data (1 + Byte_Offset (W.Position - W.Chunk_At) + 4
                           .. 1 + Byte_Offset (W.Position - W.Chunk_At) + 8), 0);
               begin
                  if Clock.Known then
                     Note_Clock (W, Env, 1, Clock.Value, W.Position, False);
                  end if;
               end;
               W.Position := W.Position + 12;
            else
               W.Position := W.Position + 4;
            end if;
         when others =>
            if Lacks (6) then
               return;
            end if;
            Length := 6 + B (4) * 256 + B (5);
            Refill (W, Env, Byte_Count (Length), Got, Read_Status);
            if Got < Byte_Count (Length) and then Read_Status /= Ok then
               Status := Read_Status;
               return;
            end if;
            Length := Natural (Byte_Count'Min (Got, Byte_Count (Length)));
            declare
               First : constant Byte_Offset := 1 + Byte_Offset (W.Position - W.Chunk_At);
            begin
               if B (3) /= 16#BB# then
                  Read_Pack_Data
                    (W, Env, Data (First .. First + Byte_Offset (Length) - 1), W.Position, Status);
               end if;
               W.Position := W.Position + Byte_Count (Length);
            end;
      end case;
   end Step_Packs;

   procedure Step_Pictures (W : in out Walker; Env : in out Environment; Status : out Status_Code) is
      Got   : Byte_Count;
      First : Byte_Offset;
      S     : Stream_State renames W.States (1).all;
   begin
      Refill (W, Env, 1, Got, Status);
      if Status /= Ok then
         return;
      elsif Got = 0 then
         Finish (W, Env, Status);
         return;
      end if;
      if W.Fresh then
         W.Fresh := False;
         Prepare (W, Env, 1);
         --  An H.264 stream counts decoding times, the others the times of showing; the first unit of a file
         --  has none.
         if W.Position > W.Layout.First then
            MPEG_Units.Mark
              (S.Cut,
               PTS    => (if W.Table.Streams (1).Form = MPEG_Units.AVC_Video then TS.Unknown else TS.At_Tick (W.Time)),
               DTS    => (if W.Table.Streams (1).Form = MPEG_Units.AVC_Video then TS.At_Tick (W.Time) else W.Leads),
               Offset => W.Position);
         else
            MPEG_Units.Mark (S.Cut, TS.Unknown, TS.Unknown, W.Position);
         end if;
      end if;
      First := 1 + Byte_Offset (W.Position - W.Chunk_At);
      W.Position := W.Position + Got;
      Give (W, Env, 1, W.Chunk.Data (First .. First + Byte_Offset (Got) - 1), Status);
   end Step_Pictures;

   procedure Step (W : in out Walker; Env : in out Environment; Status : out Status_Code) is
   begin
      if W.Chunk.Is_Null then
         Status := Out_Of_Memory;
         return;
      elsif W.Ended then
         Status := (if W.Waiting.Is_Empty then End_Of_Stream else Ok);
         return;
      end if;
      case W.Layout.Kind is
         when MPEG_Layouts.Transport => Step_Transport (W, Env, Status);
         when MPEG_Layouts.Packs => Step_Packs (W, Env, Status);
         when MPEG_Layouts.Picture_Layout => Step_Pictures (W, Env, Status);
      end case;
   end Step;

end Videolib.Internal.Containers.MPEG_Walkers;
