with Ada.Containers.Vectors;
with Interfaces;
with Videolib.Tracks;
with Videolib.Internal.Ogg_Streams;

--  @summary
--  Ogg demultiplexer.
--  @description
--  RFC 3533 and the mappings in Ogg_Streams. A file is a chain of parts that are played one after the other; each
--  begins with the headers of its own streams, which are interleaved page by page. A track is a stream of each part
--  that has one of its kind.
--
--  A position is the time at the end of a page's last packet, so the packets that end on a page are timed together.
--  The times of a part begin with its first picture or sound at the end of the part before. In a file that can seek,
--  Open finds all parts, their tracks and their lengths; in another one, tracks are those of the first part.
package Videolib.Internal.Containers.Ogg is

   type Ogg_Demuxer is new Demuxer with private;

   overriding procedure Open
     (D      : in out Ogg_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code);

   overriding procedure Next_Packet
     (D      : in out Ogg_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code);

   overriding procedure Seek
     (D      : in out Ogg_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code);

   overriding procedure Close (D : in out Ogg_Demuxer);

private

   use Interfaces;

   --  A part of the chain.
   --  @field Start, Stop Where it lies; Stop is the last offset of all while it is not known.
   --  @field Data Where its first page with pictures or sound begins.
   --  @field Origin The time of its first picture or sound, in nanoseconds of its own.
   --  @field Base The time at which it begins in the file.
   --  @field Length How long it lasts, when Measured.
   type Part is record
      Start, Stop : Byte_Count := 0;
      Data        : Byte_Count := 0;
      Origin      : Tick := 0;
      Base        : Tick := 0;
      Length      : Tick := 0;
      Measured    : Boolean := False;
   end record;
   package Part_Vectors is new Ada.Containers.Vectors (Positive, Part);

   --  A stream of the part that is being read.
   --  @field Setup What it carries.
   --  @field Track The track it belongs to, or No_Track.
   --  @field Shift What is added to its times for those of the file.
   --  @field Pending The packet of which a part was read: its first Pending_Length bytes.
   --  @field Pending_At The page on which it begins.
   --  @field Within Whether the last page ended within a packet.
   --  @field Broken Whether some of that packet is missing.
   --  @field Sequence The number of the next page, when it is known.
   --  @field Timed Whether Next is known.
   --  @field Next The time at the end of the last packet.
   --  @field Previous Half the last block of Vorbis, 0 after a gap.
   --  @field First The time of the first packet, when Has_First.
   --  @field From What ends before is not delivered; for video the picture to begin with.
   --  @field Wait_Key Whether pictures are dropped until a key picture.
   --  @field Announce Whether the next packet brings the stream's headers for the decoder.
   --  @field Lost Whether packets are missing before the next one.
   type Reading is record
      Serial         : Unsigned_32 := 0;
      Setup          : Ogg_Streams.Stream;
      Track          : Track_Id := No_Track;
      Shift          : Tick := 0;
      Pending        : Buffers.Shared_Buffer;
      Pending_Length : Byte_Offset := 0;
      Pending_At     : Byte_Count := 0;
      Within         : Boolean := False;
      Broken         : Boolean := False;
      Sequence_Known : Boolean := False;
      Sequence       : Unsigned_32 := 0;
      Timed          : Boolean := False;
      Next           : Integer_64 := 0;
      Previous       : Natural := 0;
      Has_First      : Boolean := False;
      First          : Integer_64 := 0;
      From           : Integer_64 := Integer_64'First;
      Wait_Key       : Boolean := True;
      Announce       : Boolean := False;
      Lost           : Boolean := False;
   end record;
   package Reading_Vectors is new Ada.Containers.Vectors (Positive, Reading);

   --  A packet that waits: its times are those of its stream.
   --  @field Early, Cut How many samples at its front and at its end are not heard.
   type Waiting is record
      Stream   : Positive := 1;
      Storage  : Buffers.Shared_Buffer;
      Size     : Byte_Offset := 0;
      Start    : Integer_64 := 0;
      Duration : Natural := 0;
      Early    : Natural := 0;
      Cut      : Natural := 0;
      Key      : Boolean := False;
      Lost     : Boolean := False;
      Offset   : Byte_Count := 0;
   end record;
   package Waiting_Vectors is new Ada.Containers.Vectors (Positive, Waiting);

   --  @field Cache, Cache_Start, Cache_Length The last bytes read.
   --  @field Position Where the next page is looked for.
   --  @field Parts The parts found, and Current the one that is read.
   --  @field Streams The streams of that part.
   --  @field Queue Packets that wait, from Queue_First on.
   --  @field Tracks The tracks, and Mapped whether no others are added.
   --  @field Entering Whether the headers of the current part are still to be read.
   --  @field Searching Packets are only looked at, for Seek: those of Search_For, until one is Found that decoding can
   --  begin with, the last one up to Search_Goal or with Search_After the first from it on, and the goal is Passed.
   type Ogg_Demuxer is new Demuxer with record
      Account      : Memory_Budget.Account;
      Cache        : Buffers.Shared_Buffer;
      Cache_Start  : Byte_Count := 0;
      Cache_Length : Byte_Offset := 0;
      Size_Known   : Boolean := False;
      Size         : Byte_Count := 0;
      Position     : Byte_Count := 0;
      Parts        : Part_Vectors.Vector;
      Current      : Natural := 0;
      Streams      : Reading_Vectors.Vector;
      Queue        : Waiting_Vectors.Vector;
      Queue_First  : Positive := 1;
      Queue_Bytes  : Byte_Count := 0;
      Tracks       : Videolib.Tracks.Track_Vectors.Vector;
      Entering     : Boolean := False;
      Mapped       : Boolean := False;
      Searching    : Boolean := False;
      Search_For   : Positive := 1;
      Search_Goal  : Integer_64 := 0;
      Search_After : Boolean := False;
      Found        : Boolean := False;
      Found_Start  : Integer_64 := 0;
      Passed       : Boolean := False;
   end record;

end Videolib.Internal.Containers.Ogg;
