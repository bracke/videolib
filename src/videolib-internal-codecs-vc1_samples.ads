with Interfaces;
with Videolib.Internal.Codecs.MPEG4_Samples;

--  @summary
--  The sample processing of VC-1 (SMPTE ST 421): inverse transforms, motion compensation, overlap smoothing and the
--  loop filter.
package Videolib.Internal.Codecs.VC1_Samples is

   use Interfaces;
   use MPEG4_Samples;

   ---------------------------------------------------------------------------------------------------------------
   --  Transforms (Annex A).

   --  Transform one part of an 8 x 8 block, in rows of 8: 8 or 4 columns and 8 or 4 rows, whose first coefficient is
   --  number First.
   procedure Transform
     (Block : Coefficient_Block; First : Natural; Columns, Rows : Positive; Result : in out Difference_Block)
     with Pre => Columns in 4 | 8 and then Rows in 4 | 8 and then First in 0 | 4 | 32 | 36
       and then First mod 8 + Columns <= 8 and then First / 8 + Rows <= 8;

   ---------------------------------------------------------------------------------------------------------------
   --  Motion compensation (8.3.6.5).

   --  What the samples of a reference become before they are used: intensity compensation and range reduction.
   type Sample_Map is array (Unsigned_8) of Unsigned_8;
   --  One map for the even and one for the odd lines of a frame.
   type Map_Pair is array (Natural range 0 .. 1) of Sample_Map;

   Same : constant Sample_Map := [for V in Unsigned_8 => V];

   --  A plane that predictions are taken from. Its first sample is number First. Around it the outer samples repeat;
   --  Interleaved says that above and below, the lines of each field repeat by themselves. Every_Other: line L stands
   --  for line 2 * L + Parity of a plane whose outer lines repeat as those of a frame.
   type Source_View is record
      First       : Natural := 0;
      Stride      : Positive := 1;
      Width       : Positive := 1;
      Height      : Positive := 1;
      Interleaved : Boolean := False;
      Every_Other : Boolean := False;
      Parity      : Natural range 0 .. 1 := 0;
      Mapped      : Boolean := False;
   end record;

   --  The Width x Rows samples whose first one lies at (X, Y) in units of a quarter of a sample. Rounding is RND.
   --  Bilinear chooses between the two filters. The result starts at To. Even lines go through the first map, odd
   --  ones through the second, if View.Mapped is set.
   procedure Fetch
     (Source   : Pixel_Array;
      View     : Source_View;
      Maps     : Map_Pair;
      X, Y     : Place;
      Width    : Block_Side;
      Rows     : Block_Side;
      Bilinear : Boolean;
      Rounding : Natural;
      Result   : in out Prediction;
      To       : Natural := 0)
     with Pre => Rounding <= 1 and then To + (Rows - 1) * Prediction_Stride + Width <= Prediction'Length;

   ---------------------------------------------------------------------------------------------------------------
   --  Smoothing.

   --  Smooth two samples on either side of an edge between intra blocks (8.5), before they are clipped. Odd is True
   --  for the rows or columns 1, 3, 5 and 7, counted from 1.
   procedure Smooth (A0, A1, B1, B0 : in out Difference; Odd : Boolean);

   --  Filter four pairs of samples along an edge (8.6.4). At_Sample is the first sample after the edge; Across leads
   --  from sample to sample over the edge and Along to the next pair.
   procedure Filter_Segment
     (Plane : in out Pixel_Array; At_Sample : Natural; Across, Along : Positive; Quantizer : Positive)
     with Pre => At_Sample >= Plane'First + 4 * Across
       and then At_Sample + 3 * Across + 3 * Along <= Plane'Last;

end Videolib.Internal.Codecs.VC1_Samples;
