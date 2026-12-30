with Ada.Unchecked_Deallocation;
with System;
with System.Storage_Elements;
with Videolib.Internal.Vulkan.Host;

package body Videolib.Internal.Vulkan.Shown_Images is

   use Videolib.Internal.Vulkan.API;
   use Videolib.Internal.Vulkan.Devices;

   Null_Place : System.Address renames System.Null_Address;

   procedure Free is new Ada.Unchecked_Deallocation (Image, Image_Access);

   protected Numbers is
      procedure Next (Value : out Natural_64);
   private
      Last : Natural_64 := 0;
   end Numbers;

   protected body Numbers is
      procedure Next (Value : out Natural_64) is
      begin
         Last := Last + 1;
         Value := Last;
      end Next;
   end Numbers;

   function Good (Device : not null Device_Access; Code : Result_Code) return Boolean is
      Works : Boolean;
   begin
      Judge (Device.all, Code, Works);
      return Works;
   end Good;

   --  Whether the card can hand such images and semaphores on.
   function Can_Share (Device : Devices.Device; Width, Height : Positive) return Boolean is
      Way    : aliased constant Physical_Device_External_Image_Format_Info :=
        (Handle_Type => Device.Handles, others => <>);
      Asked  : aliased constant Physical_Device_Image_Format_Info2 :=
        (Next => Way'Address, Format => Format_R8g8b8a8_Unorm, Kind => Image_Type_2d, Tiling => Image_Tiling_Optimal,
         Usage => Image_Usage, others => <>);
      Shared : aliased External_Image_Format_Properties;
      Answer : aliased Image_Format_Properties2 := (Next => Shared'Address, others => <>);
      Line   : aliased constant Semaphore_Type_Create_Info :=
        (Semaphore_Type => Semaphore_Type_Timeline, others => <>);
      Signal : aliased constant Physical_Device_External_Semaphore_Info :=
        (Next => Line'Address, Handle_Type => Device.Handles, others => <>);
      Able   : aliased External_Semaphore_Properties;
   begin
      if not Device.Shares
        or else Device.I.Get_Physical_Device_Image_Format_Properties2 (Device.Physical, Asked'Address, Answer'Address)
                /= Success
        or else (Shared.Own_External_Memory_Properties.External_Memory_Features
                 and External_Memory_Feature_Exportable) = 0
        or else Unsigned_32 (Width) > Answer.Own_Image_Format_Properties.Max_Extent.Width
        or else Unsigned_32 (Height) > Answer.Own_Image_Format_Properties.Max_Extent.Height
      then
         return False;
      end if;
      Device.I.Get_Physical_Device_External_Semaphore_Properties (Device.Physical, Signal'Address, Able'Address);
      return (Able.External_Semaphore_Features and External_Semaphore_Feature_Exportable) /= 0;
   end Can_Share;

   procedure Destroy (Item : in out Image_Access) is
      Device : Device_Access := Item.Device;
   begin
      if Item.Object /= 0 then
         Device.D.Destroy_Image (Device.Logical, Item.Object, Null_Place);
      end if;
      if Item.Memory /= 0 then
         Device.D.Free_Memory (Device.Logical, Item.Memory, Null_Place);
      end if;
      if Item.Order /= 0 then
         Device.D.Destroy_Semaphore (Device.Logical, Item.Order, Null_Place);
      end if;
      if Item.Charged > 0 then
         Memory_Budget.Release (Item.Account, Item.Charged);
      end if;
      Free (Item);
      Release (Device);
   end Destroy;

   procedure Make
     (Item    : out Image_Access;
      Device  : not null Devices.Device_Access;
      Account : Memory_Budget.Account;
      Width   : Positive;
      Height  : Positive;
      Result  : out Devices.Verdict)
   is
      Way    : aliased constant External_Memory_Image_Create_Info := (Handle_Types => Device.Handles, others => <>);
      Info   : aliased constant Image_Create_Info :=
        (Next           => Way'Address,
         Image_Type     => Image_Type_2d,
         Format         => Format_R8g8b8a8_Unorm,
         Extent         => (Unsigned_32 (Width), Unsigned_32 (Height), 1),
         Mip_Levels     => 1,
         Array_Layers   => 1,
         Samples        => Sample_Count_1,
         Tiling         => Image_Tiling_Optimal,
         Usage          => Image_Usage,
         Sharing_Mode   => Sharing_Mode_Exclusive,
         Initial_Layout => Image_Layout_Undefined,
         others         => <>);
      Needs  : aliased Memory_Requirements;
      Made   : aliased Handle := 0;
      Kind   : Unsigned_32;
      Found  : Boolean;
      Status : Status_Code;

      procedure Fail (Why : Verdict) is
      begin
         Result := (if Device.Lost then Lost else Why);
         Destroy (Item);
      end Fail;
   begin
      Item := null;
      Result := Fine;
      if not Can_Share (Device.all, Width, Height) then
         Result := Refused;
         return;
      end if;
      Item := new Image;
      Item.Device := Device;
      Share (Device);
      Item.Account := Account;
      Item.Width := Width;
      Item.Height := Height;
      Item.Users := 1;
      Numbers.Next (Item.Identity);
      if not Good (Device, Device.D.Create_Image (Device.Logical, Info'Address, Null_Place, Made'Address)) then
         Fail (Refused);
         return;
      end if;
      Item.Object := Made;
      Device.D.Get_Image_Memory_Requirements (Device.Logical, Made, Needs'Address);
      Item.Size := Needs.Size;
      Find_Memory (Device.all, Needs.Memory_Type_Bits, 0, Memory_Property_Device_Local, Kind, Found);
      if not Found or else Needs.Size > 2 ** 40 then
         Fail (Refused);
         return;
      end if;
      Memory_Budget.Reserve (Account, Byte_Count (Needs.Size), Status);
      if Status /= Ok then
         Fail (No_Room);
         return;
      end if;
      Item.Charged := Byte_Count (Needs.Size);
      declare
         --  Memory of its own, which some cards need for sharing.
         Own    : aliased constant Memory_Dedicated_Allocate_Info := (Image => Item.Object, others => <>);
         Export : aliased constant Export_Memory_Allocate_Info :=
           (Next => Own'Address, Handle_Types => Device.Handles, others => <>);
         Asked  : aliased constant Memory_Allocate_Info :=
           (Next => Export'Address, Allocation_Size => Needs.Size, Memory_Type_Index => Kind, others => <>);
      begin
         Made := 0;
         if not Good (Device, Device.D.Allocate_Memory (Device.Logical, Asked'Address, Null_Place, Made'Address)) then
            Fail (No_Room);
            return;
         end if;
         Item.Memory := Made;
         if not Good (Device, Device.D.Bind_Image_Memory (Device.Logical, Item.Object, Made, 0)) then
            Fail (Refused);
            return;
         end if;
      end;
      declare
         Export : aliased constant Export_Semaphore_Create_Info := (Handle_Types => Device.Handles, others => <>);
         Line   : aliased constant Semaphore_Type_Create_Info :=
           (Next => Export'Address, Semaphore_Type => Semaphore_Type_Timeline, others => <>);
         Asked  : aliased constant Semaphore_Create_Info := (Next => Line'Address, others => <>);
      begin
         Made := 0;
         if not Good (Device, Device.D.Create_Semaphore (Device.Logical, Asked'Address, Null_Place, Made'Address)) then
            Fail (Refused);
            return;
         end if;
         Item.Order := Made;
      end;
   end Make;

   procedure Share (Item : not null Image_Access) is
   begin
      Item.Door.Take;
      Item.Users := Item.Users + 1;
      Item.Door.Give;
   end Share;

   procedure Release (Item : in out Image_Access) is
      Last : Boolean;
   begin
      if Item /= null then
         Item.Door.Take;
         Item.Users := Item.Users - 1;
         Last := Item.Users = 0;
         Item.Door.Give;
         if Last then
            Destroy (Item);
         end if;
         Item := null;
      end if;
   end Release;

   function Is_Idle (Item : not null Image_Access) return Boolean is
      Alone   : Boolean;
      Due     : Unsigned_64;
      Reached : aliased Unsigned_64 := 0;
   begin
      Item.Door.Take;
      Alone := Item.Users = 1;
      Due := Item.Until_Value;
      Item.Door.Give;
      return Alone
        and then (Due <= Item.Ready
                  or else (Good (Item.Device, Item.Device.D.Get_Semaphore_Counter_Value
                                                (Item.Device.Logical, Item.Order, Reached'Address))
                           and then Reached >= Due));
   end Is_Idle;

   procedure Promise (Item : not null Image_Access; Value : Unsigned_64; Taken : out Boolean) is
   begin
      Item.Door.Take;
      Taken := Value > Item.Ready and then Value - Item.Ready <= 2 ** 30;
      if Taken then
         Item.Until_Value := Unsigned_64'Max (Item.Until_Value, Value);
      end if;
      Item.Door.Give;
   end Promise;

   function Number_Of (Place : System.Address) return Integer_64 is
     (Integer_64 (System.Storage_Elements.To_Integer (Place)));

   procedure Export_Memory (Item : not null Image_Access; Handle : out Integer_64; Good : out Boolean) is
      Device : constant not null Device_Access := Item.Device;
      Place  : aliased System.Address := Null_Place;
      Number : aliased Integer_32 := -1;
   begin
      if Host.Has_Handles then
         declare
            Info : aliased constant Memory_Get_Win32_Handle_Info :=
              (Memory => Item.Memory, Handle_Type => Device.Handles, others => <>);
         begin
            Judge (Device.all,
                   Device.D.Get_Memory_Win32_Handle (Device.Logical, Info'Address, Place'Address), Good);
            Handle := Number_Of (Place);
         end;
      else
         declare
            Info : aliased constant Memory_Get_Fd_Info :=
              (Memory => Item.Memory, Handle_Type => Device.Handles, others => <>);
         begin
            Judge (Device.all, Device.D.Get_Memory_Fd (Device.Logical, Info'Address, Number'Address), Good);
            Handle := Integer_64 (Number);
         end;
      end if;
   end Export_Memory;

   procedure Export_Semaphore (Item : not null Image_Access; Handle : out Integer_64; Good : out Boolean) is
      Device : constant not null Device_Access := Item.Device;
      Place  : aliased System.Address := Null_Place;
      Number : aliased Integer_32 := -1;
   begin
      if Host.Has_Handles then
         declare
            Info : aliased constant Semaphore_Get_Win32_Handle_Info :=
              (Semaphore => Item.Order, Handle_Type => Device.Handles, others => <>);
         begin
            Judge (Device.all,
                   Device.D.Get_Semaphore_Win32_Handle (Device.Logical, Info'Address, Place'Address), Good);
            Handle := Number_Of (Place);
         end;
      else
         declare
            Info : aliased constant Semaphore_Get_Fd_Info :=
              (Semaphore => Item.Order, Handle_Type => Device.Handles, others => <>);
         begin
            Judge (Device.all, Device.D.Get_Semaphore_Fd (Device.Logical, Info'Address, Number'Address), Good);
            Handle := Integer_64 (Number);
         end;
      end if;
   end Export_Semaphore;

end Videolib.Internal.Vulkan.Shown_Images;
