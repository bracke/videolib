with Videolib.Internal.Stream_Forms;
with Videolib.Packets;
private with Ada.Containers.Ordered_Multisets;
private with Ada.Containers.Vectors;
private with Ada.Finalization;
private with Videolib.Internal.AVC_Pictures;
private with Videolib.Internal.Buffers;
private with Videolib.Internal.Codecs.VC1_Headers;
private with Videolib.Timestamps;

--  Gives the packets of a track both times. Matroska tells when a picture is shown, AVI and Windows Media only when it
--  is decoded; MP4 and transport streams need both. Pictures that an AVI file packs together come apart here, and
--  the empty packets that stand for them are dropped.
package Videolib.Internal.Packet_Timing is

   use type Byte_Offset;

   type Sequencer is limited private;

   --  Begin with a track; what was held is dropped.
   --  @param Item The sequencer.
   --  @param Form What the track holds.
   --  @param Max_Packet The most bytes a packet may have.
   procedure Start (Item : in out Sequencer; Form : Stream_Forms.Form; Max_Packet : Byte_Count);

   --  Give the next packet in the order of decoding. Empty ones are skipped.
   --  @param Item The sequencer.
   --  @param Packet The packet; it needs one of its times.
   --  @param Status Ok; Invalid_Argument without a time; Unsupported_Feature when only the decoding times are known
   --  and the headers don't tell the order of the pictures; Out_Of_Memory.
   procedure Put (Item : in out Sequencer; Packet : Videolib.Packets.Packet; Status : out Status_Code);

   --  Say that no more packets come.
   --  @param Item The sequencer.
   procedure Finish (Item : in out Sequencer);

   --  Take the next packet whose times are known: decoding times grow from packet to packet and are not after the
   --  time of presentation, but in a stream that changes the depth of its reordering.
   --  @param Item The sequencer.
   --  @param Packet The packet.
   --  @param Found Whether there was one.
   procedure Take (Item : in out Sequencer; Packet : out Videolib.Packets.Packet; Found : out Boolean);

private

   --  Packets looked at before the depth of the reordering is settled, and their bytes.
   Look_Ahead  : constant := 64;
   Ahead_Bytes : constant := 32 * 1024 * 1024;

   --  Pictures an H.264 decoder may hold back at most, with one to spare.
   Most_Back : constant := 17;

   --  More than the headers before a VC-1 picture have.
   Header_Bytes : constant := 2_048;

   type Set_Access is access AVC_Pictures.Set_Store;

   type Waiting_Packet is record
      Packet : Videolib.Packets.Packet;
      Time   : Videolib.Timestamps.Timestamp;
      Order  : Tick := 0;
   end record;

   package Packet_Vectors is new Ada.Containers.Vectors (Positive, Waiting_Packet);
   package Time_Vectors is new Ada.Containers.Vectors (Positive, Tick);
   package Time_Sets is new Ada.Containers.Ordered_Multisets (Tick);

   type Sequencer is new Ada.Finalization.Limited_Controlled with record
      Codec       : Codec_Id := Unknown_Codec;
      Unit_Length : Natural := 0;
      Max_Packet  : Byte_Count := 0;
      Reorders    : Boolean := False;   --  the codec has pictures that are shown before one decoded earlier
      Finished    : Boolean := False;
      Any         : Boolean := False;
      Derive      : Boolean := False;   --  decoding times are made here
      Rank        : Boolean := False;   --  so are the times of presentation

      --  From the order of the pictures to their times.
      Waiting     : Packet_Vectors.Vector;
      Slots       : Time_Vectors.Vector;   --  decoding times that no picture is shown at yet
      Sets        : Set_Access;
      Plain       : Buffers.Shared_Buffer;   --  a header of VC-1 without what keeps start codes apart
      Windows     : Codecs.VC1_Headers.Sequence;
      Period      : Tick := 0;       --  where the order counts from
      Highest     : Tick := 0;
      Above       : Tick := 0;       --  the order count's upper part
      Low         : Tick := 0;

      --  A picture that shares its packet with another waits for the time of the next packet.
      Spare       : Videolib.Packets.Packet;
      Has_Spare   : Boolean := False;

      --  From the times of presentation to those of decoding.
      Held        : Packet_Vectors.Vector;
      Held_Bytes  : Byte_Count := 0;
      Sorted      : Time_Sets.Set;
      Settled     : Boolean := False;
      Depth       : Natural := 0;
      Sent        : Natural_64 := 0;
      First_Time  : Tick := 0;
      Step        : Tick := 1;
      Last        : Videolib.Timestamps.Timestamp;
   end record;

   overriding procedure Finalize (Item : in out Sequencer);

end Videolib.Internal.Packet_Timing;
