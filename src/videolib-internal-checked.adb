package body Videolib.Internal.Checked
  with SPARK_Mode
is

   use type Interfaces.Unsigned_64;

   procedure Add (Left, Right : Byte_Count; Result : out Byte_Count; Ok : in out Boolean) is
   begin
      if Right > Byte_Count'Last - Left then
         Result := 0;
         Ok := False;
      else
         Result := Left + Right;
      end if;
   end Add;

   procedure Multiply (Left, Right : Byte_Count; Result : out Byte_Count; Ok : in out Boolean) is
   begin
      if Left /= 0 and then Right > Byte_Count'Last / Left then
         Result := 0;
         Ok := False;
      else
         Result := Left * Right;
      end if;
   end Multiply;

   procedure Add (Left, Right : Natural_64; Result : out Natural_64; Ok : in out Boolean) is
   begin
      if Right > Natural_64'Last - Left then
         Result := 0;
         Ok := False;
      else
         Result := Left + Right;
      end if;
   end Add;

   procedure Multiply (Left, Right : Natural_64; Result : out Natural_64; Ok : in out Boolean) is
   begin
      if Left /= 0 and then Right > Natural_64'Last / Left then
         Result := 0;
         Ok := False;
      else
         Result := Left * Right;
      end if;
   end Multiply;

   procedure Multiply_Divide
     (X, Y, Z   : Unsigned_Wide;
      Quotient  : out Unsigned_Wide;
      Remainder : out Unsigned_Wide;
      Ok        : in out Boolean)
   is
      Mask : constant Unsigned_Wide := 16#FFFF_FFFF_FFFF_FFFF#;

      --  The 256-bit product as four 64-bit limbs, least significant first. With X, Y below 2**127 the
      --  halves are below 2**64 (low) and 2**63 (high), so every partial sum below fits 128 bits.
      type Limbs is array (0 .. 3) of Interfaces.Unsigned_64;

      X_Low  : constant Unsigned_Wide := X and Mask;
      X_High : constant Unsigned_Wide := Interfaces.Shift_Right (X, 64);
      Y_Low  : constant Unsigned_Wide := Y and Mask;
      Y_High : constant Unsigned_Wide := Interfaces.Shift_Right (Y, 64);
      P0     : constant Unsigned_Wide := X_Low * Y_Low;
      P1     : constant Unsigned_Wide := X_Low * Y_High;
      P2     : constant Unsigned_Wide := X_High * Y_Low;
      P3     : constant Unsigned_Wide := X_High * Y_High;
      Middle : constant Unsigned_Wide := Interfaces.Shift_Right (P0, 64) + (P1 and Mask) + (P2 and Mask);
      Upper  : constant Unsigned_Wide :=
        Interfaces.Shift_Right (Middle, 64) + Interfaces.Shift_Right (P1, 64) + Interfaces.Shift_Right (P2, 64) + P3;
      Product : constant Limbs :=
        [Interfaces.Unsigned_64 (P0 and Mask), Interfaces.Unsigned_64 (Middle and Mask),
         Interfaces.Unsigned_64 (Upper and Mask), Interfaces.Unsigned_64 (Interfaces.Shift_Right (Upper, 64))];

      Rest   : Unsigned_Wide := 0;
      Result : Unsigned_Wide := 0;
   begin
      --  Binary long division of the product by Z, most significant bit first. Rest stays below Z, so its
      --  doubling fits 128 bits.
      for Bit in reverse 0 .. 255 loop
         declare
            Limb  : constant Interfaces.Unsigned_64 := Product (Bit / 64);
            Value : constant Unsigned_Wide :=
              Unsigned_Wide (Interfaces.Shift_Right (Limb, Bit mod 64) and 1);
         begin
            Rest := Interfaces.Shift_Left (Rest, 1) or Value;
            if Rest >= Z then
               Rest := Rest - Z;
               if Bit >= 127 then
                  Ok := False;
               else
                  Result := Result or Interfaces.Shift_Left (Unsigned_Wide (1), Bit);
               end if;
            end if;
         end;
      end loop;
      Quotient := (if Ok then Result else 0);
      Remainder := Rest;
   end Multiply_Divide;

end Videolib.Internal.Checked;
