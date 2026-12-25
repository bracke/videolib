with Ada.Unchecked_Conversion;

package body Videolib.Internal.Ebml
  with SPARK_Mode
is

   use type Ada.Streams.Stream_Element_Offset;

   function Vint_Length (First : Byte) return Natural is
      Value : constant Unsigned_8 := Unsigned_8 (First);
   begin
      for L in 1 .. 8 loop
         if (Value and Shift_Right (Unsigned_8 (16#80#), L - 1)) /= 0 then
            return L;
         end if;
      end loop;
      return 0;
   end Vint_Length;

   procedure Read_Id
     (Data     : Byte_Array;
      Index    : Byte_Offset;
      Id       : out Unsigned_32;
      Length   : out Natural;
      Complete : out Boolean) is
   begin
      Id := 0;
      Length := 0;
      Complete := Index in Data'Range;
      if not Complete then
         return;
      end if;
      declare
         L : constant Natural := Vint_Length (Data (Index));
      begin
         if L = 0 or else L > 4 then
            return;
         elsif Interfaces.Integer_128 (Index) + Interfaces.Integer_128 (L) - 1 > Interfaces.Integer_128 (Data'Last)
         then
            Complete := False;
            return;
         end if;
         for K in 0 .. L - 1 loop
            Id := Shift_Left (Id, 8) or Unsigned_32 (Data (Index + Byte_Offset (K)));
         end loop;
         Length := L;
      end;
   end Read_Id;

   procedure Decode_Size (Bytes : Byte_Array; Size : out Unsigned_64; Unknown : out Boolean) is
      L       : constant Natural := Bytes'Length;
      Mask    : constant Unsigned_64 := Shift_Left (Unsigned_64 (1), 7 * L) - 1;
      Value   : Unsigned_64 := 0;
   begin
      for B of Bytes loop
         Value := Shift_Left (Value, 8) or Unsigned_64 (B);
      end loop;
      Value := Value and Mask;
      Unknown := Value = Mask;
      Size := Value;
   end Decode_Size;

   procedure Read_Size
     (Data     : Byte_Array;
      Index    : Byte_Offset;
      Size     : out Unsigned_64;
      Unknown  : out Boolean;
      Length   : out Natural;
      Complete : out Boolean) is
   begin
      Size := 0;
      Unknown := False;
      Length := 0;
      Complete := Index in Data'Range;
      if not Complete then
         return;
      end if;
      declare
         L : constant Natural := Vint_Length (Data (Index));
      begin
         if L = 0 then
            return;
         elsif Interfaces.Integer_128 (Index) + Interfaces.Integer_128 (L) - 1 > Interfaces.Integer_128 (Data'Last)
         then
            Complete := False;
            return;
         end if;
         Decode_Size (Data (Index .. Index + (Byte_Offset (L) - 1)), Size, Unknown);
         Length := L;
      end;
   end Read_Size;

   function Unsigned_Value (Payload : Byte_Array) return Unsigned_64 is
      Value : Unsigned_64 := 0;
   begin
      for B of Payload loop
         Value := Shift_Left (Value, 8) or Unsigned_64 (B);
      end loop;
      return Value;
   end Unsigned_Value;

   function Signed_Value (Payload : Byte_Array) return Integer_64 is
      function To_Signed is new Ada.Unchecked_Conversion (Unsigned_64, Integer_64);
      Value : Unsigned_64 := Unsigned_Value (Payload);
   begin
      if Payload'Length = 0 then
         return 0;
      end if;
      if Payload'Length < 8 and then (Unsigned_8 (Payload (Payload'First)) and 16#80#) /= 0 then
         --  Sign-extend.
         Value := Value or Shift_Left (not Unsigned_64'(0), 8 * Payload'Length);
      end if;
      return To_Signed (Value);
   end Signed_Value;

   --  Floating-point reinterpretation is outside the proof scope (docs/SPARK.md).
   procedure Float_Value (Payload : Byte_Array; Value : out Long_Float; Valid : out Boolean)
     with SPARK_Mode => Off
   is
      function To_Float_32 is new Ada.Unchecked_Conversion (Unsigned_32, Float);
      function To_Float_64 is new Ada.Unchecked_Conversion (Unsigned_64, Long_Float);
   begin
      Value := 0.0;
      Valid := True;
      case Payload'Length is
         when 0 =>
            null;
         when 4 =>
            --  An all-ones exponent is an infinity or a NaN; it is refused before conversion, because an
            --  invalid value fails the validity checks as soon as it is assigned.
            declare
               Bits : constant Unsigned_32 := Unsigned_32 (Unsigned_Value (Payload));
            begin
               Valid := (Shift_Right (Bits, 23) and 16#FF#) /= 16#FF#;
               if Valid then
                  Value := Long_Float (To_Float_32 (Bits));
               end if;
            end;
         when 8 =>
            declare
               Bits : constant Unsigned_64 := Unsigned_Value (Payload);
            begin
               Valid := (Shift_Right (Bits, 52) and 16#7FF#) /= 16#7FF#;
               if Valid then
                  Value := To_Float_64 (Bits);
               end if;
            end;
         when others =>
            Valid := False;
      end case;
   end Float_Value;

end Videolib.Internal.Ebml;
