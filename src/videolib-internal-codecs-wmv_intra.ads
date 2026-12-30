with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Samples;

--  @summary
--  The second way to code intra pictures of Windows Media Video 8, which version 9 kept before it became a standard:
--  blocks are predicted from the samples around them, in one of twelve directions.
package Videolib.Internal.Codecs.WMV_Intra is

   --  Decode a picture of Columns x Rows macroblocks into its planes, whose rows are 16 and 8 * Columns samples long.
   --  Double is twice the quantizer, plus one with a half step, and Offset is added to every level's magnitude.
   --  Smooth: edges are filtered. Valid is False for a damaged picture.
   procedure Decode
     (S             : in out MPEG4_Bits.Bit_Source;
      Luma          : in out MPEG4_Samples.Pixel_Array;
      Blue, Red     : in out MPEG4_Samples.Pixel_Array;
      Columns, Rows : Positive;
      Double        : Positive;
      Offset        : Natural;
      Smooth        : Boolean;
      Valid         : out Boolean)
     with Pre => Double in 2 .. 63 and then Offset <= 31
       and then Luma'First = 0 and then Blue'First = 0 and then Red'First = 0;

end Videolib.Internal.Codecs.WMV_Intra;
