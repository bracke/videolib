with Videolib.Internal.Codecs.AVC;
with Videolib.Internal.Codecs.ProRes;
with Videolib.Internal.Codecs.VC1;
with Videolib.Internal.Codecs.VC3;
with Videolib.Internal.Codecs.VP9;

package body Videolib.Internal.Codecs.Patented_Option is

   function Create (Codec : Codec_Id) return Codec_Access is
     (case Codec is
         when Videolib.AVC    => new AVC.AVC_Decoder,
         when Videolib.VP9    => new VP9.VP9_Decoder,
         when Videolib.VC1    => new VC1.VC1_Decoder,
         when Videolib.ProRes => new ProRes.ProRes_Decoder,
         when Videolib.VC3    => new VC3.VC3_Decoder,
         when others          => null);

end Videolib.Internal.Codecs.Patented_Option;
