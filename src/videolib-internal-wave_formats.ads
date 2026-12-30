with Videolib.Tracks;

--  @summary
--  The codecs behind WAVE format tags.
--  @description
--  AVI sound streams and Matroska A_MS/ACM tracks describe their sound with a WAVEFORMATEX, whose tag names the codec.
package Videolib.Internal.Wave_Formats is

   --  The codec of a format tag.
   --  @param Tag The tag; for WAVE_FORMAT_EXTENSIBLE the one its sub-format holds.
   --  @return The codec; Other_Audio when videolib does not know the tag. A-law and mu-law count as PCM.
   function Codec_Of_Tag (Tag : Natural_64) return Codec_Id is
     (case Tag is
         when 16#0001# | 16#0003# | 16#0006# | 16#0007# => PCM_Audio,
         when 16#0002# | 16#0011# => ADPCM,
         when 16#0050# => MP2,
         when 16#0055# => MP3,
         when 16#0038# | 16#0057# => AMR_NB,
         when 16#0058# => AMR_WB,
         when 16#00FF# | 16#1600# | 16#1610# | 16#706D# | 16#4143# => AAC,
         when 16#2000# => AC3,
         when 16#2001# => DTS,
         when 16#F1AC# => FLAC,
         when 16#A109# => Speex,
         when 16#0160# | 16#0161# => WMA,
         when 16#0162# => WMA_Pro,
         when 16#0163# => WMA_Lossless,
         when 16#000A# => WMA_Voice,
         when 16#674F# .. 16#6751# | 16#676F# .. 16#6771# => Vorbis,
         when others => Other_Audio);

   --  The codec of a WAVEFORMATEX.
   --  @param Format The structure with its extension.
   --  @return The codec; Other_Audio when the structure is too short to have a tag.
   function Codec_Of (Format : Videolib.Tracks.Byte_Vectors.Vector) return Codec_Id;

end Videolib.Internal.Wave_Formats;
