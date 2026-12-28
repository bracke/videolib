with Videolib.Colour;

--  @summary
--  The luma weights of the YCbCr matrices (H.273, table 4).
package Videolib.Internal.Matrix_Weights is

   --  Kr and Kb of a matrix over a common denominator N.
   procedure Weights (Matrix : Videolib.Colour.Matrix_Coefficients; Kr, Kb, N : out Long_Long_Integer);

end Videolib.Internal.Matrix_Weights;
