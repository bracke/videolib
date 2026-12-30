with Videolib.Tracks;

--  @summary
--  The codecs behind the four-character codes of AVI and of Matroska's V_MS/VFW/FOURCC tracks.
package Videolib.Internal.Video_Tags is

   --  The codec of a code, for compressed video.
   --  @param Tag The code as stored, letters in any case.
   --  @return The codec; Other_Video when videolib does not know the code.
   function Codec_Of (Tag : String) return Codec_Id
     with Pre => Tag'Length = 4;

   --  The code in a BITMAPINFOHEADER.
   --  @param Format The structure.
   --  @return Its biCompression; empty when the structure is too short.
   function Tag_Of (Format : Videolib.Tracks.Byte_Vectors.Vector) return String;

   --  The four letters that name a track's format, in capitals: where Matroska carries a Windows header, those in it.
   --  @param Track The track.
   --  @return The letters, or whatever else its container names the format by.
   function Letters (Track : Videolib.Tracks.Track_Info) return String;

end Videolib.Internal.Video_Tags;
