with Ada.Unchecked_Conversion;

package body Videolib.Internal.Encoders.AVC_Transforms is

   use AVC_Tables;
   use AVC_Writing;

   package Pixels renames AVC_Planes.Pixel_Samples;

   function Plain is new Ada.Unchecked_Conversion (Integer_32, Unsigned_32);
   function Signed is new Ada.Unchecked_Conversion (Unsigned_32, Integer_32);
   function Plain is new Ada.Unchecked_Conversion (Integer_64, Unsigned_64);
   function Signed is new Ada.Unchecked_Conversion (Unsigned_64, Integer_64);

   ---------------------------------------------------------------------------------------------------------------
   --  Factors. The scale that a decoder multiplies a level with (without the 16 of a flat list) is V of equations
   --  8-315 and 8-318; Reach is what the inverse basis function and the forward one of a place give together, and the
   --  factor of the quantiser follows from both.

   type Scales_4x4 is array (Natural range 0 .. 5, Natural range 0 .. 15) of Integer_32;
   type Scales_8x8 is array (Natural range 0 .. 5, Natural range 0 .. 63) of Integer_32;

   function Class_4x4 (Place : Natural) return Natural is
     (if (Place / 4) mod 2 = 0 and then Place mod 2 = 0 then 0
      elsif (Place / 4) mod 2 = 1 and then Place mod 2 = 1 then 1 else 2);

   function Class_8x8 (Place : Natural) return Natural is
      I : constant Natural := Place / 8;
      J : constant Natural := Place mod 8;
   begin
      return
        (if I mod 4 = 0 and then J mod 4 = 0 then 0
         elsif I mod 2 = 1 and then J mod 2 = 1 then 1
         elsif I mod 4 = 2 and then J mod 4 = 2 then 2
         elsif (I mod 4 = 0 and then J mod 2 = 1) or else (I mod 2 = 1 and then J mod 4 = 0) then 3
         elsif (I mod 4 = 0 and then J mod 4 = 2) or else (I mod 4 = 2 and then J mod 4 = 0) then 4
         else 5);
   end Class_8x8;

   type Small_Adjust is array (Natural range 0 .. 5, Natural range 0 .. 2) of Integer_32;
   Adjust_4x4 : constant Small_Adjust :=
     [[10, 16, 13], [11, 18, 14], [13, 20, 16], [14, 23, 18], [16, 25, 20], [18, 29, 23]];
   type Large_Adjust is array (Natural range 0 .. 5, Natural range 0 .. 5) of Integer_32;
   Adjust_8x8 : constant Large_Adjust :=
     [[20, 18, 32, 19, 25, 24], [22, 19, 35, 21, 28, 26], [26, 23, 42, 24, 33, 31], [28, 25, 45, 26, 35, 33],
      [32, 28, 51, 30, 40, 38], [36, 32, 58, 34, 46, 43]];

   Scale_Small : constant Scales_4x4 := [for M in 0 .. 5 => [for P in 0 .. 15 => Adjust_4x4 (M, Class_4x4 (P))]];
   Scale_Large : constant Scales_8x8 := [for M in 0 .. 5 => [for P in 0 .. 63 => Adjust_8x8 (M, Class_8x8 (P))]];

   --  4 times the squared length of the forward basis functions of 8 values: 8, 578 / 64 and 5.
   function Side_8 (K : Natural) return Integer_64 is
     (if K mod 4 = 0 then 512 elsif K mod 2 = 1 then 578 else 320);   --  in 64ths

   --  2 ** 15 / (V * 16 * Reach / 64 / 16 ...): so that a level is Value * Factor / 2 ** (15 + QP / 6), and
   --  2 ** (16 + QP / 6) for 8x8 blocks.
   Reach_4x4 : constant array (Natural range 0 .. 2) of Integer_64 := [16, 25, 20];

   function Rounded (A, B : Integer_64) return Integer_32 is (Integer_32 ((A + B / 2) / B));

   Factor_Small : constant Scales_4x4 :=
     [for M in 0 .. 5 => [for P in 0 .. 15 =>
        Rounded (2 ** 21, Integer_64 (Scale_Small (M, P)) * Reach_4x4 (Class_4x4 (P)))]];
   --  The scale of 8x8 blocks counts a quarter, and Side_8 ** 2 is 2 ** 12 times the reach.
   Factor_Large : constant Scales_8x8 :=
     [for M in 0 .. 5 => [for P in 0 .. 63 =>
        Rounded (2 ** 36, Integer_64 (Scale_Large (M, P)) * Side_8 (P / 8) * Side_8 (P mod 8))]];

   --  What a coefficient's error of 1 / 64 adds to the squared error of the samples, in units of 2 ** -24.
   Weight_4x4 : constant array (Natural range 0 .. 2) of Integer_64 := [256, 41, 102];
   type Weights is array (Natural range 0 .. 63) of Integer_64;
   Weight_8x8 : constant Weights :=
     [for P in 0 .. 63 => (2 ** 24 + Side_8 (P / 8) * Side_8 (P mod 8) / 2) / (Side_8 (P / 8) * Side_8 (P mod 8))];

   ---------------------------------------------------------------------------------------------------------------

   procedure Forward_4x4
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Into : out Small_Block)
   is
      T : Small_Block;
      S_0, S_1, D_0, D_1 : Integer_32;
   begin
      for Y in 0 .. 3 loop
         declare
            P : constant Pixel_Array (0 .. 3) := A (At_A + Y * Stride_A .. At_A + Y * Stride_A + 3);
            Q : constant Pixel_Array (0 .. 3) := B (At_B + Y * Stride_B .. At_B + Y * Stride_B + 3);

            function D (X : Natural) return Integer_32 is (Integer_32 (P (X)) - Integer_32 (Q (X)));
         begin
            S_0 := D (0) + D (3);
            S_1 := D (1) + D (2);
            D_0 := D (0) - D (3);
            D_1 := D (1) - D (2);
            T (4 * Y) := S_0 + S_1;
            T (4 * Y + 1) := 2 * D_0 + D_1;
            T (4 * Y + 2) := S_0 - S_1;
            T (4 * Y + 3) := D_0 - 2 * D_1;
         end;
      end loop;
      for X in 0 .. 3 loop
         S_0 := T (X) + T (12 + X);
         S_1 := T (4 + X) + T (8 + X);
         D_0 := T (X) - T (12 + X);
         D_1 := T (4 + X) - T (8 + X);
         Into (X) := S_0 + S_1;
         Into (4 + X) := 2 * D_0 + D_1;
         Into (8 + X) := S_0 - S_1;
         Into (12 + X) := D_0 - 2 * D_1;
      end loop;
   end Forward_4x4;

   --  V / 2 ** By, rounded down.
   function Down (V : Integer_32; By : Natural) return Integer_32 is (Signed (Shift_Right_Arithmetic (Plain (V), By)))
     with Inline_Always;
   function Down (V : Integer_64; By : Natural) return Integer_64 is (Signed (Shift_Right_Arithmetic (Plain (V), By)));

   procedure Forward_8x8
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Into : out Large_Block)
   is
      T : Large_Block;

      procedure Turn (F, Step : Natural)
        with Inline_Always;

      procedure Turn (F, Step : Natural) is
         function V (K : Natural) return Integer_32 is (T (F + K * Step));
         S_07 : constant Integer_32 := V (0) + V (7);
         S_16 : constant Integer_32 := V (1) + V (6);
         S_25 : constant Integer_32 := V (2) + V (5);
         S_34 : constant Integer_32 := V (3) + V (4);
         D_07 : constant Integer_32 := V (0) - V (7);
         D_16 : constant Integer_32 := V (1) - V (6);
         D_25 : constant Integer_32 := V (2) - V (5);
         D_34 : constant Integer_32 := V (3) - V (4);
         A_0  : constant Integer_32 := S_07 + S_34;
         A_1  : constant Integer_32 := S_16 + S_25;
         A_2  : constant Integer_32 := S_07 - S_34;
         A_3  : constant Integer_32 := S_16 - S_25;
         A_4  : constant Integer_32 := D_16 + D_25 + (Down (D_07, 1) + D_07);
         A_5  : constant Integer_32 := D_07 - D_34 - (Down (D_25, 1) + D_25);
         A_6  : constant Integer_32 := D_07 + D_34 - (Down (D_16, 1) + D_16);
         A_7  : constant Integer_32 := D_16 - D_25 + (Down (D_34, 1) + D_34);
      begin
         T (F) := A_0 + A_1;
         T (F + Step) := A_4 + Down (A_7, 2);
         T (F + 2 * Step) := A_2 + Down (A_3, 1);
         T (F + 3 * Step) := A_5 + Down (A_6, 2);
         T (F + 4 * Step) := A_0 - A_1;
         T (F + 5 * Step) := A_6 - Down (A_5, 2);
         T (F + 6 * Step) := Down (A_2, 1) - A_3;
         T (F + 7 * Step) := Down (A_4, 2) - A_7;
      end Turn;
   begin
      for Y in 0 .. 7 loop
         declare
            P : constant Pixel_Array (0 .. 7) := A (At_A + Y * Stride_A .. At_A + Y * Stride_A + 7);
            Q : constant Pixel_Array (0 .. 7) := B (At_B + Y * Stride_B .. At_B + Y * Stride_B + 7);
         begin
            for X in 0 .. 7 loop
               T (8 * Y + X) := Integer_32 (P (X)) - Integer_32 (Q (X));
            end loop;
         end;
         Turn (8 * Y, 1);
      end loop;
      for X in 0 .. 7 loop
         Turn (X, 8);
      end loop;
      Into := T;
   end Forward_8x8;

   ---------------------------------------------------------------------------------------------------------------

   Most : constant := 2_047;

   function Signed (Size : Integer_64; Like : Integer_32) return Level is
     (Level (if Like < 0 then -Integer_64'Min (Size, Most) else Integer_64'Min (Size, Most)));

   --  Weigh levels. Sizes are the absolute coefficients in scanning order, times 64; Steps what a level of 1 stands
   --  for in the same units, and Near the levels nearest to them.
   type Long_Values is array (Natural range 0 .. 63) of Integer_64;

   procedure Weigh
     (Count    : Positive;
      Sizes, Steps, Weight, Near : Long_Values;
      Category : AVC_Entropy.Block_Category;
      Lambda   : Integer_64;
      Costs    : Bin_Costs;
      Chosen   : out Long_Values;
      Any      : out Boolean)
   is
      --  In units of 2 ** -12, as Lambda / 16 times 256ths of a bit is.
      function Error (K : Natural; Size : Integer_64) return Integer_64 is
         E : constant Integer_64 := Sizes (K) - Size * Steps (K);
      begin
         return E * E * Weight (K) / 2 ** 12;
      end Error;

      Base    : constant Context_Index := Level_Context (Category);
      Ones    : Natural := 0;
      Greater : Natural := 0;
      Last    : Integer := Count - 1;
      --  Of the blocks that end at a position or behind it: what lies behind, all without levels, and the sum of the
      --  chosen levels before.
      Zero_Cost   : Integer_64 := 0;
      Best_Last   : Integer := -1;
      Running     : Integer_64 := 0;
      Best        : Integer_64;
      Kept_Cost   : Long_Values;   --  of a position as one before the last
      Ended_Cost  : Long_Values;   --  of a position as the last
      Nothing     : Long_Values;
   begin
      Chosen := [others => 0];
      Any := False;
      while Last >= 0 and then Near (Last) = 0 loop
         Last := Last - 1;
      end loop;
      if Last < 0 then
         return;
      end if;
      for K in reverse 0 .. Last loop
         Nothing (K) := Error (K, 0);
         declare
            Is_End      : constant Boolean := K = Count - 1;
            Zero_Bits   : constant Natural := (if Is_End then 0 else Costs (Significant_Context (Category, K), 0));
            One_Bits    : constant Natural :=
              (if Is_End then 0
               else Costs (Significant_Context (Category, K), 1) + Costs (Last_Context (Category, K), 0));
            End_Bits    : constant Natural :=
              (if Is_End then 0
               else Costs (Significant_Context (Category, K), 1) + Costs (Last_Context (Category, K), 1));
            Lead        : constant Context_Index := Base + (if Greater > 0 then 0 else Natural'Min (4, 1 + Ones));
            Others_Context : constant Context_Index := Base + 5 + Natural'Min (4, Greater);
            Best_Here   : Integer_64 := Nothing (K) + Lambda * Integer_64 (Zero_Bits);
            This, Whole : Integer_64;
            Bits        : Natural;
         begin
            Ended_Cost (K) := Integer_64'Last / 4;
            if Near (K) > 0 then
               for Size in Integer_64'Max (1, Near (K) - 1) .. Near (K) loop
                  if Size = 1 then
                     Bits := Costs (Lead, 0) + One_Bit;
                  elsif Size < 15 then
                     Bits := Costs (Lead, 1) + One_Bit + Natural (Size - 2) * Costs (Others_Context, 1)
                       + Costs (Others_Context, 0);
                  else
                     Bits := Costs (Lead, 1) + One_Bit + 13 * Costs (Others_Context, 1)
                       + One_Bit * UE_Bits (Natural (Size - 15));
                  end if;
                  This := Error (K, Size) + Lambda * Integer_64 (Bits);
                  Whole := This + Lambda * Integer_64 (One_Bits);
                  if Whole < Best_Here then
                     Best_Here := Whole;
                     Chosen (K) := Size;
                  end if;
                  if This + Lambda * Integer_64 (End_Bits) < Ended_Cost (K) and then Chosen (K) = Size then
                     Ended_Cost (K) := This + Lambda * Integer_64 (End_Bits);
                  end if;
               end loop;
            end if;
            Kept_Cost (K) := Best_Here;
            if Chosen (K) = 1 then
               Ones := Ones + 1;
            elsif Chosen (K) > 1 then
               Greater := Greater + 1;
            end if;
         end;
      end loop;
      --  Where to end: nowhere at first.
      for K in 0 .. Last loop
         Zero_Cost := Zero_Cost + Nothing (K);
      end loop;
      Best := Zero_Cost;
      for K in 0 .. Last loop
         Zero_Cost := Zero_Cost - Nothing (K);
         if Chosen (K) > 0 and then Running + Ended_Cost (K) + Zero_Cost < Best then
            Best := Running + Ended_Cost (K) + Zero_Cost;
            Best_Last := K;
         end if;
         Running := Running + Kept_Cost (K);
      end loop;
      for K in Best_Last + 1 .. Last loop
         Chosen (K) := 0;
      end loop;
      Any := Best_Last >= 0;
   end Weigh;

   procedure Quantise_4x4
     (Block    : Small_Block;
      QP       : QP_Range;
      First    : Natural;
      Category : AVC_Entropy.Block_Category;
      How      : Choice;
      Costs    : Bin_Costs;
      Levels   : out Level_Array;
      Any      : out Boolean)
   is
      Shift : constant Natural := 15 + QP / 6;
      M     : constant Natural := QP mod 6;
      Start : constant Natural := Levels'First;
      Zone  : constant Integer_64 := 2 ** Shift / (if How.Thorough then 2 elsif How.Intra then 3 else 6);
      Near  : Long_Values := [others => 0];
      Size  : Integer_64;
   begin
      Levels := [others => 0];
      Any := False;
      for K in First .. 15 loop
         declare
            P : constant Natural := Zig_Zag_4x4 (K);
         begin
            Size := (Integer_64 (abs Block (P)) * Integer_64 (Factor_Small (M, P)) + Zone) / 2 ** Shift;
            if Size > 0 then
               Any := True;
               Near (K - First) := Size;
               Levels (Start + K) := Signed (Size, Block (P));
            end if;
         end;
      end loop;
      if Any and then How.Thorough then
         declare
            Sizes, Steps, Weight, Chosen : Long_Values;
         begin
            for K in First .. 15 loop
               declare
                  P : constant Natural := Zig_Zag_4x4 (K);
                  C : constant Natural := Class_4x4 (P);
               begin
                  Sizes (K - First) := 64 * Integer_64 (abs Block (P));
                  Steps (K - First) := Integer_64 (Scale_Small (M, P)) * 2 ** (QP / 6) * Reach_4x4 (C);
                  Weight (K - First) := Weight_4x4 (C);
               end;
            end loop;
            Weigh (16 - First, Sizes, Steps, Weight, Near, Category, How.Lambda, Costs, Chosen, Any);
            for K in First .. 15 loop
               Levels (Start + K) := Signed (Chosen (K - First), Block (Zig_Zag_4x4 (K)));
            end loop;
         end;
      end if;
   end Quantise_4x4;

   procedure Quantise_8x8
     (Block  : Large_Block;
      QP     : QP_Range;
      How    : Choice;
      Costs  : Bin_Costs;
      Levels : out Level_Array;
      Any    : out Boolean)
   is
      Shift : constant Natural := 16 + QP / 6;
      M     : constant Natural := QP mod 6;
      Start : constant Natural := Levels'First;
      Zone  : constant Integer_64 := 2 ** Shift / (if How.Thorough then 2 elsif How.Intra then 3 else 6);
      Near  : Long_Values := [others => 0];
      Size  : Integer_64;
   begin
      Levels := [others => 0];
      Any := False;
      for K in 0 .. 63 loop
         declare
            P : constant Natural := Zig_Zag_8x8 (K);
         begin
            Size := (Integer_64 (abs Block (P)) * Integer_64 (Factor_Large (M, P)) + Zone) / 2 ** Shift;
            if Size > 0 then
               Any := True;
               Near (K) := Size;
               Levels (Start + K) := Signed (Size, Block (P));
            end if;
         end;
      end loop;
      if Any and then How.Thorough then
         declare
            Sizes, Steps, Weight, Chosen : Long_Values;
         begin
            for K in 0 .. 63 loop
               declare
                  P : constant Natural := Zig_Zag_8x8 (K);
               begin
                  Sizes (K) := 64 * Integer_64 (abs Block (P));
                  Steps (K) :=
                    Integer_64 (Scale_Large (M, P)) * 2 ** (QP / 6) * Side_8 (P / 8) * Side_8 (P mod 8) / 2 ** 14;
                  Weight (K) := Weight_8x8 (P);
               end;
            end loop;
            Weigh (64, Sizes, Steps, Weight, Near, AVC_Entropy.Luma_8x8, How.Lambda, Costs, Chosen, Any);
            for K in 0 .. 63 loop
               Levels (Start + K) := Signed (Chosen (K), Block (Zig_Zag_8x8 (K)));
            end loop;
         end;
      end if;
   end Quantise_8x8;

   procedure Hadamard (V : in out Small_Block) is
      procedure Turn (A, B, C, D : Natural) is
         S_0 : constant Integer_32 := V (A) + V (B);
         S_1 : constant Integer_32 := V (C) + V (D);
         D_0 : constant Integer_32 := V (A) - V (B);
         D_1 : constant Integer_32 := V (C) - V (D);
      begin
         --  The rows of the matrix in the order of 8-320: ++++, ++--, +--+, +-+-.
         V (A) := S_0 + S_1;
         V (B) := S_0 - S_1;
         V (C) := D_0 - D_1;
         V (D) := D_0 + D_1;
      end Turn;
   begin
      for I in 0 .. 3 loop
         Turn (4 * I, 4 * I + 1, 4 * I + 2, 4 * I + 3);
      end loop;
      for J in 0 .. 3 loop
         Turn (J, 4 + J, 8 + J, 12 + J);
      end loop;
   end Hadamard;

   procedure Quantise_Luma_DC (Values : Small_Block; QP : QP_Range; Levels : out Level_Array; Any : out Boolean) is
      V     : Small_Block := Values;
      Shift : constant Natural := 16 + QP / 6;
      Size  : Integer_64;
   begin
      Hadamard (V);
      Any := False;
      for K in 0 .. 15 loop
         declare
            Value : constant Integer_32 := V (Zig_Zag_4x4 (K));
         begin
            --  The Hadamard transform halves its result.
            Size := ((Integer_64 (abs Value) + 1) / 2 * Integer_64 (Factor_Small (QP mod 6, 0)) + 2 ** Shift / 3)
              / 2 ** Shift;
            Levels (Levels'First + K) := Signed (Size, Value);
            Any := Any or else Size > 0;
         end;
      end loop;
   end Quantise_Luma_DC;

   function Turned (V : Quad) return Quad is
     [V (0) + V (1) + V (2) + V (3), V (0) - V (1) + V (2) - V (3),
      V (0) + V (1) - V (2) - V (3), V (0) - V (1) - V (2) + V (3)];

   procedure Quantise_Chroma_DC
     (Values : Quad; QP : QP_Range; Intra : Boolean; Levels : out Level_Array; Any : out Boolean)
   is
      V     : constant Quad := Turned (Values);
      Shift : constant Natural := 16 + QP / 6;
      Size  : Integer_64;
   begin
      Any := False;
      for K in Quad'Range loop
         Size := (Integer_64 (abs V (K)) * Integer_64 (Factor_Small (QP mod 6, 0))
                  + 2 ** Shift / (if Intra then 3 else 6)) / 2 ** Shift;
         Levels (Levels'First + K) := Signed (Size, V (K));
         Any := Any or else Size > 0;
      end loop;
   end Quantise_Chroma_DC;

   ---------------------------------------------------------------------------------------------------------------

   procedure Scale_4x4
     (Levels : Level_Array; QP : QP_Range; First : Natural; Into : in out Residual; At_First : Natural)
   is
      Up : constant Integer_32 := 2 ** (QP / 6);
   begin
      for K in First .. 15 loop
         if Levels (Levels'First + K) /= 0 then
            Into (At_First + Zig_Zag_4x4 (K)) := Pixels.Coefficient
              (Integer_32 (Levels (Levels'First + K)) * Scale_Small (QP mod 6, Zig_Zag_4x4 (K)) * Up);
         end if;
      end loop;
   end Scale_4x4;

   procedure Scale_8x8 (Levels : Level_Array; QP : QP_Range; Into : in out Residual; At_First : Natural) is
      Sixth : constant Natural := QP / 6;
      P     : Natural;
      V     : Integer_32;
   begin
      for K in 0 .. 63 loop
         if Levels (Levels'First + K) /= 0 then
            P := Zig_Zag_8x8 (K);
            V := Integer_32 (Levels (Levels'First + K)) * 16 * Scale_Large (QP mod 6, P);
            Into (At_First + P) := Pixels.Confined
              (Integer_64 (if Sixth >= 6 then V * 2 ** (Sixth - 6) else Down (V + 2 ** (5 - Sixth), 6 - Sixth)));
         end if;
      end loop;
   end Scale_8x8;

   procedure Scale_Luma_DC (Levels : Level_Array; QP : QP_Range; Into : out Small_Block) is
      Sixth : constant Natural := QP / 6;
      V     : Integer_64;
   begin
      for K in 0 .. 15 loop
         Into (Zig_Zag_4x4 (K)) := Integer_32 (Levels (Levels'First + K));
      end loop;
      Hadamard (Into);
      for W of Into loop
         V := Integer_64 (W) * 16 * Integer_64 (Scale_Small (QP mod 6, 0));
         W := Integer_32
           (Pixels.Confined
              (if Sixth >= 6 then V * 2 ** (Sixth - 6)
               else Down (V + 2 ** (5 - Sixth), 6 - Sixth)));
      end loop;
   end Scale_Luma_DC;

   procedure Scale_Chroma_DC (Levels : Level_Array; QP : QP_Range; Into : out Quad) is
      V : Quad;
   begin
      for K in Quad'Range loop
         V (K) := Integer_32 (Levels (Levels'First + K));
      end loop;
      V := Turned (V);
      for K in Quad'Range loop
         Into (K) := Integer_32
           (Pixels.Confined
              (Down
                 (Integer_64 (V (K)) * 16 * Integer_64 (Scale_Small (QP mod 6, 0)) * 2 ** (QP / 6), 5)));
      end loop;
   end Scale_Chroma_DC;

end Videolib.Internal.Encoders.AVC_Transforms;
