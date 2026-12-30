package body Videolib.Internal.Codecs.VP3_Transform is

   --  Transform eight values, Step apart from First on.
   procedure Transform_Line (V : in out Value_Block; First : Place; Step : Positive) is
      C1 : constant := 64_277;
      C2 : constant := 60_547;
      C3 : constant := 54_491;
      C4 : constant := 46_341;
      C5 : constant := 36_410;
      C6 : constant := 25_080;
      C7 : constant := 12_785;

      Y0 : constant Integer_32 := V (First);
      Y1 : constant Integer_32 := V (First + Step);
      Y2 : constant Integer_32 := V (First + 2 * Step);
      Y3 : constant Integer_32 := V (First + 3 * Step);
      Y4 : constant Integer_32 := V (First + 4 * Step);
      Y5 : constant Integer_32 := V (First + 5 * Step);
      Y6 : constant Integer_32 := V (First + 6 * Step);
      Y7 : constant Integer_32 := V (First + 7 * Step);

      --  The names count the signal lines of the specification's flow graph and the stages on them.
      A0 : constant Integer_32 := Times (C4, Short (Y0 + Y4));
      A1 : constant Integer_32 := Times (C4, Short (Y0 - Y4));
      A2 : constant Integer_32 := Times (C6, Y2) - Times (C2, Y6);
      A3 : constant Integer_32 := Times (C2, Y2) + Times (C6, Y6);
      A4 : constant Integer_32 := Times (C7, Y1) - Times (C1, Y7);
      A5 : constant Integer_32 := Times (C3, Y5) - Times (C5, Y3);
      A6 : constant Integer_32 := Times (C5, Y5) + Times (C3, Y3);
      A7 : constant Integer_32 := Times (C1, Y1) + Times (C7, Y7);
      B4 : constant Integer_32 := A4 + A5;
      B5 : constant Integer_32 := Times (C4, Short (A4 - A5));
      B7 : constant Integer_32 := A7 + A6;
      B6 : constant Integer_32 := Times (C4, Short (A7 - A6));
      D0 : constant Integer_32 := A0 + A3;
      D3 : constant Integer_32 := A0 - A3;
      D1 : constant Integer_32 := A1 + A2;
      D2 : constant Integer_32 := A1 - A2;
      D6 : constant Integer_32 := B6 + B5;
      D5 : constant Integer_32 := B6 - B5;
   begin
      V (First) := Short (D0 + B7);
      V (First + Step) := Short (D1 + D6);
      V (First + 2 * Step) := Short (D2 + D5);
      V (First + 3 * Step) := Short (D3 + B4);
      V (First + 4 * Step) := Short (D3 - B4);
      V (First + 5 * Step) := Short (D2 - D5);
      V (First + 6 * Step) := Short (D1 - D6);
      V (First + 7 * Step) := Short (D0 - B7);
   end Transform_Line;

   procedure Transform (V : in out Value_Block) is
   begin
      for Row in 0 .. 7 loop
         --  A row of zeros stays one.
         if (for some C in 8 * Row .. 8 * Row + 7 => V (C) /= 0) then
            Transform_Line (V, 8 * Row, 1);
         end if;
      end loop;
      for Column in 0 .. 7 loop
         Transform_Line (V, Column, 8);
      end loop;
      for Value of V loop
         Value := Down (Value + 8, 4);
      end loop;
   end Transform;

end Videolib.Internal.Codecs.VP3_Transform;
