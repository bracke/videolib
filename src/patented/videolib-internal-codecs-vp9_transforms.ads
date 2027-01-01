with Interfaces;
with Videolib.Internal.Codecs.VP9_Samples;

--  @summary
--  The VP9 inverse transforms (VP9 Bitstream and Decoding Process Specification v0.7, section 8.7).
--  @description
--  The 2D inverse transform of a square block of dequantized coefficients: inverse DCT and ADST of sizes 4 to
--  32 (ADST up to 16) in any row and column combination, and the Walsh-Hadamard transform of lossless frames.
--  The arithmetic follows the butterfly description of the specification exactly. Values are held in 64-bit
--  integers: a conforming stream keeps every intermediate within 8 + BitDepth bits, and a non-conforming one
--  (the coefficients of a 12-bit stream are bounded by 2 ** 34) cannot overflow, so any input gives a defined
--  result.
package Videolib.Internal.Codecs.VP9_Transforms is

   subtype Value is Interfaces.Integer_64;

   --  A square block in raster order: row I, column J is element I * Size + J.
   type Block is array (Natural range <>) of Value;

   --  The transform pair: the first name is the column (vertical) transform, the second the row transform.
   type Transform_Type is (DCT_DCT, ADST_DCT, DCT_ADST, ADST_ADST);

   --  The base 2 logarithm of the block side: 2 (4x4) to 5 (32x32).
   subtype Log2_Size is Positive range 2 .. 5;

   subtype Pixel_Array is VP9_Samples.Pixel_Array;
   subtype Deep_Array is VP9_Samples.Deep_Array;

   --  Add the inverse transform of Coefficients (Size * Size elements, Size = 2 ** Log2), with its final rounding
   --  (section 8.7.2), to the Size * Size samples of Pixels whose rows start at First + I * Stride, and clamp them
   --  to a byte. Only the first Rows rows of coefficients may differ from zero. Coefficients is used as working
   --  space. Lossless selects the Walsh-Hadamard transform and requires Log2 = 2; ADST requires Log2 <= 4.
   procedure Add_Inverse_2D
     (Coefficients : in out Block;
      Log2         : Log2_Size;
      Kind         : Transform_Type;
      Lossless     : Boolean;
      Rows         : Positive;
      Pixels       : in out Pixel_Array;
      First        : Natural;
      Stride       : Positive)
   with Pre => Coefficients'First = 0 and then Coefficients'Length = 4 ** Log2 and then Rows <= 2 ** Log2
               and then (if Lossless then Log2 = 2)
               and then (if Kind /= DCT_DCT and then not Lossless then Log2 <= 4);

   --  The same for samples of Depth bits.
   procedure Add_Inverse_2D
     (Coefficients : in out Block;
      Log2         : Log2_Size;
      Kind         : Transform_Type;
      Lossless     : Boolean;
      Rows         : Positive;
      Pixels       : in out Deep_Array;
      First        : Natural;
      Stride       : Positive;
      Depth        : VP9_Samples.Deep_Depth)
   with Pre => Coefficients'First = 0 and then Coefficients'Length = 4 ** Log2 and then Rows <= 2 ** Log2
               and then (if Lossless then Log2 = 2)
               and then (if Kind /= DCT_DCT and then not Lossless then Log2 <= 4);

   --  Floor of X / 2 ** N rounded to nearest: Round2 of the specification (section 4.6).
   function Round2 (X : Value; N : Natural) return Value
   with Pre => N <= 62;

end Videolib.Internal.Codecs.VP9_Transforms;
