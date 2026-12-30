package body Videolib.Internal.Codecs.VP8_Common is

   ---------------------------------------------------------------------------------------------------------------
   --  Transforms (RFC 6386 sections 14.3 and 14.4).

   procedure Inverse_WHT (Input : Block_Coeffs; Output : out Block_Coeffs) is
      T : Block_Coeffs;
   begin
      for I in 0 .. 3 loop
         declare
            A1 : constant Integer := Input (I) + Input (12 + I);
            B1 : constant Integer := Input (4 + I) + Input (8 + I);
            C1 : constant Integer := Input (4 + I) - Input (8 + I);
            D1 : constant Integer := Input (I) - Input (12 + I);
         begin
            T (I) := Wrap_16 (A1 + B1);
            T (4 + I) := Wrap_16 (C1 + D1);
            T (8 + I) := Wrap_16 (A1 - B1);
            T (12 + I) := Wrap_16 (D1 - C1);
         end;
      end loop;
      for I in 0 .. 3 loop
         declare
            R  : constant Natural := 4 * I;
            A1 : constant Integer := T (R) + T (R + 3);
            B1 : constant Integer := T (R + 1) + T (R + 2);
            C1 : constant Integer := T (R + 1) - T (R + 2);
            D1 : constant Integer := T (R) - T (R + 3);
         begin
            Output (R) := Wrap_16 (Shift (A1 + B1 + 3, 3));
            Output (R + 1) := Wrap_16 (Shift (C1 + D1 + 3, 3));
            Output (R + 2) := Wrap_16 (Shift (A1 - B1 + 3, 3));
            Output (R + 3) := Wrap_16 (Shift (D1 - C1 + 3, 3));
         end;
      end loop;
   end Inverse_WHT;

   Cos_Minus_1 : constant := 20_091;
   Sin_Root_2  : constant := 35_468;

   procedure Inverse_DCT (Input : Block_Coeffs; Output : out Block_Coeffs) is
      T : Block_Coeffs;
   begin
      for I in 0 .. 3 loop
         declare
            I4 : constant Integer := Input (4 + I);
            I12 : constant Integer := Input (12 + I);
            A1 : constant Integer := Input (I) + Input (8 + I);
            B1 : constant Integer := Input (I) - Input (8 + I);
            C1 : constant Integer := Shift (I4 * Sin_Root_2, 16) - (I12 + Shift (I12 * Cos_Minus_1, 16));
            D1 : constant Integer := I4 + Shift (I4 * Cos_Minus_1, 16) + Shift (I12 * Sin_Root_2, 16);
         begin
            T (I) := Wrap_16 (A1 + D1);
            T (12 + I) := Wrap_16 (A1 - D1);
            T (4 + I) := Wrap_16 (B1 + C1);
            T (8 + I) := Wrap_16 (B1 - C1);
         end;
      end loop;
      for I in 0 .. 3 loop
         declare
            R  : constant Natural := 4 * I;
            A1 : constant Integer := T (R) + T (R + 2);
            B1 : constant Integer := T (R) - T (R + 2);
            C1 : constant Integer :=
              Shift (T (R + 1) * Sin_Root_2, 16) - (T (R + 3) + Shift (T (R + 3) * Cos_Minus_1, 16));
            D1 : constant Integer :=
              T (R + 1) + Shift (T (R + 1) * Cos_Minus_1, 16) + Shift (T (R + 3) * Sin_Root_2, 16);
         begin
            Output (R) := Wrap_16 (Shift (A1 + D1 + 4, 3));
            Output (R + 3) := Wrap_16 (Shift (A1 - D1 + 4, 3));
            Output (R + 1) := Wrap_16 (Shift (B1 + C1 + 4, 3));
            Output (R + 2) := Wrap_16 (Shift (B1 - C1 + 4, 3));
         end;
      end loop;
   end Inverse_DCT;

   --  Add the inverse transform of Coeffs to the 4x4 block at (X, Y) of P (RFC 6386 section 14.5).
   procedure Add_Residual (P : Plane; X, Y : Natural; Coeffs : Block_Coeffs) is
      Residue : Block_Coeffs;
   begin
      if (for all C of Coeffs (1 .. 15) => C = 0) then
         if Coeffs (0) = 0 then
            return;
         end if;
         --  A lone first coefficient gives every sample the same residue.
         Residue := [others => Wrap_16 (Shift (Coeffs (0) + 4, 3))];
      else
         Inverse_DCT (Coeffs, Residue);
      end if;
      for R in 0 .. 3 loop
         for C in 0 .. 3 loop
            declare
               At_Pixel : constant Natural := (Y + R) * P.Width + X + C;
            begin
               P.Data (At_Pixel) := Clamp_255 (Integer (P.Data (At_Pixel)) + Residue (4 * R + C));
            end;
         end loop;
      end loop;
   end Add_Residual;

   ---------------------------------------------------------------------------------------------------------------
   --  Intra prediction (RFC 6386 section 12).

   procedure Put (P : Plane; X, Y : Natural; Value : Integer) is
   begin
      P.Data (Y * P.Width + X) := Clamp_255 (Value);
   end Put;

   procedure Put_Row (P : Plane; X, Y : Natural; Row : Pixel_Array) is
      To : constant Natural := Y * P.Width + X;
   begin
      P.Data (To .. To + Row'Length - 1) := Row;
   end Put_Row;

   --  The row above and the column left of the Size x Size block at (X, Y), with the out-of-frame values
   --  127 (above, including the corner on the top row) and 129 (left, including the corner below the top
   --  row). Above (Size .. Size + 3) is the above-right extension used by subblock prediction: the row above
   --  the next macroblock, or its last pixel repeated in the rightmost column, or 127 on the top row.
   procedure Edges
     (P       : Plane;
      X, Y    : Natural;
      Size    : Positive;
      Top     : Boolean;
      Left    : Boolean;
      Right   : Boolean;
      Above   : out Edge_Row;
      Beside  : out Edge_Column) is
   begin
      Above := [others => 127];
      Beside := [others => 129];
      if not Top then
         Above (-1) := (if Left then 129 else Pixel (P, X - 1, Y - 1));
         for C in 0 .. Size - 1 loop
            Above (C) := Pixel (P, X + C, Y - 1);
         end loop;
         if Size = 16 then
            for C in 16 .. 19 loop
               Above (C) := (if Right then Pixel (P, X + 15, Y - 1) else Pixel (P, X + C, Y - 1));
            end loop;
         end if;
      end if;
      if not Left then
         for R in 0 .. Size - 1 loop
            Beside (R) := Pixel (P, X - 1, Y + R);
         end loop;
      end if;
   end Edges;

   --  Whole-block prediction for luma (Size 16) and chroma (Size 8).
   procedure Predict_Block
     (P      : Plane;
      X, Y   : Natural;
      Size   : Positive;
      Mode   : Intra_Mode;
      Top    : Boolean;
      Left   : Boolean;
      Above  : Edge_Row;
      Beside : Edge_Column)
   is
      Log : constant Natural := (if Size = 16 then 4 else 3);
   begin
      case Mode is
         when DC_Pred =>
            declare
               Sum   : Integer := 0;
               Value : Integer;
            begin
               if not Top then
                  for C in 0 .. Size - 1 loop
                     Sum := Sum + Above (C);
                  end loop;
               end if;
               if not Left then
                  for R in 0 .. Size - 1 loop
                     Sum := Sum + Beside (R);
                  end loop;
               end if;
               if Top and then Left then
                  Value := 128;
               elsif Top or else Left then
                  Value := (Sum + 2 ** (Log - 1)) / 2 ** Log;
               else
                  Value := (Sum + 2 ** Log) / 2 ** (Log + 1);
               end if;
               for R in 0 .. Size - 1 loop
                  Put_Row (P, X, Y + R, [0 .. Size - 1 => Clamp_255 (Value)]);
               end loop;
            end;
         when V_Pred =>
            declare
               Row : constant Pixel_Array (0 .. Size - 1) := [for C in 0 .. Size - 1 => Clamp_255 (Above (C))];
            begin
               for R in 0 .. Size - 1 loop
                  Put_Row (P, X, Y + R, Row);
               end loop;
            end;
         when H_Pred =>
            for R in 0 .. Size - 1 loop
               Put_Row (P, X, Y + R, [0 .. Size - 1 => Clamp_255 (Beside (R))]);
            end loop;
         when TM_Pred =>
            for R in 0 .. Size - 1 loop
               declare
                  Step : constant Integer := Beside (R) - Above (-1);
               begin
                  Put_Row (P, X, Y + R, [for C in 0 .. Size - 1 => Clamp_255 (Step + Above (C))]);
               end;
            end loop;
         when B_Pred =>
            raise Program_Error with "B_PRED is predicted per subblock";
      end case;
   end Predict_Block;

   function Avg_3 (X, Y, Z : Integer) return Integer is ((X + Y + Y + Z + 2) / 4);
   function Avg_2 (X, Y : Integer) return Integer is ((X + Y + 1) / 2);

   --  The subblock modes of RFC 6386 section 12.3.
   procedure Predict_Subblock (Mode : Intra_Bmode; A : Sub_Above; L : Sub_Left; B : out Sub_Block) is
      P : constant Integer := A (-1);
      E : constant array (0 .. 8) of Integer := [L (3), L (2), L (1), L (0), P, A (0), A (1), A (2), A (3)];
   begin
      case Mode is
         when B_DC =>
            declare
               V : Integer := 4;
            begin
               for I in 0 .. 3 loop
                  V := V + A (I) + L (I);
               end loop;
               B := [others => [others => V / 8]];
            end;
         when B_TM =>
            for R in 0 .. 3 loop
               for C in 0 .. 3 loop
                  B (R, C) := Integer (Clamp_255 (L (R) + A (C) - P));
               end loop;
            end loop;
         when B_VE =>
            for C in 0 .. 3 loop
               for R in 0 .. 3 loop
                  B (R, C) := Avg_3 (A (C - 1), A (C), A (C + 1));
               end loop;
            end loop;
         when B_HE =>
            for C in 0 .. 3 loop
               B (0, C) := Avg_3 (P, L (0), L (1));
               B (1, C) := Avg_3 (L (0), L (1), L (2));
               B (2, C) := Avg_3 (L (1), L (2), L (3));
               B (3, C) := Avg_3 (L (2), L (3), L (3));
            end loop;
         when B_LD =>
            for R in 0 .. 3 loop
               for C in 0 .. 3 loop
                  B (R, C) :=
                    (if R + C < 6 then Avg_3 (A (R + C), A (R + C + 1), A (R + C + 2))
                     else Avg_3 (A (6), A (7), A (7)));
               end loop;
            end loop;
         when B_RD =>
            for R in 0 .. 3 loop
               for C in 0 .. 3 loop
                  B (R, C) := Avg_3 (E (3 - R + C), E (4 - R + C), E (5 - R + C));
               end loop;
            end loop;
         when B_VR =>
            B (3, 0) := Avg_3 (E (1), E (2), E (3));
            B (2, 0) := Avg_3 (E (2), E (3), E (4));
            B (3, 1) := Avg_3 (E (3), E (4), E (5));
            B (1, 0) := B (3, 1);
            B (2, 1) := Avg_2 (E (4), E (5));
            B (0, 0) := B (2, 1);
            B (3, 2) := Avg_3 (E (4), E (5), E (6));
            B (1, 1) := B (3, 2);
            B (2, 2) := Avg_2 (E (5), E (6));
            B (0, 1) := B (2, 2);
            B (3, 3) := Avg_3 (E (5), E (6), E (7));
            B (1, 2) := B (3, 3);
            B (2, 3) := Avg_2 (E (6), E (7));
            B (0, 2) := B (2, 3);
            B (1, 3) := Avg_3 (E (6), E (7), E (8));
            B (0, 3) := Avg_2 (E (7), E (8));
         when B_VL =>
            B (0, 0) := Avg_2 (A (0), A (1));
            B (1, 0) := Avg_3 (A (0), A (1), A (2));
            B (2, 0) := Avg_2 (A (1), A (2));
            B (0, 1) := B (2, 0);
            B (1, 1) := Avg_3 (A (1), A (2), A (3));
            B (3, 0) := B (1, 1);
            B (2, 1) := Avg_2 (A (2), A (3));
            B (0, 2) := B (2, 1);
            B (3, 1) := Avg_3 (A (2), A (3), A (4));
            B (1, 2) := B (3, 1);
            B (2, 2) := Avg_2 (A (3), A (4));
            B (0, 3) := B (2, 2);
            B (3, 2) := Avg_3 (A (3), A (4), A (5));
            B (1, 3) := B (3, 2);
            B (2, 3) := Avg_3 (A (4), A (5), A (6));
            B (3, 3) := Avg_3 (A (5), A (6), A (7));
         when B_HD =>
            B (3, 0) := Avg_2 (E (0), E (1));
            B (3, 1) := Avg_3 (E (0), E (1), E (2));
            B (2, 0) := Avg_2 (E (1), E (2));
            B (3, 2) := B (2, 0);
            B (2, 1) := Avg_3 (E (1), E (2), E (3));
            B (3, 3) := B (2, 1);
            B (2, 2) := Avg_2 (E (2), E (3));
            B (1, 0) := B (2, 2);
            B (2, 3) := Avg_3 (E (2), E (3), E (4));
            B (1, 1) := B (2, 3);
            B (1, 2) := Avg_2 (E (3), E (4));
            B (0, 0) := B (1, 2);
            B (1, 3) := Avg_3 (E (3), E (4), E (5));
            B (0, 1) := B (1, 3);
            B (0, 2) := Avg_3 (E (4), E (5), E (6));
            B (0, 3) := Avg_3 (E (5), E (6), E (7));
         when B_HU =>
            B (0, 0) := Avg_2 (L (0), L (1));
            B (0, 1) := Avg_3 (L (0), L (1), L (2));
            B (0, 2) := Avg_2 (L (1), L (2));
            B (1, 0) := B (0, 2);
            B (0, 3) := Avg_3 (L (1), L (2), L (3));
            B (1, 1) := B (0, 3);
            B (1, 2) := Avg_2 (L (2), L (3));
            B (2, 0) := B (1, 2);
            B (1, 3) := Avg_3 (L (2), L (3), L (3));
            B (2, 1) := B (1, 3);
            B (2, 2) := L (3);
            B (2, 3) := L (3);
            B (3, 0) := L (3);
            B (3, 1) := L (3);
            B (3, 2) := L (3);
            B (3, 3) := L (3);
      end case;
   end Predict_Subblock;

   ---------------------------------------------------------------------------------------------------------------
   --  Inter prediction (RFC 6386 section 18). Reference pixels outside the macroblock-aligned plane repeat the
   --  nearest edge pixel.

   procedure Predict_Inter
     (Ref    : Plane;
      Dst    : Plane;
      X, Y   : Natural;
      W, H   : Positive;
      Vector : Motion_Vector;
      Taps   : Filter_Table)
   is
      FX : constant Natural := Vector.Col mod 8;
      FY : constant Natural := Vector.Row mod 8;
      IX : constant Integer := X + (Vector.Col - FX) / 8;
      IY : constant Integer := Y + (Vector.Row - FY) / 8;

      --  Whether the six-tap window of every sample lies inside the reference, so no position needs clamping.
      Inside : constant Boolean :=
        IX >= 2 and then IY >= 2 and then IX + W + 2 < Ref.Width and then IY + H + 2 < Ref.Height;

      function Fetch (C, R : Integer) return Integer is
        (if Inside then Integer (Ref.Data (R * Ref.Width + C))
         else Integer (Ref.Data (Clamp (R, 0, Ref.Height - 1) * Ref.Width + Clamp (C, 0, Ref.Width - 1))));

      --  The taps of a phase as those of an eight-tap filter.
      function Eight (Phase : Natural) return Filters.Tap_Set is
        [for K in Filters.Tap_Set'Range => (if K in Filter_Taps'Range then Filters.Tap (Taps (Phase) (K)) else 0)];
   begin
      pragma Assert ((for all K in Filter_Taps'Range => Taps (0) (K) = (if K = 2 then 128 else 0)),
                     "phase 0 of both filter tables is the sample itself");
      --  Phase 0 is the single tap 128, which (128 v + 64) >> 7 = v leaves unchanged: a pass with phase 0 is a copy
      --  and is skipped, giving the samples of the two-pass filter exactly.
      if FX = 0 and then FY = 0 then
         if IX >= 0 and then IY >= 0 and then IX + W <= Ref.Width and then IY + H <= Ref.Height then
            --  Rows of the reference itself.
            for R in 0 .. H - 1 loop
               declare
                  From : constant Natural := (IY + R) * Ref.Width + IX;
                  To   : constant Natural := (Y + R) * Dst.Width + X;
               begin
                  Dst.Data (To .. To + W - 1) := Ref.Data (From .. From + W - 1);
               end;
            end loop;
         else
            for R in 0 .. H - 1 loop
               for C in 0 .. W - 1 loop
                  Dst.Data ((Y + R) * Dst.Width + X + C) := Interfaces.Unsigned_8 (Fetch (IX + C, IY + R));
               end loop;
            end loop;
         end if;
         return;
      end if;
      declare
         Stride : constant := Filters.Stride;
         --  The block from two columns before to three after it, and the same rows around it.
         Around, Across, Final : Filters.Window;
      begin
         for R in (if FY = 0 then 2 else 0) .. (if FY = 0 then H + 1 else H + 4) loop
            if Inside then
               declare
                  From : constant Natural := (IY + R - 2) * Ref.Width + IX - 2;
               begin
                  Around (R * Stride .. R * Stride + W + 4) := Ref.Data (From .. From + W + 4);
               end;
            else
               for C in 0 .. W + 4 loop
                  Around (R * Stride + C) := Interfaces.Unsigned_8 (Fetch (IX + C - 2, IY + R - 2));
               end loop;
            end if;
         end loop;
         if FY = 0 then
            Filters.Filter (Around, 2 * Stride, 1, Eight (FX), W, H, Final);
         elsif FX = 0 then
            Filters.Filter (Around, 2, Stride, Eight (FY), W, H, Final);
         else
            Filters.Filter (Around, 0, 1, Eight (FX), W, H + 5, Across);
            Filters.Filter (Across, 0, Stride, Eight (FY), W, H, Final);
         end if;
         for R in 0 .. H - 1 loop
            declare
               To : constant Natural := (Y + R) * Dst.Width + X;
            begin
               Dst.Data (To .. To + W - 1) := Final (R * Stride .. R * Stride + W - 1);
            end;
         end loop;
      end;
   end Predict_Inter;

   ---------------------------------------------------------------------------------------------------------------
   --  Loop filter (RFC 6386 section 15).

   --  Filter Count samples (8 or 16) of an edge of P. Q0 is the index of the first pixel after the edge in the
   --  first segment, Across the index step across the edge and Along the step to the next segment.
   procedure Filter_Edge
     (P         : Plane;
      Q0        : Natural;
      Across    : Positive;
      Along     : Positive;
      Count     : Positive;
      Kind      : Edge_Filters.Filter_Kind;
      Edge      : Natural;
      Interior  : Natural;
      Hev_Limit : Natural) is
   begin
      for Part in 0 .. Count / 8 - 1 loop
         Edge_Filters.Filter
           (P.Data.all, Q0 + 8 * Part * Along, Across, Along, 8, Kind, Interfaces.Unsigned_16 (Edge),
            Interfaces.Unsigned_16 (Interior), Interfaces.Unsigned_16 (Hev_Limit));
      end loop;
   end Filter_Edge;

end Videolib.Internal.Codecs.VP8_Common;
