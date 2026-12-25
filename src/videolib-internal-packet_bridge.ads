with Videolib.Packets;
with Videolib.Internal.Buffers;

--  @summary
--  Construction of public packets by demultiplexers, sharing one buffer between several packets.
package Videolib.Internal.Packet_Bridge is

   type Make_Function is access function
     (Info : Videolib.Packets.Packet_Info; Storage : Buffers.Shared_Buffer; First, Last : Byte_Offset)
      return Videolib.Packets.Packet;

   type Storage_Procedure is access procedure
     (Item : Videolib.Packets.Packet; Storage : out Buffers.Shared_Buffer; First, Last : out Byte_Offset);

   type Update_Procedure is access procedure
     (Item : in out Videolib.Packets.Packet; Info : Videolib.Packets.Packet_Info);

   Make_Hook    : Make_Function := null;
   Storage_Hook : Storage_Procedure := null;
   Update_Hook  : Update_Procedure := null;

   --  A packet whose payload is Storage.Data (First .. Last).
   function Make
     (Info : Videolib.Packets.Packet_Info; Storage : Buffers.Shared_Buffer; First, Last : Byte_Offset)
      return Videolib.Packets.Packet is (Make_Hook.all (Info, Storage, First, Last));

   --  The storage and payload range of a packet.
   procedure Storage_Of
     (Item : Videolib.Packets.Packet; Storage : out Buffers.Shared_Buffer; First, Last : out Byte_Offset);

   --  Replace a handle's description.
   procedure Update (Item : in out Videolib.Packets.Packet; Info : Videolib.Packets.Packet_Info);

end Videolib.Internal.Packet_Bridge;
