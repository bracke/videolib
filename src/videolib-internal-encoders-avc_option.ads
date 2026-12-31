--  @summary
--  The H.264 encoder, if this build has H.264.
package Videolib.Internal.Encoders.AVC_Option is

   function Enabled return Boolean;

   --  An encoder, or null without H.264; with On_Card one that uses the graphics card, or null in a build that does
   --  not.
   function Create (On_Card : Boolean := False) return Encoder_Access;

end Videolib.Internal.Encoders.AVC_Option;
