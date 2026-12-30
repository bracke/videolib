--  @summary
--  The data packets of ASF files.
--  @description
--  A data packet holds payloads: whole media objects of the streams, or fragments of them. One packet is taken
--  apart here, without a file (ASF specification 01.20.03, section 5.2).
package Videolib.Internal.ASF_Packets is

   --  A payload.
   --  @field Stream The number of its stream.
   --  @field Key Whether its object is a key frame.
   --  @field Object The number of its object, as far as it is stored.
   --  @field Offset Where in the object it belongs.
   --  @field Described Whether Total and Time are given: not in files that leave the replicated data out.
   --  @field Total The size of the object.
   --  @field Time The time of the object in milliseconds, the preroll included.
   --  @field First, Last Its bytes in the packet.
   type Payload is record
      Stream    : Natural := 0;
      Key       : Boolean := False;
      Object    : Natural_64 := 0;
      Offset    : Natural_64 := 0;
      Described : Boolean := False;
      Total     : Natural_64 := 0;
      Time      : Natural_64 := 0;
      First     : Byte_Offset := 1;
      Last      : Byte_Offset := 0;
   end record;

   --  A walk through a packet.
   type Packet_Reader is private;

   --  Read the head of a packet.
   --  @param Data The packet.
   --  @param Reader The walk.
   --  @param Valid Whether the head is sound.
   procedure Open (Data : Byte_Array; Reader : out Packet_Reader; Valid : out Boolean);

   --  Read the next payload.
   --  @param Data The packet.
   --  @param Reader The walk.
   --  @param Item The payload.
   --  @param Found Whether there was one.
   --  @param Valid Whether the packet is sound as far as it was read; False also ends the walk.
   procedure Next
     (Data   : Byte_Array;
      Reader : in out Packet_Reader;
      Item   : out Payload;
      Found  : out Boolean;
      Valid  : out Boolean);

private

   --  How many bytes a field takes.
   subtype Width is Natural range 0 .. 4;

   --  @field Place What is read next, and Stop the last byte before the padding.
   --  @field Left The payloads not begun yet.
   --  @field Object_Width, Offset_Width, Extra_Width, Length_Width The widths of a payload's fields; the last is 0 in a
   --  packet with a single payload.
   --  @field Inner Whether Place is in a compressed payload, whose objects end at Inner_Stop; Step is between their
   --  times, and Current what the next of them is.
   type Packet_Reader is record
      Place        : Byte_Offset := 1;
      Stop         : Byte_Offset := 0;
      Left         : Natural := 0;
      Object_Width : Width := 0;
      Offset_Width : Width := 0;
      Extra_Width  : Width := 0;
      Length_Width : Width := 0;
      Inner        : Boolean := False;
      Inner_Stop   : Byte_Offset := 0;
      Step         : Natural_64 := 0;
      Current      : Payload;
   end record;

end Videolib.Internal.ASF_Packets;
