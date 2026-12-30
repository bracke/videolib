package body Videolib.Internal.Vulkan.Stores is

   use Videolib.Internal.Vulkan.API;
   use Videolib.Internal.Vulkan.Devices;

   procedure Free (Device : in out Devices.Device; Account : Memory_Budget.Account; Area : in out Buffer) is
   begin
      if Area.Object /= 0 then
         Device.D.Destroy_Buffer (Device.Logical, Area.Object, System.Null_Address);
      end if;
      if Area.Memory /= 0 then
         --  Freeing memory ends its mapping.
         Device.D.Free_Memory (Device.Logical, Area.Memory, System.Null_Address);
      end if;
      if Area.Bytes > 0 then
         Memory_Budget.Release (Account, Area.Bytes);
      end if;
      Area := (others => <>);
   end Free;

   procedure Provide
     (Device  : in out Devices.Device;
      Account : Memory_Budget.Account;
      Size    : Unsigned_64;
      Usage   : Unsigned_32;
      Where   : Home;
      Area    : in out Buffer;
      Result  : out Devices.Verdict;
      Next    : System.Address := System.Null_Address)
   is
      Info   : aliased constant Buffer_Create_Info :=
        (Next => Next, Size => Size, Usage => Usage, Sharing_Mode => Sharing_Mode_Exclusive, others => <>);
      Made   : aliased Handle := 0;
      Memory : aliased Handle := 0;
      Place  : aliased System.Address := System.Null_Address;
      Needs  : aliased Memory_Requirements;
      Kind   : Unsigned_32;
      Status : Status_Code;
      Found  : Boolean;

      function Good (Code : Result_Code) return Boolean is
         Works : Boolean;
      begin
         Judge (Device, Code, Works);
         return Works;
      end Good;

      function Worse return Verdict is (if Device.Lost then Lost else Refused);
   begin
      Result := Fine;
      if Area.Object /= 0 and then Area.Size >= Size then
         return;
      end if;
      Free (Device, Account, Area);
      if not Good (Device.D.Create_Buffer (Device.Logical, Info'Address, System.Null_Address, Made'Address)) then
         Result := Worse;
         return;
      end if;
      Area.Object := Made;
      Device.D.Get_Buffer_Memory_Requirements (Device.Logical, Made, Needs'Address);
      Find_Memory
        (Device, Needs.Memory_Type_Bits,
         (if Where = On_Card then 0 else Memory_Property_Host_Visible or Memory_Property_Host_Coherent),
         (case Where is
             when On_Card   => Memory_Property_Device_Local,
             when To_Card   => 0,
             when From_Card => Memory_Property_Host_Cached), Kind, Found);
      if not Found or else Needs.Size > 2 ** 40 then
         Result := Refused;
      else
         Memory_Budget.Reserve (Account, Byte_Count (Needs.Size), Status);
         if Status /= Ok then
            Result := No_Room;
         else
            Area.Bytes := Byte_Count (Needs.Size);
            declare
               Asked : aliased constant Memory_Allocate_Info :=
                 (Allocation_Size => Needs.Size, Memory_Type_Index => Kind, others => <>);
               Code  : constant Result_Code :=
                 Device.D.Allocate_Memory (Device.Logical, Asked'Address, System.Null_Address, Memory'Address);
            begin
               if Good (Code) then
                  Area.Memory := Memory;
               else
                  Result :=
                    (if Code in Error_Out_Of_Device_Memory | Error_Out_Of_Host_Memory then No_Room else Worse);
               end if;
            end;
         end if;
      end if;
      if Result = Fine
        and then (not Good (Device.D.Bind_Buffer_Memory (Device.Logical, Made, Area.Memory, 0))
                  or else (Where /= On_Card
                           and then not Good (Device.D.Map_Memory
                                                (Device.Logical, Area.Memory, 0, Unsigned_64'Last, 0, Place'Address))))
      then
         Result := Worse;
      end if;
      if Result = Fine then
         Area.Place := Place;
         Area.Size := Size;
      else
         Free (Device, Account, Area);
      end if;
   end Provide;

end Videolib.Internal.Vulkan.Stores;
