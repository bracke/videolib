package body Videolib.Internal.Sample_Filters is

   --  Run lengths: small blocks use the short one.
   generic
      Length : Positive;
   package Runs is
      subtype Run is Pixel_Array (0 .. Length - 1);

      procedure Filter
        (Source : Window;
         From   : Natural;
         Step   : Positive;
         Taps   : Tap_Set;
         Width  : Positive;
         Rows   : Positive;
         Result : in out Window);

      procedure Filter_Any
        (Source        : Pixel_Array;
         From          : Natural;
         Source_Stride : Positive;
         Step          : Positive;
         Taps          : Tap_Set;
         Width         : Positive;
         Rows          : Positive;
         Result        : in out Pixel_Array;
         To            : Natural;
         Result_Stride : Positive);

      procedure Average
        (A, B           : Window;
         From_A, From_B : Natural;
         Width          : Positive;
         Rows           : Positive;
         Result         : in out Window);
   end Runs;

   package body Runs is

      function Filtered (S0, S1, S2, S3, S4, S5, S6, S7 : Run; Taps : Tap_Set) return Run
        with Inline_Always;

      function Filtered (S0, S1, S2, S3, S4, S5, S6, S7 : Run; Taps : Tap_Set) return Run is
         --  128 * 128 keeps every sum positive: they lie within 64 + 16384 - 56 * 255 .. 64 + 16384 + 184 * 255.
         Sum   : Unsigned_16;
      begin
         return Result : Run do
            for I in Run'Range loop
               pragma Loop_Optimize (No_Unroll, Vector);
               Sum := 16_384 + 64 + Unsigned_16 (S0 (I)) * Taps (0) + Unsigned_16 (S1 (I)) * Taps (1)
                 + Unsigned_16 (S2 (I)) * Taps (2) + Unsigned_16 (S3 (I)) * Taps (3)
                 + Unsigned_16 (S4 (I)) * Taps (4) + Unsigned_16 (S5 (I)) * Taps (5)
                 + Unsigned_16 (S6 (I)) * Taps (6) + Unsigned_16 (S7 (I)) * Taps (7);
               Sum := Greater (Shift_Right (Sum, 7), 128) - 128;
               Result (I) := Unsigned_8 (Lesser (Sum, 255) and 255);
            end loop;
         end return;
      end Filtered;

      procedure Filter
        (Source : Window;
         From   : Natural;
         Step   : Positive;
         Taps   : Tap_Set;
         Width  : Positive;
         Rows   : Positive;
         Result : in out Window)
      is
         P, Column : Natural;
      begin
         for Row in 0 .. Rows - 1 loop
            Column := 0;
            while Column < Width loop
               P := From + Row * Stride + Column;
               Result (Row * Stride + Column .. Row * Stride + Column + Length - 1) :=
                 Filtered (Source (P .. P + Length - 1),
                           Source (P + Step .. P + Step + Length - 1),
                           Source (P + 2 * Step .. P + 2 * Step + Length - 1),
                           Source (P + 3 * Step .. P + 3 * Step + Length - 1),
                           Source (P + 4 * Step .. P + 4 * Step + Length - 1),
                           Source (P + 5 * Step .. P + 5 * Step + Length - 1),
                           Source (P + 6 * Step .. P + 6 * Step + Length - 1),
                           Source (P + 7 * Step .. P + 7 * Step + Length - 1), Taps);
               Column := Column + Length;
            end loop;
         end loop;
      end Filter;

      --  Filtered with nothing for the first and the last tap.
      function Six (S1, S2, S3, S4, S5, S6 : Run; Taps : Tap_Set) return Run
        with Inline_Always;

      function Six (S1, S2, S3, S4, S5, S6 : Run; Taps : Tap_Set) return Run is
         Sum : Unsigned_16;
      begin
         return Result : Run do
            for I in Run'Range loop
               pragma Loop_Optimize (No_Unroll, Vector);
               Sum := 16_384 + 64 + Unsigned_16 (S1 (I)) * Taps (1)
                 + Unsigned_16 (S2 (I)) * Taps (2) + Unsigned_16 (S3 (I)) * Taps (3)
                 + Unsigned_16 (S4 (I)) * Taps (4) + Unsigned_16 (S5 (I)) * Taps (5)
                 + Unsigned_16 (S6 (I)) * Taps (6);
               Sum := Greater (Shift_Right (Sum, 7), 128) - 128;
               Result (I) := Unsigned_8 (Lesser (Sum, 255) and 255);
            end loop;
         end return;
      end Six;

      procedure Filter_Any
        (Source        : Pixel_Array;
         From          : Natural;
         Source_Stride : Positive;
         Step          : Positive;
         Taps          : Tap_Set;
         Width         : Positive;
         Rows          : Positive;
         Result        : in out Pixel_Array;
         To            : Natural;
         Result_Stride : Positive)
      is
         P, Q, Column : Natural;
         Done         : Run;
         Short_Taps   : constant Boolean := Taps (0) = 0 and then Taps (7) = 0;
      begin
         for Row in 0 .. Rows - 1 loop
            Column := 0;
            while Column < Width loop
               P := From + Row * Source_Stride + Column;
               Q := To + Row * Result_Stride + Column;
               Done :=
                 (if Short_Taps
                  then Six (Source (P + Step .. P + Step + Length - 1),
                            Source (P + 2 * Step .. P + 2 * Step + Length - 1),
                            Source (P + 3 * Step .. P + 3 * Step + Length - 1),
                            Source (P + 4 * Step .. P + 4 * Step + Length - 1),
                            Source (P + 5 * Step .. P + 5 * Step + Length - 1),
                            Source (P + 6 * Step .. P + 6 * Step + Length - 1), Taps)
                  else Filtered (Source (P .. P + Length - 1),
                                 Source (P + Step .. P + Step + Length - 1),
                                 Source (P + 2 * Step .. P + 2 * Step + Length - 1),
                                 Source (P + 3 * Step .. P + 3 * Step + Length - 1),
                                 Source (P + 4 * Step .. P + 4 * Step + Length - 1),
                                 Source (P + 5 * Step .. P + 5 * Step + Length - 1),
                                 Source (P + 6 * Step .. P + 6 * Step + Length - 1),
                                 Source (P + 7 * Step .. P + 7 * Step + Length - 1), Taps));
               if Width - Column >= Length then
                  Result (Q .. Q + Length - 1) := Done;
               else
                  Result (Q .. Q + Width - Column - 1) := Done (0 .. Width - Column - 1);
               end if;
               Column := Column + Length;
            end loop;
         end loop;
      end Filter_Any;

      function Averaged (A, B : Run) return Run
        with Inline_Always;

      function Averaged (A, B : Run) return Run is
      begin
         return Result : Run do
            for I in Run'Range loop
               pragma Loop_Optimize (No_Unroll, Vector);
               Result (I) :=
                 Unsigned_8 (Shift_Right (Unsigned_16 (A (I)) + Unsigned_16 (B (I)) + 1, 1) and 255);
            end loop;
         end return;
      end Averaged;

      procedure Average
        (A, B           : Window;
         From_A, From_B : Natural;
         Width          : Positive;
         Rows           : Positive;
         Result         : in out Window)
      is
         P, Column : Natural;
      begin
         for Row in 0 .. Rows - 1 loop
            Column := 0;
            while Column < Width loop
               P := Row * Stride + Column;
               Result (P .. P + Length - 1) :=
                 Averaged (A (From_A + P .. From_A + P + Length - 1), B (From_B + P .. From_B + P + Length - 1));
               Column := Column + Length;
            end loop;
         end loop;
      end Average;
   end Runs;

   package Short is new Runs (8);
   package Long is new Runs (16);

   procedure Filter
     (Source : Window;
      From   : Natural;
      Step   : Positive;
      Taps   : Tap_Set;
      Width  : Positive;
      Rows   : Positive;
      Result : in out Window) is
   begin
      if Width <= 8 then
         Short.Filter (Source, From, Step, Taps, Width, Rows, Result);
      else
         Long.Filter (Source, From, Step, Taps, Width, Rows, Result);
      end if;
   end Filter;

   procedure Filter
     (Source        : Pixel_Array;
      From          : Natural;
      Source_Stride : Positive;
      Step          : Positive;
      Taps          : Tap_Set;
      Width         : Positive;
      Rows          : Positive;
      Result        : in out Pixel_Array;
      To            : Natural;
      Result_Stride : Positive) is
   begin
      if Width mod 16 = 0 then
         Long.Filter_Any
           (Source, From, Source_Stride, Step, Taps, Width, Rows, Result, To, Result_Stride);
      else
         Short.Filter_Any
           (Source, From, Source_Stride, Step, Taps, Width, Rows, Result, To, Result_Stride);
      end if;
   end Filter;

   procedure Average
     (A, B           : Window;
      From_A, From_B : Natural;
      Width          : Positive;
      Rows           : Positive;
      Result         : in out Window) is
   begin
      if Width <= 8 then
         Short.Average (A, B, From_A, From_B, Width, Rows, Result);
      else
         Long.Average (A, B, From_A, From_B, Width, Rows, Result);
      end if;
   end Average;

end Videolib.Internal.Sample_Filters;
