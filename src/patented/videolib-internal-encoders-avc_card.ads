--  H.264 encoded on the graphics card, or on the processor where the card cannot: when it refuses the video, and when
--  it stops working. Environment.Card says whether the latter is wanted.
package Videolib.Internal.Encoders.AVC_Card is

   --  An encoder, or null in a build that does not use graphics cards.
   function Create return Encoder_Access;

end Videolib.Internal.Encoders.AVC_Card;
