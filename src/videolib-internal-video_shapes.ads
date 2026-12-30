with Videolib.Tracks;
with Videolib.Internal.MPEG_Units;

--  @summary
--  Describes a video track by its first picture.
--  @description
--  For containers that hold bare MPEG, H.264 or VC-1 pictures and know little about them.
package Videolib.Internal.Video_Shapes is

   --  How the pictures of a codec are found.
   --  @param Codec The codec.
   --  @return The form.
   function Form_Of (Codec : Codec_Id) return MPEG_Units.Video_Form
     with Pre => Codec in MPEG1_Video | MPEG2_Video | MPEG4_Part2 | AVC | VC1;

   --  Fill in what a cutter found; what it did not find stays. A track of which nothing can be decoded becomes
   --  Unsupported_Feature.
   --  @param Track The track.
   --  @param Shape What was found.
   --  @param Most The largest codec configuration accepted.
   procedure Describe
     (Track : in out Videolib.Tracks.Track_Info; Shape : MPEG_Units.Stream_Shape; Most : Byte_Count);

end Videolib.Internal.Video_Shapes;
