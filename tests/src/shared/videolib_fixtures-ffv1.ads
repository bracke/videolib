--  @summary
--  The FFV1 oracle cases: what was encoded, with which settings, and the digest of each committed file.
--  @description
--  FFV1 has no conformance corpus with clear terms (docs/ROADMAP.md), so by owner decision (2026-12-25) the
--  M11 fixtures come from an independent offline oracle: the frames below are written by Pixel, encoded
--  losslessly by FFmpeg's FFV1 encoder through tools/bin/make_ffv1_oracle (never run by check_all or the
--  tests), and committed under tests/fixtures/ffv1/ with their SHA-256. Since FFV1 is lossless, a correct
--  decoder reproduces Pixel exactly: the expected samples come from this formula, not from FFmpeg.
package Videolib_Fixtures.FFV1 is

   --  The sample layout of a case.
   --  @enum YUV420 8-bit YCbCr 4:2:0 (FFmpeg yuv420p).
   --  @enum YUV422 8-bit YCbCr 4:2:2 (yuv422p).
   --  @enum YUV444 8-bit YCbCr 4:4:4 (yuv444p).
   --  @enum Gray 8-bit luma only (gray).
   --  @enum RGB 8-bit RGB through the JPEG 2000 RCT (bgr0).
   --  @enum YUV411 8-bit YCbCr 4:1:1 (yuv411p), outside the supported subset.
   --  @enum YUV420_10 10-bit YCbCr 4:2:0 (yuv420p10le), outside the supported subset.
   --  @enum YUVA420 8-bit YCbCr 4:2:0 with a transparency plane (yuva420p), outside the supported subset.
   type Layout is (YUV420, YUV422, YUV444, Gray, RGB, YUV411, YUV420_10, YUVA420);

   --  The coder_type requested.
   --  @enum Rice Golomb-Rice (coder_type 0).
   --  @enum Range_Default Range coder with the default state transition table (coder_type 1).
   --  @enum Range_Custom Range coder with a custom state transition table (coder_type 2).
   type Coder is (Rice, Range_Default, Range_Custom);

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
   --  @field Level The FFV1 version requested (3, or 1 for the refused case).
   --  @field Two_Pass Whether the encode ran two passes, so that the configuration record codes the initial
   --  context states the first pass measured.
   --  @field Digest The SHA-256 of the committed file, lowercase hexadecimal.
   type Case_Info is record
      Name          : not null access constant String;
      Kind          : Layout;
      Width         : Positive;
      Height        : Positive;
      Frames        : Positive;
      Entropy       : Coder;
      Large_Context : Boolean;
      Slices        : Positive;
      Slice_CRC     : Boolean;
      GOP           : Positive;
      Level         : Positive;
      Two_Pass      : Boolean;
      Digest        : not null access constant String;
   end record;

   type Case_List is array (Positive range <>) of Case_Info;

   --  Every case.
   --  @return The cases.
   function Cases return Case_List;

   --  Whether a layout is inside the supported subset.
   --  @param Kind The layout.
   --  @return True for 8-bit YCbCr 4:2:0, 4:2:2, 4:4:4, gray and RGB.
   function Supported (Kind : Layout) return Boolean is (Kind in YUV420 .. RGB);

   --  The plane count of the input frames.
   --  @param Kind The layout.
   --  @return 1 to 4.
   function Plane_Count (Kind : Layout) return Positive;

   --  The width of plane Plane of a Width-wide frame.
   --  @param Kind The layout.
   --  @param Plane The plane, from 1 (for RGB: 1 green, 2 blue, 3 red).
   --  @param Width The frame width.
   --  @return The plane width.
   function Plane_Width (Kind : Layout; Plane : Positive; Width : Positive) return Positive;

   --  The height of plane Plane of a Height-high frame.
   --  @param Kind The layout.
   --  @param Plane The plane, from 1.
   --  @param Height The frame height.
   --  @return The plane height.
   function Plane_Height (Kind : Layout; Plane : Positive; Height : Positive) return Positive;

   --  The sample of plane Plane at (X, Y) of frame Frame: flat blocks (run mode), smooth gradients and
   --  pseudo-random noise (large residuals and escape codes), changing from frame to frame.
   --  @param Kind The layout (10-bit for YUV420_10).
   --  @param Plane The plane, from 1.
   --  @param X The column.
   --  @param Y The row.
   --  @param Frame The frame, from 0.
   --  @return The sample.
   function Pixel (Kind : Layout; Plane : Positive; X, Y : Natural; Frame : Natural) return Natural;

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
