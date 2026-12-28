package body Videolib.Internal.Matrix_Weights is

   use Videolib.Colour;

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

end Videolib.Internal.Matrix_Weights;
