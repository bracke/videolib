with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Containers.Indefinite_Holders;
with Ada.Real_Time;
with Interfaces;

--  @summary
--  RTP packets put in order, and the reports that go with them (RFC 3550).
package Videolib.Internal.Network.RTP is

   use type Ada.Real_Time.Time;
   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;
   use type Videolib.Byte_Array;
   use type Videolib.Byte_Offset;

   --  The head of a packet. Its payload is First .. Last of the bytes it was read from.
   type Header is record
      Good     : Boolean := False;
      Marker   : Boolean := False;
      Payload  : Natural range 0 .. 127 := 0;
      Sequence : Interfaces.Unsigned_16 := 0;
      Stamp    : Interfaces.Unsigned_32 := 0;
      Source   : Interfaces.Unsigned_32 := 0;
      First    : Videolib.Byte_Offset := 1;
      Last     : Videolib.Byte_Offset := 0;
   end record;

   function Read (Data : Videolib.Byte_Array) return Header;

   package Byte_Holders is new Ada.Containers.Indefinite_Holders (Videolib.Byte_Array);

   --  Packets of one source, given out by their numbers.
   type Queue is limited private;

   --  Forget everything. With Known the first packet expected has the number First, and older ones are dropped.
   procedure Reset (Item : in out Queue; Known : Boolean := False; First : Interfaces.Unsigned_16 := 0);

   --  The packet with the number First is the next to give out; older ones that wait are dropped.
   procedure Begin_At (Item : in out Queue; First : Interfaces.Unsigned_16);

   --  Take in a packet that arrived at Now; one that comes twice or too late is dropped.
   procedure Put (Item : in out Queue; Data : Videolib.Byte_Array; Now : Ada.Real_Time.Time);

   --  The next packet. A missing one is waited for as long as Patience, or until many others wait. Broken tells that
   --  packets are missing before this one, or that the source started over.
   procedure Take
     (Item     : in out Queue;
      Now      : Ada.Real_Time.Time;
      Patience : Ada.Real_Time.Time_Span;
      Data     : out Byte_Holders.Holder;
      Broken   : out Boolean;
      Found    : out Boolean);

   function Is_Empty (Item : Queue) return Boolean;

   --  Packets that never came, and those that came too late or twice.
   function Lost (Item : Queue) return Videolib.Natural_64;
   function Late (Item : Queue) return Videolib.Natural_64;

   --  What a sender tells about its clock.
   --  @field Known Whether it told.
   --  @field Wall Its wall clock, in nanoseconds since 1900.
   --  @field Stamp The same instant on the clock of the packets.
   type Clock_Report is record
      Known : Boolean := False;
      Wall  : Videolib.Tick := 0;
      Stamp : Interfaces.Unsigned_32 := 0;
   end record;

   --  Read a compound control packet of the source whose packets the queue holds.
   procedure Read_Control
     (Item : in out Queue; Data : Videolib.Byte_Array; Now : Ada.Real_Time.Time; Clock : out Clock_Report;
      Bye  : out Boolean);

   --  Note when a packet came, for the measure of its delay's variation; Rate counts the clock.
   procedure Note_Arrival
     (Item : in out Queue; Stamp : Interfaces.Unsigned_32; Now : Ada.Real_Time.Time; Rate : Positive);

   --  A receiver report with the name that RFC 3550 demands.
   function Report (Item : in out Queue; Own : Interfaces.Unsigned_32; Now : Ada.Real_Time.Time)
      return Videolib.Byte_Array;

private

   package Packet_Maps is new Ada.Containers.Indefinite_Ordered_Maps (Videolib.Natural_64, Videolib.Byte_Array);

   type Queue is limited record
      Waiting   : Packet_Maps.Map;
      Begun     : Boolean := False;
      --  The number, with its carries, of the packet to give out next, and the highest that came.
      Next      : Videolib.Natural_64 := 0;
      Highest   : Videolib.Natural_64 := 0;
      First     : Videolib.Natural_64 := 0;
      Source    : Interfaces.Unsigned_32 := 0;
      Has_Source : Boolean := False;
      Restarted : Boolean := False;
      --  Since when the next one is missing.
      Gap       : Boolean := False;
      Gap_From  : Ada.Real_Time.Time := Ada.Real_Time.Time_First;
      Lost      : Videolib.Natural_64 := 0;
      Late      : Videolib.Natural_64 := 0;
      Came      : Videolib.Natural_64 := 0;
      --  What the last report said, and the last one that came.
      Told_High : Videolib.Natural_64 := 0;
      Told_Came : Videolib.Natural_64 := 0;
      Transit   : Interfaces.Unsigned_32 := 0;
      Has_Transit : Boolean := False;
      Jitter    : Long_Float := 0.0;
      Sent_At   : Interfaces.Unsigned_32 := 0;
      Heard_At  : Ada.Real_Time.Time := Ada.Real_Time.Time_First;
   end record;

end Videolib.Internal.Network.RTP;
