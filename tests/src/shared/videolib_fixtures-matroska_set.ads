with Ada.Containers.Vectors;
with Interfaces;
with Videolib_Fixtures.Matroska;

--  @summary
--  The Matroska and WebM fixtures of the catalogue, with the packets each one must yield.
--  @description
--  Each fixture is built together with its expected packet list, from the same frame bytes, so a test can
--  compare every packet's track, payload, times and flags exactly. Times are in nanoseconds.
package Videolib_Fixtures.Matroska_Set is

   --  One packet a fixture must yield.
   --  @field Track The track number.
   --  @field PTS The presentation time.
   --  @field Duration The duration; -1 when unknown.
   --  @field Key The key flag.
   --  @field Discardable The discardable flag.
   --  @field Data The payload.
   type Expected_Packet is record
      Track       : Positive := 1;
      PTS         : Long_Long_Integer := 0;
      Duration    : Long_Long_Integer := -1;
      Key         : Boolean := True;
      Discardable : Boolean := False;
      Data        : Builder;
   end record;

   --  Packets in file order.
   package Expected_Vectors is new Ada.Containers.Vectors (Positive, Expected_Packet);

   --  A fixture and its packets.
   --  @field File The bytes.
   --  @field Packets The packets of every track, in file order.
   type Fixture is record
      File    : Builder;
      Packets : Expected_Vectors.Vector;
   end record;

   --  Options of the raw fixture, for the hostile variants built from it.
   --  @field Cues Write Cues (and their SeekHead entry).
   --  @field Bad_Cue_Position Point every cue at the Tracks element instead of a Cluster.
   --  @field Cyclic_Seek_Head Add a second SeekHead that points back at the first and at itself.
   --  @field Corrupt_Cluster_CRC Store a wrong CRC-32 in the first Cluster.
   type Raw_Options is record
      Cues                : Boolean := True;
      Bad_Cue_Position    : Boolean := False;
      Cyclic_Seek_Head    : Boolean := False;
      Corrupt_Cluster_CRC : Boolean := False;
   end record;

   --  The width and height of the raw fixture's I420 pictures.
   Raw_Width  : constant := 8;
   Raw_Height : constant := 6;

   --  The UID of the raw fixture's video track.
   Raw_Video_UID : constant := 16#1234_5678_9ABC#;

   --  The raw fixture: an I420 8x6 video track with five pictures, a PCM audio track with Xiph, fixed and EBML
   --  laced blocks and a discardable block, a UTF-8 subtitle in a BlockGroup with BlockDuration, an AVC track,
   --  a negative relative timestamp, a ReferenceBlock, CRC-32 on Info and the first Cluster, Void elements,
   --  and a SeekHead leading to Cues, Tags (file and track, one nested SimpleTag), Chapters and an Attachment
   --  after the Clusters.
   --  @param Options The variant.
   --  @return The fixture.
   function Raw_Laced (Options : Raw_Options := (others => <>)) return Fixture;

   --  The I420 picture of the raw fixture's frame.
   --  @param Frame The frame number.
   --  @return Its Y, Cb and Cr planes.
   function Raw_Picture (Frame : Natural) return Builder;

   --  The bytes removed by header stripping in the MJPEG fixture.
   Stripped : constant Byte_Array := [16#FF#, 16#D8#, 16#FF#];

   --  The MJPEG fixture: an unknown-size Segment holding three unknown-size Clusters of two 16x16 baseline
   --  JPEG pictures each, header stripping of the first three bytes, no Cues, and a Tags element after the
   --  last Cluster that ends it.
   --  @return The fixture; its packets carry the complete pictures.
   function MJPEG_Unknown_Sizes return Fixture;

   --  The WebM fixture: VP8 32x16 and Opus tracks with CodecPrivate, CodecDelay and SeekPreRoll, key and
   --  delta frames, and Cues.
   --  @return The fixture.
   function WebM_VP8_Opus return Fixture;

   --  An EBML header and a Segment around arbitrary Segment children, for hostile variants.
   --  @param Doc The DocType.
   --  @param Children The Segment's children.
   --  @param Unknown Write the Segment with an unknown size.
   --  @return The file.
   function Wrap (Doc : String; Children : Builder; Unknown : Boolean := False) return Builder;

   --  An Info element with a 1 ms TimestampScale.
   --  @return The element.
   function Basic_Info return Builder;

   --  A Tracks element with one I420 8x6 video track (number 1) followed by Extra inside the TrackEntry.
   --  @param Extra Additional TrackEntry children.
   --  @param Codec The CodecID.
   --  @return The element.
   function Basic_Tracks (Extra : Builder := (others => <>); Codec : String := "V_UNCOMPRESSED") return Builder;

   --  The 64-bit FNV-1a digest of a builder, for comparing payloads.
   --  @param Data The bytes.
   --  @return The digest.
   function Digest (Data : Builder) return Interfaces.Unsigned_64;

   --  One-frame list.
   --  @param Frame The frame.
   --  @return The list.
   function One (Frame : Builder) return Matroska.Frame_Vectors.Vector;

end Videolib_Fixtures.Matroska_Set;
