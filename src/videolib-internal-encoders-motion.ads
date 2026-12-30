with Interfaces;
with Videolib.Internal.Encoders.Measures;
with Videolib.Internal.Encoders.Stills;
with Videolib.Internal.Sample_Filters;

--  @summary
--  Reference pictures and the search for motion of the encoders for VP8 and VP9.
--  @description
--  Vectors are in eighths of a sample of the plane they are for. A block between samples comes from two passes of an
--  eight-tap filter, first along the rows; the filters of VP8 have zeros at both ends.
package Videolib.Internal.Encoders.Motion is

   use Interfaces;

   subtype Pixel_Array is Measures.Pixel_Array;

   type Vector is record
      Row, Col : Integer_16 := 0;
   end record;

   ---------------------------------------------------------------------------------------------------------------

   --  A plane with a border on every side that repeats its edges.
   Border : constant := 32;

   --  Halves, if there are any, hold what lies half a sample to the right (1), below (2), and both (3), nearly: they
   --  are for the search alone.
   type Half_Planes is array (Positive range 1 .. 3) of Stills.Pixel_Access;
   type Reference_Plane is record
      Width, Height : Positive := 1;
      Stride        : Positive := 1;
      Origin        : Natural := 0;
      Data          : Stills.Pixel_Access;
      Halves        : Half_Planes;
   end record;

   function Size_Of (Width, Height : Positive) return Byte_Count is
     (Byte_Count (Width + 2 * Border) * Byte_Count (Height + 2 * Border));

   procedure Allocate (R : in out Reference_Plane; Width, Height : Positive; With_Halves : Boolean := False);
   procedure Free (R : in out Reference_Plane);

   --  Copy Rows rows from First of a plane whose rows are Stride apart, with their borders to the left and right.
   procedure Take
     (R : in out Reference_Plane; From : Pixel_Array; Stride : Positive; First_Row, Last_Row : Natural);

   --  Repeat the first and last row above and below.
   procedure Extend (R : in out Reference_Plane);

   --  Fill rows of the planes of halves, after Extend. Rows are counted from the first of the border; there are
   --  R.Height + 2 * Border of them.
   procedure Fill_Halves (R : Reference_Plane; First_Row, Last_Row : Natural);

   ---------------------------------------------------------------------------------------------------------------

   --  The filter for each eighth.
   type Kernel_Set is array (Natural range 0 .. 7) of Sample_Filters.Tap_Set;

   --  How far a block may reach out of the picture: nothing is gained farther out.
   Reach : constant := 16;

   --  Whether the reference has the samples for the vector of the block at (X, Y), Width x Height samples large.
   function Inside
     (R : Reference_Plane; X, Y : Natural; Row, Col : Integer; Width, Height : Positive) return Boolean is
     (8 * (X + Reach) + Col >= 0 and then 8 * (Y + Reach) + Row >= 0
      and then 8 * (X + Width - R.Width - Reach) + Col <= 0
      and then 8 * (Y + Height - R.Height - Reach) + Row <= 0)
     with Inline;

   --  Whether the block may be given the vector. None lies wholly above the picture: threaded decoders in use take
   --  it that such a one needs no row of the reference, and do not wait for the first.
   function Usable
     (R : Reference_Plane; X, Y : Natural; Row, Col : Integer; Width, Height : Positive) return Boolean is
     (Inside (R, X, Y, Row, Col, Width, Height) and then 8 * (Y + Height) + Row >= 0)
     with Inline;

   procedure Fetch
     (R       : Reference_Plane;
      X, Y    : Natural;
      V       : Vector;
      Width   : Positive;
      Height  : Positive;
      Kernels : Kernel_Set;
      Into    : in out Pixel_Array;
      First   : Natural;
      Stride  : Positive)
     with Pre => Width <= 64 and then Height <= 64
                 and then Inside (R, X, Y, Integer (V.Row), Integer (V.Col), Width, Height);

   --  The same with sixteenths of a sample, for halved chroma, whose vectors reach as far as those of luma do.
   type Fine_Kernel_Set is array (Natural range 0 .. 15) of Sample_Filters.Tap_Set;
   procedure Fetch_Fine
     (R        : Reference_Plane;
      X, Y     : Natural;
      Row, Col : Integer;
      Width    : Positive;
      Height   : Positive;
      Kernels  : Fine_Kernel_Set;
      Into     : in out Pixel_Array;
      First    : Natural;
      Stride   : Positive)
     with Pre => Width <= 64 and then Height <= 64 and then Width mod 4 = 0;

   --  Those of Measures for blocks up to 64 samples wide and high.
   function Difference
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Width, Height : Positive) return Natural;
   function Transformed
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Width, Height : Positive) return Natural;
   function Squares
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Width, Height : Positive) return Natural;

   ---------------------------------------------------------------------------------------------------------------

   --  What a difference to the predicted vector costs in 256ths of a bit, for rows and columns, by the number of
   --  steps; one that is not in the table cannot be coded.
   type Difference_Costs is array (Natural range <>, Integer range <>) of Natural;

   type Vector_List is array (Positive range <>) of Vector;

   --  @field Step The smallest step of a vector: 2 for quarters, 1 for eighths.
   --  @field Lambda What a bit is worth in transformed differences, times 16.
   --  @field Wide Whether to look far away if nothing near is good.
   --  @field Limit Find nothing if the best in whole samples costs more than this.
   --  @field Whole Whether to stop at whole samples: Cost is then 16 times the sum of absolute differences, and bits.
   --  @field Close Whether to stay near the vectors to begin with.
   type Search_Plan is record
      How    : Effort := Normal;
      Step   : Positive := 2;
      Lambda : Positive := 16;
      Wide   : Boolean := False;
      Limit  : Natural := Natural'Last;
      Whole  : Boolean := False;
      Close  : Boolean := False;
   end record;

   --  Find the vector for the block at (X, Y) of the picture whose sample is at At_Source.
   --  @param Guess The predicted vector.
   --  @param Near Vectors to begin with.
   --  @param Found The best.
   --  @param Cost 16 times its transformed difference, and its bits times Lambda; Natural'Last if there is none.
   procedure Search
     (Source    : Pixel_Array;
      At_Source : Natural;
      Stride    : Positive;
      R         : Reference_Plane;
      X, Y      : Natural;
      Width     : Positive;
      Height    : Positive;
      Kernels   : Kernel_Set;
      Costs     : Difference_Costs;
      Plan      : Search_Plan;
      Guess     : Vector;
      Near      : Vector_List;
      Found     : out Vector;
      Cost      : out Natural);

end Videolib.Internal.Encoders.Motion;
