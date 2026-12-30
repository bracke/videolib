with Ada.Containers.Vectors;
with Videolib.Internal.Indexes;
with Interfaces;
with Videolib.Tracks;

--  @summary
--  Matroska and WebM demultiplexer (RFC 8794 EBML, RFC 9559 Matroska, the WebM container guidelines).
--  @description
--  The EBML header is checked (EBMLReadVersion 1, IDs of at most 4 and sizes of at most 8 bytes,
--  DocTypeReadVersion 1 to 4); the first Segment is read. Element sizes are checked against their parents;
--  an unknown size is allowed only for the Segment and Clusters, as RFC 9559 allows, and such an element
--  ends at the first element that cannot be its child. Parsing is iterative with a bounded depth.
--
--  Before the first Cluster the demultiplexer reads Info, Tracks, Tags, Chapters, Attachments (described,
--  never extracted), Cues and SeekHead; on a seekable source the SeekHead's validated positions also reach
--  those that follow the Clusters, each element at most once. A CRC-32 child of these elements, and of a
--  Cluster no larger than Max_Packet_Bytes, is verified (Integrity_Error on mismatch).
--
--  Blocks and SimpleBlocks give packets in nanoseconds: (Cluster Timestamp + relative timestamp) x
--  TimestampScale. Laced frames (Xiph, fixed and EBML lacing) after the first have a time only when the track
--  has a DefaultDuration. Header stripping (ContentCompAlgo 3) is applied; other content compression is
--  Unsupported_Feature and encryption Protected_Content for that track.
--
--  Seeking uses Cues once each cue's cluster position is verified, else a lazy index of the track's key
--  blocks built by reading block headers only, bounded by Max_Seek_Scan_Bytes per seek and Max_Index_Entries.
--  The packet stream resumes exactly at the chosen key block. A forward-only source is read sequentially.
package Videolib.Internal.Containers.Matroska is

   --  Bytes on the heap.
   package Byte_Vectors renames Videolib.Tracks.Byte_Vectors;

   --  What the demultiplexer keeps about a track.
   --  @field Number The TrackNumber.
   --  @field Id The videolib track identifier.
   --  @field UID The TrackUID.
   --  @field Usable Whether packets of the track are delivered.
   --  @field Intra Whether DTS equals PTS (intra-only video, audio, subtitles).
   --  @field Default_Duration The DefaultDuration in nanoseconds, or 0.
   --  @field History How many packets its decoder needs before one it is to decode exactly (Audio_Lead).
   --  @field Seldom Whether decoding can start at certain packets only (Audio_Lead.Starts_Seldom).
   --  @field Deflated Whether each frame is a zlib stream.
   --  @field Strip The bytes removed by header stripping, put back before each frame.
   type Track_State is record
      Number           : Interfaces.Unsigned_64 := 0;
      Id               : Track_Id := No_Track;
      UID              : Interfaces.Unsigned_64 := 0;
      Usable           : Boolean := False;
      Intra            : Boolean := False;
      Default_Duration : Natural_64 := 0;
      History          : Positive := 1;
      Seldom           : Boolean := False;
      Reach            : Natural_64 := 0;  --  how many nanoseconds before a time the packets needed for it begin
      Counted_Rate     : Natural := 0;  --  the sampling rate of a track whose packets begin with their length
      Deflated         : Boolean := False;
      Strip            : Byte_Vectors.Vector;
   end record;

   --  The tracks in file order.
   package Track_State_Vectors is new Ada.Containers.Vectors (Positive, Track_State);

   --  Where reading stands in the cluster sequence.
   --  @field Pos The offset of the next element.
   --  @field In_Cluster Whether Pos is inside a Cluster.
   --  @field Cluster_Start The offset of the current Cluster element.
   --  @field Cluster_End The end of the Cluster's data (for an unknown size, the Segment's end).
   --  @field Cluster_Unknown Whether the Cluster has an unknown size.
   --  @field Cluster_Time The Cluster Timestamp in ticks.
   --  @field Time_Known Whether the Timestamp was read.
   --  @field Done Whether the Segment ended.
   type Cursor is record
      Pos             : Byte_Count := 0;
      In_Cluster      : Boolean := False;
      Cluster_Start   : Byte_Count := 0;
      Cluster_End     : Byte_Count := 0;
      Cluster_Unknown : Boolean := False;
      Cluster_Time    : Tick := 0;
      Time_Known      : Boolean := False;
      Done            : Boolean := False;
   end record;

   --  A cue point of one track.
   --  @field Track The TrackNumber.
   --  @field Time The time in nanoseconds.
   --  @field Cluster The absolute offset of the Cluster element.
   type Cue_Entry is record
      Track   : Interfaces.Unsigned_64 := 0;
      Time    : Tick := 0;
      Cluster : Byte_Count := 0;
   end record;

   --  Cue points in file order.
   package Cue_Vectors is new Ada.Containers.Vectors (Positive, Cue_Entry);

   --  Key blocks found by scanning: nanosecond times and cursors positioned at their block elements.
   package Key_Indexes is new Videolib.Internal.Indexes (Cursor);

   --  One laced frame waiting to be delivered.
   --  @field Storage The bytes holding the frame.
   --  @field First The first payload byte in Storage.
   --  @field Last The last payload byte.
   --  @field PTS Its presentation time in nanoseconds; may be unknown.
   --  @field Duration Its duration; may be unknown.
   --  @field Offset Its source offset.
   type Lace_Frame is record
      Storage     : Buffers.Shared_Buffer;
      First, Last : Byte_Offset := 0;
      PTS         : Videolib.Timestamps.Timestamp;
      Duration    : Videolib.Timestamps.Timestamp;
      Offset      : Byte_Count := 0;
      Side        : Buffers.Shared_Buffer;
      Discard_Padding : Tick := 0;
   end record;

   --  Laced frames in order.
   package Lace_Vectors is new Ada.Containers.Vectors (Positive, Lace_Frame);

   --  A window of source bytes for element headers.
   --  @field Start The offset of Data (1).
   --  @field Length The valid bytes.
   --  @field Data The bytes.
   type Read_Cache is record
      Start  : Byte_Count := 0;
      Length : Byte_Offset := 0;
      Data   : Byte_Array (1 .. 4_096) := [others => 0];
   end record;

   --  The demultiplexer.
   --  @field WebM Whether the DocType is webm.
   --  @field Scale The TimestampScale in nanoseconds per tick.
   --  @field Segment_Data The offset of the Segment's data (SeekPosition 0).
   --  @field Segment_End The end of the Segment's data.
   --  @field First_Cluster The offset of the first Cluster, or 0 when none was found.
   --  @field Tracks The tracks.
   --  @field Cues The cue points.
   --  @field Cues_Valid Whether the cues may be used.
   --  @field Keys The scanned key blocks of Keys_Track.
   --  @field Keys_Track The TrackNumber Keys describe, or 0.
   --  @field Scan The scanning cursor for Keys.
   --  @field Read The packet cursor.
   --  @field Shown_From The offset a seek landed at: before it, only tracks with a longer History are delivered.
   --  @field Pending Laced frames not yet delivered.
   --  @field Pending_Track The track of the pending frames.
   --  @field Pending_Key Whether the pending frames come from a key block.
   --  @field Pending_Discardable Whether they are discardable.
   --  @field Charged The bytes charged for cues (the key index charges its own).
   --  @field Unknown_Track_Seen Whether a block of an unknown track was reported.
   --  @field Cache The header read window.
   --  @field Account The session account.
   type Matroska_Demuxer is new Demuxer with record
      WebM                : Boolean := False;
      Scale               : Natural_64 := 1_000_000;
      Segment_Data        : Byte_Count := 0;
      Segment_End         : Byte_Count := 0;
      First_Cluster       : Byte_Count := 0;
      Tracks              : Track_State_Vectors.Vector;
      Cues                : Cue_Vectors.Vector;
      Cues_Valid          : Boolean := False;
      Keys                : Key_Indexes.Index;
      Keys_Track          : Interfaces.Unsigned_64 := 0;
      Scan                : Cursor;
      Read                : Cursor;
      Shown_From          : Byte_Count := 0;
      Pending             : Lace_Vectors.Vector;
      Pending_Track       : Positive := 1;
      Pending_Key         : Boolean := False;
      Pending_Discardable : Boolean := False;
      Charged             : Byte_Count := 0;
      Unknown_Track_Seen  : Boolean := False;
      Cache               : Read_Cache;
      Account             : Videolib.Internal.Memory_Budget.Account;
   end record;

   --  Read the headers and metadata up to the first Cluster (and, when seekable, what the SeekHead points to).
   --  @param D The demultiplexer.
   --  @param Env The environment.
   --  @param Info The description.
   --  @param Status Ok, Malformed, Truncated, Integrity_Error, Over_Limit, Unsupported_Feature or a source
   --  failure.
   overriding procedure Open
     (D      : in out Matroska_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code);

   --  The next frame of a usable track.
   --  @param D The demultiplexer.
   --  @param Env The environment.
   --  @param Item The packet.
   --  @param Status Ok, End_Of_Stream, Malformed, Truncated, Integrity_Error, Over_Limit or a source failure.
   overriding procedure Next_Packet
     (D      : in out Matroska_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code);

   --  Position at the key block of Track nearest Target (nanoseconds).
   --  @param D The demultiplexer.
   --  @param Env The environment.
   --  @param Track The track.
   --  @param Target The target in nanoseconds.
   --  @param Choice At or before, or at or after.
   --  @param Landed The key block's time.
   --  @param Status Ok, End_Of_Stream, Not_Seekable, Over_Limit, Invalid_Argument or a failure.
   overriding procedure Seek
     (D      : in out Matroska_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code);

   --  Release the indexes.
   --  @param D The demultiplexer.
   overriding procedure Close (D : in out Matroska_Demuxer);

end Videolib.Internal.Containers.Matroska;
