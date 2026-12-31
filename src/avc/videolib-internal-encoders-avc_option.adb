with Videolib.Internal.Encoders.AVC;
with Videolib.Internal.Encoders.AVC_Card;

package body Videolib.Internal.Encoders.AVC_Option is

   function Enabled return Boolean is (True);

   function Create (On_Card : Boolean := False) return Encoder_Access is
     (if On_Card then AVC_Card.Create else new AVC.AVC_Encoder);

end Videolib.Internal.Encoders.AVC_Option;
