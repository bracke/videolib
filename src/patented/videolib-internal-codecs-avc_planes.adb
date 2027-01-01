package body Videolib.Internal.Codecs.AVC_Planes is

   --  (1, -5, 20, 20, -5, 1) / 32 as taps that add up to 128.
   Six_Tap : constant Sample_Filters.Tap_Set :=
     [Sample_Filters.Tap (4), Sample_Filters.Tap (-20), Sample_Filters.Tap (80), Sample_Filters.Tap (80),
      Sample_Filters.Tap (-20), Sample_Filters.Tap (4), 0, 0];

   procedure Filter
     (Source : Pixel_Array; From : Natural; Step, Depth, Width, Rows : Positive; Result : in out Pixel_Array)
   is
      pragma Unreferenced (Depth);
   begin
      Sample_Filters.Filter (Source, From, Step, Six_Tap, Width, Rows, Result);
   end Filter;

   procedure Filter
     (Source : Deep_Array; From : Natural; Step, Depth, Width, Rows : Positive; Result : in out Deep_Array)
   is
      Row   : constant := 32;
      Limit : constant Integer_32 := Integer_32 (Deep_Top (Depth));

      function Value (P : Natural) return Integer_32 is (Integer_32 (Source (P)))
        with Inline_Always;

      P   : Natural;
      Sum : Integer_32;
   begin
      for R in 0 .. Rows - 1 loop
         for C in 0 .. Width - 1 loop
            P := From + R * Row + C;
            Sum := Value (P) + Value (P + 5 * Step) - 5 * (Value (P + Step) + Value (P + 4 * Step))
              + 20 * (Value (P + 2 * Step) + Value (P + 3 * Step)) + 16;
            Result (R * Row + C) :=
              Unsigned_16 (Integer_32'Max (0, Integer_32'Min (Limit, Integer_32'Max (0, Sum) / 32)));
         end loop;
      end loop;
   end Filter;

   procedure Average
     (A, B : Deep_Array; From_A, From_B : Natural; Width, Rows : Positive; Result : in out Deep_Array)
   is
      Row : constant := 32;
   begin
      for R in 0 .. Rows - 1 loop
         for C in R * Row .. R * Row + Width - 1 loop
            Result (C) := (A (From_A + C) + B (From_B + C) + 1) / 2;
         end loop;
      end loop;
   end Average;

end Videolib.Internal.Codecs.AVC_Planes;
