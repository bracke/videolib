package body Videolib.Internal.Byte_Readers is

   procedure Fail (R : in out Reader) is
   begin
      R.Failed := True;
      R.Position := R.Limit + 1;
   end Fail;

   function U8 (R : in out Reader) return Unsigned_8 is
   begin
      if R.Failed or else R.Position > R.Limit then
         Fail (R);
         return 0;
      end if;
      R.Position := R.Position + 1;
      return Unsigned_8 (R.Data (R.Position - 1));
   end U8;

   function UN_BE (R : in out Reader; Count : Natural) return Unsigned_64 is
      Value : Unsigned_64 := 0;
   begin
      if R.Failed or else not Has (R, Byte_Count (Count)) then
         Fail (R);
         return 0;
      end if;
      for I in 1 .. Count loop
         Value := Shift_Left (Value, 8) or Unsigned_64 (U8 (R));
      end loop;
      return Value;
   end UN_BE;

   function UN_LE (R : in out Reader; Count : Natural) return Unsigned_64 is
      Value : Unsigned_64 := 0;
   begin
      if R.Failed or else not Has (R, Byte_Count (Count)) then
         Fail (R);
         return 0;
      end if;
      for I in 0 .. Count - 1 loop
         Value := Value or Shift_Left (Unsigned_64 (U8 (R)), 8 * I);
      end loop;
      return Value;
   end UN_LE;

   function U16_BE (R : in out Reader) return Unsigned_16 is (Unsigned_16 (UN_BE (R, 2)));
   function U24_BE (R : in out Reader) return Unsigned_32 is (Unsigned_32 (UN_BE (R, 3)));
   function U32_BE (R : in out Reader) return Unsigned_32 is (Unsigned_32 (UN_BE (R, 4)));
   function U64_BE (R : in out Reader) return Unsigned_64 is (UN_BE (R, 8));
   function U16_LE (R : in out Reader) return Unsigned_16 is (Unsigned_16 (UN_LE (R, 2)));
   function U24_LE (R : in out Reader) return Unsigned_32 is (Unsigned_32 (UN_LE (R, 3)));
   function U32_LE (R : in out Reader) return Unsigned_32 is (Unsigned_32 (UN_LE (R, 4)));
   function U64_LE (R : in out Reader) return Unsigned_64 is (UN_LE (R, 8));

   function Four_CC (R : in out Reader) return String is
      Result : String (1 .. 4);
   begin
      for C of Result loop
         C := Character'Val (U8 (R));
      end loop;
      return Result;
   end Four_CC;

   procedure Skip (R : in out Reader; Count : Byte_Count) is
   begin
      if R.Failed or else not Has (R, Count) then
         Fail (R);
      else
         R.Position := R.Position + Byte_Offset (Count);
      end if;
   end Skip;

   procedure Read (R : in out Reader; Target : out Byte_Array) is
   begin
      if R.Failed or else not Has (R, Byte_Count (Target'Length)) then
         Target := [others => 0];
         Fail (R);
      else
         Target := R.Data (R.Position .. R.Position + Target'Length - 1);
         R.Position := R.Position + Target'Length;
      end if;
   end Read;

   procedure Sub_Reader (R : in out Reader; Count : Byte_Count; Sub : in out Reader) is
   begin
      if R.Failed or else not Has (R, Count) then
         Fail (R);
         Sub.Position := R.Position;
         Sub.Limit := R.Position - 1;
         Sub.Failed := True;
         return;
      end if;
      Sub.Position := R.Position;
      Sub.Limit := R.Position + Byte_Offset (Count) - 1;
      Sub.Failed := False;
      R.Position := R.Position + Byte_Offset (Count);
   end Sub_Reader;

   procedure Take (R : in out Reader; Count : Byte_Count; First, Last : out Byte_Offset) is
   begin
      if R.Failed or else not Has (R, Count) then
         Fail (R);
         First := R.Data'First;
         Last := R.Data'First - 1;
      else
         First := R.Position;
         Last := R.Position + Byte_Offset (Count) - 1;
         R.Position := Last + 1;
      end if;
   end Take;

   function BE_Value (Data : Byte_Array) return Unsigned_64 is
      Value : Unsigned_64 := 0;
   begin
      for B of Data loop
         Value := Shift_Left (Value, 8) or Unsigned_64 (B);
      end loop;
      return Value;
   end BE_Value;

   function LE_16 (Data : Byte_Array; Index : Byte_Offset) return Unsigned_16 is
     (Unsigned_16 (Data (Index)) or Shift_Left (Unsigned_16 (Data (Index + 1)), 8));

   function LE_32 (Data : Byte_Array; Index : Byte_Offset) return Unsigned_32 is
     (Unsigned_32 (Data (Index)) or Shift_Left (Unsigned_32 (Data (Index + 1)), 8)
      or Shift_Left (Unsigned_32 (Data (Index + 2)), 16) or Shift_Left (Unsigned_32 (Data (Index + 3)), 24));

   function BE_32 (Data : Byte_Array; Index : Byte_Offset) return Unsigned_32 is
     (Shift_Left (Unsigned_32 (Data (Index)), 24) or Shift_Left (Unsigned_32 (Data (Index + 1)), 16)
      or Shift_Left (Unsigned_32 (Data (Index + 2)), 8) or Unsigned_32 (Data (Index + 3)));

end Videolib.Internal.Byte_Readers;
