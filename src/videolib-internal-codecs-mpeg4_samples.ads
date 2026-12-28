with Interfaces;
with Videolib.Internal.Sample_Filters;

--  @summary
--  The sample processing that MPEG-4 Part 2 and H.263 share: the inverse transform and motion compensation with
--  half-sample, quarter-sample and warped positions.
--  @description
--  A reference is a plane of Width x Height samples. Positions outside it take the nearest sample inside, however
--  far away they lie.
package Videolib.Internal.Codecs.MPEG4_Samples is

   use Interfaces;
   subtype Pixel_Array is Sample_Filters.Pixel_Array;

   --  Signed sums, with an arithmetic shift.
   type Term is new Integer_32;
   pragma Provide_Shift_Operators (Term);

   subtype Coefficient is Term range -2_048 .. 2_047;
   type Coefficient_Block is array (Natural range 0 .. 63) of Coefficient;

   subtype Difference is Term range -2 ** 15 .. 2 ** 15 - 1;
   type Difference_Block is array (Natural range 0 .. 63) of Difference;

   --  The 8x8 inverse DCT, in raster order, not clipped.
   procedure Transform (Block : Coefficient_Block; Result : out Difference_Block);

   --  Write or add an 8x8 block to a plane, clipped to 0 .. 255.
   procedure Put (Block : Difference_Block; Plane : in out Pixel_Array; At_Sample : Natural; Stride : Positive);
   procedure Add (Block : Difference_Block; Plane : in out Pixel_Array; At_Sample : Natural; Stride : Positive);

   --  A plane that predictions are taken from, of Height lines. A view of one field takes every second line (Step is
   --  2), from line Parity on. Around the plane its outer samples repeat; above and below, the fields too repeat the
   --  first and the last line of the whole picture.
   type Plane_View is record
      Stride : Positive := 1;
      Width  : Positive := 1;
      Height : Positive := 1;
      Step   : Positive range 1 .. 2 := 1;
      Parity : Natural range 0 .. 1 := 0;
   end record;

   --  Predicted samples, in rows of Prediction_Stride.
   Prediction_Stride : constant := 16;
   subtype Prediction is Pixel_Array (0 .. 16 * Prediction_Stride - 1);

   subtype Block_Side is Positive range 1 .. 16;

   --  The largest distance of a block from a plane that makes a difference is far below this.
   subtype Place is Integer range -2 ** 20 .. 2 ** 20;

   --  The Width x Rows samples whose first one lies at (X, Y) in units of half a sample; Rounding is 0 or 1 and
   --  lowers the rounding constant. The result starts at To.
   procedure Fetch_Half
     (Source   : Pixel_Array;
      View     : Plane_View;
      X, Y     : Place;
      Width    : Block_Side;
      Rows     : Block_Side;
      Rounding : Natural;
      Result   : in out Prediction;
      To       : Natural := 0)
     with Pre => Rounding <= 1 and then To + (Rows - 1) * Prediction_Stride + Width <= Prediction'Length;

   --  The same with (X, Y) in units of a quarter of a sample. The filter's window ends at the edge of the block,
   --  where it is mirrored.
   procedure Fetch_Quarter
     (Source   : Pixel_Array;
      View     : Plane_View;
      X, Y     : Place;
      Width    : Block_Side;
      Rows     : Block_Side;
      Rounding : Natural;
      Result   : in out Prediction;
      To       : Natural := 0)
     with Pre => Rounding <= 1 and then To + (Rows - 1) * Prediction_Stride + Width <= Prediction'Length;

   --  Global motion. The sample in column I and row J of the block is taken at (X + Dxx * I + Dxy * J,
   --  Y + Dyx * I + Dyy * J), in units of 2 ** -(Accuracy + Shift) sample, rounded down to 2 ** -Accuracy.
   type Warp_Position is record
      X, Y               : Integer_64 := 0;
      Dxx, Dxy, Dyx, Dyy : Integer_64 := 0;
      Shift              : Natural range 0 .. 20 := 0;
      Accuracy           : Positive range 1 .. 4 := 1;
   end record;

   procedure Fetch_Warped
     (Source   : Pixel_Array;
      View     : Plane_View;
      From     : Warp_Position;
      Side     : Block_Side;
      Rounding : Natural;
      Result   : in out Prediction)
     with Pre => Rounding <= 1;

   --  Value / 2 ** Count, rounded down.
   function Floor (Value : Integer_64; Count : Natural) return Integer_64;

   --  The rounded mean of two predictions, into the first one.
   procedure Average (Into : in out Prediction; Other : Prediction);

end Videolib.Internal.Codecs.MPEG4_Samples;
