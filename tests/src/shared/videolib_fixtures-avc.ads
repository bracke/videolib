--  @summary
--  Independent AVC streams (M13-11, M13-12) of the coding tools for which the ITU publishes no conformance stream
--  or only very large ones.
--  @description
--  The pictures come from closed-form formulas (Raw_Frames). FFmpeg 6.1.1 (libx264) or the ITU's reference encoder
--  JM 19.1 encodes them once, by tools/bin/make_avc_samples, and the byte streams are committed under Directory with
--  their SHA-256. The oracle of a stream coded without loss is its source; of any other, the pictures of FFmpeg's or
--  the ITU's decoder, or of the ITU's encoder for switching SP slices, whose chroma the ITU's decoder rebuilds with
--  a wrong sign. Neither program is ever run by the tests.
package Videolib_Fixtures.AVC is

   --  Where the streams are committed, relative to the repository root.
   Directory : constant String := "tests/fixtures/avc";

   Width  : constant := 64;
   Height : constant := 64;
   --  Pictures of every stream.
   Frames : constant := 5;

   --  Who encodes a stream, and whose pictures it is checked against.
   --  @enum X264 Encoded by FFmpeg with libx264, decoded by FFmpeg.
   --  @enum X264_Lossless Encoded by FFmpeg with libx264; the pictures are the source's.
   --  @enum JM_Decoder Encoded and decoded by JM.
   --  @enum JM_Encoder Encoded by JM, whose own reconstruction counts.
   --  @enum JM_Lossless Encoded by JM; the pictures are the source's, scaled to the coded depths.
   type Maker is (X264, X264_Lossless, JM_Decoder, JM_Encoder, JM_Lossless);

   --  The planes of the source, all of 8 bits.
   --  @enum Alone Y without chroma (gray).
   --  @enum Halved Y, Cb and Cr with chroma halved both ways (4:2:0).
   --  @enum Wide Chroma halved across (4:2:2).
   --  @enum Full Chroma of full size (4:4:4).
   --  @enum Green_First G, B and R.
   type Planes is (Alone, Halved, Wide, Full, Green_First);

   --  One stream.
   --  @field Name The file name under Directory.
   --  @field By Its encoder and oracle.
   --  @field Source The source's planes.
   --  @field Woven Whether the source is interlaced, its fields at different times.
   --  @field Luma_Depth Bits of the coded luma samples.
   --  @field Chroma_Depth Bits of the coded chroma samples.
   --  @field Options The encoder's arguments apart from the common ones, separated by blanks.
   --  @field Content What the stream has, for the manifest.
   --  @field Digest The SHA-256 of the file.
   --  @field Pictures The MD5 of all pictures as videolib gives them: planes in order, rows without padding, samples
   --  of more than 8 bits as two bytes with the lower first, all planes at the deeper depth.
   type Case_Info is record
      Name         : not null access constant String;
      By           : Maker;
      Source       : Planes;
      Woven        : Boolean;
      Luma_Depth   : Positive;
      Chroma_Depth : Positive;
      Options      : not null access constant String;
      Content      : not null access constant String;
      Digest       : not null access constant String;
      Pictures     : not null access constant String;
   end record;

   type Case_List is array (Positive range <>) of Case_Info;

   --  Every stream.
   --  @return The cases.
   function Cases return Case_List;

   --  The source pictures: planes in order, rows without padding.
   --  @param Format The planes.
   --  @param Woven Give odd rows the picture of half a frame later.
   --  @return The bytes.
   function Raw_Frames (Format : Planes; Woven : Boolean := False) return Byte_Array;

   --  The number of planes of a source picture.
   --  @param Format The planes.
   --  @return 1 or 3.
   function Plane_Count (Format : Planes) return Positive is (if Format = Alone then 1 else 3);

   --  Bytes of the luma plane and of each chroma plane of a source picture.
   --  @param Format The planes.
   --  @param Plane 1 for luma, 2 or 3 for chroma.
   --  @return The number of samples.
   function Plane_Size (Format : Planes; Plane : Positive) return Positive;

   --  The MANIFEST.md row of a case with the given file size.
   --  @param Item The case.
   --  @param Size The file size.
   --  @return The row.
   function Manifest_Row (Item : Case_Info; Size : Natural) return String;

end Videolib_Fixtures.AVC;
