package body Videolib.Internal.Codecs.MPEG4_Bits is

   function Peek (S : Bit_Source; Count : Positive) return Unsigned_32 is
      At_Byte : constant Byte_Offset := S.First + Byte_Offset (S.Position / 8);
      Phase   : constant Natural := Natural (S.Position mod 8);
      Window  : Unsigned_64 := 0;
   begin
      if S.Data = null then
         return 0;
      elsif At_Byte + 4 <= S.Last then
         for I in Byte_Offset range 0 .. 4 loop
            Window := Shift_Left (Window, 8) or Unsigned_64 (S.Data (At_Byte + I));
         end loop;
      else
         for I in Byte_Offset range 0 .. 4 loop
            Window := Shift_Left (Window, 8);
            if At_Byte + I <= S.Last then
               Window := Window or Unsigned_64 (S.Data (At_Byte + I));
            end if;
         end loop;
      end if;
      return Unsigned_32 (Shift_Right (Window, 40 - Phase - Count) and (Shift_Left (Unsigned_64 (1), Count) - 1));
   end Peek;

   procedure Skip (S : in out Bit_Source; Count : Natural) is
   begin
      if Natural_64 (Count) > Left (S) then
         S.Position := Size (S);
         S.Overrun := True;
      else
         S.Position := S.Position + Natural_64 (Count);
      end if;
   end Skip;

   function Read (S : in out Bit_Source; Count : Natural) return Unsigned_32 is
      Value : Unsigned_32;
   begin
      if Count = 0 then
         return 0;
      end if;
      Value := Peek (S, Count);
      Skip (S, Count);
      return Value;
   end Read;

   function Read_Signed (S : in out Bit_Source; Count : Positive) return Integer is
      Value : constant Natural := Read (S, Count);
   begin
      return (if Value >= 2 ** (Count - 1) then Value - 2 ** Count else Value);
   end Read_Signed;

   procedure Align (S : in out Bit_Source) is
   begin
      if S.Position mod 8 /= 0 then
         S.Position := S.Position + (8 - S.Position mod 8);
      end if;
   end Align;

end Videolib.Internal.Codecs.MPEG4_Bits;
