with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.VC1_Headers;
with Videolib.Internal.Codecs.VC1_Macroblocks;

--  @summary
--  The macroblocks of predicted and bidirectional interlaced VC-1 pictures (SMPTE ST 421, clause 10): of frames, whose
--  macroblocks choose between frame and field motion, and of single fields.
package Videolib.Internal.Codecs.VC1_Interlaced is

   --  Decode rows First .. Last of macroblocks, whose slice was started. Valid is False for damage.
   procedure Decode_Rows
     (S           : in out MPEG4_Bits.Bit_Source;
      F           : in out VC1_Macroblocks.Picture_State;
      First, Last : Natural;
      Valid       : out Boolean)
     with Pre => F.Frame.Mode in VC1_Headers.Interlaced_Frame | VC1_Headers.Interlaced_Fields
       and then F.Coding.Kind in VC1_Headers.Predicted | VC1_Headers.Bidirectional;

end Videolib.Internal.Codecs.VC1_Interlaced;
