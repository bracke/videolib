with Videolib.Internal.Codecs.MPEG4_Samples;

--  @summary
--  The sample processing of Windows Media Video 7 and 8: their inverse transforms, whose rounding decoders must
--  repeat, and the finer motion compensation of version 8.
package Videolib.Internal.Codecs.WMV_Samples is

   use MPEG4_Samples;

   --  The parts a block is transformed in: the whole, two halves of four rows, two of four columns, or quarters.
   type Shape is (Whole, Wide, Tall, Small);

   --  The transform of version 7, and of the parts of blocks in version 8 and in version 9 before the standard. The
   --  part is the first one of the block, in rows of 8; what is outside it stays.
   procedure Transform_Seven (Block : Coefficient_Block; Part : Shape; Result : in out Difference_Block);

   --  The transform of whole blocks in version 8, also for coefficients of more than 12 bits.
   procedure Transform_Eight (Block : Difference_Block; Result : out Difference_Block);

   function Widened (Block : Coefficient_Block) return Difference_Block is
     ([for I in Block'Range => Difference (Block (I))]);

   --  Add the first Columns x Rows differences to a plane.
   procedure Add_Part
     (Block         : Difference_Block;
      Columns, Rows : Positive;
      Plane         : in out Pixel_Array;
      At_Sample     : Natural;
      Stride        : Positive)
     with Pre => Columns <= 8 and then Rows <= 8;

   --  The 16 x 16 samples at column X and row Y, moved right by Quarters of a sample and, if Half_Down is set, down
   --  by half a sample.
   procedure Fetch_Fine
     (Source    : Pixel_Array;
      View      : Plane_View;
      X, Y      : Place;
      Quarters  : Natural;
      Half_Down : Boolean;
      Result    : in out Prediction)
     with Pre => Quarters <= 3 and then View.Step = 1;

end Videolib.Internal.Codecs.WMV_Samples;
