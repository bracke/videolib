with Videolib.Internal.Encoders.AVC;

package body Videolib.Internal.Encoders.AVC_Option is

   function Enabled return Boolean is (True);

   function Create return Encoder_Access is (new AVC.AVC_Encoder);

end Videolib.Internal.Encoders.AVC_Option;
