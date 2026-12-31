with Ada.Unchecked_Conversion;
with Ada.Unchecked_Deallocation;
with Interfaces.C.Strings;
with Videolib.Internal.Vulkan.Host;

package body Videolib.Internal.Vulkan.Devices is

   use Ada.Strings.Unbounded;
   use Videolib.Internal.Vulkan.API;
   use type System.Address;

   procedure Free is new Ada.Unchecked_Deallocation (Device, Device_Access);

   Null_Place : System.Address renames System.Null_Address;

   --  1.3, where timeline semaphores and the barriers used here are part of the interface.
   Version_1_3 : constant Unsigned_32 := 1 * 2 ** 22 + 3 * 2 ** 12;

   Validation_Layer : aliased constant String := "VK_LAYER_KHRONOS_validation" & Character'Val (0);
   Debug_Extension  : aliased constant String := "VK_EXT_debug_utils" & Character'Val (0);

   protected body Turn is
      entry Take when not Taken is
      begin
         Taken := True;
      end Take;

      procedure Give is
      begin
         Taken := False;
      end Give;
   end Turn;

   ---------------------------------------------------------------------------------------------------------------
   --  Validation, for tests.

   protected Findings is
      procedure Add (Text : String);
      procedure Set_Layered (Value : Boolean);
      function Has_Layer return Boolean;
      function Count return Natural;
      function First return Unbounded_String;
   private
      Layer : Boolean := False;
      Total : Natural := 0;
      Text_Of_First : Unbounded_String;
   end Findings;

   protected body Findings is
      procedure Add (Text : String) is
      begin
         if Total = 0 then
            Text_Of_First := To_Unbounded_String (Text);
         end if;
         if Total < Natural'Last then
            Total := Total + 1;
         end if;
      end Add;

      procedure Set_Layered (Value : Boolean) is
      begin
         Layer := Value;
      end Set_Layered;

      function Has_Layer return Boolean is (Layer);
      function Count return Natural is (Total);
      function First return Unbounded_String is (Text_Of_First);
   end Findings;

   function Layered return Boolean is (Findings.Has_Layer);
   function Complaints return Natural is (Findings.Count);
   function First_Complaint return String is (To_String (Findings.First));

   function Heard (Severity, Kinds : Unsigned_32; Data, User : System.Address) return Unsigned_32
     with Convention => C;

   function Heard (Severity, Kinds : Unsigned_32; Data, User : System.Address) return Unsigned_32 is
      pragma Unreferenced (Severity, Kinds, User);
      function To_Text is new Ada.Unchecked_Conversion (System.Address, Interfaces.C.Strings.chars_ptr);
      Message : Debug_Utils_Messenger_Callback_Data with Import, Address => Data;
   begin
      if Message.Message /= Null_Place then
         Findings.Add (Interfaces.C.Strings.Value (To_Text (Message.Message)));
      else
         Findings.Add ("?");
      end if;
      return 0;
   exception
      when others =>
         return 0;
   end Heard;

   ---------------------------------------------------------------------------------------------------------------

   --  The text in a field that ends with a zero byte.
   function Text_Of (Field : Unsigned_8_256) return String is
      Result : String (1 .. 256);
      Length : Natural := 0;
   begin
      for Item of Field loop
         exit when Item = 0;
         Length := Length + 1;
         Result (Length) := (if Item in 32 .. 126 then Character'Val (Item) else '?');
      end loop;
      return Result (1 .. Length);
   end Text_Of;

   procedure Judge (Item : in out Device; Code : API.Result_Code; Good : out Boolean) is
   begin
      if Code = Error_Device_Lost then
         Item.Lost := True;
      end if;
      --  What one user of the device learns holds for all.
      Good := Code = Success and then not Item.Lost;
   end Judge;

   procedure Find_Memory
     (Item : Device; Allowed, Wanted, Liked : Unsigned_32; Index : out Unsigned_32; Found : out Boolean) is
   begin
      Index := 0;
      Found := False;
      for Pass in 1 .. 2 loop
         for K in 0 .. Natural (Unsigned_32'Min (Item.Memory.Memory_Type_Count, 32)) - 1 loop
            declare
               Flags : constant Unsigned_32 := Item.Memory.Memory_Types (K).Property_Flags;
               Needs : constant Unsigned_32 := (if Pass = 1 then Wanted or Liked else Wanted);
            begin
               if (Shift_Right (Allowed, K) and 1) = 1 and then (Flags and Needs) = Needs then
                  Index := Unsigned_32 (K);
                  Found := True;
                  return;
               end if;
            end;
         end loop;
      end loop;
   end Find_Memory;

   procedure Settle (Item : in out Device; Line : API.Handle; Value : Unsigned_64) is
      Order : aliased constant Handle := Line;
      Until_Value : aliased constant Unsigned_64 := Value;
      Info  : aliased constant Semaphore_Wait_Info :=
        (Semaphore_Count => 1, Semaphores => Order'Address, Values => Until_Value'Address, others => <>);
   begin
      if Line /= 0 and then Value > 0
        and then Item.D.Wait_Semaphores
                   (Item.Logical, Info'Address, (if Item.Lost then 3_000_000_000 else 10_000_000_000)) /= Success
      then
         Item.Lost := True;
      end if;
   end Settle;

   procedure Submit
     (Item    : in out Device;
      Queue   : System.Address;
      Buffer  : System.Address;
      Order   : API.Handle;
      After   : Unsigned_64;
      Reaches : Unsigned_64;
      Good    : out Boolean;
      Also    : API.Handle := 0;
      Also_Reaches  : Unsigned_64 := 0;
      Besides       : API.Handle := 0;
      Besides_After : Unsigned_64 := 0)
   is
      Wait   : aliased constant array (1 .. 2) of aliased Semaphore_Submit_Info :=
        [(Semaphore => Order, Value => After, Stage_Mask => Pipeline_Stage_2_All_Commands, others => <>),
         (Semaphore => Besides, Value => Besides_After, Stage_Mask => Pipeline_Stage_2_All_Commands, others => <>)];
      Signal : aliased constant array (1 .. 2) of aliased Semaphore_Submit_Info :=
        [(Semaphore => Order, Value => Reaches,
          Stage_Mask => Pipeline_Stage_2_All_Commands, others => <>),
         (Semaphore => Also, Value => Also_Reaches,
          Stage_Mask => Pipeline_Stage_2_All_Commands, others => <>)];
      Work   : aliased constant Command_Buffer_Submit_Info := (Command_Buffer => Buffer, others => <>);
      Info   : aliased constant Submit_Info2 :=
        (Wait_Semaphore_Info_Count => (if Besides = 0 then 1 else 2), Wait_Semaphore_Infos => Wait'Address,
         Command_Buffer_Info_Count => 1, Command_Buffer_Infos => Work'Address,
         Signal_Semaphore_Info_Count => (if Also = 0 then 1 else 2),
         Signal_Semaphore_Infos => Signal'Address, others => <>);
      Code   : Result_Code;
   begin
      if Item.Lost then
         Good := False;
         return;
      end if;
      Item.Queues.Take;
      Code := Item.D.Queue_Submit2 (Queue, 1, Info'Address, 0);
      Item.Queues.Give;
      Judge (Item, Code, Good);
   end Submit;

   ---------------------------------------------------------------------------------------------------------------
   --  Opening and closing.

   procedure Close (Item : in out Device_Access) is
      Ignored : Result_Code;
   begin
      if Item = null then
         return;
      end if;
      if Item.Logical /= Null_Place then
         Ignored := Item.D.Device_Wait_Idle (Item.Logical);
         Item.D.Destroy_Device (Item.Logical, Null_Place);
      end if;
      if Item.Instance /= Null_Place then
         if Item.Messenger /= 0 then
            Item.I.Destroy_Debug_Utils_Messenger (Item.Instance, Item.Messenger, Null_Place);
         end if;
         Item.I.Destroy_Instance (Item.Instance, Null_Place);
      end if;
      Free (Item);
   end Close;

   type Layer_Array is array (Natural range <>) of aliased Layer_Properties;
   type Extension_Array is array (Natural range <>) of aliased Extension_Properties;
   type Extension_List is access Extension_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Extension_Array, Extension_List);

   --  Make the instance. Reason stays empty when it was made.
   procedure Open_Instance (Item : in out Device; Find : Calls.Finder; Reason : in out Unbounded_String) is
      Library    : Calls.Library_Calls;
      Found      : Boolean;
      Version    : aliased Unsigned_32 := 0;
      Name       : aliased constant String := "videolib" & Character'Val (0);
      App        : aliased constant Application_Info :=
        (Application_Name => Name'Address, Engine_Name => Name'Address, Api_Version => Version_1_3, others => <>);
      Layers     : aliased constant System.Address := Validation_Layer'Address;
      Extensions : aliased constant System.Address := Debug_Extension'Address;
      Checked    : Boolean := False;
   begin
      Calls.Load (Find, Library, Found);
      if not Found or else Library.Enumerate_Instance_Version (Version'Address) /= Success
        or else Version < Version_1_3
      then
         Reason := To_Unbounded_String ("the Vulkan library is older than version 1.3");
         return;
      end if;
      if Validate then
         declare
            Count : aliased Unsigned_32 := 0;
            Known : aliased Layer_Array (0 .. 99);
         begin
            if Library.Enumerate_Instance_Layer_Properties (Count'Address, Null_Place) = Success then
               Count := Unsigned_32'Min (Count, Known'Length);
               if Library.Enumerate_Instance_Layer_Properties (Count'Address, Known'Address) in Success | Incomplete
               then
                  for K in 0 .. Integer (Count) - 1 loop
                     Checked := Checked or else Text_Of (Known (K).Layer_Name) & Character'Val (0) = Validation_Layer;
                  end loop;
               end if;
            end if;
         end;
         Findings.Set_Layered (Checked);
      end if;
      declare
         Info : aliased constant Instance_Create_Info :=
           (Application_Info       => App'Address,
            Enabled_Layer_Count     => (if Checked then 1 else 0),
            Enabled_Layer_Names     => Layers'Address,
            Enabled_Extension_Count => (if Checked then 1 else 0),
            Enabled_Extension_Names => Extensions'Address,
            others                  => <>);
         Made : aliased System.Address := Null_Place;
      begin
         if Library.Create_Instance (Info'Address, Null_Place, Made'Address) /= Success then
            Reason := To_Unbounded_String ("there is no Vulkan driver");
            return;
         end if;
         Item.Instance := Made;
      end;
      Calls.Load (Find, Item.Instance, Item.I, Found);
      if not Found then
         Reason := To_Unbounded_String ("the Vulkan library lacks entry points");
         return;
      end if;
      if Checked then
         declare
            Info : aliased constant Debug_Utils_Messenger_Create_Info :=
              (Message_Severity   => Debug_Utils_Message_Severity_Warning or Debug_Utils_Message_Severity_Error,
               Message_Type       => Debug_Utils_Message_Type_Validation,
               Pfn_User_Callback  => Heard'Address,
               others             => <>);
            Made : aliased Handle := 0;
         begin
            if Item.I.Create_Debug_Utils_Messenger (Item.Instance, Info'Address, Null_Place, Made'Address) = Success
            then
               Item.Messenger := Made;
            end if;
         end;
      end if;
   end Open_Instance;

   Max_Families : constant := 32;

   function Memory_Sharing return String is
     (if Host.Has_Handles then "VK_KHR_external_memory_win32" else "VK_KHR_external_memory_fd");
   function Semaphore_Sharing return String is
     (if Host.Has_Handles then "VK_KHR_external_semaphore_win32" else "VK_KHR_external_semaphore_fd");

   --  What a card can do that matters here.
   type Candidate is record
      Place   : System.Address := Null_Place;
      Worth   : Natural := 0;
      Codecs  : Codec_Flags := [others => False];
      Decode, Compute, Encode : Unsigned_32 := 0;
      Encodes : Boolean := False;
      Answers, Encode_Answers : Boolean := False;
      Paints  : Boolean := False;
      Shares  : Boolean := False;
   end record;

   --  Look at a card: Worth is 0 when it cannot be used.
   procedure Examine (Item : Device; Card : System.Address; Result : out Candidate) is
      Properties : aliased Physical_Device_Properties2;
      Count      : aliased Unsigned_32 := 0;
      Families   : aliased array (0 .. Max_Families - 1) of aliased Queue_Family_Properties2;
      Videos     : aliased array (0 .. Max_Families - 1) of aliased Queue_Family_Video_Properties;
      Answers    : aliased array (0 .. Max_Families - 1) of aliased Queue_Family_Query_Result_Status_Properties;
      List       : Extension_List;
      Extensions : Codec_Flags := [others => False];
      Queue_Extension, Decode_Extension, Memory_Extension, Semaphore_Extension : Boolean := False;
      Encode_Extension, Encode_H264 : Boolean := False;
      Best       : Natural := 0;
      Video      : Boolean := False;
   begin
      Result := (Place => Card, others => <>);
      Item.I.Get_Physical_Device_Properties2 (Card, Properties'Address);
      if Properties.Properties.Api_Version < Version_1_3
        or else (Properties.Properties.Device_Type = Physical_Device_Type_Cpu) /= Processor_Only
      then
         return;
      end if;

      if Item.I.Enumerate_Device_Extension_Properties (Card, Null_Place, Count'Address, Null_Place) /= Success
        or else Count = 0
      then
         return;
      end if;
      Count := Unsigned_32'Min (Count, 2_000);
      List := new Extension_Array (0 .. Natural (Count) - 1);
      if Item.I.Enumerate_Device_Extension_Properties (Card, Null_Place, Count'Address, List.all'Address)
        in Success | Incomplete
      then
         for K in 0 .. Integer (Count) - 1 loop
            declare
               Name : constant String := Text_Of (List (K).Extension_Name);
            begin
               Queue_Extension := Queue_Extension or else Name = "VK_KHR_video_queue";
               Decode_Extension := Decode_Extension or else Name = "VK_KHR_video_decode_queue";
               Encode_Extension := Encode_Extension or else Name = "VK_KHR_video_encode_queue";
               Encode_H264 := Encode_H264 or else Name = "VK_KHR_video_encode_h264";
               Memory_Extension := Memory_Extension or else Name = Memory_Sharing;
               Semaphore_Extension := Semaphore_Extension or else Name = Semaphore_Sharing;
               Extensions (H264) := Extensions (H264) or else Name = "VK_KHR_video_decode_h264";
               Extensions (VP9) := Extensions (VP9) or else Name = "VK_KHR_video_decode_vp9";
            end;
         end loop;
      end if;
      Free (List);
      Result.Shares := Memory_Extension and then Semaphore_Extension;
      Encode_H264 := Encode_H264 and then Encode_Extension and then Queue_Extension;
      if not Queue_Extension or else not Decode_Extension then
         Extensions := [others => False];
      end if;
      declare
         Features : aliased Physical_Device_Features2;
      begin
         Item.I.Get_Physical_Device_Features2 (Card, Features'Address);
         Result.Paints := Features.Features.Shader_Int64 /= 0;
      end;

      Item.I.Get_Physical_Device_Queue_Family_Properties2 (Card, Count'Address, Null_Place);
      Count := Unsigned_32'Min (Count, Max_Families);
      for K in Families'Range loop
         Videos (K).Next := Answers (K)'Address;
         Families (K).Next := Videos (K)'Address;
      end loop;
      Item.I.Get_Physical_Device_Queue_Family_Properties2 (Card, Count'Address, Families'Address);
      for K in 0 .. Integer (Count) - 1 loop
         declare
            Flags : constant Unsigned_32 := Families (K).Own_Queue_Family_Properties.Queue_Flags;
            Able  : constant Codec_Flags :=
              [H264 => Extensions (H264)
                       and then (Videos (K).Video_Codec_Operations and Video_Codec_Operation_Decode_H264) /= 0,
               VP9  => Extensions (VP9)
                       and then (Videos (K).Video_Codec_Operations and Video_Codec_Operation_Decode_Vp9) /= 0];
            Worth : constant Natural := (if (Flags and Queue_Graphics) /= 0 then 1 else 2);
         begin
            if (Flags and Queue_Video_Decode) /= 0 and then Able /= [Able'Range => False] and then not Video then
               Video := True;
               Result.Decode := Unsigned_32 (K);
               Result.Codecs := Able;
               Result.Answers := Answers (K).Query_Result_Status_Support /= 0;
            end if;
            if Encode_H264 and then not Result.Encodes and then (Flags and Queue_Video_Encode) /= 0
              and then (Videos (K).Video_Codec_Operations and Video_Codec_Operation_Encode_H264) /= 0
            then
               Result.Encodes := True;
               Result.Encode := Unsigned_32 (K);
               Result.Encode_Answers := Answers (K).Query_Result_Status_Support /= 0;
            end if;
            --  A queue that only computes is free of the drawing that goes on.
            if (Flags and Queue_Compute) /= 0 and then Worth > Best then
               Best := Worth;
               Result.Compute := Unsigned_32 (K);
            end if;
         end;
      end loop;
      if Best > 0 and then (Video or else Result.Encodes or else Result.Paints) then
         Result.Worth :=
           (if Video then 10 else 0) + (if Result.Encodes then 5 else 0)
           + (case Properties.Properties.Device_Type is
               when Physical_Device_Type_Discrete_Gpu   => 3,
               when Physical_Device_Type_Integrated_Gpu => 2,
               when others                              => 1);
      end if;
   end Examine;

   --  Open the device of the best card.
   procedure Open_Device (Item : in out Device; Reason : in out Unbounded_String) is
      Count : aliased Unsigned_32 := 16;
      Cards : aliased array (0 .. 15) of aliased System.Address := [others => Null_Place];
      Best  : Candidate;
   begin
      if Item.I.Enumerate_Physical_Devices (Item.Instance, Count'Address, Cards'Address) not in Success | Incomplete
      then
         Count := 0;
      end if;
      for K in 0 .. Integer (Count) - 1 loop
         declare
            Next : Candidate;
         begin
            Examine (Item, Cards (K), Next);
            if Next.Worth > Best.Worth then
               Best := Next;
            end if;
         end;
      end loop;
      if Best.Worth = 0 then
         Reason := To_Unbounded_String
           (if Count = 0 then "there is no graphics card with a Vulkan driver"
            else "no graphics card can be used through Vulkan");
         return;
      end if;
      Item.Physical := Best.Place;
      Item.Codecs := Best.Codecs;
      Item.Encodes := Best.Encodes;
      Item.Compute_Family := Best.Compute;
      Item.Decode_Family := (if Best.Codecs = [Card_Codec => False] then Best.Compute else Best.Decode);
      Item.Encode_Family := (if Best.Encodes then Best.Encode else Best.Compute);
      Item.Answers := Best.Answers;
      Item.Encode_Answers := Best.Encode_Answers;
      Item.Paints := Best.Paints;
      Item.Shares := Best.Shares;
      Item.Handles :=
        (if Host.Has_Handles then External_Memory_Handle_Type_Opaque_Win32 else External_Memory_Handle_Type_Opaque_Fd);
      declare
         Marks      : aliased Physical_Device_ID_Properties;
         Driver     : aliased Physical_Device_Driver_Properties := (Next => Marks'Address, others => <>);
         Properties : aliased Physical_Device_Properties2 := (Next => Driver'Address, others => <>);
      begin
         Item.I.Get_Physical_Device_Properties2 (Item.Physical, Properties'Address);
         Item.Name := To_Unbounded_String (Text_Of (Properties.Properties.Device_Name));
         Item.Driver := To_Unbounded_String (Text_Of (Driver.Driver_Name) & " " & Text_Of (Driver.Driver_Info));
         Item.Limits := Properties.Properties.Limits;
         Item.Device_UUID := Marks.Device_UUID;
         Item.Driver_UUID := Marks.Driver_UUID;
      end;
      Item.I.Get_Physical_Device_Memory_Properties (Item.Physical, Item.Memory'Address);

      declare
         Decodes : constant Boolean := Item.Codecs /= [Card_Codec => False];
         Names : constant array (1 .. 8) of Unbounded_String :=
           [To_Unbounded_String ("VK_KHR_video_queue" & Character'Val (0)),
            To_Unbounded_String ("VK_KHR_video_decode_queue" & Character'Val (0)),
            To_Unbounded_String ("VK_KHR_video_decode_h264" & Character'Val (0)),
            To_Unbounded_String ("VK_KHR_video_decode_vp9" & Character'Val (0)),
            To_Unbounded_String (Memory_Sharing & Character'Val (0)),
            To_Unbounded_String (Semaphore_Sharing & Character'Val (0)),
            To_Unbounded_String ("VK_KHR_video_encode_queue" & Character'Val (0)),
            To_Unbounded_String ("VK_KHR_video_encode_h264" & Character'Val (0))];
         Wanted : constant array (1 .. 8) of Boolean :=
           [Decodes or else Item.Encodes, Decodes, Item.Codecs (H264), Item.Codecs (VP9), Item.Shares, Item.Shares,
            Item.Encodes, Item.Encodes];
         Texts  : aliased array (1 .. 8) of String (1 .. 32) := [others => [others => Character'Val (0)]];
         Places : aliased array (1 .. 8) of System.Address := [others => Null_Place];
         Total  : Natural := 0;

         Priority : aliased constant IEEE_Float_32 := 1.0;
         Queues   : aliased array (1 .. 3) of aliased Device_Queue_Create_Info;
         Families : Natural := 0;
         VP9_Features : aliased Physical_Device_Video_Decode_VP9_Features := (Video_Decode_VP9 => 1, others => <>);
         Timeline     : aliased Physical_Device_Timeline_Semaphore_Features :=
           (Timeline_Semaphore => 1,
            Next => (if Item.Codecs (VP9) then VP9_Features'Address else Null_Place), others => <>);
         Barriers     : aliased Physical_Device_Synchronization2_Features :=
           (Synchronization2 => 1, Next => Timeline'Address, others => <>);
         Features : aliased constant Physical_Device_Features :=
           (Shader_Int64 => (if Item.Paints then 1 else 0), others => <>);
         Info     : aliased Device_Create_Info;
         Made     : aliased System.Address := Null_Place;
         Found    : Boolean;
         function To_Finder is new Ada.Unchecked_Conversion (Get_Device_Proc_Addr_Call, Calls.Finder);

         --  Ask for a queue of the family, once.
         procedure Add_Queue (Family : Unsigned_32) is
         begin
            if not (for some Q of Queues (1 .. Families) => Q.Queue_Family_Index = Family) then
               Families := Families + 1;
               Queues (Families) :=
                 (Queue_Family_Index => Family, Queue_Count => 1, Queue_Priorities => Priority'Address, others => <>);
            end if;
         end Add_Queue;
      begin
         for K in Names'Range loop
            if Wanted (K) then
               Total := Total + 1;
               Texts (Total) (1 .. Length (Names (K))) := To_String (Names (K));
               Places (Total) := Texts (Total)'Address;
            end if;
         end loop;
         Add_Queue (Item.Decode_Family);
         Add_Queue (Item.Compute_Family);
         Add_Queue (Item.Encode_Family);
         Info :=
           (Next                    => Barriers'Address,
            Queue_Create_Info_Count => Unsigned_32 (Families),
            Queue_Create_Infos      => Queues'Address,
            Enabled_Extension_Count => Unsigned_32 (Total),
            Enabled_Extension_Names => Places'Address,
            Enabled_Features        => Features'Address,
            others                  => <>);
         if Item.I.Create_Device (Item.Physical, Info'Address, Null_Place, Made'Address) /= Success then
            Reason := To_Unbounded_String ("the graphics card could not be opened");
            return;
         end if;
         Item.Logical := Made;
         Calls.Load (To_Finder (Item.I.Get_Device_Proc_Addr), Item.Logical, Item.D, Found);
         --  The entry points for video are there with their extensions only.
         if not Found
           or else (Decodes and then Item.D.Cmd_Decode_Video = null)
           or else (Item.Encodes and then (Item.D.Cmd_Encode_Video = null
                                           or else Item.D.Get_Encoded_Video_Session_Parameters = null))
           or else ((Decodes or else Item.Encodes)
                    and then (Item.D.Create_Video_Session = null or else Item.D.Destroy_Video_Session = null
                              or else Item.D.Get_Video_Session_Memory_Requirements = null
                              or else Item.D.Bind_Video_Session_Memory = null
                              or else Item.D.Create_Video_Session_Parameters = null
                              or else Item.D.Destroy_Video_Session_Parameters = null
                              or else Item.D.Update_Video_Session_Parameters = null
                              or else Item.D.Cmd_Begin_Video_Coding = null
                              or else Item.D.Cmd_End_Video_Coding = null
                              or else Item.D.Cmd_Control_Video_Coding = null))
         then
            Reason := To_Unbounded_String ("the graphics driver lacks entry points");
            return;
         end if;
      end;
      declare
         Queue : aliased System.Address := Null_Place;
      begin
         Item.D.Get_Device_Queue (Item.Logical, Item.Decode_Family, 0, Queue'Address);
         Item.Decode_Queue := Queue;
         Item.D.Get_Device_Queue (Item.Logical, Item.Encode_Family, 0, Queue'Address);
         Item.Encode_Queue := Queue;
         Item.D.Get_Device_Queue (Item.Logical, Item.Compute_Family, 0, Queue'Address);
         Item.Compute_Queue := Queue;
      end;
      Item.Shares := Item.Shares
        and then (if Host.Has_Handles
                  then Item.D.Get_Memory_Win32_Handle /= null and then Item.D.Get_Semaphore_Win32_Handle /= null
                  else Item.D.Get_Memory_Fd /= null and then Item.D.Get_Semaphore_Fd /= null);
   end Open_Device;

   procedure Open (Item : out Device_Access; Reason : out Unbounded_String) is
      function To_Finder is new Ada.Unchecked_Conversion (System.Address, Calls.Finder);
      Place : constant System.Address := (if No_Library then Null_Place else Host.Entry_Point);
   begin
      Item := null;
      Reason := Null_Unbounded_String;
      if Place = Null_Place then
         Reason := To_Unbounded_String ("there is no Vulkan library");
         return;
      end if;
      Item := new Device;
      Open_Instance (Item.all, To_Finder (Place), Reason);
      if Length (Reason) = 0 then
         Open_Device (Item.all, Reason);
      end if;
      if Length (Reason) > 0 then
         Close (Item);
      end if;
   end Open;

   --  Opening takes long and calls the driver, so it is done outside a protected action.
   Door   : Turn;
   Shared : Device_Access := null;

   procedure Acquire (Item : out Device_Access; Reason : out Unbounded_String; Wanted : Purpose := Decoding) is
   begin
      Reason := Null_Unbounded_String;
      Door.Take;
      begin
         if Shared = null or else Shared.Lost then
            --  A lost device is closed by its last user.
            Shared := null;
            Open (Shared, Reason);
         end if;
         Item := Shared;
         if Item /= null then
            Item.Users := Item.Users + 1;
            case Wanted is
               when Decoding =>
                  if Item.Codecs = [Card_Codec => False] then
                     Reason := To_Unbounded_String ("no graphics card offers video decoding through Vulkan");
                  end if;
               when Encoding =>
                  if not Item.Encodes then
                     Reason := To_Unbounded_String ("no graphics card offers H.264 encoding through Vulkan");
                  end if;
               when Painting =>
                  if not Item.Paints then
                     Reason := To_Unbounded_String ("the graphics card does not compute with 64 bits");
                  end if;
            end case;
         end if;
      exception
         when others =>
            Door.Give;
            raise;
      end;
      Door.Give;
      if Length (Reason) > 0 then
         Release (Item);
      end if;
   end Acquire;

   procedure Acquire_Apart (Item : out Device_Access; Reason : out Unbounded_String) is
   begin
      Open (Item, Reason);
      if Item /= null then
         Item.Users := 1;
      end if;
   end Acquire_Apart;

   procedure Share (Item : not null Device_Access) is
   begin
      Door.Take;
      Item.Users := Item.Users + 1;
      Door.Give;
   end Share;

   procedure Release (Item : in out Device_Access) is
   begin
      if Item = null then
         return;
      end if;
      Door.Take;
      Item.Users := Item.Users - 1;
      if Item.Users = 0 then
         if Shared = Item then
            Shared := null;
         end if;
         Close (Item);
      end if;
      Item := null;
      Door.Give;
   end Release;

end Videolib.Internal.Vulkan.Devices;
