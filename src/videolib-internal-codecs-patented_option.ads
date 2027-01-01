--  @summary
--  The decoders of the formats that patents may cover, if this build of the library has them.
--  @description
--  The build option MEDIA_PATENTED_FORMATS of videolib.gpr selects one of two bodies: "disabled", the default,
--  leaves the sources of these decoders out altogether; "enabled" compiles them. docs/CODEC_REVIEW.md says why.
package Videolib.Internal.Codecs.Patented_Option is

   --  A new decoder of AVC, VP9, VC1, ProRes or VC3; null when the build has none.
   function Create (Codec : Codec_Id) return Codec_Access
     with Pre => Codec in AVC | VP9 | VC1 | ProRes | VC3;

end Videolib.Internal.Codecs.Patented_Option;
