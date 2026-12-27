with Videolib.Internal.Codecs.AVC;

package body Videolib.Internal.Codecs.AVC_Option is

   function Enabled return Boolean is (True);

   function Create return Codec_Access is (new AVC.AVC_Decoder);

end Videolib.Internal.Codecs.AVC_Option;
