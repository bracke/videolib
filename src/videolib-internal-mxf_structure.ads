with Ada.Containers.Vectors;
with Videolib.Tracks;

--  @summary
--  The structure of MXF files, apart from reading them: keys, partitions, the description of tracks, and indexes.
--  @description
--  SMPTE ST 377-1. A file is a row of key, length and value triplets (ST 336). Partitions divide it; the first holds
--  the header metadata, a graph of sets that describes the tracks. Everything here works on bytes that are in memory.
package Videolib.Internal.MXF_Structure is

   use type Byte_Offset;

   --  A key or universal label.
   subtype Label is Byte_Array (1 .. 16);

   --  What a triplet holds.
   --  @enum Partition A partition pack.
   --  @enum Primer The meaning of the tags of the metadata.
   --  @enum Metadata A metadata set.
   --  @enum Index An index table segment.
   --  @enum Essence A piece of picture, sound or other data.
   --  @enum System Data about the pieces that follow.
   --  @enum Encrypted An encrypted piece.
   --  @enum Partition_List The random index pack at the end of a file.
   --  @enum Other Fill and everything else that a reader passes over.
   --  @enum Damaged No key.
   type Triplet_Kind is
     (Partition, Primer, Metadata, Index, Essence, System, Encrypted, Partition_List, Other, Damaged);

   --  What a key announces.
   --  @param Key The key.
   --  @return What follows.
   function Kind_Of (Key : Label) return Triplet_Kind;

   --  The track number in the key of a piece of essence.
   --  @param Key The key.
   --  @return Its last four bytes.
   function Number_Of (Key : Label) return Natural_64;

   --  An unsigned number, the highest byte first; one too large for the type is its last value.
   --  @param Data The bytes.
   --  @param From The first.
   --  @param Size How many.
   --  @return The number.
   function Value (Data : Byte_Array; From : Byte_Offset; Size : Positive) return Natural_64
     with Pre => Size <= 8 and then From >= Data'First and then From + Byte_Offset (Size) - 1 <= Data'Last;

   --  A partition pack.
   --  @field Footer Whether it is the last partition.
   --  @field Complete Whether its metadata are finished: closed and complete.
   --  @field This Where the partition begins, from the first partition on.
   --  @field Previous Where the one before begins.
   --  @field Footer_At Where the last one begins, or 0.
   --  @field Header_Bytes The size of its metadata.
   --  @field Index_Bytes The size of its index segments.
   --  @field Index_SID The stream of its index segments, or 0.
   --  @field Body_Offset How much of the essence stream is in partitions before.
   --  @field Body_SID Its essence stream, or 0.
   type Partition_Pack is record
      Footer       : Boolean := False;
      Complete     : Boolean := False;
      This         : Byte_Count := 0;
      Previous     : Byte_Count := 0;
      Footer_At    : Byte_Count := 0;
      Header_Bytes : Byte_Count := 0;
      Index_Bytes  : Byte_Count := 0;
      Index_SID    : Natural_64 := 0;
      Body_Offset  : Byte_Count := 0;
      Body_SID     : Natural_64 := 0;
   end record;

   --  The bytes of a partition pack that are always there.
   Least_Pack : constant := 88;

   --  Read a partition pack.
   --  @param Key Its key.
   --  @param Data Its value, at least Least_Pack bytes.
   --  @return The pack.
   function Pack_Of (Key : Label; Data : Byte_Array) return Partition_Pack
     with Pre => Data'Length >= Least_Pack;

   --  How the pieces of a track are cut.
   --  @enum Unknown_Wrapping The labels don't tell.
   --  @enum Frame_Wrapping Each piece is one edit unit.
   --  @enum Clip_Wrapping One piece holds all.
   --  @enum Other_Wrapping Pieces of other lengths.
   type Wrapping is (Unknown_Wrapping, Frame_Wrapping, Clip_Wrapping, Other_Wrapping);

   --  How uncompressed pictures and samples are to be changed to be one of videolib's formats.
   --  @enum As_Stored Not at all.
   --  @enum Swap_Pairs Neighbouring bytes change places: the pictures have chroma before luma.
   --  @enum AES3_Words Sound of 8 channels in words of 32 bits (SMPTE ST 331).
   type Conversion is (As_Stored, Swap_Pairs, AES3_Words);

   --  A track that the file has essence of.
   --  @field Body_SID The essence stream.
   --  @field Number The track number, which the keys of its pieces end with.
   --  @field Rate_Above Edit units in Rate_Below seconds.
   --  @field Rate_Below See Rate_Above.
   --  @field First The edit unit that is shown first.
   --  @field Length The number of edit units to show; negative when unknown.
   --  @field Edited Whether the file asks for more than one clip of it.
   --  @field Wrapped How it is cut.
   --  @field Change How its data have to be changed.
   --  @field Two_Fields Whether an uncompressed picture has its first field before the second.
   --  @field Alignment What the size of an uncompressed picture is a multiple of.
   --  @field Block_Bytes The bytes of a sample of all channels.
   --  @field Info What is known for the user: kind, codec, size, colours, format of sound.
   type Essence_Track is record
      Body_SID    : Natural_64 := 0;
      Number      : Natural_64 := 0;
      Rate_Above  : Positive_64 := 25;
      Rate_Below  : Positive_64 := 1;
      First       : Natural_64 := 0;
      Length      : Tick := -1;
      Edited      : Boolean := False;
      Wrapped     : Wrapping := Unknown_Wrapping;
      Change      : Conversion := As_Stored;
      Two_Fields  : Boolean := False;
      Alignment   : Positive_64 := 1;
      Block_Bytes : Natural := 0;
      Info        : Videolib.Tracks.Track_Info;
   end record;
   package Track_Vectors is new Ada.Containers.Vectors (Positive, Essence_Track);

   --  What the header metadata say.
   --  @field Found Whether there is a content storage, without which nothing is described.
   --  @field Tracks The tracks, in the order of the file.
   --  @field External Whether tracks are described whose essence is in other files.
   type Description is record
      Found    : Boolean := False;
      Tracks   : Track_Vectors.Vector;
      External : Boolean := False;
   end record;

   --  Read the header metadata.
   --  @param Data The triplets from the primer pack on.
   --  @param Most The most tracks wanted.
   --  @param Result What they say.
   procedure Read_Metadata (Data : Byte_Array; Most : Positive; Result : out Description);

   --  An index table segment.
   --  @field Valid Whether it can be used.
   --  @field Body_SID The essence stream, 0 when it isn't told.
   --  @field Index_SID The stream of the index.
   --  @field Start The first edit unit.
   --  @field Length The number of edit units; 0 for all.
   --  @field Unit_Bytes The size of every edit unit, or 0 when entries tell where they begin.
   --  @field Entries Where in the value the entries begin.
   --  @field Count Their number.
   --  @field Stride The size of each: the offset to the picture shown at its place, that to the key picture, flags,
   --  and the place in the stream (8 bytes); then what isn't needed.
   type Index_Segment is record
      Valid      : Boolean := False;
      Body_SID   : Natural_64 := 0;
      Index_SID  : Natural_64 := 0;
      Start      : Natural_64 := 0;
      Length     : Natural_64 := 0;
      Unit_Bytes : Natural_64 := 0;
      Entries    : Byte_Offset := 0;
      Count      : Natural_64 := 0;
      Stride     : Byte_Offset := 11;
   end record;

   --  Read an index table segment.
   --  @param Data Its value.
   --  @return The segment.
   function Segment_Of (Data : Byte_Array) return Index_Segment;

end Videolib.Internal.MXF_Structure;
