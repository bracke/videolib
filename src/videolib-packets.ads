with Videolib.Timestamps;
private with Videolib.Internal.Buffers;

package Videolib.Packets is

   --  @summary
   --  Compressed packets: immutable payload bytes with timing and flags.
   --  @description
   --  A Packet carries one unit of compressed data for one track, without container framing but with
   --  everything the codec needs. Timing is in the packet's own time base: PTS, DTS and duration may each
   --  be unknown. Packets from a reader come in container (decode) order, never sorted by PTS.
   --
   --  Ownership: copying a Packet shares its payload (reference counted); Release drops a handle. Payload
   --  storage made by a reader is charged to the reader's memory account until the last handle goes. A
   --  caller may build packets with Create for decoding elementary streams it frames itself (for example
   --  AVC Annex B with caller-supplied timestamps); the payload is copied.

   --  How a payload delimits codec units.
   --  @enum Unframed One codec unit per packet, as the codec binding defines.
   --  @enum Annex_B Start-code delimited NAL units (AVC Annex B).
   --  @enum Length_Prefixed_1 NAL units each preceded by a 1-byte big-endian length.
   --  @enum Length_Prefixed_2 Lengths of 2 bytes.
   --  @enum Length_Prefixed_4 Lengths of 4 bytes.
   type Payload_Framing is (Unframed, Annex_B, Length_Prefixed_1, Length_Prefixed_2, Length_Prefixed_4);

   --  A packet's description.
   --  @field Track The track.
   --  @field PTS Presentation time; may be unknown.
   --  @field DTS Decode time; may be unknown.
   --  @field Duration Duration in ticks; may be unknown.
   --  @field Time_Base The time base of PTS, DTS and Duration.
   --  @field Keyframe The container marks it as a keyframe.
   --  @field Random_Access Decoding may start here (container mark confirmed by the binding).
   --  @field Discardable The container marks it discardable.
   --  @field Framing How the payload delimits codec units.
   --  @field Config_Generation The codec configuration it belongs to; changes at a configuration switch.
   --  @field Offset_Known Whether Source_Offset is meaningful.
   --  @field Source_Offset The byte offset of the payload in the source.
   --  @field Index_Known Whether Sample_Index is meaningful.
   --  @field Sample_Index The packet's index in its track, from 0.
   --  @field Discard_Padding Nanoseconds of decoded audio to discard (Matroska DiscardPadding): at the end of
   --  the packet when positive, at its start when negative; 0 for none.
   --  @field Lead_In After a seek: the packet ends at or before the time reached and belongs to another track than
   --  the one sought. It is delivered for its track's decoder, which may need it for the packets that follow.
   --  @field Discontinuity Data of the track is missing before this packet, which can be decoded without it:
   --  Videolib.Decoders starts over with it.
   type Packet_Info is record
      Track             : Track_Id := No_Track;
      PTS               : Videolib.Timestamps.Timestamp;
      DTS               : Videolib.Timestamps.Timestamp;
      Duration          : Videolib.Timestamps.Timestamp;
      Time_Base         : Videolib.Timestamps.Time_Base := Videolib.Timestamps.Nanoseconds;
      Keyframe          : Boolean := False;
      Random_Access     : Boolean := False;
      Discardable       : Boolean := False;
      Framing           : Payload_Framing := Unframed;
      Config_Generation : Natural := 0;
      Offset_Known      : Boolean := False;
      Source_Offset     : Byte_Count := 0;
      Index_Known       : Boolean := False;
      Sample_Index      : Natural_64 := 0;
      Discard_Padding   : Tick := 0;
      Lead_In           : Boolean := False;
      Discontinuity     : Boolean := False;
   end record;

   --  A shared immutable packet, or the null packet.
   type Packet is tagged private;

   --  The null packet.
   --  @return A packet holding nothing.
   function Null_Packet return Packet;

   --  Whether the handle holds nothing.
   --  @param Item The packet.
   --  @return True for the null packet.
   function Is_Null (Item : Packet) return Boolean;

   --  Build a packet from caller bytes (copied).
   --  @param Item The packet when Status is Ok.
   --  @param Info Its description.
   --  @param Data The payload.
   --  @param Max_Bytes The largest payload accepted.
   --  @param Status Ok, Over_Limit or Out_Of_Memory.
   procedure Create
     (Item      : out Packet;
      Info      : Packet_Info;
      Data      : Byte_Array;
      Max_Bytes : Byte_Count;
      Status    : out Status_Code);

   --  The packet's description.
   --  @param Item The packet; not null.
   --  @return Its information.
   function Info (Item : Packet) return Packet_Info
     with Pre => not Is_Null (Item);

   --  The payload size.
   --  @param Item The packet.
   --  @return The number of payload bytes (0 for the null packet).
   function Size (Item : Packet) return Byte_Count;

   --  Pass a read-only view of the payload to Process for the duration of the call.
   --  @param Item The packet; not null.
   --  @param Process Receives the payload.
   procedure Read_Payload (Item : Packet; Process : not null access procedure (Data : Byte_Array))
     with Pre => not Is_Null (Item);

   --  A copy of the payload.
   --  @param Item The packet; not null.
   --  @return The bytes, indexed from 1.
   function Payload (Item : Packet) return Byte_Array
     with Pre => not Is_Null (Item);

   --  The identifier of side data that is not the container's: the Codec_Private of the track for this packet and those
   --  that follow. The parts of a chained Ogg file have headers of their own.
   New_Headers : constant Natural_64 := Natural_64'Last;

   --  Whether the container attached side data to the packet: a Matroska BlockAdditional with BlockAddID 1, or
   --  New_Headers.
   --  @param Item The packet.
   --  @return True when Side_Data has content.
   function Has_Side_Data (Item : Packet) return Boolean;

   --  The identifier of the side data (Matroska BlockAddID, or New_Headers).
   --  @param Item The packet.
   --  @return The identifier, 0 without side data.
   function Side_Data_Id (Item : Packet) return Natural_64;

   --  A copy of the side data, at most Max_Metadata_Field bytes (the reader refuses larger ones).
   --  @param Item The packet.
   --  @return The bytes, indexed from 1; empty without side data.
   function Side_Data (Item : Packet) return Byte_Array;

   --  Give this handle another description. The payload stays shared, and other handles keep theirs.
   --  @param Item The packet; not null.
   --  @param Info The description.
   procedure Set_Info (Item : in out Packet; Info : Packet_Info)
     with Pre => not Is_Null (Item);

   --  Attach New_Headers to this handle.
   --  @param Item The packet; not null.
   --  @param Data The Codec_Private from this packet on; copied.
   --  @param Status Ok or Out_Of_Memory.
   procedure Set_New_Headers (Item : in out Packet; Data : Byte_Array; Status : out Status_Code)
     with Pre => not Is_Null (Item);

   --  Drop this handle.
   --  @param Item The handle; becomes null.
   procedure Release (Item : in out Packet);

private
   type Packet is tagged record
      Data    : Packet_Info;
      Storage : Videolib.Internal.Buffers.Shared_Buffer;
      First   : Byte_Offset := 1;
      Last    : Byte_Offset := 0;
      Side    : Videolib.Internal.Buffers.Shared_Buffer;
      Side_Id : Natural_64 := 0;
   end record;
end Videolib.Packets;
