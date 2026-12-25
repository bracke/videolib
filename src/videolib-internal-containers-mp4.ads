with Ada.Containers.Vectors;
with Videolib.Packets;
with Videolib.Timestamps;

--  @summary
--  ISO base media file format (MP4) and QuickTime movie demultiplexer.
--  @description
--  Reads the box (atom) structure of ISO/IEC 14496-12 and the QuickTime File Format: 32-bit, 64-bit and
--  to-the-end box sizes, ftyp, moov before or after the media data, mvhd, trak, tkhd, edts/elst, mdia, mdhd,
--  hdlr, minf, dinf/dref, stbl with stsd, stts, ctts (versions 0 and 1), stss, stsc, stsz or stz2 and stco or
--  co64. The sample tables are never expanded: each track reads its tables through small windows, and a
--  cursor walks them one sample at a time or jumps to a sample by runs. Samples are delivered in file order
--  across tracks, every one checked to lie inside a media data box. Fragmented files, external data
--  references, protected sample entries and edit lists other than leading empty edits followed by one
--  unit-rate media edit are reported, never approximated.
package Videolib.Internal.Containers.MP4 is

   --  Bytes of one table window.
   Window_Bytes : constant := 4096;

   --  The last window index.
   Window_Last : constant := Window_Bytes - 1;

   --  A sample table in the file: Count entries of Entry_Bytes bytes each from Offset, read through a window.
   --  @field Present Whether the box was found.
   --  @field Offset The file offset of the first entry.
   --  @field Count The number of entries.
   --  @field Entry_Bytes Bytes per entry (for stz2 the bits per entry are in Field_Bits).
   --  @field Version The box version.
   --  @field Field_Bits The stz2 field size in bits, or 0.
   --  @field Constant_Size The stsz sample size when all samples have it, or 0.
   --  @field Window_First The table byte position of the first window byte.
   --  @field Window_Length The number of valid window bytes.
   --  @field Window The window.
   type Table is record
      Present       : Boolean := False;
      Offset        : Byte_Count := 0;
      Count         : Natural_64 := 0;
      Entry_Bytes   : Natural := 0;
      Version       : Natural := 0;
      Field_Bits    : Natural := 0;
      Constant_Size : Natural_64 := 0;
      Window_First  : Byte_Count := 0;
      Window_Length : Byte_Count := 0;
      Window        : Byte_Array (0 .. Window_Last) := [others => 0];
   end record;

   --  The position of a track's next sample in its tables.
   --  @field Sample The next sample, from 0.
   --  @field Decode The decode time of Sample in media units.
   --  @field Stts_Entry The time-to-sample entry holding Sample.
   --  @field Stts_Left The samples of that entry from Sample on.
   --  @field Stts_Delta The entry's sample delta.
   --  @field Ctts_Entry The composition offset entry holding Sample.
   --  @field Ctts_Left The samples of that entry from Sample on.
   --  @field Ctts_Offset The entry's composition offset.
   --  @field Stsc_Entry The sample-to-chunk entry holding Chunk.
   --  @field Per_Chunk Its samples per chunk.
   --  @field Description Its sample description index.
   --  @field Next_First The first chunk of the following entry (one past the last chunk for the last entry).
   --  @field Chunk The chunk holding Sample, from 1.
   --  @field In_Chunk The position of Sample in its chunk, from 0.
   --  @field Offset The file offset of Sample.
   --  @field Sync_Entry The next sync sample table entry, from 0.
   type Cursor is record
      Sample      : Natural_64 := 0;
      Decode      : Tick := 0;
      Stts_Entry  : Natural_64 := 0;
      Stts_Left   : Natural_64 := 0;
      Stts_Delta  : Natural_64 := 0;
      Ctts_Entry  : Natural_64 := 0;
      Ctts_Left   : Natural_64 := 0;
      Ctts_Offset : Tick := 0;
      Stsc_Entry  : Natural_64 := 0;
      Per_Chunk   : Natural_64 := 0;
      Description : Natural_64 := 0;
      Next_First  : Natural_64 := 0;
      Chunk       : Natural_64 := 1;
      In_Chunk    : Natural_64 := 0;
      Offset      : Byte_Count := 0;
      Sync_Entry  : Natural_64 := 0;
   end record;

   --  One track and its tables.
   --  @field Id The library track id.
   --  @field Active Whether the track delivers packets.
   --  @field Samples The sample count.
   --  @field Chunks The chunk count.
   --  @field Stts The time-to-sample table.
   --  @field Ctts The composition offset table.
   --  @field Stss The sync sample table.
   --  @field Stsc The sample-to-chunk table.
   --  @field Sizes The sample size table (stsz or stz2).
   --  @field Offsets The chunk offset table (stco or co64).
   --  @field Signed_Ctts Whether version 0 composition offsets are signed (QuickTime).
   --  @field Base The media time base.
   --  @field Shift The edit list shift added to decode and composition times.
   --  @field Framing The payload framing.
   --  @field Next The position of the next sample to deliver.
   --  @field Usable Whether the track's tables were accepted at open, so that seeking may restart it.
   --  @field Last_Per The samples per chunk of the last sample-to-chunk entry (validation).
   --  @field Other_Description Whether a chunk uses a sample description other than the first.
   type Track_State is record
      Id          : Track_Id := No_Track;
      Active      : Boolean := False;
      Usable      : Boolean := False;
      Last_Per    : Natural_64 := 1;
      Other_Description : Boolean := False;
      Samples     : Natural_64 := 0;
      Chunks      : Natural_64 := 0;
      Stts        : Table;
      Ctts        : Table;
      Stss        : Table;
      Stsc        : Table;
      Sizes       : Table;
      Offsets     : Table;
      Signed_Ctts : Boolean := False;
      Base        : Videolib.Timestamps.Time_Base := Videolib.Timestamps.Seconds;
      Shift       : Tick := 0;
      Framing     : Videolib.Packets.Payload_Framing := Videolib.Packets.Unframed;
      Next        : Cursor;
   end record;

   type Track_Access is access Track_State;

   package Track_Lists is new Ada.Containers.Vectors (Positive, Track_Access);

   --  A media data extent [First, Last + 1).
   --  @field First The first byte.
   --  @field Past One past the last byte.
   type Extent is record
      First : Byte_Count := 0;
      Past  : Byte_Count := 0;
   end record;

   package Extent_Lists is new Ada.Containers.Vectors (Positive, Extent);

   type MP4_Demuxer is new Demuxer with record
      Tracks     : Track_Lists.Vector;
      Media      : Extent_Lists.Vector;
      Quick_Time : Boolean := False;
      Account    : Videolib.Internal.Memory_Budget.Account;
      Charged    : Byte_Count := 0;
   end record;

   overriding procedure Open
     (D      : in out MP4_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code);

   overriding procedure Next_Packet
     (D      : in out MP4_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code);

   overriding procedure Seek
     (D      : in out MP4_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code);

   overriding procedure Close (D : in out MP4_Demuxer);

end Videolib.Internal.Containers.MP4;
