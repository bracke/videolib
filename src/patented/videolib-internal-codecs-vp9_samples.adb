package body Videolib.Internal.Codecs.VP9_Samples is

   use type Edge_Filters.Filter_Kind;

   Stride : constant := Sample_Filters.Stride;

   procedure Filter
     (Source : Pixel_Array;
      From   : Natural;
      Step   : Positive;
      Taps   : Sample_Filters.Tap_Set;
      Depth  : Positive;
      Width  : Positive;
      Rows   : Positive;
      Result : in out Pixel_Array)
   is
      pragma Unreferenced (Depth);
   begin
      Sample_Filters.Filter (Source, From, Step, Taps, Width, Rows, Result);
   end Filter;

   procedure Filter
     (Source : Deep_Array;
      From   : Natural;
      Step   : Positive;
      Taps   : Sample_Filters.Tap_Set;
      Depth  : Positive;
      Width  : Positive;
      Rows   : Positive;
      Result : in out Deep_Array)
   is
      Limit : constant Integer_32 := 2 ** Depth - 1;

      --  A tap as the signed number it stands for.
      function Weight (T : Natural) return Integer_32 is
        (if Taps (T) < 2 ** 15 then Integer_32 (Taps (T)) else Integer_32 (Taps (T)) - 2 ** 16);

      T0 : constant Integer_32 := Weight (0);
      T1 : constant Integer_32 := Weight (1);
      T2 : constant Integer_32 := Weight (2);
      T3 : constant Integer_32 := Weight (3);
      T4 : constant Integer_32 := Weight (4);
      T5 : constant Integer_32 := Weight (5);
      T6 : constant Integer_32 := Weight (6);
      T7 : constant Integer_32 := Weight (7);

      function Value (P : Natural) return Integer_32 is (Integer_32 (Source (P)))
      with Inline_Always;

      P   : Natural;
      Sum : Integer_32;
   begin
      for R in 0 .. Rows - 1 loop
         for C in 0 .. Width - 1 loop
            P := From + R * Stride + C;
            Sum := T0 * Value (P) + T1 * Value (P + Step) + T2 * Value (P + 2 * Step) + T3 * Value (P + 3 * Step)
              + T4 * Value (P + 4 * Step) + T5 * Value (P + 5 * Step) + T6 * Value (P + 6 * Step)
              + T7 * Value (P + 7 * Step) + 64;
            --  Negative sums clamp to 0 either way.
            Result (R * Stride + C) := Unsigned_16 (Integer_32'Min (Limit, Integer_32'Max (0, Sum) / 128));
         end loop;
      end loop;
   end Filter;

   procedure Average (A, B : Pixel_Array; Width, Rows : Positive; Result : in out Pixel_Array) is
   begin
      Sample_Filters.Average (A, B, 0, 0, Width, Rows, Result);
   end Average;

   procedure Average (A, B : Deep_Array; Width, Rows : Positive; Result : in out Deep_Array) is
   begin
      for R in 0 .. Rows - 1 loop
         for C in R * Stride .. R * Stride + Width - 1 loop
            Result (C) := (A (C) + B (C) + 1) / 2;
         end loop;
      end loop;
   end Average;

   procedure Filter_Edge
     (Data          : in out Deep_Array;
      Q0            : Natural;
      Across, Along : Positive;
      Count         : Positive;
      Kind          : Edge_Filters.Filter_Kind;
      Edge          : Edge_Filters.Threshold;
      Interior      : Edge_Filters.Threshold;
      Hev           : Edge_Filters.Threshold;
      Depth         : Deep_Depth)
   is
      Scale : constant Positive := 2 ** (Depth - 8);
      Top   : constant Integer := 2 ** Depth - 1;
      Half  : constant Integer := 2 ** (Depth - 1);

      --  The limits of section 8.8.5.1 at this depth.
      Edge_Limit     : constant Integer := Integer (Edge) * Scale;
      Interior_Limit : constant Integer := Integer (Interior) * Scale;
      Hev_Limit      : constant Integer := Integer (Hev) * Scale;

      --  Samples on both sides read: 4, or 8 for the widest filter. V (0) is q0 and V (-1) is p0.
      Reach : constant Positive := (if Kind = Edge_Filters.Flat_16 then 8 else 4);
      V     : array (-8 .. 7) of Integer := [others => 0];

      function Clamp (Value : Integer) return Integer is (Integer'Max (-Half, Integer'Min (Half - 1, Value)));

      --  Floor (Value / 2 ** Bits) of a value above -2 ** 20.
      function Down (Value : Integer; Bits : Positive) return Integer is
        ((Value + 2 ** 20) / 2 ** Bits - 2 ** (20 - Bits));

      function Differs (A, B, Limit : Integer) return Boolean is (abs (V (A) - V (B)) > Limit);

      --  Whether the samples From .. To beyond the edge on both sides are within one step of those at it.
      function Is_Flat (From, To : Positive) return Boolean is
        (for all K in From .. To => not Differs (K, 0, Scale) and then not Differs (-1 - K, -1, Scale));

      --  The narrow filter process (section 8.8.5.2).
      procedure Narrow (At_Q0 : Natural) is
         High    : constant Boolean := Differs (-2, -1, Hev_Limit) or else Differs (1, 0, Hev_Limit);
         Base    : constant Integer :=
           Clamp ((if High then Clamp (V (-2) - V (1)) else 0) + 3 * (V (0) - V (-1)));
         Filter1 : constant Integer := Down (Clamp (Base + 4), 3);
         Filter2 : constant Integer := Down (Clamp (Base + 3), 3);
         Outer   : constant Integer := Down (Filter1 + 1, 1);

         function Stored (Value : Integer) return Unsigned_16 is
           (Unsigned_16 (Integer'Max (0, Integer'Min (Top, Value))));
      begin
         Data (At_Q0) := Stored (V (0) - Filter1);
         Data (At_Q0 - Across) := Stored (V (-1) + Filter2);
         if not High then
            Data (At_Q0 + Across) := Stored (V (1) - Outer);
            Data (At_Q0 - 2 * Across) := Stored (V (-2) + Outer);
         end if;
      end Narrow;

      --  The wide filter process (section 8.8.5.3) with N + 1 samples on both sides.
      procedure Wide (At_Q0 : Natural; N, Bits : Positive) is
         Sum : Integer;
      begin
         for I in -N .. N - 1 loop
            Sum := V (I) + 2 ** (Bits - 1);
            for J in -N .. N loop
               Sum := Sum + V (Integer'Max (-(N + 1), Integer'Min (N, I + J)));
            end loop;
            Data (At_Q0 + I * Across) := Unsigned_16 (Sum / 2 ** Bits);
         end loop;
      end Wide;
   begin
      for Line in 0 .. Count - 1 loop
         declare
            At_Q0 : constant Natural := Q0 + Line * Along;
         begin
            for K in -Reach .. Reach - 1 loop
               V (K) := Integer (Data (At_Q0 + K * Across));
            end loop;
            if abs (V (-1) - V (0)) * 2 + abs (V (-2) - V (1)) / 2 > Edge_Limit
              or else Differs (-4, -3, Interior_Limit) or else Differs (-3, -2, Interior_Limit)
              or else Differs (-2, -1, Interior_Limit) or else Differs (1, 0, Interior_Limit)
              or else Differs (2, 1, Interior_Limit) or else Differs (3, 2, Interior_Limit)
            then
               null;
            elsif Kind = Edge_Filters.Narrow or else not Is_Flat (1, 3) then
               Narrow (At_Q0);
            elsif Kind = Edge_Filters.Flat_8 or else not Is_Flat (4, 7) then
               Wide (At_Q0, 3, 3);
            else
               Wide (At_Q0, 7, 4);
            end if;
         end;
      end loop;
   end Filter_Edge;

end Videolib.Internal.Codecs.VP9_Samples;
