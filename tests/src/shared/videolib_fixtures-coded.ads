--  @summary
--  Small video files made by independent encoders, for the formats added after the first release.
--  @description
--  The pictures come from closed-form formulas (Raw_Frames). FFmpeg 6.1.1 encodes them once, by
--  tools/bin/make_coded_samples, and the files are committed under Directory with their SHA-256. These formats let a
--  decoder's inverse transform round in its own way, so no two decoders agree in every sample. The tool therefore
--  compares videolib's pictures with FFmpeg's when a file is made, demands that no sample differs by more than the
--  case allows, and pins the digest of videolib's pictures. FFmpeg is never run by the tests.
package Videolib_Fixtures.Coded is

   --  Where the files are committed, relative to the repository root.
   Directory : constant String := "tests/fixtures/coded";

   --  The formats, by the milestone that needs the file.
   --  @enum MPEG4 MPEG-4 Part 2 (M23).
   --  @enum H263 H.263 and Sorenson's variant (M23).
   --  @enum Microsoft Microsoft's MPEG-4 variants (M23).
   --  @enum MPEG12 MPEG-1 and MPEG-2 video (M14).
   --  @enum Windows Windows Media Video 7 and 8, and ASF files (M29).
   --  @enum Streams MPEG transport and program streams and bare pictures (M24), but for H.264.
   --  @enum AVC_Streams The same with H.264, which a build may leave out.
   --  @enum Ogg_Video Theora in Ogg and Matroska, and VP8 in Ogg (M28).
   --  @enum Flash Flash video, but for H.264 (M28).
   --  @enum AVC_Flash Flash video with H.264 (M28).
   --  @enum Studio Production formats and MXF of 8 bits (M30).
   --  @enum VP9_HDR High dynamic range in VP9, 10 bits (M25).
   --  @enum AVC_HDR High dynamic range in H.264, 10 bits (M25).
   --  @enum Deep_Studio Production formats and MXF of 4:2:2 and 10 bits (M30).
   --  @enum Full_Studio Production formats of 4:4:4, encoded from 10 bits and with 12 or 16 when decoded (M30).
   type Group is (MPEG4, H263, Microsoft, MPEG12, Windows, Streams, AVC_Streams, Ogg_Video, Flash, AVC_Flash,
                  Studio, VP9_HDR, AVC_HDR, Deep_Studio, Full_Studio);

   --  The formats that need the H.264 decoder.
   subtype AVC_Group is Group
     with Static_Predicate => AVC_Group in AVC_Streams | AVC_Flash | AVC_HDR;

   --  The formats whose source has 10 bits, stored in 16 with the lower byte first.
   subtype Deep_Group is Group range VP9_HDR .. Full_Studio;

   --  How a file is made and checked.
   --  @enum FFmpeg Encoded by FFmpeg; no sample differs from its decoder's by more than Allowed.
   --  @enum FFmpeg_Reversible The same with an FFmpeg whose MPEG-4 encoder writes the reversible coefficient codes.
   --  @enum Source_Closer Encoded by FFmpeg, whose decoder departs from the specification; videolib's pictures are
   --  at least as near to the source as FFmpeg's.
   type Maker is (FFmpeg, FFmpeg_Reversible, Source_Closer);

   --  One file.
   --  @field Name The file name under Directory.
   --  @field Kind Its format.
   --  @field By How it is made and checked.
   --  @field Width The pictures' width.
   --  @field Height The pictures' height.
   --  @field Woven Whether the source is interlaced, its fields at different times.
   --  @field Tall_Chroma Whether chroma has a row for each luma row, 4:2:2 instead of 4:2:0.
   --  @field Frames The number of pictures.
   --  @field Allowed The largest difference of a sample to FFmpeg's.
   --  @field Options The encoder's arguments apart from the common ones, separated by blanks.
   --  @field Content What the file has, for the manifest.
   --  @field Digest The SHA-256 of the file.
   --  @field Pictures The MD5 of all pictures as videolib gives them: planes in order, rows without padding.
   type Case_Info is record
      Name          : not null access constant String;
      Kind          : Group;
      By            : Maker;
      Width, Height : Positive;
      Woven         : Boolean;
      Tall_Chroma   : Boolean;
      Frames        : Positive;
      Allowed       : Natural;
      Options       : not null access constant String;
      Content       : not null access constant String;
      Digest        : not null access constant String;
      Pictures      : not null access constant String;
   end record;

   type Case_List is array (Positive range <>) of Case_Info;

   --  Whether a case has transparency: only those that say with how many bits.
   --  @param Item The case.
   --  @return True if so.
   function Has_Alpha (Item : Case_Info) return Boolean;

   --  Whether a build needs the formats with patents (MEDIA_PATENTED_FORMATS) to play a case.
   --  @param Item The case.
   --  @return True if so.
   function Is_Patented (Item : Case_Info) return Boolean;

   --  Every file.
   --  @return The cases.
   function Cases return Case_List;

   --  The source pictures of a case: planes in order, rows without padding.
   --  @param Item The case.
   --  @return The bytes.
   function Raw_Frames (Item : Case_Info) return Byte_Array;

   --  The MANIFEST.md row of a case with the given file size.
   --  @param Item The case.
   --  @param Size The file size.
   --  @return The row.
   function Manifest_Row (Item : Case_Info; Size : Natural) return String;

end Videolib_Fixtures.Coded;
