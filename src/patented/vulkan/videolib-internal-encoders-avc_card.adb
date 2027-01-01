with Videolib.Internal.Encoders.AVC_Card_Coding;

package body Videolib.Internal.Encoders.AVC_Card is

   function Create return Encoder_Access is (new AVC_Card_Coding.Card_Encoder);

end Videolib.Internal.Encoders.AVC_Card;
