with Interfaces;

package body Videolib.Internal.Codecs.WMV_Samples is

   use Interfaces;

   --  Sums of products do not fit 32 bits if the coefficients are not those of a picture.
   type Sum is new Integer_64;
   pragma Provide_Shift_Operators (Sum);
   type Work_Block is array (Natural range 0 .. 63) of Sum;

   function Confined (Value : Sum) return Difference is
     (Difference (Sum'Max (Sum (Difference'First), Sum'Min (Sum (Difference'Last), Value))));

   ---------------------------------------------------------------------------------------------------------------
   --  Version 7.

   --  sqrt (2) * cos (K * pi / 16) in 14 bits, number 4 one too small.
   S1 : constant := 22_725;
   S2 : constant := 21_407;
   S3 : constant := 19_266;
   S4 : constant := 16_383;
   S5 : constant := 12_873;
   S6 : constant := 8_867;
   S7 : constant := 4_520;

   procedure Eight_Points (Data : in out Work_Block; From : Natural; Step : Positive; Half : Sum; Shift : Natural) is
      A : constant array (Natural range 0 .. 7) of Sum := [for K in 0 .. 7 => Data (From + K * Step)];
      E0 : constant Sum := S4 * (A (0) + A (4)) + Half + S2 * A (2) + S6 * A (6);
      E1 : constant Sum := S4 * (A (0) - A (4)) + Half + S6 * A (2) - S2 * A (6);
      E2 : constant Sum := S4 * (A (0) - A (4)) + Half - S6 * A (2) + S2 * A (6);
      E3 : constant Sum := S4 * (A (0) + A (4)) + Half - S2 * A (2) - S6 * A (6);
      O0 : constant Sum := S1 * A (1) + S3 * A (3) + S5 * A (5) + S7 * A (7);
      O1 : constant Sum := S3 * A (1) - S7 * A (3) - S1 * A (5) - S5 * A (7);
      O2 : constant Sum := S5 * A (1) - S1 * A (3) + S7 * A (5) + S3 * A (7);
      O3 : constant Sum := S7 * A (1) - S5 * A (3) + S3 * A (5) - S1 * A (7);

      procedure Store (K : Natural; Even, Odd : Sum) is
      begin
         Data (From + K * Step) := Shift_Right_Arithmetic (Even + Odd, Shift);
         Data (From + (7 - K) * Step) := Shift_Right_Arithmetic (Even - Odd, Shift);
      end Store;
   begin
      Store (0, E0, O0);
      Store (1, E1, O1);
      Store (2, E2, O2);
      Store (3, E3, O3);
   end Eight_Points;

   --  C1, C2 and C3 are cos (pi / 8), sin (pi / 8) and sqrt (1 / 2) in the bits of the pass.
   procedure Four_Points
     (Data : in out Work_Block; From : Natural; Step : Positive; C1, C2, C3, Half : Sum; Shift : Natural)
   is
      A0 : constant Sum := Data (From);
      A1 : constant Sum := Data (From + Step);
      A2 : constant Sum := Data (From + 2 * Step);
      A3 : constant Sum := Data (From + 3 * Step);
      E0 : constant Sum := (A0 + A2) * C3 + Half;
      E1 : constant Sum := (A0 - A2) * C3 + Half;
      O0 : constant Sum := A1 * C1 + A3 * C2;
      O1 : constant Sum := A1 * C2 - A3 * C1;
   begin
      Data (From) := Shift_Right_Arithmetic (E0 + O0, Shift);
      Data (From + Step) := Shift_Right_Arithmetic (E1 + O1, Shift);
      Data (From + 2 * Step) := Shift_Right_Arithmetic (E1 - O1, Shift);
      Data (From + 3 * Step) := Shift_Right_Arithmetic (E0 - O0, Shift);
   end Four_Points;

   procedure Transform_Seven (Block : Coefficient_Block; Part : Shape; Result : in out Difference_Block) is
      Columns : constant Positive := (if Part in Whole | Wide then 8 else 4);
      Rows    : constant Positive := (if Part in Whole | Tall then 8 else 4);
      Data    : Work_Block := [for I in Block'Range => Sum (Block (I))];
   begin
      for Row in 0 .. Rows - 1 loop
         if Columns = 4 then
            Four_Points (Data, 8 * Row, 1, 30_274, 12_540, 23_170, 2 ** 10, 11);
         elsif (for all K in 8 * Row + 1 .. 8 * Row + 7 => Data (K) = 0) then
            Data (8 * Row .. 8 * Row + 7) := [others => 8 * Data (8 * Row)];
         else
            Eight_Points (Data, 8 * Row, 1, 2 ** 10, 11);
         end if;
         for K in 8 * Row .. 8 * Row + Columns - 1 loop
            Data (K) := Sum (Confined (Data (K)));
         end loop;
      end loop;
      for Column in 0 .. Columns - 1 loop
         if Rows = 4 then
            Four_Points (Data, Column, 8, 3_784, 1_567, 2_896, 2 ** 16, 17);
         else
            Eight_Points (Data, Column, 8, 32 * S4, 20);
         end if;
         for Row in 0 .. Rows - 1 loop
            Result (8 * Row + Column) := Confined (Data (8 * Row + Column));
         end loop;
      end loop;
   end Transform_Seven;

   ---------------------------------------------------------------------------------------------------------------
   --  Version 8.

   --  sqrt (2) * cos (K * pi / 16) in 11 bits; 181 / 256 is near sqrt (1 / 2).
   T1 : constant := 2_841;
   T2 : constant := 2_676;
   T3 : constant := 2_408;
   T4 : constant := 2_048;
   T5 : constant := 1_609;
   T6 : constant := 1_108;
   T7 : constant := 565;

   --  Early is dropped of the products already, Late in the end.
   procedure Pass
     (Data : in out Work_Block; From : Natural; Step : Positive; Early_Half : Sum; Early : Natural; Late : Positive)
   is
      function Cut (Value : Sum) return Sum is (Shift_Right_Arithmetic (Value + Early_Half, Early));
      function Part (K : Natural) return Sum is (Data (From + K * Step));

      P1 : constant Sum := Cut (T1 * Part (1) + T7 * Part (7));
      P7 : constant Sum := Cut (T7 * Part (1) - T1 * Part (7));
      P5 : constant Sum := Cut (T5 * Part (5) + T3 * Part (3));
      P3 : constant Sum := Cut (T3 * Part (5) - T5 * Part (3));
      P2 : constant Sum := Cut (T2 * Part (2) + T6 * Part (6));
      P6 : constant Sum := Cut (T6 * Part (2) - T2 * Part (6));
      P0 : constant Sum := Shift_Right_Arithmetic (T4 * (Part (0) + Part (4)), Early);
      P4 : constant Sum := Shift_Right_Arithmetic (T4 * (Part (0) - Part (4)), Early);
      R1 : constant Sum := Shift_Right_Arithmetic (181 * (P1 - P5 + P7 - P3) + 128, 8);
      R2 : constant Sum := Shift_Right_Arithmetic (181 * (P1 - P5 - P7 + P3) + 128, 8);

      procedure Store (K : Natural; Value : Sum) is
      begin
         Data (From + K * Step) :=
           Sum (Confined (Shift_Right_Arithmetic (Value + 2 ** (Late - 1), Late)));
      end Store;
   begin
      Store (0, P0 + P2 + P1 + P5);
      Store (1, P4 + P6 + R1);
      Store (2, P4 - P6 + R2);
      Store (3, P0 - P2 + P7 + P3);
      Store (4, P0 - P2 - P7 - P3);
      Store (5, P4 - P6 - R2);
      Store (6, P4 + P6 - R1);
      Store (7, P0 + P2 - P1 - P5);
   end Pass;

   procedure Transform_Eight (Block : Difference_Block; Result : out Difference_Block) is
      Data : Work_Block := [for I in Block'Range => Sum (Block (I))];
   begin
      for Row in 0 .. 7 loop
         Pass (Data, 8 * Row, 1, 0, 0, 8);
      end loop;
      for Column in 0 .. 7 loop
         Pass (Data, Column, 8, 4, 3, 14);
      end loop;
      Result := [for I in Data'Range => Difference (Data (I))];
   end Transform_Eight;

   procedure Add_Part
     (Block         : Difference_Block;
      Columns, Rows : Positive;
      Plane         : in out Pixel_Array;
      At_Sample     : Natural;
      Stride        : Positive) is
   begin
      for Row in 0 .. Rows - 1 loop
         for Column in 0 .. Columns - 1 loop
            declare
               P : Unsigned_8 renames Plane (At_Sample + Row * Stride + Column);
            begin
               P := Unsigned_8 (Term'Max (0, Term'Min (255, Term (P) + Block (8 * Row + Column))));
            end;
         end loop;
      end loop;
   end Add_Part;

   ---------------------------------------------------------------------------------------------------------------

   procedure Fetch_Fine
     (Source    : Pixel_Array;
      View      : Plane_View;
      X, Y      : Place;
      Quarters  : Natural;
      Half_Down : Boolean;
      Result    : in out Prediction)
   is
      --  One sample to the left and above, two to the right and below.
      type Window is array (Integer range -1 .. 17, Integer range -1 .. 17) of Integer range 0 .. 255;
      From, Right, Down : Window;

      function Sample (Column, Row : Integer) return Integer is
        (Integer (Source (View.Stride * Integer'Max (0, Integer'Min (View.Height - 1, Row))
                          + Integer'Max (0, Integer'Min (View.Width - 1, Column)))));

      --  Halfway between B and C.
      function Middle (A, B, C, D : Integer) return Integer is
        (Integer'Max (0, Integer'Min (255, Integer (Shift_Right_Arithmetic (Term (9 * (B + C) - A - D + 8), 4)))));

      function Mean (A, B : Integer) return Unsigned_8 is (Unsigned_8 ((A + B + 1) / 2));
   begin
      for Row in Window'Range (1) loop
         for Column in Window'Range (2) loop
            From (Row, Column) := Sample (X + Column, Y + Row);
         end loop;
      end loop;
      Right := From;
      if Quarters > 0 then
         for Row in Window'Range (1) loop
            for Column in 0 .. 15 loop
               Right (Row, Column) :=
                 Middle (From (Row, Column - 1), From (Row, Column), From (Row, Column + 1), From (Row, Column + 2));
            end loop;
         end loop;
      end if;
      --  A quarter to either side is the mean with the whole position there.
      declare
         Side : constant Natural := (if Quarters = 3 then 1 else 0);
      begin
         if Half_Down then
            Down := Right;
            for Row in 0 .. 15 loop
               for Column in 0 .. 15 loop
                  Down (Row, Column) :=
                    Middle (Right (Row - 1, Column), Right (Row, Column), Right (Row + 1, Column),
                            Right (Row + 2, Column));
                  Result (Row * Prediction_Stride + Column) :=
                    (if Quarters mod 2 = 0 then Unsigned_8 (Down (Row, Column))
                     else Mean (Down (Row, Column),
                                Middle (From (Row - 1, Column + Side), From (Row, Column + Side),
                                        From (Row + 1, Column + Side), From (Row + 2, Column + Side))));
               end loop;
            end loop;
         else
            for Row in 0 .. 15 loop
               for Column in 0 .. 15 loop
                  Result (Row * Prediction_Stride + Column) :=
                    (if Quarters mod 2 = 0 then Unsigned_8 (Right (Row, Column))
                     else Mean (Right (Row, Column), From (Row, Column + Side)));
               end loop;
            end loop;
         end if;
      end;
   end Fetch_Fine;

end Videolib.Internal.Codecs.WMV_Samples;
