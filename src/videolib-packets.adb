with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Packet_Bridge;

package body Videolib.Packets is

   use type Ada.Streams.Stream_Element_Offset;
   use Videolib.Internal;

   function Null_Packet return Packet is
     ((Data => <>, Storage => Buffers.Null_Buffer, First => 1, Last => 0));

   function Is_Null (Item : Packet) return Boolean is (Item.Storage.Is_Null);

   procedure Create
     (Item      : out Packet;
      Info      : Packet_Info;
      Data      : Byte_Array;
      Max_Bytes : Byte_Count;
      Status    : out Status_Code)
   is
      Account : constant Memory_Budget.Account := Memory_Budget.Create (Max_Bytes + 64);
      Storage : Buffers.Shared_Buffer;
   begin
      Item := Null_Packet;
      if Byte_Count (Data'Length) > Max_Bytes then
         Status := Over_Limit;
         return;
      end if;
      Buffers.Allocate_Copy (Storage, Account, Data, Status);
      if Status = Ok then
         Item := (Data => Info, Storage => Storage, First => 1, Last => Data'Length);
      end if;
   end Create;

   function Info (Item : Packet) return Packet_Info is (Item.Data);

   function Size (Item : Packet) return Byte_Count is
     (if Item.Storage.Is_Null or else Item.Last < Item.First then 0 else Byte_Count (Item.Last - Item.First + 1));

   procedure Read_Payload (Item : Packet; Process : not null access procedure (Data : Byte_Array)) is
   begin
      Process (Item.Storage.Data (Item.First .. Item.Last));
   end Read_Payload;

   function Payload (Item : Packet) return Byte_Array is
      Length : constant Byte_Offset := Byte_Offset (Size (Item));
   begin
      return Result : Byte_Array (1 .. Length) do
         Result := Item.Storage.Data (Item.First .. Item.Last);
      end return;
   end Payload;

   procedure Release (Item : in out Packet) is
   begin
      Item.Storage.Clear;
      Item.Data := (others => <>);
      Item.First := 1;
      Item.Last := 0;
   end Release;

   function Make
     (Info : Packet_Info; Storage : Buffers.Shared_Buffer; First, Last : Byte_Offset) return Packet is
   begin
      if Storage.Is_Null
        or else (Last >= First and then (First < 1 or else Last > Byte_Offset (Storage.Length)))
      then
         raise Program_Error with "packet range outside its storage";
      end if;
      return (Data => Info, Storage => Storage, First => First, Last => Last);
   end Make;

   procedure Storage_Of
     (Item : Packet; Storage : out Buffers.Shared_Buffer; First, Last : out Byte_Offset) is
   begin
      Storage := Item.Storage;
      First := Item.First;
      Last := Item.Last;
   end Storage_Of;

   procedure Update (Item : in out Packet; Info : Packet_Info) is
   begin
      Item.Data := Info;
   end Update;

begin
   Packet_Bridge.Make_Hook := Make'Access;
   Packet_Bridge.Storage_Hook := Storage_Of'Access;
   Packet_Bridge.Update_Hook := Update'Access;
end Videolib.Packets;
