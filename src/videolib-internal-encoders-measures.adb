with Interfaces;

package body Videolib.Internal.Encoders.Measures is

   use Interfaces;

   subtype Row_4 is Pixel_Array (0 .. 3);
   subtype Row_8 is Pixel_Array (0 .. 7);
   subtype Row_16 is Pixel_Array (0 .. 15);

   ---------------------------------------------------------------------------------------------------------------
   --  Blocks are copied so that their rows follow each other, and measured in one long loop, which compilers turn into
   --  vector instructions. There is one instance for each size, so that the numbers of turns are known.

   generic
      Width  : Positive;
      Height : Positive;
   package Sized is

      function Difference
        (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive)
         return Natural;

      function Squares
        (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive)
         return Natural;

      function Transformed
        (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive)
         return Natural;

   end Sized;

   package body Sized is

      Size : constant Positive := Width * Height;

      subtype Samples is Pixel_Array (0 .. Size - 1);
      subtype Samples_Of_Row is Pixel_Array (0 .. Width - 1);

      --  Values modulo 2 ** 16, so that no sum needs a check: differences of samples have 9 bits and grow by 4.
      type Values is array (0 .. Size - 1) of Unsigned_16;

      procedure Gather (From : Pixel_Array; First : Natural; Stride : Positive; Into : out Samples)
        with Inline_Always;

      procedure Gather (From : Pixel_Array; First : Natural; Stride : Positive; Into : out Samples) is
      begin
         for Row in 0 .. Height - 1 loop
            declare
               Line : constant Samples_Of_Row := From (First + Row * Stride .. First + Row * Stride + Width - 1);
            begin
               for I in Line'Range loop
                  Into (Row * Width + I) := Line (I);
               end loop;
            end;
         end loop;
      end Gather;

      function Difference
        (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive)
         return Natural
      is
         X, Y : Samples;
         Sum  : Unsigned_32 := 0;
      begin
         Gather (A, At_A, Stride_A, X);
         Gather (B, At_B, Stride_B, Y);
         for I in Samples'Range loop
            Sum := Sum + Unsigned_32 (abs (Integer_32 (X (I)) - Integer_32 (Y (I))));
         end loop;
         return Natural (Sum);
      end Difference;

      function Squares
        (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive)
         return Natural
      is
         X, Y : Samples;
         Sum  : Unsigned_32 := 0;
      begin
         Gather (A, At_A, Stride_A, X);
         Gather (B, At_B, Stride_B, Y);
         for I in Samples'Range loop
            declare
               D : constant Integer_16 := Integer_16 (X (I)) - Integer_16 (Y (I));
            begin
               Sum := Sum + Unsigned_32 (Integer_32 (D) * Integer_32 (D));
            end;
         end loop;
         return Natural (Sum);
      end Squares;

      --  The absolute value of a number that stands modulo 2 ** 16.
      function Size_Of (V : Unsigned_16) return Unsigned_16 is
        (Sample_Filters.Lesser (V + 2 ** 15, -V + 2 ** 15) - 2 ** 15)
        with Inline_Always;

      function Transformed
        (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive)
         return Natural
      is
         X, Y : Samples;
         D, V : Values;
         Sum  : Unsigned_32 := 0;
      begin
         Gather (A, At_A, Stride_A, X);
         Gather (B, At_B, Stride_B, Y);
         for I in Values'Range loop
            D (I) := Unsigned_16 (X (I)) - Unsigned_16 (Y (I));
         end loop;
         for Band in 0 .. Height / 4 - 1 loop
            for I in 4 * Width * Band .. 4 * Width * Band + Width - 1 loop
               declare
                  S_0 : constant Unsigned_16 := D (I) + D (I + Width);
                  D_0 : constant Unsigned_16 := D (I) - D (I + Width);
                  S_1 : constant Unsigned_16 := D (I + 2 * Width) + D (I + 3 * Width);
                  D_1 : constant Unsigned_16 := D (I + 2 * Width) - D (I + 3 * Width);
               begin
                  V (I) := S_0 + S_1;
                  V (I + Width) := S_0 - S_1;
                  V (I + 2 * Width) := D_0 + D_1;
                  V (I + 3 * Width) := D_0 - D_1;
               end;
            end loop;
         end loop;
         --  abs (A + B) + abs (A - B) is twice the larger of the two, which saves the last step.
         for G in 0 .. Size / 4 - 1 loop
            declare
               S_0 : constant Unsigned_16 := V (4 * G) + V (4 * G + 1);
               D_0 : constant Unsigned_16 := V (4 * G) - V (4 * G + 1);
               S_1 : constant Unsigned_16 := V (4 * G + 2) + V (4 * G + 3);
               D_1 : constant Unsigned_16 := V (4 * G + 2) - V (4 * G + 3);
            begin
               Sum := Sum
                 + Unsigned_32 (Sample_Filters.Greater (Size_Of (S_0), Size_Of (S_1))
                                + Sample_Filters.Greater (Size_Of (D_0), Size_Of (D_1)));
            end;
         end loop;
         return Natural (Sum);
      end Transformed;

   end Sized;

   package S_16x16 is new Sized (16, 16);
   package S_16x8 is new Sized (16, 8);
   package S_8x16 is new Sized (8, 16);
   package S_8x8 is new Sized (8, 8);
   package S_8x4 is new Sized (8, 4);
   package S_4x8 is new Sized (4, 8);
   package S_4x4 is new Sized (4, 4);

   function Difference
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Width, Height : Positive) return Natural is
   begin
      if Width = 16 then
         return (if Height = 16 then S_16x16.Difference (A, At_A, Stride_A, B, At_B, Stride_B)
                 else S_16x8.Difference (A, At_A, Stride_A, B, At_B, Stride_B));
      elsif Width = 8 then
         return (if Height = 8 then S_8x8.Difference (A, At_A, Stride_A, B, At_B, Stride_B)
                 elsif Height = 16 then S_8x16.Difference (A, At_A, Stride_A, B, At_B, Stride_B)
                 else S_8x4.Difference (A, At_A, Stride_A, B, At_B, Stride_B));
      else
         return (if Height = 4 then S_4x4.Difference (A, At_A, Stride_A, B, At_B, Stride_B)
                 else S_4x8.Difference (A, At_A, Stride_A, B, At_B, Stride_B));
      end if;
   end Difference;

   function Transformed
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Width, Height : Positive) return Natural is
   begin
      if Width = 16 then
         return (if Height = 16 then S_16x16.Transformed (A, At_A, Stride_A, B, At_B, Stride_B)
                 else S_16x8.Transformed (A, At_A, Stride_A, B, At_B, Stride_B));
      elsif Width = 8 then
         return (if Height = 8 then S_8x8.Transformed (A, At_A, Stride_A, B, At_B, Stride_B)
                 elsif Height = 16 then S_8x16.Transformed (A, At_A, Stride_A, B, At_B, Stride_B)
                 else S_8x4.Transformed (A, At_A, Stride_A, B, At_B, Stride_B));
      else
         return (if Height = 4 then S_4x4.Transformed (A, At_A, Stride_A, B, At_B, Stride_B)
                 else S_4x8.Transformed (A, At_A, Stride_A, B, At_B, Stride_B));
      end if;
   end Transformed;

   function Squares
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Width, Height : Positive) return Natural is
   begin
      if Width = 16 then
         return (if Height = 16 then S_16x16.Squares (A, At_A, Stride_A, B, At_B, Stride_B)
                 else S_16x8.Squares (A, At_A, Stride_A, B, At_B, Stride_B));
      elsif Width = 8 then
         return (if Height = 8 then S_8x8.Squares (A, At_A, Stride_A, B, At_B, Stride_B)
                 elsif Height = 16 then S_8x16.Squares (A, At_A, Stride_A, B, At_B, Stride_B)
                 else S_8x4.Squares (A, At_A, Stride_A, B, At_B, Stride_B));
      else
         return (if Height = 4 then S_4x4.Squares (A, At_A, Stride_A, B, At_B, Stride_B)
                 else S_4x8.Squares (A, At_A, Stride_A, B, At_B, Stride_B));
      end if;
   end Squares;

   procedure Average
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Width, Height : Positive; Result : in out Pixel_Array; At_R : Natural; Stride_R : Positive)
   is
      function Mean (X, Y : Unsigned_8) return Unsigned_8 is
        (Unsigned_8 (Shift_Right (Unsigned_16 (X) + Unsigned_16 (Y) + 1, 1) and 255))
        with Inline_Always;
   begin
      for Row in 0 .. Height - 1 loop
         declare
            P : constant Natural := At_A + Row * Stride_A;
            Q : constant Natural := At_B + Row * Stride_B;
            R : constant Natural := At_R + Row * Stride_R;
         begin
            if Width = 16 then
               declare
                  X : constant Row_16 := A (P .. P + 15);
                  Y : constant Row_16 := B (Q .. Q + 15);
                  Z : Row_16;
               begin
                  for I in Row_16'Range loop
                     Z (I) := Mean (X (I), Y (I));
                  end loop;
                  Result (R .. R + 15) := Z;
               end;
            elsif Width = 8 then
               declare
                  X : constant Row_8 := A (P .. P + 7);
                  Y : constant Row_8 := B (Q .. Q + 7);
                  Z : Row_8;
               begin
                  for I in Row_8'Range loop
                     Z (I) := Mean (X (I), Y (I));
                  end loop;
                  Result (R .. R + 7) := Z;
               end;
            else
               for I in 0 .. 3 loop
                  Result (R + I) := Mean (A (P + I), B (Q + I));
               end loop;
            end if;
         end;
      end loop;
   end Average;

   procedure Copy
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; Width, Height : Positive; Result : in out Pixel_Array;
      At_R : Natural; Stride_R : Positive) is
   begin
      for Row in 0 .. Height - 1 loop
         declare
            P : constant Natural := At_A + Row * Stride_A;
            R : constant Natural := At_R + Row * Stride_R;
         begin
            if Width = 16 then
               Result (R .. R + 15) := Row_16 (A (P .. P + 15));
            elsif Width = 8 then
               Result (R .. R + 7) := Row_8 (A (P .. P + 7));
            else
               Result (R .. R + 3) := Row_4 (A (P .. P + 3));
            end if;
         end;
      end loop;
   end Copy;

   --  Samples are handled in runs of this many.
   Run : constant := 32;
   subtype Run_Of_Pixels is Pixel_Array (0 .. Run - 1);
   subtype Longer_Run is Pixel_Array (0 .. Run + 4);
   type Sums is array (0 .. Run + 4) of Unsigned_16;

   procedure Halves
     (Source : Pixel_Array; First : Natural; Stride : Positive; Count : Positive;
      Across, Down, Both : in out Pixel_Array)
   is
      --  Sums stand modulo 2 ** 16 with Raise_By added, so that they are never negative. One filter gives between
      --  -10 * 255 and 42 * 255.
      Raise_By : constant := 2_560;

      --  (Value + Rounding) / 2 ** By and clamped, for a sum raised by Raise_By * Gain.
      function Clamped (V : Unsigned_16) return Unsigned_8 is
        (Unsigned_8 (Sample_Filters.Lesser (V, 255)))
        with Inline_Always;

      At_Run : Natural := 0;
   begin
      while At_Run < Count loop
         --  The last run ends where the row does and repeats some samples.
         declare
            From : constant Natural := (if Count >= Run then Natural'Min (At_Run, Count - Run) else 0);
            To   : constant Natural := Natural'Min (Run, Count);
            F    : constant Natural := First + From;
            subtype Line_Index is Natural range 0 .. Run + 4;
            A : constant Longer_Run := Source (F - 2 - 2 * Stride .. F + Run + 2 - 2 * Stride);
            B : constant Longer_Run := Source (F - 2 - Stride .. F + Run + 2 - Stride);
            C : constant Longer_Run := Source (F - 2 .. F + Run + 2);
            D : constant Longer_Run := Source (F - 2 + Stride .. F + Run + 2 + Stride);
            E : constant Longer_Run := Source (F - 2 + 2 * Stride .. F + Run + 2 + 2 * Stride);
            G : constant Longer_Run := Source (F - 2 + 3 * Stride .. F + Run + 2 + 3 * Stride);
            V : Sums;
            R : Run_Of_Pixels;
         begin
            for I in Line_Index loop
               V (I) := Unsigned_16 (A (I)) - 5 * Unsigned_16 (B (I)) + 20 * Unsigned_16 (C (I))
                 + 20 * Unsigned_16 (D (I)) - 5 * Unsigned_16 (E (I)) + Unsigned_16 (G (I)) + Raise_By;
            end loop;
            for I in Run_Of_Pixels'Range loop
               R (I) := Clamped (Shift_Right (Sample_Filters.Greater (V (I + 2) + 16, Raise_By) - Raise_By, 5));
            end loop;
            Down (Down'First + From .. Down'First + From + To - 1) := R (0 .. To - 1);
            for I in Run_Of_Pixels'Range loop
               declare
                  H : constant Unsigned_16 :=
                    Unsigned_16 (C (I)) - 5 * Unsigned_16 (C (I + 1)) + 20 * Unsigned_16 (C (I + 2))
                    + 20 * Unsigned_16 (C (I + 3)) - 5 * Unsigned_16 (C (I + 4)) + Unsigned_16 (C (I + 5)) + Raise_By;
               begin
                  R (I) := Clamped (Shift_Right (Sample_Filters.Greater (H + 16, Raise_By) - Raise_By, 5));
               end;
            end loop;
            Across (Across'First + From .. Across'First + From + To - 1) := R (0 .. To - 1);
            for I in Run_Of_Pixels'Range loop
               declare
                  --  32 times Raise_By goes in with the six sums.
                  S : constant Integer_32 :=
                    Integer_32 (V (I)) - 5 * Integer_32 (V (I + 1)) + 20 * Integer_32 (V (I + 2))
                    + 20 * Integer_32 (V (I + 3)) - 5 * Integer_32 (V (I + 4)) + Integer_32 (V (I + 5))
                    - 32 * Raise_By + 512;
               begin
                  R (I) := Unsigned_8 (Integer_32'Max (0, Integer_32'Min (255, S / 1_024)));
               end;
            end loop;
            Both (Both'First + From .. Both'First + From + To - 1) := R (0 .. To - 1);
         end;
         At_Run := At_Run + Run;
      end loop;
   end Halves;

   procedure Shrink
     (Source : Pixel_Array; First : Natural; Stride : Positive; Count : Positive; Result : in out Pixel_Array;
      At_R : Natural)
   is
      Upper : constant Pixel_Array (0 .. 2 * Count - 1) := Source (First .. First + 2 * Count - 1);
      Lower : constant Pixel_Array (0 .. 2 * Count - 1) := Source (First + Stride .. First + Stride + 2 * Count - 1);
      Into  : Pixel_Array (0 .. Count - 1);
   begin
      for I in Into'Range loop
         Into (I) := Unsigned_8
           (Shift_Right (Unsigned_16 (Upper (2 * I)) + Unsigned_16 (Upper (2 * I + 1)) + Unsigned_16 (Lower (2 * I))
                         + Unsigned_16 (Lower (2 * I + 1)) + 2, 2) and 255);
      end loop;
      Result (At_R .. At_R + Count - 1) := Into;
   end Shrink;

end Videolib.Internal.Encoders.Measures;
