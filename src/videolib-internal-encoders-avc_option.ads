--  @summary
--  The H.264 encoder, if this build has H.264.
package Videolib.Internal.Encoders.AVC_Option is

   function Enabled return Boolean;

   --  An encoder, or null without H.264.
   function Create return Encoder_Access;

end Videolib.Internal.Encoders.AVC_Option;
