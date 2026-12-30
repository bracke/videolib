with Ada.Containers.Doubly_Linked_Lists;
with Ada.Containers.Vectors;
with Videolib.Internal.MPEG_Units;
with Videolib.Internal.MXF_Structure;

--  @summary
--  MXF demultiplexer.
--  @description
--  SMPTE ST 377-1 with the mappings of ProRes (RDD 44), VC-3 (ST 2019-4), MPEG-2 and H.264 (ST 381), type D-10
--  (ST 386), uncompressed pictures (ST 384), and sound (ST 382). The pictures and sound of a file are in one or more
--  essence streams, each cut by partitions. In most files the pieces of all tracks follow one another, an edit unit
--  after the other; in others, as those of OP-Atom, a single piece holds a whole track. Of several streams the one
--  whose time is the earliest is read next.
--
--  A seek asks the index tables. Without them the pieces are walked through from the start, once, and remembered.
package Videolib.Internal.Containers.MXF is

   type MXF_Demuxer is new Demuxer with private;

   overriding procedure Open
     (D      : in out MXF_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code);

   overriding procedure Next_Packet
     (D      : in out MXF_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code);

   overriding procedure Seek
     (D      : in out MXF_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code);

   overriding procedure Close (D : in out MXF_Demuxer);

private

   type Cutter_Access is access MPEG_Units.Cutter;

   --  How a track is delivered.
   --  @enum Pieces Each piece of the stream is a packet.
   --  @enum One_Piece One piece holds the whole track, and packets are taken from it.
   --  @enum Cut_Pieces The pieces hold several pictures of the MPEG kinds, which have to be looked for.
   type Delivery is (Pieces, One_Piece, Cut_Pieces);

   --  A track.
   --  @field Source What the metadata say.
   --  @field Playable Whether it is delivered at all.
   --  @field Stream Its essence stream in Streams.
   --  @field Way How it is delivered.
   --  @field Base The unit of its times.
   --  @field Shift The time in the file that is shown at 0.
   --  @field Stop The time after the last one shown, or the last number of all.
   --  @field Unit The edit unit that comes next, counted from the start of the stream.
   --  @field Sample The sample that comes next, counted likewise.
   --  @field First, Size Where a single piece begins, and how large it is.
   --  @field Unit_Bytes The size of all edit units in it, or 0 when the index tells.
   --  @field Group How many MPEG pictures are shown before the current group of pictures.
   --  @field Cutter Finds the pictures in pieces of any length.
   --  @field Resume Pieces that end before this place are passed over, after a seek.
   --  @field Clock The time of the first picture after Resume, for the cutter.
   --  @field Leads When the first of the pictures coded after that one is shown.
   --  @field Waits Whether pictures are dropped until one that decoding can start at.
   type Track_State is record
      Source      : MXF_Structure.Essence_Track;
      Playable    : Boolean := False;
      Stream      : Positive := 1;
      Way         : Delivery := Pieces;
      Base        : Videolib.Timestamps.Time_Base;
      Shift       : Tick := 0;
      Stop        : Tick := Tick'Last;
      Unit        : Natural_64 := 0;
      Sample      : Natural_64 := 0;
      First       : Byte_Count := 0;
      Size        : Byte_Count := 0;
      Unit_Bytes  : Byte_Count := 0;
      Group       : Natural_64 := 0;
      Cutter      : Cutter_Access;
      Resume      : Byte_Count := 0;
      Clock       : Videolib.Timestamps.Timestamp;
      Leads       : Videolib.Timestamps.Timestamp;
      Waits       : Boolean := False;
   end record;
   package State_Vectors is new Ada.Containers.Vectors (Positive, Track_State);

   --  A partition.
   --  @field At_Place Where it begins.
   --  @field Pack What its pack says.
   --  @field Essence Where its essence begins.
   type Part_State is record
      At_Place : Byte_Count := 0;
      Pack     : MXF_Structure.Partition_Pack;
      Essence  : Byte_Count := 0;
   end record;
   package Partition_Vectors is new Ada.Containers.Vectors (Positive, Part_State);

   --  A part of an index.
   --  @field Segment What it says.
   --  @field Base Where its first edit unit begins in the stream, when all have one size.
   --  @field Storage Its bytes, when it has entries.
   type Index_Part is record
      Segment : MXF_Structure.Index_Segment;
      Base    : Byte_Count := 0;
      Storage : Buffers.Shared_Buffer;
   end record;
   package Index_Vectors is new Ada.Containers.Vectors (Positive, Index_Part);

   --  Where a stream is read.
   --  @field Place Where the next triplet begins.
   --  @field Inside Whether the partition at Place is one of this stream.
   --  @field Header_Bytes The size of the metadata of that partition.
   --  @field Begun How many edit units began.
   --  @field Leader The track number whose pieces begin an edit unit; 0 until one was met.
   --  @field Cut_Place, Cut_Left What is still to be read of a piece that is cut into pictures.
   --  @field Cut_Track Its track, 0 for none.
   --  @field Done Whether the stream came to its end.
   type Cursor is record
      Place        : Byte_Count := 0;
      Inside       : Boolean := False;
      Header_Bytes : Byte_Count := 0;
      Begun        : Natural_64 := 0;
      Leader       : Natural_64 := 0;
      Cut_Place    : Byte_Count := 0;
      Cut_Left     : Byte_Count := 0;
      Cut_Track    : Natural := 0;
      Done         : Boolean := False;
   end record;

   --  An edit unit that was met on the way: where it begins, and whether decoding can start there.
   type Landmark is record
      Place : Byte_Count := 0;
      Key   : Boolean := False;
      Shown : Tick := 0;
   end record;
   package Landmark_Vectors is new Ada.Containers.Vectors (Natural, Landmark);

   --  An essence stream.
   --  @field SID Its number.
   --  @field Walked Whether its pieces are read one after the other.
   --  @field Now Where it is read.
   --  @field Index The index, sorted; empty when there is none that can be used.
   --  @field Total The number of edit units that the index knows, or that the stream has room for.
   --  @field Marks Whether the index tells key pictures, and Orders whether it tells the order of pictures.
   --  @field Way_Points The edit units met by seeks, when there is no index, and Frontier how far they went.
   type Stream_State is record
      SID        : Natural_64 := 0;
      Walked     : Boolean := False;
      Now        : Cursor;
      Index      : Index_Vectors.Vector;
      Total      : Natural_64 := 0;
      Marks      : Boolean := False;
      Orders     : Boolean := False;
      Way_Points : Landmark_Vectors.Vector;
      Frontier   : Cursor;
   end record;
   package Stream_Vectors is new Ada.Containers.Vectors (Positive, Stream_State);
   package Packet_Lists is new Ada.Containers.Doubly_Linked_Lists (Videolib.Packets.Packet, Videolib.Packets."=");

   --  @field Can_Seek Whether the source can, and Size its size or the last number of all.
   --  @field Run_In Where the first partition begins; places in the file count from there.
   --  @field Parts The partitions that are known.
   --  @field Ready Packets that were made and not yet delivered.
   --  @field Sought The track of the last seek, 0 for none, and Shown the time it reached, in nanoseconds.
   --  @field Scanned How much a seek has read.
   type MXF_Demuxer is new Demuxer with record
      Can_Seek : Boolean := False;
      Size     : Byte_Count := Byte_Count'Last;
      Run_In   : Byte_Count := 0;
      Parts    : Partition_Vectors.Vector;
      Tracks   : State_Vectors.Vector;
      Streams  : Stream_Vectors.Vector;
      Ready    : Packet_Lists.List;
      Sought   : Natural := 0;
      Shown    : Tick := 0;
      Scanned  : Byte_Count := 0;
   end record;

end Videolib.Internal.Containers.MXF;
