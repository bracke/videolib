--  @summary
--  Independent interoperability samples (M17-04): one file per required container and codec binding, written by
--  FFmpeg offline from this project's frames.
--  @description
--  Each case's frames come from closed-form formulas (Raw_Frames writes them as FFmpeg raw video); FFmpeg 6.1.1
--  encodes and multiplexes them once, by tools/bin/make_interop_samples, and the outputs are committed under
--  Directory with their SHA-256. A case's oracle is the source itself for lossless codecs, a PSNR bound for
--  MJPEG (JPEG decoders may differ within the standard's accuracy), and the per-frame MD5 of FFmpeg's own
--  decoder for VP8 and AVC, whose reconstruction the specification makes exact. FFmpeg is never run by the tests.
package Videolib_Fixtures.Interop is

   --  Where the samples are committed, relative to the repository root.
   Directory : constant String := "tests/fixtures/interop";

   --  The containers of the samples.
   --  @enum Y4M_File YUV4MPEG2.
   --  @enum AVI_File RIFF AVI.
   --  @enum GIF_File GIF.
   --  @enum Matroska_File Matroska.
   --  @enum WebM_File WebM.
   --  @enum MP4_File ISO BMFF MP4.
   --  @enum MOV_File QuickTime.
   --  @enum FLV_File Flash video.
   type Container is (Y4M_File, AVI_File, GIF_File, Matroska_File, WebM_File, MP4_File, MOV_File, FLV_File);

   --  The codecs of the samples.
   --  @enum Raw Uncompressed video.
   --  @enum MJPEG Motion JPEG.
   --  @enum GIF_Codec GIF animation.
   --  @enum VP8_Codec VP8.
   --  @enum VP9_Codec VP9 (lossless mode).
   --  @enum AVC_Codec H.264.
   --  @enum Screen_1 Flash Screen Video.
   --  @enum Screen_2 Flash Screen Video version 2.
   type Codec is (Raw, MJPEG, GIF_Codec, VP8_Codec, VP9_Codec, AVC_Codec, Screen_1, Screen_2);

   --  The raw video FFmpeg reads.
   --  @enum YUV420P Planar Y, Cb, Cr with chroma halved both ways (limited range).
   --  @enum YUVJ420P As YUV420P, full range (JPEG).
   --  @enum Gray One luma plane.
   --  @enum BGR24 Packed B, G, R.
   --  @enum RGB24 Packed R, G, B.
   --  @enum YUYV422 Packed Y0 Cb Y1 Cr.
   type Source_Format is (YUV420P, YUVJ420P, Gray, BGR24, RGB24, YUYV422);

   --  How decoded frames are checked.
   --  @enum Exact Every decoded sample equals the source.
   --  @enum Lossy Every plane is within Min_PSNR of the source.
   --  @enum Decoder_Digests Each decoded frame's MD5 equals FFmpeg's decoder's.
   type Oracle_Kind is (Exact, Lossy, Decoder_Digests);

   --  At least this PSNR (dB) per plane for Lossy cases.
   Min_PSNR : constant := 38.0;

   Width  : constant := 32;
   Height : constant := 24;
   Frames : constant := 4;

   type Digest_List is array (1 .. Frames) of not null access constant String;

   --  One sample.
   --  @field Name The file name under Directory.
   --  @field Box The container.
   --  @field Kind The codec.
   --  @field Source The raw video given to FFmpeg.
   --  @field Oracle How decoded frames are checked.
   --  @field Digest The SHA-256 of the file.
   --  @field Frame_Digests For Decoder_Digests: FFmpeg's per-frame MD5 of the decoded yuv420p picture.
   type Case_Info is record
      Name          : not null access constant String;
      Box           : Container;
      Kind          : Codec;
      Source        : Source_Format;
      Oracle        : Oracle_Kind;
      Digest        : not null access constant String;
      Frame_Digests : Digest_List;
   end record;

   type Case_List is array (Positive range <>) of Case_Info;

   --  Every sample.
   --  @return The cases.
   function Cases return Case_List;

   --  Whether a build needs the formats with patents (MEDIA_PATENTED_FORMATS) to play a case.
   --  @param Item The case.
   --  @return True if so.
   function Is_Patented (Item : Case_Info) return Boolean;

   --  The number of planes FFmpeg's raw video of a format has.
   --  @param Format The format.
   --  @return 1 or 3.
   function Plane_Count (Format : Source_Format) return Positive;

   --  The bytes per row of a plane.
   --  @param Format The format.
   --  @param Plane The plane (1-based).
   --  @return The row length.
   function Row_Bytes (Format : Source_Format; Plane : Positive) return Positive;

   --  The rows of a plane.
   --  @param Format The format.
   --  @param Plane The plane (1-based).
   --  @return The row count.
   function Rows (Format : Source_Format; Plane : Positive) return Positive;

   --  Byte X of row Y of a plane of frame F of the source (X counts bytes in packed formats).
   --  @param Format The format.
   --  @param Plane The plane (1-based).
   --  @param X The byte in the row.
   --  @param Y The row.
   --  @param F The frame (0-based).
   --  @return The byte.
   function Source_Byte (Format : Source_Format; Plane : Positive; X, Y, F : Natural) return Natural;

   --  The red, green and blue of a pixel of the packed RGB sources.
   --  @param Component 1 red, 2 green, 3 blue.
   --  @param X The column.
   --  @param Y The row.
   --  @param F The frame.
   --  @return The value.
   function RGB (Component : Positive; X, Y, F : Natural) return Natural;

   --  The frames of a case as FFmpeg raw video (planes in order, rows without padding).
   --  @param Format The source format.
   --  @return The bytes.
   function Raw_Frames (Format : Source_Format) return Byte_Array;

   --  FFmpeg's name of a source format.
   --  @param Format The format.
   --  @return The pix_fmt name.
   function Pixel_Format_Name (Format : Source_Format) return String;

   --  The MANIFEST.md row of a case with the given file size.
   --  @param Item The case.
   --  @param Size The file size.
   --  @return The row.
   function Manifest_Row (Item : Case_Info; Size : Natural) return String;

end Videolib_Fixtures.Interop;
