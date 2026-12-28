with Ada.Streams;
with Interfaces;
with Videolib.Internal.Bit_Readers;

package body Videolib.Internal.LATM is

   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_32;

   Rates : constant array (Natural range 0 .. 12) of Natural :=
     [96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025, 8_000, 7_350];

   function Element_Bytes (Data : Byte_Array) return Natural is
      B : Byte_Array renames Data;
      F : constant Byte_Offset := Data'First;
   begin
      if Data'Length < Header_Bytes or else B (F) /= 16#56# or else Natural (B (F + 1)) / 32 /= 7 then
         return 0;
      end if;
      return Natural (B (F + 1)) mod 32 * 256 + Natural (B (F + 2));
   end Element_Bytes;

   procedure Read_Element
     (Data   : aliased Byte_Array;
      Config : in out Mux_Config;
      List   : out Payload_List;
      Count  : out Natural;
      Result : out Outcome)
   is
      R : Bit_Readers.Reader (Data'Access);

      function Get (Bits : Natural) return Natural is (Natural (Bit_Readers.Read_Bits (R, Bits)));

      --  LatmGetValue: 1 to 4 bytes.
      function Get_Value return Natural is
         Bytes : constant Positive := Get (2) + 1;
         Value : Interfaces.Unsigned_32 := 0;
      begin
         for I in 1 .. Bytes loop
            Value := Interfaces.Unsigned_32'Mod (Long_Long_Integer (Value) * 256) + Bit_Readers.Read_Bits (R, 8);
         end loop;
         return Natural (Interfaces.Unsigned_32'Min (Value, 2 ** 30));
      end Get_Value;

      --  A program_config_element, which describes the channels one by one (table 4.2).
      procedure Skip_Channel_List (Start : Natural_64; Channels : out Natural) is
         Front, Side, Back, Low, Data_Elements, Coupling : Natural;
         Ignored : Natural;

         procedure Pairs (Elements : Natural) is
         begin
            for I in 1 .. Elements loop
               Channels := Channels + 1 + Get (1);
               Ignored := Get (4);
            end loop;
         end Pairs;
      begin
         Channels := 0;
         Ignored := Get (10);
         Front := Get (4);
         Side := Get (4);
         Back := Get (4);
         Low := Get (2);
         Data_Elements := Get (3);
         Coupling := Get (4);
         for I in 1 .. 2 loop
            if Get (1) = 1 then
               Ignored := Get (4);
            end if;
         end loop;
         if Get (1) = 1 then
            Ignored := Get (3);
         end if;
         Pairs (Front);
         Pairs (Side);
         Pairs (Back);
         Channels := Channels + Low;
         for I in 1 .. Low + Data_Elements loop
            Ignored := Get (4);
         end loop;
         for I in 1 .. Coupling loop
            Ignored := Get (5);
         end loop;
         --  byte_alignment counts from the start of the AudioSpecificConfig.
         while (R.Position - Start) mod 8 /= 0 and then not R.Failed loop
            Ignored := Get (1);
         end loop;
         for I in 1 .. Get (8) loop
            Ignored := Get (8);
         end loop;
      end Skip_Channel_List;

      --  An AudioSpecificConfig (table 1.15) and the bits it takes.
      procedure Read_Setup (Next : in out Mux_Config; Length : Natural) is
         Start    : constant Natural_64 := R.Position;
         Kind     : Natural;
         Rate     : Natural;
         Channels : Natural;
         Ignored  : Natural;

         function Object_Type return Natural is
            Value : constant Natural := Get (5);
         begin
            return (if Value = 31 then 32 + Get (6) else Value);
         end Object_Type;

         function Sampling_Rate return Natural is
            Index : constant Natural := Get (4);
         begin
            return (if Index = 15 then Get (24) elsif Index <= Rates'Last then Rates (Index) else 0);
         end Sampling_Rate;
      begin
         Kind := Object_Type;
         Rate := Sampling_Rate;
         Channels := Get (4);
         if Kind in 5 | 29 then
            --  Band replication told in advance: the rate of the extension, and the type underneath.
            Ignored := Sampling_Rate;
            Kind := Object_Type;
         end if;
         if Kind not in 1 .. 4 or else Rate = 0 then
            Result := (if R.Failed then Damaged else Unsupported);
            return;
         end if;
         --  GASpecificConfig: frameLengthFlag, dependsOnCoreCoder.
         Next.Samples := (if Get (1) = 1 then 960 else 1_024);
         if Get (1) = 1 then
            Ignored := Get (14);
         end if;
         declare
            Extension : constant Natural := Get (1);
         begin
            if Channels = 0 then
               Skip_Channel_List (Start, Next.Channels);
            else
               Next.Channels := (if Channels = 7 then 8 else Channels);
            end if;
            if Extension = 1 then
               Ignored := Get (1);
            end if;
         end;
         Next.Rate := Rate;
         Next.Setup_Bits := (if Length > 0 then Length else Natural (R.Position - Start));
         if R.Failed or else Natural (R.Position - Start) > Next.Setup_Bits
           or else Next.Setup_Bits > 8 * Max_Setup
         then
            Result := Damaged;
            return;
         end if;
         Next.Setup := [others => 0];
         R.Position := Start;
         for Bit in 0 .. Next.Setup_Bits - 1 loop
            if Get (1) = 1 then
               declare
                  Place : Byte renames Next.Setup (1 + Byte_Offset (Bit / 8));
               begin
                  Place := Place + 2 ** (7 - Bit mod 8);
               end;
            end if;
         end loop;
      end Read_Setup;

      procedure Read_Config is
         Next    : Mux_Config;
         Version : constant Natural := Get (1);
         Ignored : Natural;
      begin
         if Version = 1 and then Get (1) = 1 then
            Result := Unsupported;
            return;
         end if;
         if Version = 1 then
            Ignored := Get_Value;
         end if;
         --  allStreamsSameTimeFraming.
         Ignored := Get (1);
         Next.Frames := Get (6) + 1;
         --  numProgram and numLayer.
         if Get (4) /= 0 or else Get (3) /= 0 then
            Result := (if R.Failed then Damaged else Unsupported);
            return;
         end if;
         if Version = 0 then
            Read_Setup (Next, 0);
         else
            declare
               Length : constant Natural := Get_Value;
               Start  : constant Natural_64 := R.Position;
            begin
               if Length = 0 or else Length > 8 * Max_Setup then
                  Result := Damaged;
                  return;
               end if;
               Read_Setup (Next, Length);
               R.Position := Start + Natural_64 (Length);
            end;
         end if;
         if Result /= Good then
            return;
         end if;
         --  frameLengthType 0: payloads tell their own length.
         if Get (3) /= 0 then
            Result := (if R.Failed then Damaged else Unsupported);
            return;
         end if;
         Ignored := Get (8);
         --  otherData comes after the payloads, where nothing is read.
         if Get (1) = 1 then
            if Version = 1 then
               Ignored := Get_Value;
            else
               while Get (1) = 1 and then not R.Failed loop
                  Ignored := Get (8);
               end loop;
               Ignored := Get (8);
            end if;
         end if;
         if Get (1) = 1 then
            Ignored := Get (8);
         end if;
         if R.Failed then
            Result := Damaged;
            return;
         end if;
         Next.Known := True;
         Config := Next;
      end Read_Config;
   begin
      List := [others => <>];
      Count := 0;
      Result := Good;
      --  useSameStreamMux.
      if Get (1) = 0 then
         Read_Config;
         if Result /= Good then
            return;
         end if;
      elsif not Config.Known then
         Result := No_Config;
         return;
      end if;
      for I in 1 .. Config.Frames loop
         declare
            Bytes : Natural := 0;
            Part  : Natural;
         begin
            loop
               Part := Get (8);
               Bytes := Bytes + Part;
               exit when Part /= 255 or else R.Failed;
            end loop;
            if R.Failed or else 8 * Natural_64 (Bytes) > Bit_Readers.Bits_Left (R) then
               Result := Damaged;
               return;
            end if;
            List (I) := (First_Bit => Natural (R.Position), Bytes => Bytes);
            Count := I;
            R.Position := R.Position + 8 * Natural_64 (Bytes);
         end;
      end loop;
   end Read_Element;

   procedure Copy (Data : Byte_Array; From : Payload; Into : out Byte_Array) is
      Shift : constant Natural := From.First_Bit mod 8;
      Place : Byte_Offset := Data'First + Byte_Offset (From.First_Bit / 8);
   begin
      if Shift = 0 then
         Into := Data (Place .. Place + Into'Length - 1);
         return;
      end if;
      for Item of Into loop
         Item := Byte (Natural (Data (Place)) * 2 ** Shift mod 256 + Natural (Data (Place + 1)) / 2 ** (8 - Shift));
         Place := Place + 1;
      end loop;
   end Copy;

end Videolib.Internal.LATM;
