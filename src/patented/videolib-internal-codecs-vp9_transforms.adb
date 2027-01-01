with Ada.Unchecked_Conversion;
with Videolib.Internal.Codecs.VP9_Tables;

package body Videolib.Internal.Codecs.VP9_Transforms is

   use Interfaces;

   --  Arithmetic shift right: floor (X / 2 ** N).
   function Shift (X : Value; N : Natural) return Value is
     (if X >= 0 then X / 2 ** N else -((-X - 1) / 2 ** N) - 1)
   with Pre => N <= 62;

   function Round2 (X : Value; N : Natural) return Value is
     (if N = 0 then X else Shift (X + 2 ** (N - 1), N));

   --  The working arrays T and S of section 8.7.1, for one row or column of up to 32 values.
   type Vector is array (0 .. 31) of Value;

   --  round (16384 * cos (Angle * pi / 64)) (section 8.7.1.1), for Angle mod 128.
   function Cos64_Value (A : Natural) return Value is
   begin
      if A <= 32 then
         return Value (VP9_Tables.Cos64_Lookup (A));
      elsif A <= 64 then
         return -Value (VP9_Tables.Cos64_Lookup (64 - A));
      elsif A <= 96 then
         return -Value (VP9_Tables.Cos64_Lookup (A - 64));
      else
         return Value (VP9_Tables.Cos64_Lookup (128 - A));
      end if;
   end Cos64_Value;

   type Angle_Table is array (0 .. 127) of Value;

   function Make_Angles return Angle_Table is
     ([for A in 0 .. 127 => Cos64_Value (A)]);

   --  Cos64_Value of every angle, computed once.
   Angles : constant Angle_Table := Make_Angles;

   function Cos64 (Angle : Integer) return Value is (Angles (Angle mod 128))
   with Inline;

   function Sin64 (Angle : Integer) return Value is (Angles ((Angle - 32) mod 128))
   with Inline;

   --  The bit reversal of the low Bits bits of X, bit by bit.
   function Reversed (Bits : Natural; X : Natural) return Natural is
      Result : Natural := 0;
   begin
      for I in 0 .. Bits - 1 loop
         if (X / 2 ** I) mod 2 = 1 then
            Result := Result + 2 ** (Bits - 1 - I);
         end if;
      end loop;
      return Result;
   end Reversed;

   subtype Bit_Count is Natural range 1 .. 5;
   type Reversal_Table is array (Bit_Count, 0 .. 31) of Natural;

   function Make_Reversals return Reversal_Table is
     ([for Bits in Bit_Count => [for X in 0 .. 31 => (if X < 2 ** Bits then Reversed (Bits, X) else 0)]]);

   --  Reversed for every bit count and value, computed once.
   Reversals : constant Reversal_Table := Make_Reversals;

   function Brev (Bits : Natural; X : Natural) return Natural is (Reversals (Bits, X))
   with Inline, Pre => Bits in Bit_Count and then X < 2 ** Bits;

   --  Butterfly rotation B (A, B, Angle, Flip).
   procedure B (T : in out Vector; A, Bx : Natural; Angle : Integer; Flip : Boolean)
   with Inline;

   procedure B (T : in out Vector; A, Bx : Natural; Angle : Integer; Flip : Boolean) is
      X : constant Value := T (A) * Cos64 (Angle) - T (Bx) * Sin64 (Angle);
      Y : constant Value := T (A) * Sin64 (Angle) + T (Bx) * Cos64 (Angle);
   begin
      if Flip then
         T (A) := Round2 (Y, 14);
         T (Bx) := Round2 (X, 14);
      else
         T (A) := Round2 (X, 14);
         T (Bx) := Round2 (Y, 14);
      end if;
   end B;

   --  Hadamard rotation H (A, B, Flip).
   procedure H (T : in out Vector; A, Bx : Natural; Flip : Boolean)
   with Inline;

   procedure H (T : in out Vector; A, Bx : Natural; Flip : Boolean) is
      First  : constant Natural := (if Flip then Bx else A);
      Second : constant Natural := (if Flip then A else Bx);
      X      : constant Value := T (First);
      Y      : constant Value := T (Second);
   begin
      T (First) := X + Y;
      T (Second) := X - Y;
   end H;

   --  Butterfly rotation into the high precision array: SB (A, B, Angle, Flip).
   procedure SB (T : Vector; S : in out Vector; A, Bx : Natural; Angle : Integer; Flip : Boolean) is
      X : constant Value := T (A) * Cos64 (Angle) - T (Bx) * Sin64 (Angle);
      Y : constant Value := T (A) * Sin64 (Angle) + T (Bx) * Cos64 (Angle);
   begin
      if Flip then
         S (A) := Y;
         S (Bx) := X;
      else
         S (A) := X;
         S (Bx) := Y;
      end if;
   end SB;

   --  Hadamard rotation with rounding out of the high precision array: SH (A, B).
   procedure SH (T : in out Vector; S : Vector; A, Bx : Natural) is
   begin
      T (A) := Round2 (S (A) + S (Bx), 14);
      T (Bx) := Round2 (S (A) - S (Bx), 14);
   end SH;

   --  Inverse DCT array permutation (section 8.7.1.2).
   procedure DCT_Permute (T : in out Vector; N : Log2_Size) is
      Copy : constant Vector := T;
   begin
      for I in 0 .. 2 ** N - 1 loop
         T (I) := Copy (Brev (N, I));
      end loop;
   end DCT_Permute;

   --  Inverse DCT of the permuted array (section 8.7.1.3), as a network of the rotations B and H: over one row or
   --  column, or over several at once.
   generic
      type Values is private;
      with procedure B (T : in out Values; A, Bx : Natural; Angle : Integer; Flip : Boolean);
      with procedure H (T : in out Values; A, Bx : Natural; Flip : Boolean);
   procedure DCT_Network (T : in out Values; N : Log2_Size);

   procedure DCT_Network (T : in out Values; N : Log2_Size) is
      N0 : constant Natural := 2 ** N;
      N1 : constant Natural := 2 ** (N - 1);
      N2 : constant Natural := 2 ** (N - 2);
      N3 : constant Natural := (if N >= 3 then 2 ** (N - 3) else 0);
   begin
      if N = 2 then
         B (T, 0, 1, 16, True);
      else
         DCT_Network (T, N - 1);
      end if;
      for I in 0 .. N2 - 1 loop
         B (T, N1 + I, N0 - 1 - I, 32 - Brev (5, N1 + I), False);
      end loop;
      if N >= 3 then
         for I in 0 .. N3 - 1 loop
            for J in 0 .. 1 loop
               H (T, N1 + 4 * I + 2 * J, N1 + 1 + 4 * I + 2 * J, J = 1);
            end loop;
         end loop;
      end if;
      if N = 5 then
         for I in 0 .. 1 loop
            for J in 0 .. 1 loop
               B (T, N0 - N + 3 - N2 * J - 4 * I, N1 + N - 4 + N2 * J + 4 * I, 28 - 16 * I + 56 * J, True);
            end loop;
         end loop;
         for I in 0 .. 1 loop
            for J in 0 .. 3 loop
               H (T, N1 + N3 * J + I, N1 + N2 - 5 + N3 * J - I, J mod 2 = 1);
            end loop;
         end loop;
      end if;
      if N >= 4 then
         for I in 0 .. (if N = 5 then 1 else 0) loop
            for J in 0 .. 1 loop
               B (T, N0 - N + 2 - I - N2 * J, N1 + N - 3 + I + N2 * J, 24 + 48 * J, True);
            end loop;
         end loop;
         for I in 0 .. 2 * N - 7 loop
            for J in 0 .. 1 loop
               H (T, N1 + N2 * J + I, N1 + N2 - 1 + N2 * J - I, J mod 2 = 1);
            end loop;
         end loop;
      end if;
      if N >= 3 then
         for I in 0 .. N3 - 1 loop
            B (T, N0 - N3 - 1 - I, N1 + N3 + I, 16, True);
         end loop;
      end if;
      for I in 0 .. N1 - 1 loop
         H (T, I, N0 - 1 - I, False);
      end loop;
   end DCT_Network;

   procedure Inverse_DCT is new DCT_Network (Vector, B, H);

   --  Inverse ADST input array permutation (section 8.7.1.4).
   procedure ADST_Input_Permute (T : in out Vector; N : Log2_Size) is
      Copy : constant Vector := T;
      N0   : constant Natural := 2 ** N;
   begin
      for I in 0 .. 2 ** (N - 1) - 1 loop
         T (2 * I) := Copy (N0 - 1 - 2 * I);
         T (2 * I + 1) := Copy (2 * I);
      end loop;
   end ADST_Input_Permute;

   --  Inverse ADST output array permutation (section 8.7.1.5), for N = 3 or 4.
   procedure ADST_Output_Permute (T : in out Vector; N : Log2_Size) is
      Copy : constant Vector := T;
   begin
      for A in 0 .. 1 loop
         for Bv in 0 .. 1 loop
            for C in 0 .. 1 loop
               if N = 4 then
                  for D in 0 .. 1 loop
                     T (8 * A + 4 * Bv + 2 * C + D) :=
                       Copy (8 * ((D + C) mod 2) + 4 * ((C + Bv) mod 2) + 2 * ((Bv + A) mod 2) + A);
                  end loop;
               else
                  T (4 * A + 2 * Bv + C) := Copy (4 * ((C + Bv) mod 2) + 2 * ((Bv + A) mod 2) + A);
               end if;
            end loop;
         end loop;
      end loop;
   end ADST_Output_Permute;

   Sinpi_1_9 : constant := 5283;
   Sinpi_2_9 : constant := 9929;
   Sinpi_3_9 : constant := 13377;
   Sinpi_4_9 : constant := 15212;

   --  Inverse ADST4 (section 8.7.1.6).
   procedure Inverse_ADST4 (T : in out Vector) is
      S0 : constant Value := Sinpi_1_9 * T (0);
      S1 : constant Value := Sinpi_2_9 * T (0);
      S2 : constant Value := Sinpi_3_9 * T (1);
      S3 : constant Value := Sinpi_4_9 * T (2);
      S4 : constant Value := Sinpi_1_9 * T (2);
      S5 : constant Value := Sinpi_2_9 * T (3);
      S6 : constant Value := Sinpi_4_9 * T (3);
      V  : constant Value := T (0) - T (2) + T (3);
      S7 : constant Value := Sinpi_3_9 * V;
      X0 : constant Value := S0 + S3 + S5;
      X1 : constant Value := S1 - S4 - S6;
      X2 : constant Value := S7;
      X3 : constant Value := S2;
   begin
      T (0) := Round2 (X0 + X3, 14);
      T (1) := Round2 (X1 + X3, 14);
      T (2) := Round2 (X2, 14);
      T (3) := Round2 (X0 + X1 - X3, 14);
   end Inverse_ADST4;

   --  Inverse ADST8 (section 8.7.1.7).
   procedure Inverse_ADST8 (T : in out Vector) is
      S : Vector := [others => 0];
   begin
      ADST_Input_Permute (T, 3);
      for I in 0 .. 3 loop
         SB (T, S, 2 * I, 1 + 2 * I, 30 - 8 * I, True);
      end loop;
      for I in 0 .. 3 loop
         SH (T, S, I, 4 + I);
      end loop;
      for I in 0 .. 1 loop
         SB (T, S, 4 + 3 * I, 5 + I, 24 - 16 * I, True);
      end loop;
      for I in 0 .. 1 loop
         SH (T, S, 4 + I, 6 + I);
      end loop;
      for I in 0 .. 1 loop
         H (T, I, 2 + I, False);
      end loop;
      for I in 0 .. 1 loop
         B (T, 2 + 4 * I, 3 + 4 * I, 16, True);
      end loop;
      ADST_Output_Permute (T, 3);
      for I in 0 .. 3 loop
         T (1 + 2 * I) := -T (1 + 2 * I);
      end loop;
   end Inverse_ADST8;

   --  Inverse ADST16 (section 8.7.1.8).
   procedure Inverse_ADST16 (T : in out Vector) is
      S : Vector := [others => 0];
   begin
      ADST_Input_Permute (T, 4);
      for I in 0 .. 7 loop
         SB (T, S, 2 * I, 1 + 2 * I, 31 - 4 * I, True);
      end loop;
      for I in 0 .. 7 loop
         SH (T, S, I, 8 + I);
      end loop;
      for I in 0 .. 3 loop
         SB (T, S, 8 + 2 * I, 9 + 2 * I, 28 - 16 * I, True);
      end loop;
      for I in 0 .. 3 loop
         SH (T, S, 8 + I, 12 + I);
      end loop;
      for I in 0 .. 3 loop
         H (T, I, 4 + I, False);
      end loop;
      for I in 0 .. 1 loop
         for J in 0 .. 1 loop
            SB (T, S, 4 + 8 * I + 3 * J, 5 + 8 * I + J, 24 - 16 * J, True);
         end loop;
      end loop;
      for I in 0 .. 1 loop
         for J in 0 .. 1 loop
            SH (T, S, 4 + 8 * J + I, 6 + 8 * J + I);
         end loop;
      end loop;
      for I in 0 .. 1 loop
         for J in 0 .. 1 loop
            H (T, 8 * J + I, 2 + 8 * J + I, False);
         end loop;
      end loop;
      for I in 0 .. 1 loop
         for J in 0 .. 1 loop
            B (T, 2 + 4 * J + 8 * I, 3 + 4 * J + 8 * I, 48 + 64 * ((I + J) mod 2), False);
         end loop;
      end loop;
      ADST_Output_Permute (T, 4);
      for I in 0 .. 1 loop
         for J in 0 .. 1 loop
            T (1 + 12 * J + 2 * I) := -T (1 + 12 * J + 2 * I);
         end loop;
      end loop;
   end Inverse_ADST16;

   procedure Inverse_ADST (T : in out Vector; N : Log2_Size) is
   begin
      case N is
         when 2 => Inverse_ADST4 (T);
         when 3 => Inverse_ADST8 (T);
         when 4 => Inverse_ADST16 (T);
         when 5 => raise Program_Error with "no 32-point ADST";
      end case;
   end Inverse_ADST;

   --  Inverse Walsh-Hadamard transform (section 8.7.1.10).
   procedure Inverse_WHT (T : in out Vector; Pre_Shift : Natural) is
      A : Value := Shift (T (0), Pre_Shift);
      C : Value := Shift (T (1), Pre_Shift);
      D : Value := Shift (T (2), Pre_Shift);
      Bv : Value := Shift (T (3), Pre_Shift);
      E : Value;
   begin
      A := A + C;
      D := D - Bv;
      E := Shift (A - D, 1);
      Bv := E - Bv;
      C := E - C;
      A := A - Bv;
      D := D + C;
      T (0) := A;
      T (1) := Bv;
      T (2) := C;
      T (3) := D;
   end Inverse_WHT;

   ---------------------------------------------------------------------------------------------------------------
   --  Eight columns at once, in 32 bits.

   subtype Lane is Natural range 0 .. 7;
   type Lanes is array (Lane) of Unsigned_32;
   type Lane_Vector is array (0 .. 31) of Lanes;

   function Signed is new Ada.Unchecked_Conversion (Unsigned_32, Integer_32);
   function Unsigned is new Ada.Unchecked_Conversion (Integer_32, Unsigned_32);

   --  The largest sum of the magnitudes of a column that is transformed in 32 bits. Every value inside the
   --  DCT network is a sum of the inputs times factors of at most sqrt (2) ** 5 < 5.66: a rotation keeps the length
   --  of a pair of values and a Hadamard step multiplies it by sqrt (2), and at most five of those follow each
   --  other. The roundings add less than 100. No value therefore exceeds 85_000, and no product sum
   --  85_000 * sqrt (2) * 2 ** 14 + 2 ** 13 < 2 ** 31.
   Column_Limit : constant := 15_000;

   function Rotated (X, Y : Lanes; By_X, By_Y : Unsigned_32) return Lanes
   with Inline_Always;

   function Rotated (X, Y : Lanes; By_X, By_Y : Unsigned_32) return Lanes is
   begin
      return Result : Lanes do
         for I in Lane loop
            pragma Loop_Optimize (No_Unroll, Vector);
            Result (I) := Shift_Right_Arithmetic (X (I) * By_X + Y (I) * By_Y + 2 ** 13, 14);
         end loop;
      end return;
   end Rotated;

   function Sum (X, Y : Lanes) return Lanes
   with Inline_Always;

   function Sum (X, Y : Lanes) return Lanes is
   begin
      return Result : Lanes do
         for I in Lane loop
            pragma Loop_Optimize (No_Unroll, Vector);
            Result (I) := X (I) + Y (I);
         end loop;
      end return;
   end Sum;

   function Difference (X, Y : Lanes) return Lanes
   with Inline_Always;

   function Difference (X, Y : Lanes) return Lanes is
   begin
      return Result : Lanes do
         for I in Lane loop
            pragma Loop_Optimize (No_Unroll, Vector);
            Result (I) := X (I) - Y (I);
         end loop;
      end return;
   end Difference;

   procedure B (T : in out Lane_Vector; A, Bx : Natural; Angle : Integer; Flip : Boolean)
   with Inline;

   procedure B (T : in out Lane_Vector; A, Bx : Natural; Angle : Integer; Flip : Boolean) is
      Cos : constant Unsigned_32 := Unsigned (Integer_32 (Cos64 (Angle)));
      Sin : constant Unsigned_32 := Unsigned (Integer_32 (Sin64 (Angle)));
      X   : constant Lanes := Rotated (T (A), T (Bx), Cos, 0 - Sin);
      Y   : constant Lanes := Rotated (T (A), T (Bx), Sin, Cos);
   begin
      T (A) := (if Flip then Y else X);
      T (Bx) := (if Flip then X else Y);
   end B;

   procedure H (T : in out Lane_Vector; A, Bx : Natural; Flip : Boolean)
   with Inline;

   procedure H (T : in out Lane_Vector; A, Bx : Natural; Flip : Boolean) is
      First  : constant Natural := (if Flip then Bx else A);
      Second : constant Natural := (if Flip then A else Bx);
      X      : constant Lanes := T (First);
      Y      : constant Lanes := T (Second);
   begin
      T (First) := Sum (X, Y);
      T (Second) := Difference (X, Y);
   end H;

   procedure Inverse_DCT is new DCT_Network (Lane_Vector, B, H);

   subtype Eight is Pixel_Array (Lane);

   --  Samples plus the residue Round2 (Values, Bits), clamped to a byte.
   function Added (Samples : Eight; Values : Lanes; Bits : Positive) return Eight
   with Inline_Always;

   function Added (Samples : Eight; Values : Lanes; Bits : Positive) return Eight is
      Half : constant Unsigned_32 := Shift_Left (1, Bits - 1);
   begin
      return Result : Eight do
         for I in Lane loop
            pragma Loop_Optimize (No_Unroll, Vector);
            Result (I) :=
              Unsigned_8
                (Unsigned
                   (Integer_32'Min
                      (Integer_32'Max
                         (Signed (Unsigned_32 (Samples (I)) + Shift_Right_Arithmetic (Values (I) + Half, Bits)), 0),
                       255))
                 and 255);
         end loop;
      end return;
   end Added;

   --  Add one line of residues to Count (4 or 8) samples from First on.
   procedure Add_Line
     (Pixels : in out Pixel_Array;
      First  : Natural;
      Count  : Positive;
      Values : Lanes;
      Bits   : Positive;
      Top    : Integer_32)
   with Inline;

   procedure Add_Line
     (Pixels : in out Pixel_Array;
      First  : Natural;
      Count  : Positive;
      Values : Lanes;
      Bits   : Positive;
      Top    : Integer_32)
   is
      pragma Unreferenced (Top);
   begin
      if Count = 8 then
         Pixels (First .. First + 7) := Added (Pixels (First .. First + 7), Values, Bits);
      else
         declare
            Line : Eight := [others => 0];
         begin
            Line (0 .. 3) := Pixels (First .. First + 3);
            Line := Added (Line, Values, Bits);
            Pixels (First .. First + 3) := Line (0 .. 3);
         end;
      end if;
   end Add_Line;

   --  The row transforms of the first Rows rows; the others are zero.
   procedure Transform_Rows
     (Coefficients : in out Block;
      Log2         : Log2_Size;
      Kind         : Transform_Type;
      Lossless     : Boolean;
      Rows         : Positive)
   is
      N0 : constant Natural := 2 ** Log2;
      T  : Vector := [others => 0];
   begin
      --  Rows: DCT for DCT_DCT and ADST_DCT, ADST otherwise. A row of zeros stays zeros under every row
      --  transform (each output is a sum of products of the inputs, rounded: Round2 (0, N) = 0), so it is
      --  skipped.
      for I in 0 .. Rows - 1 loop
         for J in 0 .. N0 - 1 loop
            T (J) := Coefficients (I * N0 + J);
         end loop;
         if (for all J in 0 .. N0 - 1 => T (J) = 0) then
            null;
         elsif Lossless then
            Inverse_WHT (T, 2);
         elsif Kind in DCT_DCT | ADST_DCT then
            DCT_Permute (T, Log2);
            Inverse_DCT (T, Log2);
         else
            Inverse_ADST (T, Log2);
         end if;
         for J in 0 .. N0 - 1 loop
            Coefficients (I * N0 + J) := T (J);
         end loop;
      end loop;
   end Transform_Rows;

   --  The column transforms and the final rounding.
   procedure Transform_Columns
     (Coefficients : in out Block;
      Log2         : Log2_Size;
      Kind         : Transform_Type;
      Lossless     : Boolean)
   is
      N0 : constant Natural := 2 ** Log2;
      T  : Vector := [others => 0];
   begin
      --  Columns: DCT for DCT_DCT and DCT_ADST, ADST otherwise.
      for J in 0 .. N0 - 1 loop
         for I in 0 .. N0 - 1 loop
            T (I) := Coefficients (I * N0 + J);
         end loop;
         if Lossless then
            Inverse_WHT (T, 0);
         elsif Kind in DCT_DCT | DCT_ADST then
            DCT_Permute (T, Log2);
            Inverse_DCT (T, Log2);
         else
            Inverse_ADST (T, Log2);
         end if;
         for I in 0 .. N0 - 1 loop
            Coefficients (I * N0 + J) := (if Lossless then T (I) else Round2 (T (I), Natural'Min (6, Log2 + 2)));
         end loop;
      end loop;
   end Transform_Columns;

   --  Add one line of residues to Count (4 or 8) samples of Depth bits from First on.
   procedure Add_Line
     (Pixels : in out Deep_Array;
      First  : Natural;
      Count  : Positive;
      Values : Lanes;
      Bits   : Positive;
      Top    : Integer_32)
   with Inline;

   procedure Add_Line
     (Pixels : in out Deep_Array;
      First  : Natural;
      Count  : Positive;
      Values : Lanes;
      Bits   : Positive;
      Top    : Integer_32)
   is
      Half : constant Unsigned_32 := Shift_Left (1, Bits - 1);
   begin
      for I in 0 .. Count - 1 loop
         Pixels (First + I) :=
           Unsigned_16
             (Integer_32'Min
                (Integer_32'Max
                   (Signed (Unsigned_32 (Pixels (First + I)) + Shift_Right_Arithmetic (Values (I) + Half, Bits)), 0),
                 Top));
      end loop;
   end Add_Line;

   --  The whole process for either type of sample; Top is the largest value of one.
   generic
      type Sample is mod <>;
      type Sample_Array is array (Natural range <>) of Sample;
      with procedure Add_Line
        (Pixels : in out Sample_Array;
         First  : Natural;
         Count  : Positive;
         Values : Lanes;
         Bits   : Positive;
         Top    : Integer_32);
   procedure Add_Inverse_Of
     (Coefficients : in out Block;
      Log2         : Log2_Size;
      Kind         : Transform_Type;
      Lossless     : Boolean;
      Rows         : Positive;
      Pixels       : in out Sample_Array;
      First        : Natural;
      Stride       : Positive;
      Top          : Integer_32);

   procedure Add_Inverse_Of
     (Coefficients : in out Block;
      Log2         : Log2_Size;
      Kind         : Transform_Type;
      Lossless     : Boolean;
      Rows         : Positive;
      Pixels       : in out Sample_Array;
      First        : Natural;
      Stride       : Positive;
      Top          : Integer_32)
   is
      N0    : constant Natural := 2 ** Log2;
      Count : constant Positive := Natural'Min (8, N0);
      Bits  : constant Positive := Natural'Min (6, Log2 + 2);

      --  A bound of the sum of the magnitudes of every column.
      function Column_Sum return Value is
         Total, Largest : Value := 0;
      begin
         for I in 0 .. Rows - 1 loop
            Largest := 0;
            for J in 0 .. N0 - 1 loop
               Largest := Value'Max (Largest, abs Coefficients (I * N0 + J));
            end loop;
            Total := Total + Largest;
         end loop;
         return Total;
      end Column_Sum;
   begin
      if not Lossless and then Kind = DCT_DCT and then Rows = 1
        and then (for all J in 1 .. N0 - 1 => Coefficients (J) = 0)
      then
         --  A lone first coefficient gives one value in all places: the network only multiplies it by
         --  cos (pi / 4) in each direction and adds zeros to it.
         declare
            Line  : constant Value := Round2 (Coefficients (0) * Cos64 (16), 14);
            Flat  : constant Value := Round2 (Line * Cos64 (16), 14);
            --  A residue beyond the largest sample clamps every sample just as that one does.
            Bound : constant Value := (Value (Top) + 1) * 2 ** Bits;
            Same  : constant Lanes :=
              [others => Unsigned (Integer_32 (Value'Max (-Bound, Value'Min (Bound, Flat))))];
         begin
            for I in 0 .. N0 - 1 loop
               for Part in 0 .. N0 / Count - 1 loop
                  Add_Line (Pixels, First + I * Stride + Part * Count, Count, Same, Bits, Top);
               end loop;
            end loop;
         end;
         return;
      end if;

      Transform_Rows (Coefficients, Log2, Kind, Lossless, Rows);
      if not Lossless and then Kind in DCT_DCT | DCT_ADST and then Column_Sum <= Column_Limit then
         for Part in 0 .. N0 / Count - 1 loop
            declare
               T : Lane_Vector;
            begin
               --  The columns in the order of the inverse DCT array permutation.
               for I in 0 .. N0 - 1 loop
                  declare
                     Row  : constant Natural := Brev (Log2, I);
                     Line : Lanes := [others => 0];
                  begin
                     if Row < Rows then
                        for J in 0 .. Count - 1 loop
                           Line (J) := Unsigned (Integer_32 (Coefficients (Row * N0 + Part * Count + J)));
                        end loop;
                     end if;
                     T (I) := Line;
                  end;
               end loop;
               Inverse_DCT (T, Log2);
               for I in 0 .. N0 - 1 loop
                  Add_Line (Pixels, First + I * Stride + Part * Count, Count, T (I), Bits, Top);
               end loop;
            end;
         end loop;
         return;
      end if;

      Transform_Columns (Coefficients, Log2, Kind, Lossless);
      for I in 0 .. N0 - 1 loop
         for J in 0 .. N0 - 1 loop
            declare
               Index : constant Natural := First + I * Stride + J;
               Sum   : constant Value := Value (Pixels (Index)) + Coefficients (I * N0 + J);
            begin
               Pixels (Index) := Sample (Value'Max (0, Value'Min (Value (Top), Sum)));
            end;
         end loop;
      end loop;
   end Add_Inverse_Of;

   procedure Add_Bytes is new Add_Inverse_Of (Unsigned_8, Pixel_Array, Add_Line);
   procedure Add_Words is new Add_Inverse_Of (Unsigned_16, Deep_Array, Add_Line);

   procedure Add_Inverse_2D
     (Coefficients : in out Block;
      Log2         : Log2_Size;
      Kind         : Transform_Type;
      Lossless     : Boolean;
      Rows         : Positive;
      Pixels       : in out Pixel_Array;
      First        : Natural;
      Stride       : Positive) is
   begin
      Add_Bytes (Coefficients, Log2, Kind, Lossless, Rows, Pixels, First, Stride, 255);
   end Add_Inverse_2D;

   procedure Add_Inverse_2D
     (Coefficients : in out Block;
      Log2         : Log2_Size;
      Kind         : Transform_Type;
      Lossless     : Boolean;
      Rows         : Positive;
      Pixels       : in out Deep_Array;
      First        : Natural;
      Stride       : Positive;
      Depth        : VP9_Samples.Deep_Depth) is
   begin
      Add_Words (Coefficients, Log2, Kind, Lossless, Rows, Pixels, First, Stride, 2 ** Depth - 1);
   end Add_Inverse_2D;

end Videolib.Internal.Codecs.VP9_Transforms;
