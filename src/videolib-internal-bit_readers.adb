package body Videolib.Internal.Bit_Readers is

   procedure Restrict (R : in out Reader; First : Byte_Offset; Last : Byte_Offset) is
      Start : constant Natural_64 := (if First > R.Data'Last then 8 * Natural_64 (R.Data'Length)
                                      else 8 * Natural_64 (Byte_Offset'Max (First, R.Data'First) - R.Data'First));
      Stop  : constant Natural_64 :=
        (if Last < First or else Last < R.Data'First then Start
         else 8 * Natural_64 (Byte_Offset'Min (Last, R.Data'Last) - R.Data'First + 1));
   begin
      R.Position := Start;
      R.Bit_Limit := Natural_64'Max (Start, Stop);
      R.Failed := False;
   end Restrict;

   procedure Fail (R : in out Reader) is
   begin
      R.Failed := True;
      R.Position := R.Bit_Limit;
   end Fail;

   function Bit_At (R : Reader; Position : Natural_64) return Unsigned_32 is
      Byte_Value : constant Unsigned_32 :=
        Unsigned_32 (R.Data (R.Data'First + Byte_Offset (Position / 8)));
      Shift : constant Natural := Natural (Position mod 8);
   begin
      if R.Order = MSB_First then
         return Shift_Right (Byte_Value, 7 - Shift) and 1;
      else
         return Shift_Right (Byte_Value, Shift) and 1;
      end if;
   end Bit_At;

   function Read_Bits (R : in out Reader; Count : Natural) return Unsigned_32 is
      Value : Unsigned_32 := 0;
   begin
      if Count = 0 then
         return 0;
      elsif R.Failed or else Bits_Left (R) < Natural_64 (Count) then
         Fail (R);
         return 0;
      end if;
      if R.Order = MSB_First then
         --  Whole bytes at a time where aligned.
         for I in 0 .. Count - 1 loop
            Value := Shift_Left (Value, 1) or Bit_At (R, R.Position + Natural_64 (I));
         end loop;
      else
         for I in 0 .. Count - 1 loop
            Value := Value or Shift_Left (Bit_At (R, R.Position + Natural_64 (I)), I);
         end loop;
      end if;
      R.Position := R.Position + Natural_64 (Count);
      return Value;
   end Read_Bits;

   function Read_Bits_64 (R : in out Reader; Count : Natural) return Unsigned_64 is
   begin
      if Count <= 32 then
         return Unsigned_64 (Read_Bits (R, Count));
      elsif R.Order = MSB_First then
         declare
            High : constant Unsigned_64 := Unsigned_64 (Read_Bits (R, Count - 32));
            Low  : constant Unsigned_64 := Unsigned_64 (Read_Bits (R, 32));
         begin
            return Shift_Left (High, 32) or Low;
         end;
      else
         declare
            Low  : constant Unsigned_64 := Unsigned_64 (Read_Bits (R, 32));
            High : constant Unsigned_64 := Unsigned_64 (Read_Bits (R, Count - 32));
         begin
            return Shift_Left (High, 32) or Low;
         end;
      end if;
   end Read_Bits_64;

   function Peek_Bits (R : Reader; Count : Natural) return Unsigned_32 is
      Value : Unsigned_32 := 0;
      Bit   : Unsigned_32;
   begin
      for I in 0 .. Count - 1 loop
         Bit := (if R.Position + Natural_64 (I) < R.Bit_Limit and then not R.Failed
                 then Bit_At (R, R.Position + Natural_64 (I)) else 0);
         if R.Order = MSB_First then
            Value := Shift_Left (Value, 1) or Bit;
         else
            Value := Value or Shift_Left (Bit, I);
         end if;
      end loop;
      return Value;
   end Peek_Bits;

   function Read_Flag (R : in out Reader) return Boolean is (Read_Bits (R, 1) = 1);

   function Read_Signed (R : in out Reader; Count : Natural) return Integer_32 is
      Value : constant Unsigned_32 := Read_Bits (R, Count);
   begin
      if Count = 32 then
         return (if Value >= 2 ** 31 then Integer_32 (Integer_64 (Value) - 2 ** 32) else Integer_32 (Value));
      elsif Value >= Shift_Left (Unsigned_32 (1), Count - 1) then
         return Integer_32 (Integer_64 (Value) - Integer_64 (Shift_Left (Unsigned_64 (1), Count)));
      else
         return Integer_32 (Value);
      end if;
   end Read_Signed;

   procedure Skip_Bits (R : in out Reader; Count : Natural_64) is
   begin
      if R.Failed or else Bits_Left (R) < Count then
         Fail (R);
      else
         R.Position := R.Position + Count;
      end if;
   end Skip_Bits;

   procedure Align (R : in out Reader) is
      Extra : constant Natural_64 := (8 - R.Position mod 8) mod 8;
   begin
      Skip_Bits (R, Extra);
   end Align;

   function Read_UE (R : in out Reader) return Unsigned_32 is
      Zeros : Natural := 0;
   begin
      while not R.Failed and then Read_Bits (R, 1) = 0 loop
         Zeros := Zeros + 1;
         if Zeros > 31 then
            Fail (R);
            return 0;
         end if;
      end loop;
      if R.Failed then
         return 0;
      end if;
      declare
         Suffix : constant Unsigned_64 := Unsigned_64 (Read_Bits (R, Zeros));
         Value  : constant Unsigned_64 := Shift_Left (Unsigned_64 (1), Zeros) - 1 + Suffix;
      begin
         if Value > Unsigned_64 (Unsigned_32'Last) then
            Fail (R);
            return 0;
         end if;
         return Unsigned_32 (Value);
      end;
   end Read_UE;

   function Read_SE (R : in out Reader) return Integer_32 is
      Code : constant Unsigned_32 := Read_UE (R);
   begin
      --  k maps to (-1)**(k+1) * Ceil (k / 2).
      if Code mod 2 = 1 then
         return Integer_32 ((Unsigned_64 (Code) + 1) / 2);
      else
         return -Integer_32 (Code / 2);
      end if;
   end Read_SE;

   function Read_TE (R : in out Reader; Max : Unsigned_32) return Unsigned_32 is
   begin
      if Max = 1 then
         return 1 - Read_Bits (R, 1);
      else
         return Read_UE (R);
      end if;
   end Read_TE;

   function Byte_Position (R : Reader) return Byte_Offset is
     (R.Data'First + Byte_Offset (R.Position / 8));

   function Read_VLC (R : in out Reader; Table : VLC_Table; Max_Length : Positive) return Integer is
      Code : Unsigned_32 := 0;
   begin
      for Length in 1 .. Max_Length loop
         if R.Failed or else Bits_Left (R) = 0 then
            Fail (R);
            return 0;
         end if;
         Code := Shift_Left (Code, 1) or Read_Bits (R, 1);
         for E of Table loop
            if E.Length = Length and then E.Code = Code then
               return E.Symbol;
            end if;
         end loop;
      end loop;
      Fail (R);
      return 0;
   end Read_VLC;

end Videolib.Internal.Bit_Readers;
