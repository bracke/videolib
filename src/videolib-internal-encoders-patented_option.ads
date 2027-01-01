--  @summary
--  The encoders of H.264 and VP9, if this build has the formats that patents may cover.
package Videolib.Internal.Encoders.Patented_Option is

   --  An encoder of AVC or VP9, or null without these formats; with On_Card one that uses the graphics card, which
   --  only AVC has, or null in a build that does not.
   function Create (Codec : Codec_Id; On_Card : Boolean := False) return Encoder_Access
     with Pre => Codec in AVC | VP9;

end Videolib.Internal.Encoders.Patented_Option;
