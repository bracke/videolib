package body Videolib.Internal.Wave_Formats is

   function Codec_Of (Format : Videolib.Tracks.Byte_Vectors.Vector) return Codec_Id is
      Length : constant Natural := Natural (Format.Length);

      function U16 (At_Byte : Natural) return Natural_64 is
        (Natural_64 (Format.Element (At_Byte)) + 256 * Natural_64 (Format.Element (At_Byte + 1)))
        with Pre => At_Byte + 1 < Length;
   begin
      if Length < 2 then
         return Other_Audio;
      elsif U16 (0) = 16#FFFE# and then Length >= 26 then
         --  WAVE_FORMAT_EXTENSIBLE: the sub-format GUID starts with the format tag.
         return Codec_Of_Tag (U16 (24));
      else
         return Codec_Of_Tag (U16 (0));
      end if;
   end Codec_Of;

end Videolib.Internal.Wave_Formats;
