with Ada.Containers.Vectors;
with Videolib.Internal.ASF_Packets;

--  @summary
--  ASF demultiplexer: Windows Media files.
--  @description
--  A file is a header, data packets of one size, and indexes behind them. The header describes the streams; the packets
--  hold their objects, often in fragments that go through several packets.
--
--  A seek asks the indexes where a key picture is, and checks it with the packets there; without an index it halves the
--  packets by their times and walks back to a key picture.
--
--  Written from the ASF specification, revision 01.20.03.
package Videolib.Internal.Containers.ASF is

   type ASF_Demuxer is new Demuxer with private;

   overriding procedure Open
     (D      : in out ASF_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code);

   overriding procedure Next_Packet
     (D      : in out ASF_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code);

   overriding procedure Seek
     (D      : in out ASF_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code);

   overriding procedure Close (D : in out ASF_Demuxer);

private

   --  A stream.
   --  @field Number Its number in the file.
   --  @field Sound Whether it is sound, Picture whether video; the packets of others are left out.
   --  @field Ordered Whether pictures are shown in the order in which they are stored, so that times are certain.
   --  @field Shift What is added to its times, in milliseconds.
   --  @field Bytes_A_Second The average rate of sound.
   --  @field Span, Portion, Piece Sound that is spread: over how many packets, their size, and that of the pieces.
   --  @field Lead How far before the time of a seek its sound has to be decoded, in milliseconds.
   --  @field Index Where its simple index begins, or 0: Entries packet numbers, one each Interval hundreds of
   --  nanoseconds.
   --  @field Column The column of the common index that is for it, or 0.
   --  @field Storage The object that is put together: Object is its number, Total its size, Filled what is there.
   --  @field Offset Where the first packet of the object begins.
   --  @field From Objects before are not delivered.
   --  @field Wait_Key Whether pictures are dropped until one that needs no other.
   --  @field Fresh Whether no object was met since the beginning or the last seek.
   --  @field Lost Whether data were lost before the next packet.
   type Stream is record
      Number         : Natural := 0;
      Sound          : Boolean := False;
      Picture        : Boolean := False;
      Ordered        : Boolean := True;
      Shift          : Tick := 0;
      Bytes_A_Second : Natural_64 := 0;
      Span           : Natural := 1;
      Portion        : Natural := 0;
      Piece          : Natural := 0;
      Lead           : Tick := 0;
      Index          : Byte_Count := 0;
      Entries        : Natural_64 := 0;
      Interval       : Natural_64 := 0;
      Column         : Natural := 0;
      Storage        : Buffers.Shared_Buffer;
      Object         : Natural_64 := 0;
      Total          : Byte_Offset := 0;
      Filled         : Byte_Offset := 0;
      Time           : Tick := 0;
      Key            : Boolean := False;
      Offset         : Byte_Count := 0;
      From           : Tick := Tick'First;
      Wait_Key       : Boolean := False;
      Fresh          : Boolean := True;
      Lost           : Boolean := False;
   end record;
   package Stream_Vectors is new Ada.Containers.Vectors (Positive, Stream);

   --  @field Can_Seek Whether the source can, and Size its size or the last number of all.
   --  @field Preroll What all times include, in milliseconds.
   --  @field First, Stop Where the packets begin and end.
   --  @field Packet_Size The size of each.
   --  @field Number The packet that is read, from 0.
   --  @field Storage The packet that is taken apart by Reader, if Loaded.
   --  @field Common The index of all streams: where its blocks begin or 0, with Columns columns, an entry each Interval
   --  milliseconds, in Blocks blocks.
   --  @field Probe The packet a seek looks at, and Scanned how much it has read.
   type ASF_Demuxer is new Demuxer with record
      Account     : Memory_Budget.Account;
      Can_Seek    : Boolean := False;
      Size        : Byte_Count := Byte_Count'Last;
      Streams     : Stream_Vectors.Vector;
      Preroll     : Tick := 0;
      First       : Byte_Count := 0;
      Stop        : Byte_Count := Byte_Count'Last;
      Packet_Size : Byte_Count := 0;
      Number      : Natural_64 := 0;
      Storage     : Buffers.Shared_Buffer;
      Loaded      : Boolean := False;
      Reader      : ASF_Packets.Packet_Reader;
      Common      : Byte_Count := 0;
      Columns     : Natural_64 := 0;
      Interval    : Natural_64 := 0;
      Blocks      : Natural_64 := 0;
      Probe       : Buffers.Shared_Buffer;
      Scanned     : Byte_Count := 0;
   end record;

end Videolib.Internal.Containers.ASF;
