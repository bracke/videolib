--  @summary
--  Creates the codec implementation for a track's codec, or null when there is none.
package Videolib.Internal.Codecs.Factory is

   function Create (Codec : Codec_Id; Container : Container_Kind) return Codec_Access;

   --  Whether an implementation exists (it may still refuse a profile at Configure).
   function Has_Implementation (Codec : Codec_Id) return Boolean;

end Videolib.Internal.Codecs.Factory;
