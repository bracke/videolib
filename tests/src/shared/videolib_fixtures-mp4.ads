with Ada.Containers.Vectors;

--  @summary
--  Writer of ISO base media (MP4) and QuickTime test files.
--  @description
--  Builds files from a description of their tracks and samples, following the box syntax of ISO/IEC
--  14496-12 (as published in the MPEG file format conformance framework) and the QuickTime File Format,
--  independently of the demultiplexer: the writer lays out the media data, writes the movie box before or
--  after it, compresses the sample tables into runs, and computes for every sample the packet the library
--  must deliver (file offset, size, decode and presentation time, sync flag, bytes).
package Videolib_Fixtures.MP4 is

   --  A box with a 32-bit size.
   --  @param Kind The four-character type.
   --  @param Content The payload.
   --  @return The box.
   function Box (Kind : String; Content : Builder) return Builder;

   --  A box with a 64-bit size (size field 1).
   --  @param Kind The four-character type.
   --  @param Content The payload.
   --  @return The box.
   function Large_Box (Kind : String; Content : Builder) return Builder;

   --  A full box: version, 24-bit flags, payload.
   --  @param Kind The four-character type.
   --  @param Version The version.
   --  @param Flags The flags.
   --  @param Content The payload after the flags.
   --  @return The box.
   function Full_Box (Kind : String; Version : Natural; Flags : Natural; Content : Builder) return Builder;

   --  One sample.
   --  @field Data The sample bytes.
   --  @field Duration The decode duration (time-to-sample delta) in media units.
   --  @field Composition The composition offset in media units.
   --  @field Sync Whether it is a sync sample.
   type Sample is record
      Data        : Builder;
      Duration    : Natural := 1;
      Composition : Integer := 0;
      Sync        : Boolean := True;
   end record;

   package Sample_Vectors is new Ada.Containers.Vectors (Positive, Sample);
   package Count_Vectors is new Ada.Containers.Vectors (Positive, Positive);

   --  How sample sizes are written.
   --  @enum Sizes_Table stsz with one entry per sample.
   --  @enum Sizes_Constant stsz with one size for all samples (they must be equal).
   --  @enum Compact_4 stz2 with 4-bit fields.
   --  @enum Compact_8 stz2 with 8-bit fields.
   --  @enum Compact_16 stz2 with 16-bit fields.
   type Size_Table is (Sizes_Table, Sizes_Constant, Compact_4, Compact_8, Compact_16);

   --  How sync samples are written.
   --  @enum Sync_Auto stss only when some sample is not a sync sample.
   --  @enum Sync_Always stss always.
   --  @enum Sync_Empty stss without entries (no sample is a sync sample).
   type Sync_Table is (Sync_Auto, Sync_Always, Sync_Empty);

   --  One edit list entry.
   --  @field Duration The segment duration in movie units.
   --  @field Media_Time The media start time, or -1 for an empty edit.
   --  @field Rate The 16.16 media rate.
   type Edit is record
      Duration   : Long_Long_Integer := 0;
      Media_Time : Long_Long_Integer := 0;
      Rate       : Integer := 16#1_0000#;
   end record;

   package Edit_Vectors is new Ada.Containers.Vectors (Positive, Edit);

   --  The linear part of a transformation matrix, each value -1, 0 or 1 (written as 16.16).
   type Turn is record
      A, B, C, D : Integer := 0;
   end record;

   Upright_Turn : constant Turn := (1, 0, 0, 1);

   --  One track.
   --  @field Handler The handler type (vide, soun, text, ...).
   --  @field Sample_Entry The complete sample entry box.
   --  @field Samples The samples in decode order.
   --  @field Timescale The media time scale.
   --  @field Chunks The samples per successive chunk; the last value repeats; empty means 1.
   --  @field Sizes The sample size table kind.
   --  @field Wide_Offsets Whether chunk offsets use co64.
   --  @field Composition Whether a ctts table is written.
   --  @field Ctts_Version The ctts version (0 writes negative offsets as two's complement).
   --  @field Sync How sync samples are written.
   --  @field Edits The edit list (none when empty).
   --  @field Wide_Edits Whether the edit list is version 1.
   --  @field Matrix The track matrix.
   --  @field Number The tkhd track ID.
   --  @field Enabled The tkhd enabled flag.
   --  @field Display_Width The tkhd width (0: the entry's).
   --  @field Display_Height The tkhd height.
   --  @field Language The ISO 639-2/T language.
   --  @field External Whether the data reference names another file.
   --  @field Wide_Headers Whether tkhd and mdhd are version 1.
   --  @field Unknown_Duration Whether mdhd gives the all-ones (unknown) duration.
   type Track_Spec is record
      Handler          : String (1 .. 4) := "vide";
      Sample_Entry     : Builder;
      Samples          : Sample_Vectors.Vector;
      Timescale        : Positive := 1000;
      Chunks           : Count_Vectors.Vector;
      Sizes            : Size_Table := Sizes_Table;
      Wide_Offsets     : Boolean := False;
      Composition      : Boolean := False;
      Ctts_Version     : Natural := 0;
      Sync             : Sync_Table := Sync_Auto;
      Edits            : Edit_Vectors.Vector;
      Wide_Edits       : Boolean := False;
      Matrix           : Turn := Upright_Turn;
      Number           : Positive := 1;
      Enabled          : Boolean := True;
      Display_Width    : Natural := 0;
      Display_Height   : Natural := 0;
      Language         : String (1 .. 3) := "und";
      External         : Boolean := False;
      Wide_Headers     : Boolean := False;
      Unknown_Duration : Boolean := False;
   end record;

   package Track_Vectors is new Ada.Containers.Vectors (Positive, Track_Spec);

   --  A movie.
   --  @field Brand The ftyp major brand.
   --  @field With_Ftyp Whether an ftyp box is written.
   --  @field Moov_First Whether the movie box precedes the media data.
   --  @field Timescale The movie time scale.
   --  @field Unknown_Duration Whether mvhd gives the all-ones (unknown) duration.
   --  @field Matrix The movie matrix.
   --  @field Tracks The tracks; chunks are interleaved track by track in the media data.
   --  @field Large_Mdat Whether the media data box uses a 64-bit size.
   --  @field Mdat_To_End Whether the media data box has size 0 (to the end of the file); it is then last.
   --  @field Free_Bytes The payload bytes of a free box between the movie and the media data (0: none).
   --  @field Wide_Movie_Header Whether mvhd is version 1.
   type Movie_Spec is record
      Brand             : String (1 .. 4) := "isom";
      With_Ftyp         : Boolean := True;
      Moov_First        : Boolean := True;
      Timescale         : Positive := 1000;
      Unknown_Duration  : Boolean := False;
      Matrix            : Turn := Upright_Turn;
      Tracks            : Track_Vectors.Vector;
      Large_Mdat        : Boolean := False;
      Mdat_To_End       : Boolean := False;
      Free_Bytes        : Natural := 0;
      Wide_Movie_Header : Boolean := False;
   end record;

   --  One packet the demultiplexer must deliver, in delivery (file) order.
   --  @field Track The library track id (the track's position in the movie).
   --  @field Offset The file offset.
   --  @field Size The size.
   --  @field DTS The decode time in media units, with the edit shift.
   --  @field PTS The presentation time in media units, with the edit shift.
   --  @field Duration The decode duration.
   --  @field Key Whether it is a sync sample.
   --  @field Index The sample number in its track, from 0.
   --  @field Data The bytes.
   type Expected_Packet is record
      Track    : Positive := 1;
      Offset   : Natural := 0;
      Size     : Natural := 0;
      DTS      : Long_Long_Integer := 0;
      PTS      : Long_Long_Integer := 0;
      Duration : Natural := 0;
      Key      : Boolean := True;
      Index    : Natural := 0;
      Data     : Builder;
   end record;

   package Expected_Vectors is new Ada.Containers.Vectors (Positive, Expected_Packet);

   --  A file and the packets it must yield.
   --  @field File The bytes.
   --  @field Packets The packets in delivery order.
   type Fixture is record
      File    : Builder;
      Packets : Expected_Vectors.Vector;
   end record;

   --  Build a movie. Edits must be leading empty edits followed by at most one media edit for the expected
   --  times to apply; the empty duration must convert exactly to the media time scale.
   --  @param Movie The description.
   --  @return The file and its packets.
   function Build (Movie : Movie_Spec) return Fixture;

   --  A visual sample entry (78 bytes of fields, then Children).
   --  @param Format The data format.
   --  @param Width The width.
   --  @param Height The height.
   --  @param Depth The depth field.
   --  @param Children The child boxes.
   --  @return The entry box.
   function Visual_Entry
     (Format : String; Width, Height : Positive; Depth : Natural := 24; Children : Builder := (others => <>))
      return Builder;

   --  A sound sample entry: version 0, or the QuickTime versions 1 and 2.
   --  @param Format The data format.
   --  @param Channels The channel count.
   --  @param Bits The sample size.
   --  @param Rate The sample rate in Hz.
   --  @param Version The sound description version.
   --  @param Children The child boxes.
   --  @return The entry box.
   function Sound_Entry
     (Format   : String;
      Channels : Positive;
      Bits     : Positive;
      Rate     : Positive;
      Version  : Natural := 0;
      Children : Builder := (others => <>)) return Builder;

   --  A text sample entry with the given format and no description data beyond the header.
   --  @param Format The data format.
   --  @return The entry box.
   function Text_Entry (Format : String) return Builder;

   --  An avcC box with one SPS and one PPS of fixed bytes and the given NAL length size.
   --  @param Length_Size The NAL length field size (1, 2, 3 or 4).
   --  @return The box.
   function AVC_Configuration (Length_Size : Positive) return Builder;

   --  A vpcC box (version 1).
   --  @param Profile The profile.
   --  @param Primaries The colour primaries code.
   --  @param Transfer The transfer characteristics code.
   --  @param Matrix The matrix coefficients code.
   --  @param Full_Range The video full range flag.
   --  @return The box.
   function VP_Configuration
     (Profile : Natural; Primaries, Transfer, Matrix : Natural; Full_Range : Boolean) return Builder;

   --  The bytes of row Y, column X, component C (1 R, 2 G, 3 B) of uncompressed RGB frame Frame.
   --  @param Width The width.
   --  @param X The column.
   --  @param Y The row.
   --  @param Component The component.
   --  @param Frame The frame.
   --  @return The value.
   function RGB_Value (Width : Positive; X, Y : Natural; Component : Positive; Frame : Natural) return Natural;

   --  An uncompressed QuickTime RGB frame ('raw ', depth 24): rows of R, G, B padded to an even length.
   --  @param Width The width.
   --  @param Height The height.
   --  @param Frame The frame.
   --  @return The frame bytes.
   function RGB_Frame (Width, Height : Positive; Frame : Natural) return Builder;

   --  The position of the box at Path (types separated by '/', for example "moov/trak/mdia/mdhd") in File.
   --  The N-th box of a type is named "type#N". Raises Constraint_Error when it is absent.
   --  @param File The file.
   --  @param Path The path.
   --  @return The offset of the box's first byte.
   function Find (File : Builder; Path : String) return Natural;

end Videolib_Fixtures.MP4;
