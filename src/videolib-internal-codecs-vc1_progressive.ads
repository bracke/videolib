with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.VC1_Macroblocks;

--  @summary
--  The macroblocks of progressive VC-1 pictures (SMPTE ST 421, clause 8), and of all intra pictures.
package Videolib.Internal.Codecs.VC1_Progressive is

   --  Decode rows First .. Last of macroblocks, whose slice was started. Valid is False for damage.
   procedure Decode_Rows
     (S           : in out MPEG4_Bits.Bit_Source;
      F           : in out VC1_Macroblocks.Picture_State;
      First, Last : Natural;
      Valid       : out Boolean);

end Videolib.Internal.Codecs.VC1_Progressive;
