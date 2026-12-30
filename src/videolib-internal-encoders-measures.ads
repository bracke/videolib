with Videolib.Internal.Sample_Filters;

--  @summary
--  How much two blocks of samples differ, and planes at half samples, for the encoders that search for motion.
--  @description
--  Blocks are 4, 8 or 16 samples wide, and are named by their first sample in an
--  array and the distance of their rows.
package Videolib.Internal.Encoders.Measures is

   subtype Pixel_Array is Sample_Filters.Pixel_Array;

   --  The sizes of the blocks that motion is coded for.
   function Measurable (Width, Height : Positive) return Boolean is
     (case Width is
         when 16     => Height in 8 | 16,
         when 8      => Height in 4 | 8 | 16,
         when 4      => Height in 4 | 8,
         when others => False);

   --  Sum of absolute differences.
   function Difference
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Width, Height : Positive) return Natural
     with Pre => Measurable (Width, Height);

   --  Half the sum of the absolute values of the Hadamard transforms of the 4x4 blocks of the difference.
   function Transformed
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Width, Height : Positive) return Natural
     with Pre => Measurable (Width, Height);

   --  Sum of squared differences.
   function Squares
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Width, Height : Positive) return Natural
     with Pre => Measurable (Width, Height);

   --  Result := (A + B + 1) / 2 for a block.
   procedure Average
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Width, Height : Positive; Result : in out Pixel_Array; At_R : Natural; Stride_R : Positive)
     with Pre => Width in 4 | 8 | 16;

   procedure Copy
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; Width, Height : Positive; Result : in out Pixel_Array;
      At_R : Natural; Stride_R : Positive)
     with Pre => Width in 4 | 8 | 16;

   --  A row of the planes at half samples with the filter (1, -5, 20, 20, -5, 1) / 32 of H.264: Across half a sample
   --  to the right, Down half a row down, and Both. The row begins at First of Source and is Count samples long; two
   --  samples and rows before it and three behind it must be there.
   procedure Halves
     (Source : Pixel_Array; First : Natural; Stride : Positive; Count : Positive;
      Across, Down, Both : in out Pixel_Array)
     with Pre => First >= 2 * Stride + 2;

   --  Half the size: each sample the mean of four, for Count samples of a row from First of Source.
   procedure Shrink
     (Source : Pixel_Array; First : Natural; Stride : Positive; Count : Positive; Result : in out Pixel_Array;
      At_R : Natural);

end Videolib.Internal.Encoders.Measures;
