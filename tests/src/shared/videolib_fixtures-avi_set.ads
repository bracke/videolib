with Jpeglib.Encoding;
with Videolib_Fixtures.AVI;
with Videolib_Fixtures.JPEG;

--  @summary
--  The AVI fixtures of the catalogue and the tests.
--  @description
--  Each function describes one file through Videolib_Fixtures.AVI; the expected pixels are the fixture
--  patterns at the frame numbers given, and the expected times follow from the stream headers stated here.
package Videolib_Fixtures.AVI_Set is

   --  BI_RGB 24-bit, 5x3 (rows padded from 15 to 16 bytes), bottom-up, 10 fps, 3 frames; idx1 relative;
   --  an odd 3-byte JUNK chunk before movi; INFO title "rgb fixture".
   --  @return The file.
   function RGB24_Bottom_Up return Byte_Array;

   --  BI_RGB 32-bit, 4x2, top-down (negative height), 30000/1001 fps, 2 frames; idx1 with file offsets.
   --  @return The file.
   function RGB32_Top_Down return Byte_Array;

   --  YUY2 8x4, 25 fps, 3 frames grouped in rec lists, no index.
   --  @return The file.
   function YUY2_No_Index return Byte_Array;

   --  I420 (or YV12 with Swap) 5x3, 25 fps, 2 frames; idx1 relative.
   --  @param Swap Whether to write YV12.
   --  @return The file.
   function Planar_420 (Swap : Boolean) return Byte_Array;

   --  MJPEG 32x16 4:2:0 baseline, dwStart 2 at 25 fps: frames 0, 1, a dropped (empty) chunk, 2, 3, so the
   --  pictures are at ticks 2, 3, 5 and 6. Interleaved PCM audio: 8-bit mono 11025 Hz, dwSampleSize 1,
   --  chunks of 441 bytes (odd, padded). vprp aspect 16:9. idx1 relative.
   --  @return The file.
   function MJPEG_With_Audio return Byte_Array;

   --  MJPEG 24x16 4:2:2 progressive, 3 frames over a RIFF AVI and a RIFF AVIX with OpenDML indexes.
   --  @return The file.
   function MJPEG_Progressive_OpenDML return Byte_Array;

   --  MJPEG 16x16 4:2:0 baseline without DHT segments (the Annex K convention), 3 frames; idx1 relative.
   --  @return The file.
   function MJPEG_Without_Tables return Byte_Array;

   --  The MJPEG chunks of a 16x16 picture sequence.
   --  @param Frames How many.
   --  @param Kind What the pictures hold.
   --  @param Subsampling Their chroma subsampling.
   --  @param Progressive Whether progressive.
   --  @param Width The width.
   --  @param Height The height.
   --  @return One chunk per picture, stream 0.
   function Pictures
     (Frames      : Positive;
      Kind        : JPEG.Picture_Kind := JPEG.Colour_Picture;
      Subsampling : Jpeglib.Encoding.Chroma_Subsampling := Jpeglib.Encoding.Subsampling_420;
      Progressive : Boolean := False;
      Width       : Positive := 16;
      Height      : Positive := 16) return AVI.Chunk_Vectors.Vector;

   --  A video stream header for MJPEG.
   --  @param Width The width.
   --  @param Height The height.
   --  @return The stream.
   function MJPEG_Stream (Width, Height : Positive) return AVI.Stream;

end Videolib_Fixtures.AVI_Set;
