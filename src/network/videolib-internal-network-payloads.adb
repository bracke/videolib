with Ada.Streams;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Videolib.Timestamps;

package body Videolib.Internal.Network.Payloads is

   use Ada.Strings.Unbounded;
   use Videolib.Internal.Network.Descriptions;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;

   package Cutters renames Videolib.Elementary_Streams;
   package TS renames Videolib.Timestamps;

   Second : constant := 1_000_000_000;

   type Natural_List is array (Positive range <>) of Natural;

   subtype Cut_Form is Payload_Form
     with Static_Predicate => Cut_Form in AVC | MPEG_Video | MPEG4_Video | MPEG_Sound | AAC_LATM;

   Start_Code : constant Byte_Array := [0, 0, 0, 1];

   --  The longest AudioMuxElement that a LOAS header can tell.
   Longest_Element : constant := 8_191;

   function Number (Text : String; Otherwise : Natural) return Natural is
     (if Text'Length in 1 .. 9 and then (for all C of Text => C in '0' .. '9') then Natural'Value (Text)
      else Otherwise);

   procedure Append (Into : in out Videolib.Tracks.Byte_Vectors.Vector; Data : Byte_Array) is
   begin
      for B of Data loop
         Into.Append (B);
      end loop;
   end Append;

   function Bytes_Of (From : Videolib.Tracks.Byte_Vectors.Vector) return Byte_Array is
   begin
      return Result : Byte_Array (1 .. Byte_Offset (From.Length)) do
         for K in Result'Range loop
            Result (K) := From.Element (Natural (K) - 1);
         end loop;
      end return;
   end Bytes_Of;

   procedure Start
     (Item   : in out Unpacker;
      Medium : Videolib.Internal.Network.Descriptions.Medium;
      Track  : Track_Id;
      Bounds : Videolib.Limits.Limit_Set;
      Status : out Status_Code)
   is
      Parameters : constant String := To_String (Medium.Parameters);
      Config     : constant Byte_Array := From_Hexadecimal (Parameter (Parameters, "config"));

      procedure Start_Cutter (Form : Cutters.Stream_Form) is
      begin
         Cutters.Start (Item.Cutter, Form, Track, Bounds);
      end Start_Cutter;

      --  sprop-parameter-sets: units in base 64, separated by commas.
      procedure Read_Sets (Text : String) is
         First : Positive := Text'First;
         Stop  : Natural;
      begin
         while First <= Text'Last loop
            Stop := Ada.Strings.Fixed.Index (Text (First .. Text'Last), ",");
            Stop := (if Stop = 0 then Text'Last + 1 else Stop);
            declare
               Unit : constant Byte_Array := From_Base_64 (Text (First .. Stop - 1));
            begin
               if Unit'Length > 0 and then Unit'Length < 65_536 then
                  Append (Item.Setup, Start_Code);
                  Append (Item.Setup, Unit);
               end if;
            end;
            First := Stop + 1;
         end loop;
      end Read_Sets;

      function Field (Name : String) return Natural is (Number (Parameter (Parameters, Name), 0));
   begin
      Clear (Item);
      Item.Medium := Medium;
      Item.Track := Track;
      Item.Bounds := Bounds;
      Status := Ok;
      if Medium.Rate not in 1_000 .. 1_000_000 then
         Status := (if Medium.Form = Unknown then Unsupported_Codec else Malformed);
         return;
      end if;
      case Medium.Form is
         when Unknown =>
            Status := Unsupported_Codec;
         when AVC =>
            if Number (Parameter (Parameters, "packetization-mode"), 0) > 1 then
               --  Interleaved units.
               Status := Unsupported_Feature;
               return;
            end if;
            Read_Sets (Parameter (Parameters, "sprop-parameter-sets"));
            Start_Cutter (Cutters.AVC_Video);
            Cutters.Prepare (Item.Cutter, Bytes_Of (Item.Setup), Status);
         when MPEG_Video =>
            Start_Cutter (Cutters.MPEG_Video);
         when MPEG4_Video =>
            Append (Item.Setup, Config);
            Start_Cutter (Cutters.MPEG4_Video);
            Cutters.Feed (Item.Cutter, Config, Status);
         when MPEG_Sound =>
            Start_Cutter (Cutters.MPEG_Sound);
         when AAC_LATM =>
            Item.In_Band := Parameter (Parameters, "cpresent") /= "0";
            if not Item.In_Band and then Config'Length = 0 then
               Status := Malformed;
               return;
            end if;
            Start_Cutter (Cutters.LATM_Sound);
            Cutters.Prepare (Item.Cutter, Config, Status);
         when AAC_Units =>
            if Config'Length not in 2 .. 64 then
               Status := Malformed;
               return;
            elsif Field ("maxDisplacement") > 0 or else Field ("de-interleaveBufferSize") > 0 then
               Status := Unsupported_Feature;
               return;
            end if;
            --  4 is MPEG-2 AAC as well as MPEG-4 audio, and CELP has a mode of its own.
            if Ada.Strings.Fixed.Index (Parameter (Parameters, "mode"), "CELP") > 0
              or else Parameter (Parameters, "streamType") not in "" | "5"
            then
               Status := Unsupported_Codec;
               return;
            end if;
            Append (Item.Setup, Config);
            Item.Size_Bits := Field ("sizeLength");
            Item.Index_Bits := Field ("indexLength");
            Item.Delta_Bits := Field ("indexDeltaLength");
            Item.Shown_Bits := Field ("CTSDeltaLength");
            Item.Coded_Bits := Field ("DTSDeltaLength");
            Item.State_Bits := Field ("streamStateIndication");
            Item.Extra_Bits := Field ("auxiliaryDataSizeLength");
            Item.Has_Access := Field ("randomAccessIndication") = 1;
            Item.Fixed_Size := Field ("constantSize");
            Item.Unit_Ticks := Integer'Max (1, Number (Parameter (Parameters, "constantDuration"), 1_024));
            if (for some N of Natural_List'
                  [Item.Size_Bits, Item.Index_Bits, Item.Delta_Bits, Item.Shown_Bits, Item.Coded_Bits,
                   Item.State_Bits, Item.Extra_Bits] => N > 32)
              or else (Item.Size_Bits > 0 and then Item.Fixed_Size > 0)
            then
               Status := Malformed;
            end if;
         when Mu_Law | A_Law =>
            if Medium.Channels > 2 then
               Status := Unsupported_Feature;
            end if;
      end case;
   end Start;

   procedure Feed (Item : in out Unpacker; Data : Byte_Array; Status : in out Status_Code) is
   begin
      if Status = Ok and then Data'Length > 0 then
         Cutters.Feed (Item.Cutter, Data, Status);
      end if;
   end Feed;

   procedure Mark (Item : in out Unpacker; Time : Tick) is
   begin
      Cutters.Mark (Item.Cutter, (if Time >= 0 then (Time * 9 + 50_000) / 100_000 else (Time * 9 - 50_000) / 100_000));
   end Mark;

   ---------------------------------------------------------------------------------------------------------------
   --  H.264

   --  The start of a unit of H.264.
   procedure Begin_Unit (Item : in out Unpacker; Head, Next : Byte; Status : in out Status_Code) is
      Kind : constant Natural := Natural (Head mod 32);
   begin
      if Kind = 7 then
         Item.Has_Sets := True;
      elsif Kind = 5 and then not Item.Has_Sets then
         --  Decoding can start here with what the description told.
         Feed (Item, Bytes_Of (Item.Setup), Status);
         Item.Has_Sets := True;
      end if;
      if Item.Lost and then (Kind in 6 .. 9 or else (Kind in 1 | 2 | 5 and then Next >= 128)) then
         --  Something that begins a picture: first_mb_in_slice is 0.
         Item.Lost := False;
      end if;
      if not Item.Lost then
         Feed (Item, Start_Code, Status);
      end if;
   end Begin_Unit;

   procedure Put_Unit (Item : in out Unpacker; Data : Byte_Array; Status : in out Status_Code) is
   begin
      if Data'Length > 1 then
         Begin_Unit (Item, Data (Data'First), Data (Data'First + 1), Status);
         if not Item.Lost then
            Feed (Item, Data, Status);
         end if;
      end if;
   end Put_Unit;

   procedure Put_AVC (Item : in out Unpacker; Data : Byte_Array; Broken : Boolean; Status : in out Status_Code) is
      Place : Byte_Offset := Data'First + 1;
      Size  : Byte_Offset;
      Head  : Byte;
   begin
      if Broken then
         Item.In_Pieces := False;
      end if;
      if Data'Length < 2 then
         return;
      end if;
      case Data (Data'First) mod 32 is
         when 1 .. 23 =>
            Item.In_Pieces := False;
            Put_Unit (Item, Data, Status);
         when 24 =>
            --  STAP-A.
            Item.In_Pieces := False;
            while Place + 1 < Data'Last and then Status = Ok loop
               Size := Byte_Offset (Data (Place)) * 256 + Byte_Offset (Data (Place + 1));
               exit when Size > Data'Last - Place - 1;
               Put_Unit (Item, Data (Place + 2 .. Place + 1 + Size), Status);
               Place := Place + 2 + Size;
            end loop;
         when 28 =>
            --  FU-A.
            Head := (Data (Data'First) and 16#E0#) or (Data (Place) and 16#1F#);
            if Data'Length < 3 then
               return;
            elsif Data (Place) >= 128 then
               Begin_Unit (Item, Head, Data (Place + 1), Status);
               Item.In_Pieces := not Item.Lost;
               if Item.In_Pieces then
                  Feed (Item, [Head], Status);
               end if;
            end if;
            if Item.In_Pieces then
               Feed (Item, Data (Place + 1 .. Data'Last), Status);
               Item.In_Pieces := (Data (Place) and 16#40#) = 0;
            end if;
         when others =>
            null;
      end case;
   end Put_AVC;

   ---------------------------------------------------------------------------------------------------------------
   --  AAC

   procedure Give
     (Item : in out Unpacker; Data : Byte_Array; Time : Tick; Ticks : Positive; Status : in out Status_Code)
   is
      Info   : Videolib.Packets.Packet_Info;
      Packet : Videolib.Packets.Packet;
   begin
      if Status /= Ok or else Data'Length = 0 then
         return;
      end if;
      Info.Track := Item.Track;
      Info.PTS := TS.At_Tick (Time);
      Info.DTS := Info.PTS;
      Info.Duration := TS.At_Tick (Tick (Ticks) * Second / Tick (Item.Medium.Rate));
      Info.Time_Base := TS.Nanoseconds;
      Info.Keyframe := True;
      Info.Random_Access := True;
      Info.Discontinuity := Item.Next_Broken;
      Videolib.Packets.Create (Packet, Info, Data, Item.Bounds.Max_Packet_Bytes, Status);
      if Status = Ok then
         Item.Ready.Append (Packet);
         Item.Next_Broken := False;
      end if;
   end Give;

   --  An AudioMuxElement in one or several packets.
   procedure Put_LATM
     (Item : in out Unpacker; Data : Byte_Array; Marker : Boolean; Time : Tick; Status : in out Status_Code)
   is
      Size : Byte_Offset;
   begin
      if Item.Lost then
         --  The rest of an element whose start is missing ends with a marker.
         Item.Lost := not Marker;
         return;
      elsif Natural (Item.Held.Length) + Data'Length >= Longest_Element then
         Item.Held.Clear;
         Item.Lost := not Marker;
         return;
      elsif Item.Held.Is_Empty then
         Mark (Item, Time);
      end if;
      Append (Item.Held, Data);
      if not Marker then
         return;
      end if;
      declare
         Plain   : constant Byte_Array := Bytes_Of (Item.Held);
         Element : Byte_Array (1 .. Plain'Length + 1) := [others => 0];
      begin
         Item.Held.Clear;
         if Item.In_Band then
            Size := Plain'Length;
            Element (1 .. Size) := Plain;
         else
            --  useSameStreamMux, which such streams leave out, goes before it.
            Size := Element'Length;
            Element (1) := 128;
            for K in Plain'Range loop
               Element (K) := Element (K) or Plain (K) / 2;
               Element (K + 1) := (Plain (K) and 1) * 128;
            end loop;
         end if;
         Feed (Item, [16#56#, 16#E0# or Byte (Size / 256), Byte (Size mod 256)] & Element (1 .. Size), Status);
      end;
   end Put_LATM;

   --  Access units behind their headers (RFC 3640, 3.2).
   procedure Put_Units
     (Item : in out Unpacker; Data : Byte_Array; Marker : Boolean; Time : Tick; Status : in out Status_Code)
   is
      Place  : Natural_64 := 0;   --  in bits
      Ends   : Natural_64;
      Failed : Boolean := False;

      function Get (Bits : Natural) return Natural_64 is
         Value : Natural_64 := 0;
         Where : Byte_Offset;
      begin
         if Place + Natural_64 (Bits) > 8 * Natural_64 (Data'Length) then
            Failed := True;
            return 0;
         end if;
         for K in 1 .. Bits loop
            Where := Data'First + Byte_Offset (Place / 8);
            Value := Value * 2 + Natural_64 (Data (Where) / 2 ** (7 - Natural (Place mod 8)) mod 2);
            Place := Place + 1;
         end loop;
         return Value;
      end Get;

      Has_Heads : constant Boolean :=
        (for some N of Natural_List'
           [Item.Size_Bits, Item.Index_Bits, Item.Delta_Bits, Item.Shown_Bits, Item.Coded_Bits, Item.State_Bits]
         => N > 0) or else Item.Has_Access;
      Sizes   : array (1 .. 64) of Natural := [others => 0];
      Count   : Natural := 0;
      Ignored : Natural_64;
      Step    : Natural_64;
      Next    : Byte_Offset;
      Left    : Natural;
   begin
      if Has_Heads then
         Ends := Get (16);
         Ends := Place + Ends;
         while Place < Ends and then not Failed and then Count < Sizes'Last loop
            Count := Count + 1;
            Sizes (Count) :=
              (if Item.Size_Bits > 0 then Natural (Natural_64'Min (Get (Item.Size_Bits), 2 ** 20))
               else Item.Fixed_Size);
            Step := Get (if Count = 1 then Item.Index_Bits else Item.Delta_Bits);
            if Count > 1 and then Step > 0 then
               --  Interleaved without saying so.
               Status := Unsupported_Feature;
               return;
            end if;
            if Item.Shown_Bits > 0 and then Get (1) = 1 then
               Ignored := Get (Item.Shown_Bits);
            end if;
            if Item.Coded_Bits > 0 and then Get (1) = 1 then
               Ignored := Get (Item.Coded_Bits);
            end if;
            if Item.Has_Access then
               Ignored := Get (1);
            end if;
            Ignored := Get (Item.State_Bits);
         end loop;
         Failed := Failed or else Place /= Ends;
         Place := (Ends + 7) / 8 * 8;
      end if;
      if Item.Extra_Bits > 0 and then not Failed then
         Step := Get (Item.Extra_Bits);
         Place := (Place + Step + 7) / 8 * 8;
      end if;
      if Failed or else Place >= 8 * Natural_64 (Data'Length) then
         return;
      end if;
      Next := Data'First + Byte_Offset (Place / 8);
      Left := Natural (Data'Last - Next + 1);
      if not Has_Heads then
         --  Units of one size, or a single one, which ends with a marker.
         if Item.Fixed_Size > 0 then
            Count := Integer'Min (Sizes'Last, Left / Item.Fixed_Size);
            Sizes (1 .. Count) := [others => Item.Fixed_Size];
         else
            Append (Item.Held, Data (Next .. Data'Last));
            if Marker and then not Item.Lost then
               Give (Item, Bytes_Of (Item.Held), Item.Time, Item.Unit_Ticks, Status);
            end if;
            if Marker or else Natural (Item.Held.Length) > 65_536 then
               Item.Held.Clear;
               Item.Lost := False;
            end if;
            return;
         end if;
      end if;
      if Count = 1 and then Sizes (1) > Left then
         --  A piece of a unit.
         if Item.Held.Is_Empty then
            Item.Whole := Sizes (1);
         end if;
         if Item.Lost or else Item.Whole /= Sizes (1)
           or else Natural (Item.Held.Length) + Left > Item.Whole
         then
            Item.Held.Clear;
            Item.Lost := not Marker;
            return;
         end if;
         Append (Item.Held, Data (Next .. Data'Last));
         if Natural (Item.Held.Length) = Item.Whole then
            Give (Item, Bytes_Of (Item.Held), Time, Item.Unit_Ticks, Status);
            Item.Held.Clear;
         end if;
         return;
      end if;
      Item.Held.Clear;
      Item.Lost := False;
      for K in 1 .. Count loop
         exit when Sizes (K) > Natural (Data'Last - Next + 1);
         Give (Item, Data (Next .. Next + Byte_Offset (Sizes (K)) - 1),
               Time + Tick (K - 1) * Tick (Item.Unit_Ticks) * Second / Tick (Item.Medium.Rate), Item.Unit_Ticks,
               Status);
         Next := Next + Byte_Offset (Sizes (K));
      end loop;
      Item.Count := Count;
   end Put_Units;

   ---------------------------------------------------------------------------------------------------------------

   procedure Put
     (Item   : in out Unpacker;
      Data   : Byte_Array;
      Marker : Boolean;
      Time   : Tick;
      Broken : Boolean;
      Status : out Status_Code)
   is
      New_Time : constant Boolean := not Item.Has_Time or else Time /= Item.Time;
      Ticks    : Tick;
   begin
      Status := Ok;
      if Broken then
         Item.Lost := True;
         Item.Held.Clear;
         Item.Next_Broken := True;
         if Item.Medium.Form in Cut_Form then
            Cutters.Interrupt (Item.Cutter);
            if Item.Medium.Form = MPEG4_Video then
               Feed (Item, Bytes_Of (Item.Setup), Status);
            end if;
         end if;
      elsif New_Time and then Item.Has_Time and then Item.Count > 0 and then Item.Medium.Form = AAC_Units then
         --  How long a unit lasts shows in the times.
         Ticks := ((Time - Item.Time) * Tick (Item.Medium.Rate) / Tick (Item.Count) + Second / 2) / Second;
         if Ticks in 960 | 1_024 | 1_920 | 2_048 then
            Item.Unit_Ticks := Positive (Ticks);
         end if;
      end if;
      Item.Has_Time := True;
      Item.Time := Time;
      if Data'Length = 0 then
         return;
      end if;
      case Item.Medium.Form is
         when Unknown =>
            Status := Invalid_State;
         when AVC =>
            if New_Time or else Broken then
               Item.Has_Sets := False;
               Mark (Item, Time);
            end if;
            Put_AVC (Item, Data, Broken, Status);
         when MPEG_Video =>
            if New_Time or else Broken then
               Mark (Item, Time);
            end if;
            declare
               --  With T a second word follows.
               Skip : constant Byte_Offset := (if (Data (Data'First) and 4) /= 0 then 8 else 4);
            begin
               if Data'Length > Skip then
                  Feed (Item, Data (Data'First + Skip .. Data'Last), Status);
               end if;
            end;
         when MPEG4_Video =>
            if New_Time or else Broken then
               Mark (Item, Time);
            end if;
            Feed (Item, Data, Status);
         when MPEG_Sound =>
            if Data'Length > 4 then
               if Data (Data'First + 2) = 0 and then Data (Data'First + 3) = 0 then
                  Item.Lost := False;
                  Mark (Item, Time);
               end if;
               if not Item.Lost then
                  Feed (Item, Data (Data'First + 4 .. Data'Last), Status);
               end if;
            end if;
         when AAC_LATM =>
            Put_LATM (Item, Data, Marker, Time, Status);
         when AAC_Units =>
            Item.Count := 0;
            Put_Units (Item, Data, Marker, Time, Status);
         when Mu_Law | A_Law =>
            Give (Item, Data, Time, Integer'Max (1, Data'Length / Integer'Max (1, Item.Medium.Channels)), Status);
      end case;
   end Put;

   procedure Take
     (Item   : in out Unpacker;
      Final  : Boolean;
      Packet : out Videolib.Packets.Packet;
      Found  : out Boolean;
      Status : out Status_Code)
   is
      Info : Videolib.Packets.Packet_Info;

      function In_Nanoseconds (Time : TS.Timestamp) return TS.Timestamp is
        (if Time.Known then TS.At_Tick (Time.Value * 100_000 / 9) else Time);
   begin
      Status := Ok;
      if Item.Medium.Form in Cut_Form then
         Cutters.Take (Item.Cutter, Final, Packet, Found, Status);
         if Found then
            Info := Videolib.Packets.Info (Packet);
            Info.PTS := In_Nanoseconds (Info.PTS);
            Info.DTS := In_Nanoseconds (Info.DTS);
            Info.Duration := In_Nanoseconds (Info.Duration);
            Info.Time_Base := TS.Nanoseconds;
            Videolib.Packets.Set_Info (Packet, Info);
         end if;
         return;
      end if;
      Found := not Item.Ready.Is_Empty;
      Packet := (if Found then Item.Ready.First_Element else Videolib.Packets.Null_Packet);
      if Found then
         Item.Ready.Delete_First;
      end if;
   end Take;

   function Is_Known (Item : Unpacker) return Boolean is
     (Item.Medium.Form in AAC_Units | Mu_Law | A_Law
      or else (Item.Medium.Form in Cut_Form and then Cutters.Is_Known (Item.Cutter)));

   function Description (Item : Unpacker) return Videolib.Tracks.Track_Info is
      Result : Videolib.Tracks.Track_Info;
   begin
      if Item.Medium.Form in Cut_Form then
         Result := Cutters.Description (Item.Cutter);
      else
         Result.Id := Item.Track;
         Result.Kind := Videolib.Tracks.Audio_Track;
         Result.Codec := (if Item.Medium.Form = AAC_Units then AAC else PCM_Audio);
         Result.Codec_Tag := To_Unbounded_String
           (case Item.Medium.Form is
               when Mu_Law => "ulaw",
               when A_Law  => "alaw",
               when others => "A_AAC");
         Result.Codec_Private := Item.Setup;
         Result.Audio.Rate_Known := True;
         Result.Audio.Sample_Rate := Natural_64 (Item.Medium.Rate);
         Result.Audio.Channels_Known := True;
         Result.Audio.Channels := Integer'Max (1, Item.Medium.Channels);
         Result.Support := Ok;
      end if;
      Result.Time_Base := TS.Nanoseconds;
      return Result;
   end Description;

   procedure Clear (Item : in out Unpacker) is
   begin
      Cutters.Clear (Item.Cutter);
      Item.Medium := (others => <>);
      Item.Setup.Clear;
      Item.Held.Clear;
      Item.Ready.Clear;
      Item.Has_Time := False;
      Item.Lost := False;
      Item.In_Pieces := False;
      Item.Has_Sets := False;
      Item.In_Band := False;
      Item.Whole := 0;
      Item.Count := 0;
      Item.Next_Broken := False;
   end Clear;

end Videolib.Internal.Network.Payloads;
