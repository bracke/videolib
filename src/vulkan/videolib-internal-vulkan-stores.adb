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

   procedure Allocate
     (Device  : in out Devices.Device;
      Account : Memory_Budget.Account;
      Needs   : API.Memory_Requirements;
      Wanted  : Unsigned_32;
      Liked   : Unsigned_32;
      Memory  : out API.Handle;
      Bytes   : out Byte_Count;
      Result  : out Devices.Verdict)
   is
      Kind   : Unsigned_32;
      Found  : Boolean;
      Status : Status_Code;
      Made   : aliased Handle := 0;
   begin
      Memory := 0;
      Bytes := 0;
      Result := Refused;
      Find_Memory (Device, Needs.Memory_Type_Bits, Wanted, Liked, Kind, Found);
      if not Found or else Needs.Size > 2 ** 40 then
         return;
      end if;
      Memory_Budget.Reserve (Account, Byte_Count (Needs.Size), Status);
      if Status /= Ok then
         Result := No_Room;
         return;
      end if;
      declare
         Info  : aliased constant Memory_Allocate_Info :=
           (Allocation_Size => Needs.Size, Memory_Type_Index => Kind, others => <>);
         Code  : constant Result_Code :=
           Device.D.Allocate_Memory (Device.Logical, Info'Address, System.Null_Address, Made'Address);
         Works : Boolean;
      begin
         Judge (Device, Code, Works);
         if Works then
            Memory := Made;
            Bytes := Byte_Count (Needs.Size);
            Result := Fine;
         else
            Memory_Budget.Release (Account, Byte_Count (Needs.Size));
            Result :=
              (if Code in Error_Out_Of_Device_Memory | Error_Out_Of_Host_Memory then No_Room
               elsif Device.Lost then Lost
               else Refused);
         end if;
      end;
   end Allocate;

   procedure Free (Device : in out Devices.Device; Account : Memory_Budget.Account; Area : in out Image) is
   begin
      if Area.View /= 0 then
         Device.D.Destroy_Image_View (Device.Logical, Area.View, System.Null_Address);
      end if;
      if Area.Object /= 0 then
         Device.D.Destroy_Image (Device.Logical, Area.Object, System.Null_Address);
      end if;
      if Area.Memory /= 0 then
         Device.D.Free_Memory (Device.Logical, Area.Memory, System.Null_Address);
         Memory_Budget.Release (Account, Area.Bytes);
      end if;
      Area := (others => <>);
   end Free;

   procedure Make
     (Device     : in out Devices.Device;
      Account    : Memory_Budget.Account;
      Info       : API.Image_Create_Info;
      View_Usage : Unsigned_32;
      Area       : out Image;
      Result     : out Devices.Verdict)
   is
      Asked : aliased constant Image_Create_Info := Info;
      Made  : aliased Handle := 0;
      View  : aliased Handle := 0;
      Needs : aliased Memory_Requirements;

      procedure Check (Code : Result_Code) is
         Works : Boolean;
      begin
         Judge (Device, Code, Works);
         if not Works then
            Result := (if Device.Lost then Lost else Refused);
         end if;
      end Check;
   begin
      Area := (others => <>);
      Result := Fine;
      Check (Device.D.Create_Image (Device.Logical, Asked'Address, System.Null_Address, Made'Address));
      if Result /= Fine then
         return;
      end if;
      Area.Object := Made;
      Device.D.Get_Image_Memory_Requirements (Device.Logical, Made, Needs'Address);
      Allocate (Device, Account, Needs, 0, Memory_Property_Device_Local, Area.Memory, Area.Bytes, Result);
      if Result = Fine then
         Check (Device.D.Bind_Image_Memory (Device.Logical, Made, Area.Memory, 0));
      end if;
      if Result = Fine then
         declare
            Use_Of    : aliased constant Image_View_Usage_Create_Info := (Usage => View_Usage, others => <>);
            View_Info : aliased constant Image_View_Create_Info :=
              (Next              => Use_Of'Address,
               Image             => Made,
               View_Type         => (if Info.Array_Layers = 1 then Image_View_Type_2d else Image_View_Type_2d_Array),
               Format            => Info.Format,
               Subresource_Range => (Image_Aspect_Color, 0, 1, 0, Info.Array_Layers),
               others            => <>);
         begin
            Check (Device.D.Create_Image_View (Device.Logical, View_Info'Address, System.Null_Address, View'Address));
            Area.View := View;
         end;
      end if;
      if Result /= Fine then
         Free (Device, Account, Area);
      end if;
   end Make;

end Videolib.Internal.Vulkan.Stores;
