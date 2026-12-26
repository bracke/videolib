with Ada.Streams;

--  The M18-03 benchmark datasets: what each file holds, how it is made, and the SHA-256 it must have.
--
--  The source pictures are computed here, deterministically. The raw Y4M files are written by this package; the
--  coded files are encoded offline by FFmpeg (make_benchmark_samples, owner decision 2026-12-25 extending the
--  M11 offline oracle) with single-threaded, bit-exact settings. The files are large and are not committed:
--  they go to tests/fixtures/benchmark/, and their digests below make every regeneration checkable.
package Videolib_Benchmark_Cases is

   --  The directory below the repository root.
   Directory : constant String := "tests/fixtures/benchmark";

   --  The coding of a case.
   type Codec_Kind is (Raw_Y4M, MJPEG_AVI, VP8_WebM, VP9_WebM, VP9_MP4, FFV1_Matroska);

   --  The picture content. Synthetic: smooth moving gradients and a moving block. Noisy: the same with
   --  pseudo-random noise of amplitude 32 in every plane, which defeats prediction and raises the bit rate.
   type Content_Kind is (Synthetic, Noisy);

   --  A resolution of the target table.
   type Resolution is (P480, P720, P1080);

   Frames : constant := 30;
   Rate   : constant := 30;

   function Width (Size : Resolution) return Positive is
     (case Size is when P480 => 854, when P720 => 1_280, when P1080 => 1_920);

   function Height (Size : Resolution) return Positive is
     (case Size is when P480 => 480, when P720 => 720, when P1080 => 1_080);

   function Label (Size : Resolution) return String is
     (case Size is when P480 => "480p", when P720 => "720p", when P1080 => "1080p");

   type Text_Access is not null access constant String;

   type Case_Info is record
      Name    : Text_Access;
      Codec   : Codec_Kind;
      Content : Content_Kind;
      Size    : Resolution;
      Digest  : Text_Access;
   end record;

   type Case_List is array (Positive range <>) of Case_Info;

   function Cases return Case_List;

   --  Whether the decoder of a codec has a parallel path (and so is measured with several workers).
   function Parallel (Codec : Codec_Kind) return Boolean is
     (Codec in MJPEG_AVI | VP8_WebM | VP9_WebM | VP9_MP4 | FFV1_Matroska);

   function Codec_Label (Codec : Codec_Kind) return String is
     (case Codec is
         when Raw_Y4M => "raw (Y4M)", when MJPEG_AVI => "MJPEG (AVI)", when VP8_WebM => "VP8 (WebM)",
         when VP9_WebM => "VP9 (WebM)", when VP9_MP4 => "VP9 (MP4)", when FFV1_Matroska => "FFV1 (Matroska)");

   --  One source picture as planar 8-bit YCbCr 4:2:0 (Y, then Cb, then Cr), rows without padding.
   function Picture (Content : Content_Kind; Size : Resolution; Index : Natural)
      return Ada.Streams.Stream_Element_Array;

   --  The FFmpeg arguments after the input, up to the output path, for a coded case.
   type Argument_List is array (Positive range <>) of Text_Access;

   function Encoder_Arguments (Item : Case_Info) return Argument_List
     with Pre => Item.Codec /= Raw_Y4M;

end Videolib_Benchmark_Cases;
