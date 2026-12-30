package body Videolib.Internal.Fine_Transforms is

   --  Half the cosines of the multiples of one sixteenth of a half turn, times 2 ** 20.
   C1 : constant := 514_214;
   C2 : constant := 484_379;
   C3 : constant := 435_930;
   C4 : constant := 370_728;
   C5 : constant := 291_279;
   C6 : constant := 200_636;
   C7 : constant := 102_284;

   --  Binary digits after the point: of the cosines, and those kept between the passes.
   Cosine_Digits : constant := 20;
   Kept_Digits   : constant := 10;

   type Wide_Block is array (Natural range 0 .. 63) of Integer_64;

   --  Value divided by 2 ** Digits, rounded down.
   function Lower (Value : Integer_64; Digit_Count : Natural) return Integer_64 is
     (Integer_64 (Shift_Right (Unsigned_64 (Value + 2 ** 61), Digit_Count)) - 2 ** (61 - Digit_Count))
   with Inline, Pre => Digit_Count <= 40 and then Value in -(2 ** 61) .. 2 ** 61;

   procedure Inverse (Item : in out Block; Drop : Integer) is
      Between : Wide_Block;
      Shift   : constant Positive := Cosine_Digits + Kept_Digits + Drop;
      Half    : constant Integer_64 := 2 ** (Shift - 1);

      function Bounded (Value : Integer_32) return Integer_64 is
        (Integer_64 (Integer_32'Max (-Largest, Integer_32'Min (Largest, Value))))
      with Inline;
   begin
      --  Down the columns.
      for X in 0 .. 7 loop
         if Item (8 + X) = 0 and then Item (16 + X) = 0 and then Item (24 + X) = 0 and then Item (32 + X) = 0
           and then Item (40 + X) = 0 and then Item (48 + X) = 0 and then Item (56 + X) = 0
         then
            declare
               Same : constant Integer_64 :=
                 (if Item (X) = 0 then 0
                  else Lower (C4 * Bounded (Item (X)) + 2 ** (Cosine_Digits - Kept_Digits - 1),
                              Cosine_Digits - Kept_Digits));
            begin
               for Y in 0 .. 7 loop
                  Between (8 * Y + X) := Same;
               end loop;
            end;
         else
            declare
               F0 : constant Integer_64 := Bounded (Item (X));
               F1 : constant Integer_64 := Bounded (Item (8 + X));
               F2 : constant Integer_64 := Bounded (Item (16 + X));
               F3 : constant Integer_64 := Bounded (Item (24 + X));
               F4 : constant Integer_64 := Bounded (Item (32 + X));
               F5 : constant Integer_64 := Bounded (Item (40 + X));
               F6 : constant Integer_64 := Bounded (Item (48 + X));
               F7 : constant Integer_64 := Bounded (Item (56 + X));
               Up    : constant Integer_64 := C4 * (F0 + F4) + 2 ** (Cosine_Digits - Kept_Digits - 1);
               Down  : constant Integer_64 := C4 * (F0 - F4) + 2 ** (Cosine_Digits - Kept_Digits - 1);
               Outer : constant Integer_64 := C2 * F2 + C6 * F6;
               Inner : constant Integer_64 := C6 * F2 - C2 * F6;
               O0 : constant Integer_64 := C1 * F1 + C3 * F3 + C5 * F5 + C7 * F7;
               O1 : constant Integer_64 := C3 * F1 - C7 * F3 - C1 * F5 - C5 * F7;
               O2 : constant Integer_64 := C5 * F1 - C1 * F3 + C7 * F5 + C3 * F7;
               O3 : constant Integer_64 := C7 * F1 - C5 * F3 + C3 * F5 - C1 * F7;
            begin
               Between (X)      := Lower (Up + Outer + O0, Cosine_Digits - Kept_Digits);
               Between (56 + X) := Lower (Up + Outer - O0, Cosine_Digits - Kept_Digits);
               Between (8 + X)  := Lower (Down + Inner + O1, Cosine_Digits - Kept_Digits);
               Between (48 + X) := Lower (Down + Inner - O1, Cosine_Digits - Kept_Digits);
               Between (16 + X) := Lower (Down - Inner + O2, Cosine_Digits - Kept_Digits);
               Between (40 + X) := Lower (Down - Inner - O2, Cosine_Digits - Kept_Digits);
               Between (24 + X) := Lower (Up - Outer + O3, Cosine_Digits - Kept_Digits);
               Between (32 + X) := Lower (Up - Outer - O3, Cosine_Digits - Kept_Digits);
            end;
         end if;
      end loop;
      --  Along the rows.
      for Y in 0 .. 7 loop
         declare
            R  : constant Natural := 8 * Y;
            F0 : constant Integer_64 := Between (R);
            F1 : constant Integer_64 := Between (R + 1);
            F2 : constant Integer_64 := Between (R + 2);
            F3 : constant Integer_64 := Between (R + 3);
            F4 : constant Integer_64 := Between (R + 4);
            F5 : constant Integer_64 := Between (R + 5);
            F6 : constant Integer_64 := Between (R + 6);
            F7 : constant Integer_64 := Between (R + 7);
            Up    : constant Integer_64 := C4 * (F0 + F4) + Half;
            Down  : constant Integer_64 := C4 * (F0 - F4) + Half;
            Outer : constant Integer_64 := C2 * F2 + C6 * F6;
            Inner : constant Integer_64 := C6 * F2 - C2 * F6;
            O0 : constant Integer_64 := C1 * F1 + C3 * F3 + C5 * F5 + C7 * F7;
            O1 : constant Integer_64 := C3 * F1 - C7 * F3 - C1 * F5 - C5 * F7;
            O2 : constant Integer_64 := C5 * F1 - C1 * F3 + C7 * F5 + C3 * F7;
            O3 : constant Integer_64 := C7 * F1 - C5 * F3 + C3 * F5 - C1 * F7;

            --  No output is larger than eight coefficients, times 2 ** 8 at most.
            function Rounded (Value : Integer_64) return Integer_32 is
              (Integer_32 (Integer_64'Max (-(2 ** 31), Integer_64'Min (2 ** 31 - 1, Lower (Value, Shift)))))
            with Inline;
         begin
            Item (R)     := Rounded (Up + Outer + O0);
            Item (R + 7) := Rounded (Up + Outer - O0);
            Item (R + 1) := Rounded (Down + Inner + O1);
            Item (R + 6) := Rounded (Down + Inner - O1);
            Item (R + 2) := Rounded (Down - Inner + O2);
            Item (R + 5) := Rounded (Down - Inner - O2);
            Item (R + 3) := Rounded (Up - Outer + O3);
            Item (R + 4) := Rounded (Up - Outer - O3);
         end;
      end loop;
   end Inverse;

end Videolib.Internal.Fine_Transforms;
