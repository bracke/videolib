with Ada.Containers.Vectors;
with Videolib.Tracks;
with Videolib.Internal.FLV_Tags;

--  @summary
--  Flash video demultiplexer.
--  @description
--  A file is a header and a sequence of tags with a time in milliseconds each. It has no list of its tracks: Open reads
--  tags until it has met a tag of everything that the header and the metadata promise, within bounds. Tracks that begin
--  later are left out.
--
--  Files that were joined byte for byte have further headers among the tags; the times of a part begin where the part
--  before ended. When something hints at that in a file that can seek, Open looks for all parts.
--
--  There is no index either. A seek halves the part again and again, finding the next tag from each place on by its
--  form and by the size of itself that follows it, and then walks from tag to tag.
--
--  The configuration of a codec is a tag of its own. When it changes, or another part has another one, the next packet
--  brings it as side data.
package Videolib.Internal.Containers.FLV is

   type FLV_Demuxer is new Demuxer with private;

   overriding procedure Open
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code);

   overriding procedure Next_Packet
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code);

   overriding procedure Seek
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code);

   overriding procedure Close (D : in out FLV_Demuxer);

private

   --  A file among those joined.
   --  @field Start Where its header is, First where its first tag is, and Stop where the next part begins.
   --  @field Shift What is added to its times, in milliseconds.
   type Part is record
      Start : Byte_Count := 0;
      First : Byte_Count := 0;
      Stop  : Byte_Count := Byte_Count'Last;
      Shift : Tick := 0;
   end record;
   package Part_Vectors is new Ada.Containers.Vectors (Positive, Part);

   --  A codec configuration, and the place from which on it holds.
   type Codec_Setup is record
      Offset : Byte_Count := 0;
      Stream : Positive := 1;
      Data   : Videolib.Tracks.Byte_Vectors.Vector;
   end record;
   package Setup_Vectors is new Ada.Containers.Vectors (Positive, Codec_Setup);

   --  A track.
   --  @field Form The unit it was found by: its number, its codec and what else its tags say.
   --  @field Sound Whether it is sound.
   --  @field Current The configuration that holds, an index into Setups or 0; Given the one the decoder has.
   --  @field From What ends before is not delivered, in milliseconds.
   --  @field Wait_Key Whether pictures are dropped until one that needs no other.
   --  @field Lost Whether data were lost before the next packet.
   --  @field Told Whether it was told that a change of the codec is ignored.
   --  @field Lead How far before the time of a seek its sound has to be decoded, in milliseconds.
   --  @field Described Whether enough was met to describe it.
   --  @field Encrypted Whether its tags are encrypted.
   --  @field Width, Height The size of its pictures, when the pictures say it.
   --  @field Rate, Channels What its first frame of AC-3 says.
   --  @field First The time of its first tag.
   type Stream is record
      Form      : FLV_Tags.Unit;
      Sound     : Boolean := False;
      Current   : Natural := 0;
      Given     : Natural := 0;
      From      : Tick := Tick'First;
      Wait_Key  : Boolean := False;
      Lost      : Boolean := False;
      Told      : Boolean := False;
      Lead      : Tick := 0;
      Described : Boolean := False;
      Encrypted : Boolean := False;
      Width     : Natural := 0;
      Height    : Natural := 0;
      Rate      : Natural := 0;
      Channels  : Natural := 0;
      First     : Tick := 0;
   end record;
   package Stream_Vectors is new Ada.Containers.Vectors (Positive, Stream);

   --  A walk from tag to tag.
   --  @field Place Where the next tag is.
   --  @field Part The part it is in.
   --  @field Searching Whether Place need not be the beginning of a tag.
   --  @field Joined Whether the part was entered without knowing the shift of its times.
   --  @field Skipped Whether bytes were skipped before the last tag.
   --  @field Last The times of the last sound and picture, Step the times between them and the ones before.
   type Time_Pair is array (Boolean) of Tick;
   type Walk is record
      Place     : Byte_Count := 0;
      Part      : Positive := 1;
      Searching : Boolean := False;
      Joined    : Boolean := False;
      Skipped   : Boolean := False;
      Last      : Time_Pair := [others => Tick'First];
      Step      : Time_Pair := [others => 0];
   end record;

   --  A tag whose units are delivered.
   type Loaded_Tag is record
      Storage : Buffers.Shared_Buffer;
      Kind    : FLV_Tags.Tag_Kind := FLV_Tags.Other;
      Time    : Tick := 0;
      Offset  : Byte_Count := 0;
      Size    : Byte_Count := 0;
   end record;
   package Loaded_Vectors is new Ada.Containers.Vectors (Positive, Loaded_Tag);

   --  @field Cache, Cache_Start, Cache_Length The last bytes read.
   --  @field Scanned How many bytes were read since the count began.
   --  @field Can_Seek Whether the source can, and Size its size or the last number of all.
   --  @field Reader Where the packets come from.
   --  @field Parts The parts found, and Mapped whether these are all.
   --  @field Streams The tracks, and Settled whether no others are added.
   --  @field Setups The configurations met.
   --  @field Kept Tags that Open had to read and that a source without seeking does not give again; from Next_Kept on.
   --  @field Loaded, Units, Unit_Count, Next_Unit The tag whose units are delivered.
   --  @field Fine Whether times are in nanoseconds instead of milliseconds.
   --  @field Told_Late Whether it was told that a track is left out.
   type FLV_Demuxer is new Demuxer with record
      Account      : Memory_Budget.Account;
      Cache        : Buffers.Shared_Buffer;
      Cache_Start  : Byte_Count := 0;
      Cache_Length : Byte_Offset := 0;
      Scanned      : Byte_Count := 0;
      Can_Seek     : Boolean := False;
      Size         : Byte_Count := Byte_Count'Last;
      Reader       : Walk;
      Parts        : Part_Vectors.Vector;
      Mapped       : Boolean := False;
      Streams      : Stream_Vectors.Vector;
      Settled      : Boolean := False;
      Setups       : Setup_Vectors.Vector;
      Kept         : Loaded_Vectors.Vector;
      Next_Kept    : Positive := 1;
      Loaded       : Loaded_Tag;
      Units        : FLV_Tags.Unit_Array (1 .. FLV_Tags.Max_Units);
      Unit_Count   : Natural := 0;
      Next_Unit    : Positive := 1;
      Fine         : Boolean := False;
      Told_Late    : Boolean := False;
   end record;

end Videolib.Internal.Containers.FLV;
