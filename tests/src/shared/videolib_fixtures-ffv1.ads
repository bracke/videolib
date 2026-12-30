--  @summary
--  The FFV1 oracle cases: what was encoded, with which settings, and the digest of each committed file.
--  @description
--  FFV1 has no conformance corpus with clear terms (docs/ROADMAP.md), so by owner decision (2026-12-25) the
--  M11 fixtures come from an independent offline oracle: the frames below are written by Pixel, encoded
--  losslessly by FFmpeg's FFV1 encoder through tools/bin/make_ffv1_oracle (never run by check_all or the
--  tests), and committed under tests/fixtures/ffv1/ with their SHA-256. Since FFV1 is lossless, a correct
--  decoder reproduces Pixel exactly: the expected samples come from this formula, not from FFmpeg.
package Videolib_Fixtures.FFV1 is

   --  The sample layout of a case, by the FFmpeg pixel format it is made from.
   --  @enum YUV420 8-bit YCbCr 4:2:0 (yuv420p).
   --  @enum YUV422 8-bit YCbCr 4:2:2 (yuv422p).
   --  @enum YUV444 8-bit YCbCr 4:4:4 (yuv444p).
   --  @enum Gray 8-bit luma only (gray).
   --  @enum RGB 8-bit RGB through the JPEG 2000 RCT (bgr0).
   --  @enum YUV411 8-bit YCbCr 4:1:1 (yuv411p).
   --  @enum YUV420_10 10-bit YCbCr 4:2:0 (yuv420p10le).
   --  @enum YUVA420 8-bit YCbCr 4:2:0 with alpha (yuva420p).
   --  @enum YUV410 8-bit YCbCr 4:1:0 (yuv410p).
   --  @enum YUV440 8-bit YCbCr 4:4:0 (yuv440p).
   --  @enum YUV420_9 9-bit YCbCr 4:2:0 (yuv420p9le).
   --  @enum YUV422_10 10-bit YCbCr 4:2:2 (yuv422p10le).
   --  @enum YUV440_10 10-bit YCbCr 4:4:0 (yuv440p10le).
   --  @enum YUV444_12 12-bit YCbCr 4:4:4 (yuv444p12le).
   --  @enum YUV422_14 14-bit YCbCr 4:2:2 (yuv422p14le).
   --  @enum YUV420_16 16-bit YCbCr 4:2:0 (yuv420p16le).
   --  @enum YUV444_16 16-bit YCbCr 4:4:4 (yuv444p16le).
   --  @enum Gray_9 9-bit luma only (gray9le).
   --  @enum Gray_12 12-bit luma only (gray12le).
   --  @enum Gray_14 14-bit luma only (gray14le).
   --  @enum Gray_16 16-bit luma only (gray16le).
   --  @enum Gray_Alpha 8-bit luma only with alpha (ya8).
   --  @enum YUVA422 8-bit YCbCr 4:2:2 with alpha (yuva422p).
   --  @enum YUVA444 8-bit YCbCr 4:4:4 with alpha (yuva444p).
   --  @enum YUVA420_9 9-bit YCbCr 4:2:0 with alpha (yuva420p9le).
   --  @enum YUVA422_10 10-bit YCbCr 4:2:2 with alpha (yuva422p10le).
   --  @enum YUVA444_12 12-bit YCbCr 4:4:4 with alpha (yuva444p12le).
   --  @enum YUVA420_16 16-bit YCbCr 4:2:0 with alpha (yuva420p16le).
   --  @enum RGB_9 9-bit RGB through the JPEG 2000 RCT (gbrp9le).
   --  @enum RGB_10 10-bit RGB through the JPEG 2000 RCT (gbrp10le).
   --  @enum RGB_12 12-bit RGB through the JPEG 2000 RCT (gbrp12le).
   --  @enum RGB_14 14-bit RGB through the JPEG 2000 RCT (gbrp14le).
   --  @enum RGB_16 16-bit RGB through the JPEG 2000 RCT (gbrp16le).
   --  @enum RGBA 8-bit RGB through the JPEG 2000 RCT with alpha (bgra).
   --  @enum RGBA_10 10-bit RGB through the JPEG 2000 RCT with alpha (gbrap10le).
   --  @enum RGBA_12 12-bit RGB through the JPEG 2000 RCT with alpha (gbrap12le).
   --  @enum RGBA_14 14-bit RGB through the JPEG 2000 RCT with alpha (gbrap14le).
   --  @enum RGBA_16 16-bit RGB through the JPEG 2000 RCT with alpha (gbrap16le).
   type Layout is
     (YUV420, YUV422, YUV444, Gray, RGB, YUV411, YUV420_10, YUVA420, YUV410, YUV440, YUV420_9,
      YUV422_10, YUV440_10, YUV444_12, YUV422_14, YUV420_16, YUV444_16, Gray_9, Gray_12, Gray_14, Gray_16, Gray_Alpha,
      YUVA422, YUVA444, YUVA420_9, YUVA422_10, YUVA444_12, YUVA420_16, RGB_9, RGB_10, RGB_12, RGB_14, RGB_16, RGBA,
      RGBA_10, RGBA_12, RGBA_14, RGBA_16);

   --  What the coded planes hold.
   --  @enum Luma_Only Y.
   --  @enum YCbCr Y, Cb and Cr.
   --  @enum RCT Green, blue and red through the JPEG 2000 RCT.
   type Colour_Model is (Luma_Only, YCbCr, RCT);

   --  A sample layout by its properties.
   --  @field Model What the planes hold.
   --  @field Bits Bits of a sample.
   --  @field Log2_H How many columns a chroma sample stands for, as a power of two.
   --  @field Log2_V How many rows, likewise.
   --  @field Alpha Whether an alpha plane follows.
   type Shape is record
      Model  : Colour_Model := YCbCr;
      Bits   : Positive := 8;
      Log2_H : Natural := 0;
      Log2_V : Natural := 0;
      Alpha  : Boolean := False;
   end record;

   --  The properties of a layout.
   --  @param Kind The layout.
   --  @return Its shape.
   function Shape_Of (Kind : Layout) return Shape;

   --  The coder_type requested.
   --  @enum Rice Golomb-Rice (coder_type 0).
   --  @enum Range_Default Range coder with the default state transition table (coder_type 1).
   --  @enum Range_Custom Range coder with a custom state transition table (coder_type 2).
   type Coder is (Rice, Range_Default, Range_Custom);

   --  A name or a digest.
   type Text is access constant String;

   --  The container of a case.
   --  @enum Matroska V_MS/VFW/FOURCC in Matroska.
   --  @enum AVI AVI.
   --  @enum QuickTime QuickTime.
   --  @enum MP4 An ISO base media file (brand mp42).
   type Container is (Matroska, AVI, QuickTime, MP4);

   --  One oracle case.
   --  @field Name The file name under tests/fixtures/ffv1/.
   --  @field Kind The sample layout.
   --  @field Width The frame width.
   --  @field Height The frame height.
   --  @field Frames The frame count.
   --  @field Entropy The coder.
   --  @field Large_Context Whether the large context model was requested.
   --  @field Slices The slice count requested.
   --  @field Slice_CRC Whether slice CRCs were requested.
   --  @field GOP The key frame interval (1: every frame is a key frame).
   --  @field Level The FFV1 version requested: 0, 1 or 3.
   --  @field Two_Pass Whether the encode ran two passes, so that the configuration record codes the initial
   --  context states the first pass measured.
   --  @field Digest The SHA-256 of the committed file, lowercase hexadecimal.
   --  @field Inside The container.
   type Case_Info is record
      Name          : not null Text;
      Kind          : Layout;
      Width         : Positive;
      Height        : Positive;
      Frames        : Positive;
      Entropy       : Coder;
      Large_Context : Boolean;
      Slices        : Positive;
      Slice_CRC     : Boolean;
      GOP           : Positive;
      Level         : Natural;
      Two_Pass      : Boolean;
      Digest        : not null Text;
      Inside        : Container := Matroska;
   end record;

   type Case_List is array (Positive range <>) of Case_Info;

   --  Every case.
   --  @return The cases.
   function Cases return Case_List;

   --  The plane count of the input frames.
   --  @param Kind The layout.
   --  @return 1 to 4.
   function Plane_Count (Kind : Shape) return Positive;

   --  The width of plane Plane of a Width-wide frame.
   --  @param Kind The layout.
   --  @param Plane The plane, from 1 (for RGB: 1 green, 2 blue, 3 red).
   --  @param Width The frame width.
   --  @return The plane width.
   function Plane_Width (Kind : Shape; Plane : Positive; Width : Positive) return Positive;

   --  The height of plane Plane of a Height-high frame.
   --  @param Kind The layout.
   --  @param Plane The plane, from 1.
   --  @param Height The frame height.
   --  @return The plane height.
   function Plane_Height (Kind : Shape; Plane : Positive; Height : Positive) return Positive;

   --  The sample of plane Plane at (X, Y) of frame Frame: flat blocks (run mode), smooth gradients and
   --  pseudo-random noise (large residuals and escape codes), changing from frame to frame.
   --  @param Kind The layout.
   --  @param Plane The plane, from 1.
   --  @param X The column.
   --  @param Y The row.
   --  @param Frame The frame, from 0.
   --  @return The sample.
   function Pixel (Kind : Shape; Plane : Positive; X, Y : Natural; Frame : Natural) return Natural;

   --  The frames of a case in the FFmpeg rawvideo layout of its pixel format.
   --  @param Item The case.
   --  @return The bytes.
   function Raw_Frames (Item : Case_Info) return Byte_Array;

   --  The FFmpeg pixel format name of a layout.
   --  @param Kind The layout.
   --  @return The name.
   function Pixel_Format_Name (Kind : Layout) return String;

   --  The fields of a configuration record (RFC 9043 section 4.2), for building records with chosen values. The
   --  quantization tables are fixed: per set, table 0 has six levels, table 1 three and tables 2 to 4 one, so
   --  each set has 28 contexts.
   --  @field Version version.
   --  @field Micro_Version micro_version.
   --  @field Coder_Type coder_type (2 codes a transition table that adds 1 to every default entry below 200).
   --  @field Colorspace colorspace_type.
   --  @field Bits bits_per_raw_sample.
   --  @field Chroma_Planes chroma_planes.
   --  @field Log2_H log2_h_chroma_subsample.
   --  @field Log2_V log2_v_chroma_subsample.
   --  @field Extra_Plane extra_plane.
   --  @field Num_H num_h_slices.
   --  @field Num_V num_v_slices.
   --  @field Set_Count quant_table_set_count.
   --  @field Overlong_Run Whether the first table's runs pass 128 entries.
   --  @field Many_Contexts Whether the tables give more than 32768 contexts.
   --  @field EC ec.
   --  @field Intra intra.
   --  @field Bad_CRC Whether the CRC is wrong.
   type Parameters is record
      Version       : Natural := 3;
      Micro_Version : Natural := 4;
      Coder_Type    : Natural := 1;
      Colorspace    : Natural := 0;
      Bits          : Natural := 8;
      Chroma_Planes : Boolean := True;
      Log2_H        : Natural := 1;
      Log2_V        : Natural := 1;
      Extra_Plane   : Boolean := False;
      Num_H         : Positive := 1;
      Num_V         : Positive := 1;
      Set_Count     : Natural := 1;
      Overlong_Run  : Boolean := False;
      Many_Contexts : Boolean := False;
      EC            : Natural := 0;
      Intra         : Natural := 0;
      Bad_CRC       : Boolean := False;
   end record;

   --  A frame of the Pixel formula encoded here rather than by FFmpeg, for layouts FFmpeg has no pixel format for:
   --  a key frame of one slice with the range coder, and the quantization tables of Parameters.
   --  @param Kind The layout.
   --  @param Width The frame width.
   --  @param Height The frame height.
   --  @param Frame The frame, from 0.
   --  @param Version 0, 1 or 3. For version 3 the stream needs the record of Parameters_Of (Kind).
   --  @return The packet.
   function Encoded_Frame
     (Kind : Shape; Width, Height : Positive; Frame : Natural; Version : Natural) return Byte_Array;

   --  The parameters of a version 3 stream of Encoded_Frame.
   --  @param Kind The layout.
   --  @return The parameters.
   function Parameters_Of (Kind : Shape) return Parameters is
     ((Colorspace => (if Kind.Model = RCT then 1 else 0), Bits => Kind.Bits, Chroma_Planes => Kind.Model /= Luma_Only,
       Log2_H => Kind.Log2_H, Log2_V => Kind.Log2_V, Extra_Plane => Kind.Alpha, EC => 1, others => <>));

   --  A configuration record with its CRC, range coded with an encoder that inverts RFC 9043 section 3.8.1.
   --  @param Item The fields.
   --  @return The record bytes.
   function Configuration_Record (Item : Parameters) return Byte_Array;

   --  The tests/fixtures/MANIFEST.md row of a case.
   --  @param Item The case.
   --  @param Size The size of its committed file.
   --  @return "| name | size | SHA-256 | description | licence |".
   function Manifest_Row (Item : Case_Info; Size : Natural) return String;

   --  The directory of the files, relative to the repository root.
   Directory : constant String := "tests/fixtures/ffv1";

end Videolib_Fixtures.FFV1;
