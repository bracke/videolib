with Videolib.Internal.Indexes;
with Videolib.Timestamps;

--  @summary
--  IVF (DKIF) demultiplexer.
--  @description
--  Supported subset (docs/FORMAT_SUPPORT.md, docs/SPECIFICATION.md): the 32-byte DKIF file header with version
--  0 and a header length of at least 32, the FourCCs VP80 and VP90, and frames made of a 12-byte header (32-bit
--  little-endian size and 64-bit timestamp) followed by the payload. Timestamps count in units of scale / rate
--  seconds taken from the file header. Key frames are recognised from the first payload bytes (the VP8 frame
--  tag of RFC 6386 section 9.1, the VP9 uncompressed header frame type). Seeking uses a lazy index of key
--  frames built by reading frame headers only, bounded by Max_Index_Entries, Max_Seek_Scan_Bytes and the work
--  limit.
package Videolib.Internal.Containers.IVF is

   --  Where a frame starts: the offset of its 12-byte header and its number in file order.
   --  @field Offset Byte offset of the frame header.
   --  @field Number Zero-based frame number.
   type Frame_Position is record
      Offset : Byte_Count := 0;
      Number : Natural_64 := 0;
   end record;

   package Key_Indexes is new Videolib.Internal.Indexes (Frame_Position);

   --  @field Codec VP8 or VP9 from the FourCC.
   --  @field Base Seconds per timestamp unit.
   --  @field Header_End Offset of the first frame header.
   --  @field Next_Offset Offset of the next frame header to read.
   --  @field Next_Number Number of that frame.
   --  @field Keys Key frames discovered so far, in file order.
   --  @field Scan_Offset Offset of the first frame not yet examined for the key index.
   --  @field Scan_Number Number of that frame.
   --  @field Scan_Done Whether the key index covers the whole file.
   --  @field Account Memory account charged for the index.
   --  @field Lone Whether the frames have heads as RCV files have them: 24 bits of size, a bit that marks key frames,
   --  and 32 bits of milliseconds.
   --  @field Ordered Whether pictures are shown in the order in which they are stored.
   type IVF_Demuxer is new Demuxer with record
      Lone        : Boolean := False;
      Ordered     : Boolean := True;
      Codec       : Codec_Id := Unknown_Codec;
      Base        : Videolib.Timestamps.Time_Base := Videolib.Timestamps.Seconds;
      Header_End  : Byte_Count := 32;
      Next_Offset : Byte_Count := 32;
      Next_Number : Natural_64 := 0;
      Keys        : Key_Indexes.Index;
      Scan_Offset : Byte_Count := 32;
      Scan_Number : Natural_64 := 0;
      Scan_Done   : Boolean := False;
      Account     : Videolib.Internal.Memory_Budget.Account;
   end record;

   overriding procedure Open
     (D      : in out IVF_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code);

   overriding procedure Next_Packet
     (D      : in out IVF_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code);

   overriding procedure Seek
     (D      : in out IVF_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code);

   overriding procedure Close (D : in out IVF_Demuxer);

   --  Whether a payload starting with Head is a key frame of Codec.
   --  @param Codec VP8 or VP9.
   --  @param Head The first bytes of the payload (at most 2 are examined).
   --  @return True for a VP8 key frame (frame tag bit 0 clear) or a VP9 key frame that is not a
   --  show_existing_frame reference.
   function Is_Key (Codec : Codec_Id; Head : Byte_Array) return Boolean;

end Videolib.Internal.Containers.IVF;
