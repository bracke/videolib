package body Videolib.Internal.Packet_Bridge is

   procedure Storage_Of
     (Item : Videolib.Packets.Packet; Storage : out Buffers.Shared_Buffer; First, Last : out Byte_Offset) is
   begin
      Storage_Hook.all (Item, Storage, First, Last);
   end Storage_Of;

   procedure Update (Item : in out Videolib.Packets.Packet; Info : Videolib.Packets.Packet_Info) is
   begin
      Update_Hook.all (Item, Info);
   end Update;

   procedure Attach_Side (Item : in out Videolib.Packets.Packet; Id : Natural_64; Storage : Buffers.Shared_Buffer) is
   begin
      Side_Hook.all (Item, Id, Storage);
   end Attach_Side;

end Videolib.Internal.Packet_Bridge;
