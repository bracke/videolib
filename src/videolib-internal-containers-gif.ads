with Ada.Containers.Vectors;

--  @summary
--  GIF87a and GIF89a animations as one video track.
--  @description
--  The demultiplexer frames the block stream of the GIF89a specification (sections 17 to 27): the header,
--  logical screen descriptor and global colour table become the track's codec private data; each packet is
--  one image together with the extension blocks that precede it (graphic control, comment, application,
--  unknown), ending with the image's data terminator. Pixels are decoded by giflib in
--  Videolib.Internal.Codecs.GIF, which receives the packets in order.
--
--  Time is in centiseconds: a frame's duration is its graphic control delay, its presentation time the sum
--  of the preceding delays. Zero delays are kept and reported (Gif_Zero_Delay), never replaced. A frame is a
--  sync point when it is the first, or covers the whole logical screen without a transparent index and
--  without disposal 3, so that its composed picture and everything after it are independent of earlier
--  frames.
--
--  On a seekable source Open walks every block once, building a frame index (bounded by Max_Index_Entries,
--  48 bytes charged per entry) and collecting the repetition count and comments; on a forward-only source
--  only the blocks before the first image are inspected and frames are framed as they are read. Plain text
--  extensions are not rendered (Gif_Plain_Text_Not_Rendered); application extensions are only identified,
--  never interpreted beyond the NETSCAPE2.0 and ANIMEXTS1.0 repetition count.
package Videolib.Internal.Containers.GIF is

   --  One indexed frame.
   --  @field Start The offset of the first block of the frame's packet.
   --  @field Finish The offset just after the frame's data terminator.
   --  @field Time The presentation time in centiseconds.
   --  @field Length The duration in centiseconds.
   --  @field Key Whether the frame is a sync point.
   type Frame_Entry is record
      Start  : Byte_Count := 0;
      Finish : Byte_Count := 0;
      Time   : Tick := 0;
      Length : Tick := 0;
      Key    : Boolean := False;
   end record;

   --  Indexed frames in file order.
   package Frame_Vectors is new Ada.Containers.Vectors (Natural, Frame_Entry);

   --  A window of source bytes, so that block headers are not read one by one.
   --  @field Start The offset of Data (1).
   --  @field Length The valid bytes in Data.
   --  @field Data The bytes.
   type Read_Cache is record
      Start  : Byte_Count := 0;
      Length : Byte_Offset := 0;
      Data   : Byte_Array (1 .. 4_096) := [others => 0];
   end record;

   --  The demultiplexer.
   --  @field Width The logical screen width.
   --  @field Height The logical screen height.
   --  @field Body_Start The offset after the global colour table.
   --  @field Frames The frame index.
   --  @field Charged The bytes charged for the index.
   --  @field Recording Whether scanned frames are still added to the index.
   --  @field Scan_At Where the next unscanned block starts.
   --  @field Scan_Time The presentation time of the next unscanned frame.
   --  @field Scan_Done Whether the scan reached the end of the stream.
   --  @field Tail The status reported once every frame has been delivered (End_Of_Stream, or why the stream
   --  ended early).
   --  @field Scanned The number of frames scanned before Scan_At.
   --  @field Position The next frame to deliver.
   --  @field Plain_Text_Seen Whether a plain text extension was reported.
   --  @field Zero_Seen Whether a zero delay was reported.
   --  @field Cache The read window.
   --  @field Account The session account.
   type GIF_Demuxer is new Demuxer with record
      Width, Height   : Natural := 0;
      Body_Start      : Byte_Count := 0;
      Frames          : Frame_Vectors.Vector;
      Charged         : Byte_Count := 0;
      Recording       : Boolean := True;
      Scan_At         : Byte_Count := 0;
      Scan_Time       : Tick := 0;
      Scan_Done       : Boolean := False;
      Tail            : Status_Code := End_Of_Stream;
      Scanned         : Natural := 0;
      Position        : Natural := 0;
      Plain_Text_Seen : Boolean := False;
      Zero_Seen       : Boolean := False;
      Cache           : Read_Cache;
      Account         : Videolib.Internal.Memory_Budget.Account;
   end record;

   --  Read the header, the logical screen and global colour table, and (on a seekable source) every block.
   --  @param D The demultiplexer.
   --  @param Env The environment.
   --  @param Info The description.
   --  @param Status Ok, Malformed, Truncated, Over_Limit, Unsupported_Feature or a source failure.
   overriding procedure Open
     (D      : in out GIF_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code);

   --  The next frame's packet.
   --  @param D The demultiplexer.
   --  @param Env The environment.
   --  @param Item The packet.
   --  @param Status Ok, End_Of_Stream, Truncated, Malformed, Over_Limit or a source failure.
   overriding procedure Next_Packet
     (D      : in out GIF_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code);

   --  Position at a sync point near Target (centiseconds).
   --  @param D The demultiplexer.
   --  @param Env The environment.
   --  @param Track The track (1).
   --  @param Target The target time in centiseconds.
   --  @param Choice The sync point at or before, or at or after, the target.
   --  @param Landed The sync point's time.
   --  @param Status Ok, End_Of_Stream, Not_Seekable, Over_Limit or Invalid_Argument.
   overriding procedure Seek
     (D      : in out GIF_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code);

   --  Release the index.
   --  @param D The demultiplexer.
   overriding procedure Close (D : in out GIF_Demuxer);

end Videolib.Internal.Containers.GIF;
