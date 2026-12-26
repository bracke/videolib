package body Videolib.Colour is

   use Videolib.Diagnostics;

   function Matrix_From_Code (Code : Natural) return Matrix_Coefficients is
     (case Code is
         when 0 => Identity_Matrix,
         when 1 => BT709_Matrix,
         when 2 => Unknown_Matrix,
         when 4 => FCC_Matrix,
         when 5 => BT470BG_Matrix,
         when 6 => BT601_Matrix,
         when 7 => SMPTE240M_Matrix,
         when 8 => YCgCo_Matrix,
         when 9 => BT2020_NCL_Matrix,
         when 10 => BT2020_CL_Matrix,
         when others => Other_Matrix);

   function Primaries_From_Code (Code : Natural) return Colour_Primaries is
     (case Code is
         when 0 | 2 => Unknown_Primaries,
         when 1 => BT709_Primaries,
         when 4 => BT470M_Primaries,
         when 5 => BT470BG_Primaries,
         when 6 => SMPTE170M_Primaries,
         when 7 => SMPTE240M_Primaries,
         when 8 => Film_Primaries,
         when 9 => BT2020_Primaries,
         when 10 => XYZ_Primaries,
         when 11 => DCI_P3_Primaries,
         when 12 => Display_P3_Primaries,
         when 22 => EBU3213_Primaries,
         when others => Other_Primaries);

   function Transfer_From_Code (Code : Natural) return Transfer_Characteristics is
     (case Code is
         when 0 | 2 => Unknown_Transfer,
         when 1 => BT709_Transfer,
         when 4 => Gamma22_Transfer,
         when 5 => Gamma28_Transfer,
         when 6 => SMPTE170M_Transfer,
         when 7 => SMPTE240M_Transfer,
         when 8 => Linear_Transfer,
         when 9 | 10 => Log_Transfer,
         when 11 => IEC61966_2_4_Transfer,
         when 12 => BT1361_Transfer,
         when 13 => SRGB_Transfer,
         when 14 | 15 => BT2020_Transfer,
         when 16 => PQ_Transfer,
         when 17 => SMPTE428_Transfer,
         when 18 => HLG_Transfer,
         when others => Other_Transfer);

   function Location_From_Code (Code : Natural) return Chroma_Location is
     (case Code is
         when 0 => Left_Location,
         when 1 => Center_Location,
         when 2 => Top_Left_Location,
         when 3 => Top_Location,
         when 4 => Bottom_Left_Location,
         when 5 => Bottom_Location,
         when others => Unknown_Location);

   function Merge
     (Codec       : Colour_Description;
      Container   : Colour_Description;
      Diagnostics : in out Videolib.Diagnostics.Diagnostic_List) return Colour_Description
   is
      Result : Colour_Description := Codec;
   begin
      if Codec.Sample_Range = Unknown_Range then
         Result.Sample_Range := Container.Sample_Range;
         Result.Range_Source := Container.Range_Source;
      elsif Container.Sample_Range /= Unknown_Range and then Container.Sample_Range /= Codec.Sample_Range then
         Add (Diagnostics, Colour_Conflict, Warning, "range: codec value used");
      end if;
      if Codec.Matrix = Unknown_Matrix then
         Result.Matrix := Container.Matrix;
         Result.Matrix_Source := Container.Matrix_Source;
      elsif Container.Matrix /= Unknown_Matrix and then Container.Matrix /= Codec.Matrix then
         Add (Diagnostics, Colour_Conflict, Warning, "matrix: codec value used");
      end if;
      if Codec.Primaries = Unknown_Primaries then
         Result.Primaries := Container.Primaries;
         Result.Primaries_Source := Container.Primaries_Source;
      elsif Container.Primaries /= Unknown_Primaries and then Container.Primaries /= Codec.Primaries then
         Add (Diagnostics, Colour_Conflict, Warning, "primaries: codec value used");
      end if;
      if Codec.Transfer = Unknown_Transfer then
         Result.Transfer := Container.Transfer;
         Result.Transfer_Source := Container.Transfer_Source;
      elsif Container.Transfer /= Unknown_Transfer and then Container.Transfer /= Codec.Transfer then
         Add (Diagnostics, Colour_Conflict, Warning, "transfer: codec value used");
      end if;
      if Codec.Location = Unknown_Location then
         Result.Location := Container.Location;
         Result.Location_Source := Container.Location_Source;
      end if;
      return Result;
   end Merge;

   function Resolve
     (Item        : Colour_Description;
      Height      : Natural;
      Is_RGB      : Boolean;
      Diagnostics : in out Videolib.Diagnostics.Diagnostic_List) return Colour_Description
   is
      Result : Colour_Description := Item;
   begin
      if Is_RGB then
         if Result.Matrix = Unknown_Matrix then
            Result.Matrix := Identity_Matrix;
            Result.Matrix_Source := Assumed;
         end if;
         if Result.Sample_Range = Unknown_Range then
            Result.Sample_Range := Full_Range;
            Result.Range_Source := Assumed;
         end if;
         return Result;
      end if;
      if Result.Sample_Range = Unknown_Range then
         Result.Sample_Range := Limited_Range;
         Result.Range_Source := Assumed;
         Add (Diagnostics, Colour_Assumed, Information, "range: limited assumed");
      end if;
      if Result.Matrix = Unknown_Matrix then
         Result.Matrix := (if Height <= 576 then BT601_Matrix else BT709_Matrix);
         Result.Matrix_Source := Assumed;
         Add (Diagnostics, Colour_Assumed, Information,
              (if Height <= 576 then "matrix: BT.601 assumed" else "matrix: BT.709 assumed"));
      end if;
      return Result;
   end Resolve;

   --  Round Numerator / Denominator half up, for a positive denominator.
   function Round_Div (Numerator, Denominator : Long_Long_Integer) return Long_Long_Integer is
     (if Numerator >= 0 then (2 * Numerator + Denominator) / (2 * Denominator)
      else -((2 * (-Numerator) + Denominator - 1) / (2 * Denominator)));

   --  Kr and Kb of a matrix over a common denominator N.
   procedure Weights (Matrix : Matrix_Coefficients; Kr, Kb, N : out Long_Long_Integer) is
   begin
      case Matrix is
         when BT601_Matrix | BT470BG_Matrix =>
            Kr := 299;
            Kb := 114;
            N := 1_000;
         when BT709_Matrix =>
            Kr := 2_126;
            Kb := 722;
            N := 10_000;
         when BT2020_NCL_Matrix =>
            Kr := 2_627;
            Kb := 593;
            N := 10_000;
         when FCC_Matrix =>
            Kr := 30;
            Kb := 11;
            N := 100;
         when SMPTE240M_Matrix =>
            Kr := 212;
            Kb := 87;
            N := 1_000;
         when others =>
            Kr := 0;
            Kb := 0;
            N := 1;
      end case;
   end Weights;

   One : constant Long_Long_Integer := 65_536;

   procedure Prepare
     (Item      : Colour_Description;
      Bit_Depth : Positive;
      Allow_HDR : Boolean;
      Result    : out Conversion;
      Status    : out Status_Code)
   is
      --  A depth outside the range is refused below; the constants are computed from the nearest one in it.
      Depth    : constant Positive := Integer'Max (8, Integer'Min (Bit_Depth, 16));
      Scale    : constant Long_Long_Integer := 2 ** (Depth - 8);
      Full     : constant Boolean := Item.Sample_Range = Full_Range;
      Max_Code : constant Long_Long_Integer := 2 ** Depth - 1;
      --  Denominators of Y' and of the colour differences.
      Y_Den    : constant Long_Long_Integer := (if Full then Max_Code else 219 * Scale);
      C_Den    : constant Long_Long_Integer := (if Full then Max_Code else 224 * Scale);
      Kr, Kb, N : Long_Long_Integer;
   begin
      Result := (others => <>);
      Result.Depth := Bit_Depth;
      Result.Full := Full;
      Result.Y_Offset := (if Full then 0 else Integer (16 * Scale));
      Result.C_Offset := 2 ** (Depth - 1);
      if Bit_Depth not in 8 .. 16 then
         Status := Invalid_Argument;
         return;
      elsif Is_HDR (Item.Transfer) and then not Allow_HDR then
         Status := Unsupported_Feature;
         return;
      end if;
      Result.Y_Scale := Round_Div (One * 255, Y_Den);
      case Item.Matrix is
         when Identity_Matrix =>
            Result.Identity := True;
            Status := Ok;
         when YCgCo_Matrix =>
            --  Handled in To_RGB: R = Y - Cg + Co, G = Y + Cg, B = Y - Cg - Co, all scaled like luma.
            Result.YCgCo := True;
            Result.Cr_R := Round_Div (One * 255, C_Den);
            Status := Ok;
         when BT601_Matrix | BT470BG_Matrix | BT709_Matrix | BT2020_NCL_Matrix | FCC_Matrix
            | SMPTE240M_Matrix =>
            Weights (Item.Matrix, Kr, Kb, N);
            declare
               Kg : constant Long_Long_Integer := N - Kr - Kb;
            begin
               Result.Cr_R := Round_Div (One * 255 * 2 * (N - Kr), N * C_Den);
               Result.Cb_B := Round_Div (One * 255 * 2 * (N - Kb), N * C_Den);
               Result.Cb_G := Round_Div (One * 255 * 2 * Kb * (N - Kb), N * Kg * C_Den);
               Result.Cr_G := Round_Div (One * 255 * 2 * Kr * (N - Kr), N * Kg * C_Den);
            end;
            Status := Ok;
         when Unknown_Matrix | BT2020_CL_Matrix | Other_Matrix =>
            Status := Unsupported_Feature;
      end case;
   end Prepare;

   --  Floor (Value / 65536) for any sign.
   function Shift_Down (Value : Long_Long_Integer) return Long_Long_Integer is
     (if Value >= 0 then Value / One else -((-Value + One - 1) / One));

   function Clamp (Value : Long_Long_Integer) return Byte is
     (if Value < 0 then 0 elsif Value > 255 then 255 else Byte (Value));

   procedure To_RGB (Item : Conversion; Y, Cb, Cr : Natural; R, G, B : out Byte) is
      Half : constant Long_Long_Integer := One / 2;
   begin
      if Item.Identity then
         --  Planes hold G, B, R: Y is G, Cb is B, Cr is R; only the range is scaled.
         G := Clamp (Shift_Down (Item.Y_Scale * Long_Long_Integer (Y - Item.Y_Offset) + Half));
         B := Clamp (Shift_Down (Item.Y_Scale * Long_Long_Integer (Cb - Item.Y_Offset) + Half));
         R := Clamp (Shift_Down (Item.Y_Scale * Long_Long_Integer (Cr - Item.Y_Offset) + Half));
         return;
      end if;
      declare
         Luma : constant Long_Long_Integer := Item.Y_Scale * Long_Long_Integer (Y - Item.Y_Offset);
         Db   : constant Long_Long_Integer := Long_Long_Integer (Cb - Item.C_Offset);
         Dr   : constant Long_Long_Integer := Long_Long_Integer (Cr - Item.C_Offset);
      begin
         if Item.YCgCo then
            --  YCgCo: Cb holds Cg and Cr holds Co, both scaled by Cr_R.
            declare
               Cg : constant Long_Long_Integer := Item.Cr_R * Db;
               Co : constant Long_Long_Integer := Item.Cr_R * Dr;
            begin
               R := Clamp (Shift_Down (Luma - Cg + Co + Half));
               G := Clamp (Shift_Down (Luma + Cg + Half));
               B := Clamp (Shift_Down (Luma - Cg - Co + Half));
            end;
         else
            R := Clamp (Shift_Down (Luma + Item.Cr_R * Dr + Half));
            G := Clamp (Shift_Down (Luma - Item.Cb_G * Db - Item.Cr_G * Dr + Half));
            B := Clamp (Shift_Down (Luma + Item.Cb_B * Db + Half));
         end if;
      end;
   end To_RGB;

   function Gray_Level (Item : Conversion; Y : Natural) return Byte is
     (Clamp (Shift_Down (Item.Y_Scale * Long_Long_Integer (Y - Item.Y_Offset) + One / 2)));

   function Is_Identity (Item : Conversion) return Boolean is (Item.Identity);

   procedure Prepare_Lookup (Item : Conversion; Result : out Lookup; Usable : out Boolean) is
      Bound : constant Long_Long_Integer := 2 ** 29;

      function Term (Value : Long_Long_Integer) return Integer is
      begin
         if abs Value >= Bound then
            Usable := False;
            return 0;
         end if;
         return Integer (Value);
      end Term;
   begin
      Result := (others => <>);
      Usable := Item.Depth = 8 and then not Item.Identity and then not Item.YCgCo;
      if not Usable then
         return;
      end if;
      for V in Byte loop
         declare
            Luma : constant Long_Long_Integer := Item.Y_Scale * Long_Long_Integer (Integer (V) - Item.Y_Offset);
            D    : constant Long_Long_Integer := Long_Long_Integer (Integer (V) - Item.C_Offset);
         begin
            --  To_RGB: R = Luma + Cr_R Dr + Half, G = Luma - Cb_G Db - Cr_G Dr + Half, B = Luma + Cb_B Db + Half.
            Result.Luma (V) := Term (Luma + One / 2);
            Result.R_Cr (V) := Term (Item.Cr_R * D);
            Result.G_Cb (V) := Term (-(Item.Cb_G * D));
            Result.G_Cr (V) := Term (-(Item.Cr_G * D));
            Result.B_Cb (V) := Term (Item.Cb_B * D);
         end;
      end loop;
   end Prepare_Lookup;

   --  Clamp (Shift_Down (Value)) for a term sum: a negative sum is below 0 after the floor division, one at or
   --  above 256 * 65536 is above 255, and the others divide exactly as Shift_Down.
   function To_Byte (Value : Integer) return Byte is
     (if Value < 0 then 0 elsif Value >= 256 * 65_536 then 255 else Byte (Value / 65_536))
   with Inline;

   procedure To_RGB (Table : Lookup; Y, Cb, Cr : Byte; R, G, B : out Byte) is
      L : constant Integer := Table.Luma (Y);
   begin
      R := To_Byte (L + Table.R_Cr (Cr));
      G := To_Byte (L + Table.G_Cb (Cb) + Table.G_Cr (Cr));
      B := To_Byte (L + Table.B_Cb (Cb));
   end To_RGB;

end Videolib.Colour;
