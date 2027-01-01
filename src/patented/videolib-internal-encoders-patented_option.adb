with Videolib.Internal.Codecs.VP9.Encoding;
with Videolib.Internal.Encoders.AVC;
with Videolib.Internal.Encoders.AVC_Card;

package body Videolib.Internal.Encoders.Patented_Option is

   function Create (Codec : Codec_Id; On_Card : Boolean := False) return Encoder_Access is
     (if On_Card then (if Codec = Videolib.AVC then AVC_Card.Create else null)
      elsif Codec = Videolib.AVC then new AVC.AVC_Encoder
      else new Videolib.Internal.Codecs.VP9.Encoding.VP9_Encoder);

end Videolib.Internal.Encoders.Patented_Option;
