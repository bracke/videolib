--  @summary
--  Whether this build of the library contains the AVC (H.264) decoder.
--  @description
--  The build option VIDEOLIB_AVC of videolib.gpr selects one of two bodies: "enabled", the default,
--  compiles the decoder; "disabled" leaves its sources out altogether. docs/CODEC_REVIEW.md says why.
package Videolib.Internal.Codecs.AVC_Option is

   function Enabled return Boolean;

   --  A new decoder; null when the build has none.
   function Create return Codec_Access;

end Videolib.Internal.Codecs.AVC_Option;
