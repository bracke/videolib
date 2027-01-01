--  What a layer of scalable video takes from the layer below when that has pictures of another size or kind: motion,
--  intra samples and residuals (F.6 and F.8.6). Everything is made for one macroblock at a time, as it is parsed.
private package Videolib.Internal.Codecs.AVC.Resampling is

   --  How the pictures in progress of two decoders lie on each other.
   --  @param Own The decoder of the layer in work.
   --  @param Below That of the layer below.
   --  @param Place Where that layer lies.
   --  @param Cropped Whether each picture gives its own place.
   function Map_Of
     (Own : AVC_Decoder; Below : View_Access; Place : Layer_Placement; Cropped : Boolean) return Layer_Map;

   --  The motion for the macroblock at Address (F.8.6.1). It is intra when only intra macroblocks lie below. Direct
   --  tells of a B slice; Lists are the references of the slice.
   procedure Take_Motion
     (Codec   : AVC_Decoder;
      Address : Natural;
      Field   : Boolean;
      Double  : Boolean;
      Lists   : Reference_Lists;
      Result  : out Motion);

   --  Predict the samples of a macroblock from the intra samples of the layer below (F.8.6.2).
   procedure Take_Intra (Codec : in out AVC_Decoder; Address : Natural; Field : Boolean; Constrained : Boolean);

   --  Predict the residual kept of a macroblock from that of the layer below (F.8.6.3).
   procedure Take_Residual (Codec : in out AVC_Decoder; Address : Natural; Field : Boolean);

   --  The luma samples of a macroblock, by line and column, that lie on intra macroblocks of the layer below.
   type Sample_Mask is array (Natural range 0 .. 15, Natural range 0 .. 15) of Boolean;
   function Intra_Below (Codec : AVC_Decoder; Address : Natural; Field : Boolean) return Sample_Mask;

end Videolib.Internal.Codecs.AVC.Resampling;
