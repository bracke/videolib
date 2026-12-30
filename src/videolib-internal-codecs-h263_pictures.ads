with Videolib.Internal.Codecs.H263_Headers;
with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Frames;
with Videolib.Internal.Codecs.MPEG4_Pictures;

--  @summary
--  The macroblocks of an H.263 picture, in groups of blocks or slices.
--  @description
--  Besides the baseline: Annexes D (motion over picture edges and long vectors), F (four vectors and overlapped
--  prediction), G and M (PB frames), I (advanced intra coding), J (deblocking filter), K (slices), S (alternative
--  inter codes) and T (modified quantization).
package Videolib.Internal.Codecs.H263_Pictures is

   --  Decode what follows a picture header into picture F.Target. With a twin, the picture between the reference and
   --  this one goes to slot Twin; Gap is the time from the reference to this picture, in the ticks of the twin's time.
   procedure Decode
     (S      : in out MPEG4_Bits.Bit_Source;
      F      : in out MPEG4_Frames.Frame_State;
      Header : H263_Headers.Picture_Header;
      Gap    : Positive;
      Twin   : MPEG4_Pictures.Slot;
      Env    : in out Environment;
      Status : out Status_Code);

   --  The deblocking filter of Annex J over all blocks of picture F.Target. Fine_Chroma: chroma has quantizers of its
   --  own (Annex T).
   procedure Filter_Picture (F : in out MPEG4_Frames.Frame_State; Fine_Chroma : Boolean);

end Videolib.Internal.Codecs.H263_Pictures;
