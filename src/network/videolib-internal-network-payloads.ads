with Ada.Containers.Doubly_Linked_Lists;
with Videolib.Elementary_Streams;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Tracks;
with Videolib.Internal.Network.Descriptions;

--  @summary
--  Pictures and sound out of the payloads of RTP packets.
--  @description
--  H.264 (RFC 6184, packetization modes 0 and 1), MPEG-1 and MPEG-2 video and MPEG audio (RFC 2250), MPEG-4 Part 2
--  video and AAC in LATM (RFC 6416), AAC access units (RFC 3640) and G.711 (RFC 3551).
package Videolib.Internal.Network.Payloads is

   use type Videolib.Byte_Offset;

   type Unpacker is limited private;

   --  Prepare for a medium. Status is Ok, or Unsupported_Codec, Unsupported_Feature or Malformed when its packets
   --  can't be read. Bounds limits what is held.
   procedure Start
     (Item   : in out Unpacker;
      Medium : Videolib.Internal.Network.Descriptions.Medium;
      Track  : Videolib.Track_Id;
      Bounds : Videolib.Limits.Limit_Set;
      Status : out Videolib.Status_Code);

   --  Take a payload, in the order of the packets' numbers.
   --  @param Item The unpacker.
   --  @param Data The payload.
   --  @param Marker The marker bit.
   --  @param Time The packet's time in nanoseconds.
   --  @param Broken Whether packets are missing before it.
   --  @param Status Ok, or a failure of memory or a limit.
   procedure Put
     (Item   : in out Unpacker;
      Data   : Videolib.Byte_Array;
      Marker : Boolean;
      Time   : Videolib.Tick;
      Broken : Boolean;
      Status : out Videolib.Status_Code);

   --  Take a packet, whose times count nanoseconds. Final tells that no more payloads come.
   procedure Take
     (Item   : in out Unpacker;
      Final  : Boolean;
      Packet : out Videolib.Packets.Packet;
      Found  : out Boolean;
      Status : out Videolib.Status_Code);

   --  Whether the track can be described, and its description.
   function Is_Known (Item : Unpacker) return Boolean;
   function Description (Item : Unpacker) return Videolib.Tracks.Track_Info;

   procedure Clear (Item : in out Unpacker);

private

   package Packet_Lists is new Ada.Containers.Doubly_Linked_Lists (Videolib.Packets.Packet, Videolib.Packets."=");

   type Unpacker is limited record
      Medium   : Videolib.Internal.Network.Descriptions.Medium;
      Track    : Videolib.Track_Id := Videolib.No_Track;
      Bounds   : Videolib.Limits.Limit_Set;
      Cutter   : Videolib.Elementary_Streams.Cutter;
      --  What is fed before the first picture: parameter sets behind start codes, or headers.
      Setup    : Videolib.Tracks.Byte_Vectors.Vector;
      Has_Time : Boolean := False;
      Time     : Videolib.Tick := 0;
      --  Wait for the start of a unit after a loss.
      Lost     : Boolean := False;
      --  H.264: a unit in pieces is under way, and the picture has parameter sets.
      In_Pieces : Boolean := False;
      Has_Sets : Boolean := False;
      --  LATM and AAC: what came of an element in pieces, and how long the whole is; 0 when that isn't known.
      Held     : Videolib.Tracks.Byte_Vectors.Vector;
      Whole    : Natural := 0;
      In_Band  : Boolean := False;
      --  AAC access units: the lengths of the fields in bits, and ticks of the clock in a unit.
      Size_Bits, Index_Bits, Delta_Bits, Shown_Bits, Coded_Bits, State_Bits, Extra_Bits : Natural := 0;
      Has_Access : Boolean := False;
      Fixed_Size : Natural := 0;
      Unit_Ticks : Positive := 1_024;
      Count      : Natural := 0;
      Ready      : Packet_Lists.List;
      Next_Broken : Boolean := False;
   end record;

end Videolib.Internal.Network.Payloads;
