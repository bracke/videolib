with Interfaces;
with Videolib.Internal.Codecs.AVC_Entropy;
with Videolib.Internal.Codecs.AVC_Planes;
with Videolib.Internal.Codecs.AVC_Tables;
with Videolib.Internal.Encoders.AVC_Writing;
with Videolib.Internal.Encoders.Measures;

--  @summary
--  The forward transforms and the quantisation that belong to the inverse ones of Rec. ITU-T H.264 (clause 8.5) with
--  flat scaling lists, for 8-bit samples.
package Videolib.Internal.Encoders.AVC_Transforms is

   use Interfaces;
   use Videolib.Internal.Codecs;

   subtype Pixel_Array is Measures.Pixel_Array;
   subtype QP_Range is AVC_Tables.QP_Range;

   type Coefficients is array (Natural range <>) of Integer_32;
   subtype Small_Block is Coefficients (0 .. 15);   --  in raster order
   subtype Large_Block is Coefficients (0 .. 63);
   subtype Quad is Coefficients (0 .. 3);

   --  The transform of A - B.
   procedure Forward_4x4
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Into : out Small_Block);
   procedure Forward_8x8
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Into : out Large_Block);

   --  How levels are chosen.
   --  @field Thorough Weigh what each level costs against what it corrects, else round with a dead zone.
   --  @field Intra Whether the dead zone is the narrower one of intra blocks.
   --  @field Lambda 16 times the squared error that a bit is worth.
   type Choice is record
      Thorough : Boolean := False;
      Intra    : Boolean := False;
      Lambda   : Integer_64 := 16;
   end record;

   --  Levels in scanning order: from position First on, 0 or 1, of a 4x4 block, and of an 8x8 block.
   procedure Quantise_4x4
     (Block    : Small_Block;
      QP       : QP_Range;
      First    : Natural;
      Category : AVC_Entropy.Block_Category;
      How      : Choice;
      Costs    : AVC_Writing.Bin_Costs;
      Levels   : out AVC_Writing.Level_Array;
      Any      : out Boolean)
     with Pre => First <= 1 and then Levels'Length = 16;
   procedure Quantise_8x8
     (Block  : Large_Block;
      QP     : QP_Range;
      How    : Choice;
      Costs  : AVC_Writing.Bin_Costs;
      Levels : out AVC_Writing.Level_Array;
      Any    : out Boolean)
     with Pre => Levels'Length = 64;

   --  The DC levels of an Intra_16x16 macroblock, given and taken by the raster order of its blocks, in scanning order.
   procedure Quantise_Luma_DC
     (Values : Small_Block; QP : QP_Range; Levels : out AVC_Writing.Level_Array; Any : out Boolean)
     with Pre => Levels'Length = 16;
   procedure Quantise_Chroma_DC
     (Values : Quad; QP : QP_Range; Intra : Boolean; Levels : out AVC_Writing.Level_Array; Any : out Boolean)
     with Pre => Levels'Length = 4;

   ---------------------------------------------------------------------------------------------------------------
   --  Back to what the inverse transforms of the decoder take.

   subtype Residual is AVC_Planes.Pixel_Samples.Residual;

   procedure Scale_4x4
     (Levels : AVC_Writing.Level_Array; QP : QP_Range; First : Natural; Into : in out Residual; At_First : Natural)
     with Pre => First <= 1 and then Levels'Length = 16;
   procedure Scale_8x8
     (Levels : AVC_Writing.Level_Array; QP : QP_Range; Into : in out Residual; At_First : Natural)
     with Pre => Levels'Length = 64;
   procedure Scale_Luma_DC (Levels : AVC_Writing.Level_Array; QP : QP_Range; Into : out Small_Block)
     with Pre => Levels'Length = 16;
   procedure Scale_Chroma_DC (Levels : AVC_Writing.Level_Array; QP : QP_Range; Into : out Quad)
     with Pre => Levels'Length = 4;

   --  QPc of table 8-15 without an offset.
   function Chroma_QP (QP : QP_Range) return QP_Range is
     (case QP is
         when 0 .. 29 => QP, when 30 => 29, when 31 => 30, when 32 => 31, when 33 | 34 => 32, when 35 => 33,
         when 36 | 37 => 34, when 38 | 39 => 35, when 40 | 41 => 36, when 42 .. 44 => 37, when 45 .. 47 => 38,
         when 48 .. 51 => 39);

end Videolib.Internal.Encoders.AVC_Transforms;
