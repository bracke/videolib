with Videolib.Internal.Codecs.AVC_Tables;

package body Videolib.Internal.Codecs.AVC_Layers is

   use AVC_Syntax;

   --  Beyond what conforming streams reach, and such that sixteen of them can be added up.
   Limit : constant := 2 ** 23;

   function Confined (Value : Integer_64) return Integer_32 is
     (Integer_32 (Integer_64'Max (-Limit, Integer_64'Min (Limit - 1, Value))));

   --  Value / 2 ** Bits, rounded down.
   function Down (Value : Integer_64; Bits : Natural) return Integer_64 is
     ((Value - Value mod 2 ** Bits) / 2 ** Bits);

   --  Level * Scale * 2 ** (QP / 6 - Bits), rounded: 8-321, 8-322, 8-336, 8-337, 8-356 and 8-357.
   function Scaled (Level : Integer_32; Scale : Natural; QP : QP_Value; Bits : Natural) return Integer_32 is
      Product : constant Integer_64 := Integer_64 (Level) * Integer_64 (Scale);
      Up      : constant Integer := QP / 6 - Bits;
   begin
      return
        (if Up >= 0 then Confined (Product * 2 ** Up) else Confined (Down (Product + 2 ** (-Up - 1), -Up)));
   end Scaled;

   ---------------
   -- Scales_Of --
   ---------------

   function Scales_Of (Sequence : Sequence_Parameters; Pictures : Picture_Parameters) return Scale_Set is
      Weights : constant Scaling_Lists := Active_Lists (Sequence, Pictures);
      type Small_Adjust is array (Natural range 0 .. 5, Natural range 0 .. 2) of Positive;
      Adjust_4x4 : constant Small_Adjust :=
        [[10, 16, 13], [11, 18, 14], [13, 20, 16], [14, 23, 18], [16, 25, 20], [18, 29, 23]];
      type Large_Adjust is array (Natural range 0 .. 5, Natural range 0 .. 5) of Positive;
      Adjust_8x8 : constant Large_Adjust :=
        [[20, 18, 32, 19, 25, 24], [22, 19, 35, 21, 28, 26], [26, 23, 42, 24, 33, 31], [28, 25, 45, 26, 35, 33],
         [32, 28, 51, 30, 40, 38], [36, 32, 58, 34, 46, 43]];
      I, J, Class : Natural;
   begin
      return Result : Scale_Set do
         for K in 0 .. 15 loop
            I := AVC_Tables.Zig_Zag_4x4 (K) / 4;
            J := AVC_Tables.Zig_Zag_4x4 (K) mod 4;
            Class :=
              (if I mod 2 = 0 and then J mod 2 = 0 then 0 elsif I mod 2 = 1 and then J mod 2 = 1 then 1 else 2);
            for List in Result.Small'Range (1) loop
               for M in Result.Small'Range (2) loop
                  Result.Small (List, M, 4 * I + J) := Weights (List) (K) * Adjust_4x4 (M, Class);
               end loop;
            end loop;
         end loop;
         for K in 0 .. 63 loop
            I := AVC_Tables.Zig_Zag_8x8 (K) / 8;
            J := AVC_Tables.Zig_Zag_8x8 (K) mod 8;
            Class :=
              (if I mod 4 = 0 and then J mod 4 = 0 then 0
               elsif I mod 2 = 1 and then J mod 2 = 1 then 1
               elsif I mod 4 = 2 and then J mod 4 = 2 then 2
               elsif (I mod 4 = 0 and then J mod 2 = 1) or else (I mod 2 = 1 and then J mod 4 = 0) then 3
               elsif (I mod 4 = 0 and then J mod 4 = 2) or else (I mod 4 = 2 and then J mod 4 = 0) then 4
               else 5);
            for List in Result.Large'Range (1) loop
               for M in Result.Large'Range (2) loop
                  Result.Large (List, M, 8 * I + J) := Weights (6 + List) (K) * Adjust_8x8 (M, Class);
               end loop;
            end loop;
         end loop;
      end return;
   end Scales_Of;

   --  The plane that a value belongs to.
   function Plane_Of (Index : Value_Index) return Plane_Index is
     (if Index < 256 then 0 elsif Index < 320 then 1 else 2);

   -------------
   -- Rescale --
   -------------

   procedure Rescale (Levels : in out Value_Set; Before, Now : QP_Set) is
      --  Table F-6.
      Factors : constant array (Natural range 0 .. 5) of Integer_64 := [8, 9, 10, 11, 13, 14];
      Step    : Natural;
   begin
      for K in Levels'Range loop
         if Levels (K) /= 0 then
            Step := Before (Plane_Of (K)) - Now (Plane_Of (K)) + 54;
            Levels (K) := Confined (Down (Factors (Step mod 6) * Integer_64 (Levels (K)) * 2 ** (Step / 6), 12));
         end if;
      end loop;
   end Rescale;

   ------------
   -- Refine --
   ------------

   procedure Refine
     (Levels           : in out Value_Set;
      Values           : in out Value_Set;
      Sent             : Value_Set;
      Kind             : Transform_Kind;
      Intra            : Boolean;
      QP               : QP_Set;
      Scales           : Scale_Set;
      Refines          : Boolean;
      Level_Prediction : Boolean;
      Base_Mode        : Boolean)
   is
      Group : constant Natural := (if Intra then 0 else 3);

      --  Join one level to what is there. Scaled is a function of the sum of levels or of the level alone.
      procedure Join (K : Value_Index; Scale : Natural; Q : QP_Value; Bits : Natural) is
      begin
         Levels (K) := Confined (Integer_64 (Levels (K)) + Integer_64 (Sent (K)));
         if Levels (K) /= 0 then
            Values (K) :=
              Confined (Integer_64 (Values (K)) + Integer_64 (Scaled (Levels (K), Scale, Q, Bits)));
         end if;
      end Join;

      --  The DC coefficients of an Intra_16x16 macroblock (8.5.10), one of each block.
      procedure Join_DC is
         D, S : array (Natural range 0 .. 15) of Integer_32;
         P, Q : Integer_32;
      begin
         for B in D'Range loop
            Levels (16 * B) := Confined (Integer_64 (Levels (16 * B)) + Integer_64 (Sent (16 * B)));
            D (B) := Levels (16 * B);
         end loop;
         for I in 0 .. 3 loop
            P := D (4 * I) + D (4 * I + 1);
            Q := D (4 * I + 2) + D (4 * I + 3);
            S (4 * I) := P + Q;
            S (4 * I + 1) := P - Q;
            P := D (4 * I) - D (4 * I + 1);
            Q := D (4 * I + 2) - D (4 * I + 3);
            S (4 * I + 2) := P - Q;
            S (4 * I + 3) := P + Q;
         end loop;
         for J in 0 .. 3 loop
            P := S (J) + S (4 + J);
            Q := S (8 + J) + S (12 + J);
            D (J) := P + Q;
            D (4 + J) := P - Q;
            P := S (J) - S (4 + J);
            Q := S (8 + J) - S (12 + J);
            D (8 + J) := P - Q;
            D (12 + J) := P + Q;
         end loop;
         for B in D'Range loop
            Values (16 * B) := Scaled (D (B), Scales.Small (Group, QP (0) mod 6, 0), QP (0), 6);
         end loop;
      end Join_DC;
   begin
      if not Refines then
         Levels := [others => 0];
         Values := [others => 0];
      end if;
      if Kind = Of_PCM then
         if not Base_Mode then
            Levels := [others => 0];
            Values := Sent;
         end if;
         return;
      elsif Level_Prediction then
         Values := [others => 0];
      else
         Levels := [others => 0];
      end if;

      if Kind = Of_8x8 then
         for K in 0 .. 255 loop
            Join (K, Scales.Large (Boolean'Pos (not Intra), QP (0) mod 6, K mod 64), QP (0), 6);
         end loop;
      else
         if Kind = Of_16x16 then
            Join_DC;
         end if;
         for K in 0 .. 255 loop
            if Kind = Of_4x4 or else K mod 16 > 0 then
               Join (K, Scales.Small (Group, QP (0) mod 6, K mod 16), QP (0), 4);
            end if;
         end loop;
      end if;
      for K in 256 .. Value_Index'Last loop
         declare
            P     : constant Plane_Index := Plane_Of (K);
            Scale : constant Natural := Scales.Small (Group + P, QP (P) mod 6, K mod 16);
         begin
            --  F-161: the DC coefficients are not divided yet.
            Join (K, Scale, QP (P), (if K mod 16 = 0 then 0 else 4));
         end;
      end loop;
   end Refine;

   ---------------
   -- Transform --
   ---------------

   procedure Transform (Values : Value_Set; Kind : Transform_Kind; Result : out Residual_Set) is

      function Half (Value : Integer_32) return Integer_32 is ((Value - Value mod 2) / 2);
      function Quarter (Value : Integer_32) return Integer_32 is ((Value - Value mod 4) / 4);
      function Rounded (Value : Integer_32) return Integer_32 is ((Value + 32 - (Value + 32) mod 64) / 64);

      subtype Block_4x4 is Value_List (0 .. 15);
      subtype Block_8x8 is Value_List (0 .. 63);

      --  8.5.12.2, with the lines of the result Stride apart.
      procedure Put_4x4 (Source : Block_4x4; First : Value_Index; Stride : Positive) is
         D : Block_4x4 := Source;
         E0, E1, E2, E3 : Integer_32;
      begin
         if Source = [Source'Range => 0] then
            for I in 0 .. 3 loop
               for J in 0 .. 3 loop
                  Result (First + I * Stride + J) := 0;
               end loop;
            end loop;
            return;
         end if;
         for I in 0 .. 3 loop
            E0 := D (4 * I) + D (4 * I + 2);
            E1 := D (4 * I) - D (4 * I + 2);
            E2 := Half (D (4 * I + 1)) - D (4 * I + 3);
            E3 := D (4 * I + 1) + Half (D (4 * I + 3));
            D (4 * I) := E0 + E3;
            D (4 * I + 1) := E1 + E2;
            D (4 * I + 2) := E1 - E2;
            D (4 * I + 3) := E0 - E3;
         end loop;
         for J in 0 .. 3 loop
            E0 := D (J) + D (8 + J);
            E1 := D (J) - D (8 + J);
            E2 := Half (D (4 + J)) - D (12 + J);
            E3 := D (4 + J) + Half (D (12 + J));
            Result (First + J) := Rounded (E0 + E3);
            Result (First + Stride + J) := Rounded (E1 + E2);
            Result (First + 2 * Stride + J) := Rounded (E1 - E2);
            Result (First + 3 * Stride + J) := Rounded (E0 - E3);
         end loop;
      end Put_4x4;

      --  8.5.13.2, for luma.
      procedure Put_8x8 (Source : Block_8x8; First : Value_Index) is
         D : Block_8x8 := Source;

         procedure Turn (From : Natural; Step : Positive) is
            I : array (Natural range 0 .. 7) of Integer_32;
            A, B : array (Natural range 0 .. 7) of Integer_32;
         begin
            for K in I'Range loop
               I (K) := D (From + K * Step);
            end loop;
            A := [I (0) + I (4),
                  I (5) - I (3) - I (7) - Half (I (7)),
                  I (0) - I (4),
                  I (1) + I (7) - I (3) - Half (I (3)),
                  Half (I (2)) - I (6),
                  I (7) - I (1) + I (5) + Half (I (5)),
                  I (2) + Half (I (6)),
                  I (3) + I (5) + I (1) + Half (I (1))];
            B := [A (0) + A (6),
                  A (1) + Quarter (A (7)),
                  A (2) + A (4),
                  A (3) + Quarter (A (5)),
                  A (2) - A (4),
                  Quarter (A (3)) - A (5),
                  A (0) - A (6),
                  A (7) - Quarter (A (1))];
            for K in 0 .. 3 loop
               D (From + K * Step) := B (2 * K) + B (7 - 2 * K);
               D (From + (7 - K) * Step) := B (2 * K) - B (7 - 2 * K);
            end loop;
         end Turn;
      begin
         for K in 0 .. 7 loop
            Turn (8 * K, 1);
         end loop;
         for K in 0 .. 7 loop
            Turn (K, 8);
         end loop;
         for Y in 0 .. 7 loop
            for X in 0 .. 7 loop
               Result (First + 16 * Y + X) := Rounded (D (8 * Y + X));
            end loop;
         end loop;
      end Put_8x8;
   begin
      if Kind = Of_PCM then
         Result := Values;
         return;
      elsif Kind = Of_8x8 then
         for Q in 0 .. 3 loop
            Put_8x8 (Block_8x8 (Values (64 * Q .. 64 * Q + 63)), 128 * (Q / 2) + 8 * (Q mod 2));
         end loop;
      else
         for B in 0 .. 15 loop
            Put_4x4 (Block_4x4 (Values (16 * B .. 16 * B + 15)), 64 * (B / 4) + 4 * (B mod 4), 16);
         end loop;
      end if;
      for P in 0 .. 1 loop
         declare
            First : constant Value_Index := 256 + 64 * P;
            C_0   : constant Integer_32 := Values (First);
            C_1   : constant Integer_32 := Values (First + 16);
            C_2   : constant Integer_32 := Values (First + 32);
            C_3   : constant Integer_32 := Values (First + 48);
            DC    : constant array (Natural range 0 .. 3) of Integer_32 :=
              [C_0 + C_1 + C_2 + C_3, C_0 - C_1 + C_2 - C_3, C_0 + C_1 - C_2 - C_3, C_0 - C_1 - C_2 + C_3];
            Block : Block_4x4;
         begin
            for B in DC'Range loop
               Block := Block_4x4 (Values (First + 16 * B .. First + 16 * B + 15));
               Block (0) := (DC (B) - DC (B) mod 32) / 32;
               Put_4x4 (Block, First + 32 * (B / 2) + 4 * (B mod 2), 8);
            end loop;
         end;
      end loop;
   end Transform;

end Videolib.Internal.Codecs.AVC_Layers;
