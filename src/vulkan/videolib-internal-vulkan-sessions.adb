with Videolib.Internal.Vulkan.Calls;

package body Videolib.Internal.Vulkan.Sessions is

   use Videolib.Internal.Vulkan.API;
   use Videolib.Internal.Vulkan.Devices;
   use type System.Address;
   use type Byte_Offset;
   use type Buffers.Late_Access;

   Null_Place : System.Address renames System.Null_Address;

   Ignored_Family : constant Unsigned_32 := Unsigned_32'Last;

   --  How long to wait for the card, in nanoseconds. One that takes longer hangs.
   Patience : constant := 10_000_000_000;

   --  A picture that came back may be converted on the card (Painters).
   Back_Usage : constant Unsigned_32 := Buffer_Usage_Transfer_Dst or Buffer_Usage_Storage_Buffer;

   Decode_Access : constant Unsigned_64 := Access_2_Video_Decode_Read or Access_2_Video_Decode_Write;

   function Is_Open (Item : Session) return Boolean is (Item.Video /= 0);
   function Card_Name (Item : Session) return String is
     (if Item.Device = null then "" else To_String (Item.Device.Name) & ", " & To_String (Item.Device.Driver));
   function Slot_Count (Item : Session) return Natural is (Item.Slots);
   function Is_Lost (Item : Session) return Boolean is (Item.Device /= null and then Item.Device.Lost);

   function Worse (Item : Session) return Verdict is (if Is_Lost (Item) then Lost else Refused);

   --  Rows and columns of the pictures on the card and in memory.
   function Sample_Bytes (Item : Session) return Unsigned_64 is (if Item.Asked.Depth = 8 then 1 else 2);
   function Luma_Bytes (Item : Session) return Unsigned_64 is
     (Unsigned_64 (Item.Asked.Width) * Unsigned_64 (Item.Asked.Height) * Sample_Bytes (Item));

   --  Whether Code means success.
   function Good (Item : Session; Code : Result_Code) return Boolean is
      Fine : Boolean;
   begin
      Judge (Item.Device.all, Code, Fine);
      return Fine;
   end Good;

   ---------------------------------------------------------------------------------------------------------------
   --  Memory.

   --  Take memory on the card and charge it.
   procedure Allocate
     (Item   : in out Session;
      Needs  : Memory_Requirements;
      Wanted : Unsigned_32;
      Liked  : Unsigned_32;
      Memory : out Handle;
      Bytes  : out Byte_Count;
      Result : out Verdict)
   is
      Kind   : Unsigned_32;
      Found  : Boolean;
      Status : Status_Code;
      Made   : aliased Handle := 0;
   begin
      Memory := 0;
      Bytes := 0;
      Result := Refused;
      Find_Memory (Item.Device.all, Needs.Memory_Type_Bits, Wanted, Liked, Kind, Found);
      if not Found or else Needs.Size > 2 ** 40 then
         return;
      end if;
      Memory_Budget.Reserve (Item.Account, Byte_Count (Needs.Size), Status);
      if Status /= Ok then
         Result := No_Room;
         return;
      end if;
      declare
         Info : aliased constant Memory_Allocate_Info :=
           (Allocation_Size => Needs.Size, Memory_Type_Index => Kind, others => <>);
         Code : constant Result_Code :=
           Item.Device.D.Allocate_Memory (Item.Device.Logical, Info'Address, Null_Place, Made'Address);
      begin
         if Good (Item, Code) then
            Memory := Made;
            Bytes := Byte_Count (Needs.Size);
            Result := Fine;
         else
            Memory_Budget.Release (Item.Account, Byte_Count (Needs.Size));
            Result :=
              (if Code in Error_Out_Of_Device_Memory | Error_Out_Of_Host_Memory then No_Room else Worse (Item));
         end if;
      end;
   end Allocate;

   procedure Free (Item : in out Session; Memory : in out Handle; Bytes : in out Byte_Count) is
   begin
      if Memory /= 0 then
         Item.Device.D.Free_Memory (Item.Device.Logical, Memory, Null_Place);
         Memory_Budget.Release (Item.Account, Bytes);
      end if;
      Memory := 0;
      Bytes := 0;
   end Free;

   procedure Free (Item : in out Session; Area : in out Image) is
   begin
      if Area.View /= 0 then
         Item.Device.D.Destroy_Image_View (Item.Device.Logical, Area.View, Null_Place);
      end if;
      if Area.Object /= 0 then
         Item.Device.D.Destroy_Image (Item.Device.Logical, Area.Object, Null_Place);
      end if;
      Free (Item, Area.Memory, Area.Bytes);
      Area := (others => <>);
   end Free;

   function Usage_Of_References (Item : Session) return Unsigned_32 is
     (if Item.Together
      then Image_Usage_Video_Decode_Dpb or Image_Usage_Video_Decode_Dst or Image_Usage_Transfer_Src
      else Image_Usage_Video_Decode_Dpb);

   Usage_Of_Output : constant Unsigned_32 := Image_Usage_Video_Decode_Dst or Image_Usage_Transfer_Src;

   procedure Make
     (Item : in out Session; Layers : Positive; Usage : Unsigned_32; Area : out Image; Result : out Verdict)
   is
      Shared : constant Boolean :=
        (Usage and Image_Usage_Transfer_Src) /= 0
        and then Item.Device.Decode_Family /= Item.Device.Compute_Family;
      Info   : aliased constant Image_Create_Info :=
        (Next                     => Item.Profiles'Address,
         Image_Type               => Image_Type_2d,
         Format                   => Item.Format,
         Extent                   => (Unsigned_32 (Item.Asked.Width), Unsigned_32 (Item.Asked.Height), 1),
         Mip_Levels               => 1,
         Array_Layers             => Unsigned_32 (Layers),
         Samples                  => Sample_Count_1,
         Tiling                   => Image_Tiling_Optimal,
         Usage                    => Usage,
         Sharing_Mode             => (if Shared then Sharing_Mode_Concurrent else Sharing_Mode_Exclusive),
         Queue_Family_Index_Count => (if Shared then 2 else 0),
         Queue_Family_Indices     => Item.Families'Address,
         Initial_Layout           => Image_Layout_Undefined,
         others                   => <>);
      Made   : aliased Handle := 0;
      View   : aliased Handle := 0;
      Needs  : aliased Memory_Requirements;
   begin
      Area := (others => <>);
      if not Good (Item, Item.Device.D.Create_Image (Item.Device.Logical, Info'Address, Null_Place, Made'Address)) then
         Result := Worse (Item);
         return;
      end if;
      Area.Object := Made;
      Item.Device.D.Get_Image_Memory_Requirements (Item.Device.Logical, Made, Needs'Address);
      Allocate (Item, Needs, 0, Memory_Property_Device_Local, Area.Memory, Area.Bytes, Result);
      if Result = Fine
        and then not Good (Item, Item.Device.D.Bind_Image_Memory (Item.Device.Logical, Made, Area.Memory, 0))
      then
         Result := Worse (Item);
      end if;
      if Result = Fine then
         declare
            Of_Video  : aliased constant Image_View_Usage_Create_Info :=
              (Usage => Usage and (Image_Usage_Video_Decode_Dpb or Image_Usage_Video_Decode_Dst), others => <>);
            View_Info : aliased constant Image_View_Create_Info :=
              (Next              => Of_Video'Address,
               Image             => Made,
               View_Type         => (if Layers = 1 then Image_View_Type_2d else Image_View_Type_2d_Array),
               Format            => Item.Format,
               Subresource_Range => (Image_Aspect_Color, 0, 1, 0, Unsigned_32 (Layers)),
               others            => <>);
         begin
            if not Good
              (Item, Item.Device.D.Create_Image_View (Item.Device.Logical, View_Info'Address, Null_Place, View'Address))
            then
               Result := Worse (Item);
            end if;
            Area.View := View;
         end;
      end if;
      if Result /= Fine then
         Free (Item, Area);
      end if;
   end Make;

   ---------------------------------------------------------------------------------------------------------------
   --  Waiting.

   procedure Wait (Item : in out Session; Value : Unsigned_64; Result : out Verdict) is
      Order : aliased constant Handle := Item.Order;
      Until_Value : aliased constant Unsigned_64 := Value;
      Info  : aliased constant Semaphore_Wait_Info :=
        (Semaphore_Count => 1, Semaphores => Order'Address, Values => Until_Value'Address, others => <>);
      Code  : Result_Code;
   begin
      Result := Fine;
      if Value > 0 then
         Code := Item.Device.D.Wait_Semaphores (Item.Device.Logical, Info'Address, Patience);
         if Code = Timeout then
            --  It hangs: nobody shall wait for it again.
            Item.Device.Lost := True;
         end if;
         if not Good (Item, Code) then
            Result := Worse (Item);
         end if;
      end if;
   end Wait;

   ---------------------------------------------------------------------------------------------------------------
   --  Opening and closing.

   procedure Close (Item : in out Session) is
      Ignored : Verdict;
   begin
      if Item.Device = null then
         return;
      end if;
      if Item.Order /= 0 and then not Item.Device.Lost then
         Wait (Item, Item.Submitted, Ignored);
      end if;
      for Pic of Item.Pictures loop
         Free (Item, Pic.Kept);
         Free (Item, Pic.Shown);
         Stores.Free (Item.Device.all, Item.Account, Pic.Back);
         Pic := (others => <>);
      end loop;
      Free (Item, Item.Layers);
      for S of Item.Ring loop
         Stores.Free (Item.Device.all, Item.Account, S.Data);
         S := (others => <>);
      end loop;
      declare
         D : Calls.Device_Calls renames Item.Device.D;
         L : constant System.Address := Item.Device.Logical;
      begin
         if Item.Decode_Pool /= 0 then
            D.Destroy_Command_Pool (L, Item.Decode_Pool, Null_Place);
         end if;
         if Item.Compute_Pool /= 0 then
            D.Destroy_Command_Pool (L, Item.Compute_Pool, Null_Place);
         end if;
         if Item.Questions /= 0 then
            D.Destroy_Query_Pool (L, Item.Questions, Null_Place);
         end if;
         if Item.Order /= 0 then
            D.Destroy_Semaphore (L, Item.Order, Null_Place);
         end if;
         if Item.Parameters /= 0 then
            D.Destroy_Video_Session_Parameters (L, Item.Parameters, Null_Place);
         end if;
         if Item.Video /= 0 then
            D.Destroy_Video_Session (L, Item.Video, Null_Place);
         end if;
         for M of Item.Memories loop
            if M /= 0 then
               D.Free_Memory (L, M, Null_Place);
               M := 0;
            end if;
         end loop;
      end;
      if Item.Memory_Bytes > 0 then
         Memory_Budget.Release (Item.Account, Item.Memory_Bytes);
      end if;
      Kept_Pictures.Leave (Item.Spares);
      Item.Memory_Bytes := 0;
      Item.Memory_Count := 0;
      Item.Decode_Pool := 0;
      Item.Compute_Pool := 0;
      Item.Questions := 0;
      Item.Order := 0;
      Item.Parameters := 0;
      Item.Video := 0;
      Item.Submitted := 0;
      Item.Used := 0;
      Item.Current := 0;
      Item.Fresh := True;
      Release (Item.Device);
   end Close;

   --  Whether the card can have pictures of Item.Format for Usage.
   function Offers (Item : Session; Usage : Unsigned_32) return Boolean is
      type Property_Array is array (0 .. 63) of aliased Video_Format_Properties;
      Asked : aliased constant Physical_Device_Video_Format_Info :=
        (Next => Item.Profiles'Address, Image_Usage => Usage, others => <>);
      Count : aliased Unsigned_32 := 64;
      Known : aliased Property_Array;
   begin
      return
        Item.Device.I.Get_Physical_Device_Video_Format_Properties
          (Item.Device.Physical, Asked'Address, Count'Address, Known'Address) in Success | Incomplete
        and then (for some K in 0 .. Integer (Unsigned_32'Min (Count, 64)) - 1 =>
                    Known (K).Format = Item.Format and then Known (K).Image_Tiling = Image_Tiling_Optimal
                    and then (Known (K).Image_Usage_Flags and Usage) = Usage);
   end Offers;

   --  Give the session the memory it asks for.
   procedure Bind_Memory (Item : in out Session; Result : out Verdict) is
      Count : aliased Unsigned_32 := 0;
      Needs : aliased array (0 .. 31) of aliased Video_Session_Memory_Requirements;
      Binds : aliased array (0 .. 31) of aliased Bind_Video_Session_Memory_Info;
      Bytes : Byte_Count;
      D     : Calls.Device_Calls renames Item.Device.D;
      L     : constant System.Address := Item.Device.Logical;
   begin
      Result := Refused;
      if not Good (Item, D.Get_Video_Session_Memory_Requirements (L, Item.Video, Count'Address, Null_Place))
        or else Count > 32
        or else not Good
          (Item, D.Get_Video_Session_Memory_Requirements (L, Item.Video, Count'Address, Needs'Address))
      then
         return;
      end if;
      for K in 0 .. Integer (Count) - 1 loop
         Allocate
           (Item, Needs (K).Own_Memory_Requirements, 0, Memory_Property_Device_Local, Item.Memories (K), Bytes, Result);
         if Result /= Fine then
            return;
         end if;
         Item.Memory_Bytes := Item.Memory_Bytes + Bytes;
         Item.Memory_Count := K + 1;
         Binds (K) :=
           (Memory_Bind_Index => Needs (K).Memory_Bind_Index, Memory => Item.Memories (K), Memory_Offset => 0,
            Memory_Size => Needs (K).Own_Memory_Requirements.Size, others => <>);
      end loop;
      Result :=
        (if Count = 0 or else Good (Item, D.Bind_Video_Session_Memory (L, Item.Video, Count, Binds'Address)) then Fine
         else Worse (Item));
   end Bind_Memory;

   --  The command buffers, the timeline and the questions whether pictures were decoded.
   procedure Make_Tools (Item : in out Session; Result : out Verdict) is
      D : Calls.Device_Calls renames Item.Device.D;
      L : constant System.Address := Item.Device.Logical;

      type Command_Array is array (Ring_Index) of aliased System.Address;

      procedure Make_Pool (Family : Unsigned_32; Pool : out Handle; List : out Command_Array; Fine : out Boolean) is
         Info  : aliased constant Command_Pool_Create_Info :=
           (Flags => Command_Pool_Create_Reset_Command_Buffer, Queue_Family_Index => Family, others => <>);
         Made  : aliased Handle := 0;
         Named : aliased Command_Array := [others => Null_Place];
      begin
         Fine := Good (Item, D.Create_Command_Pool (L, Info'Address, Null_Place, Made'Address));
         Pool := Made;
         if Fine then
            declare
               Asked : aliased constant Command_Buffer_Allocate_Info :=
                 (Command_Pool => Made, Level => Command_Buffer_Level_Primary, Command_Buffer_Count => Ring_Size,
                  others => <>);
            begin
               Fine := Good (Item, D.Allocate_Command_Buffers (L, Asked'Address, Named'Address));
            end;
         end if;
         List := Named;
      end Make_Pool;

      Line       : aliased constant Semaphore_Type_Create_Info :=
        (Semaphore_Type => Semaphore_Type_Timeline, others => <>);
      Order_Info : aliased constant Semaphore_Create_Info := (Next => Line'Address, others => <>);
      Made       : aliased Handle := 0;
      Decoding, Copying : Command_Array;
      Works      : Boolean;
   begin
      Works := Good (Item, D.Create_Semaphore (L, Order_Info'Address, Null_Place, Made'Address));
      Item.Order := Made;
      if Works then
         Make_Pool (Item.Device.Decode_Family, Item.Decode_Pool, Decoding, Works);
      end if;
      if Works then
         Make_Pool (Item.Device.Compute_Family, Item.Compute_Pool, Copying, Works);
      end if;
      if Works then
         for K in Ring_Index loop
            Item.Ring (K).Commands := Decoding (K);
            Item.Ring (K).Copies := Copying (K);
         end loop;
      end if;
      if Works and then Item.Device.Answers then
         declare
            Info  : aliased constant Query_Pool_Create_Info :=
              (Next => Item.Profile'Address, Query_Type => Query_Type_Result_Status_Only,
               Query_Count => 2 * Max_Pictures, others => <>);
            Asked : aliased Handle := 0;
         begin
            Works := Good (Item, D.Create_Query_Pool (L, Info'Address, Null_Place, Asked'Address));
            Item.Questions := Asked;
         end;
      end if;
      Result := (if Works then Fine else Worse (Item));
   end Make_Tools;

   procedure Open
     (Item    : in out Session;
      Asked   : Request;
      Account : Memory_Budget.Account;
      Result  : out Verdict;
      Reason  : out Unbounded_String)
   is
      Decoding : aliased Video_Decode_Capabilities := (Next => Asked.Capabilities, others => <>);
      Able     : aliased Video_Capabilities := (Next => Decoding'Address, others => <>);
      Slots    : Natural := (if Asked.References = 0 then 0 else Asked.References + 1);
      Active   : constant Unsigned_32 :=
        Unsigned_32 ((if Asked.At_Once = 0 then Asked.References else Asked.At_Once) * (if Asked.Fields then 2 else 1));

      procedure Refuse (Text : String; Why : Verdict := Refused) is
      begin
         Result := (if Item.Device /= null and then Item.Device.Lost then Lost else Why);
         Reason := To_Unbounded_String (Text);
         Close (Item);
      end Refuse;

      Code : Result_Code;
   begin
      Close (Item);
      Result := Refused;
      Acquire (Item.Device, Reason);
      if Item.Device = null then
         return;
      end if;
      Item.Account := Account;
      Item.Asked := Asked;
      Item.Families := [Item.Device.Decode_Family, Item.Device.Compute_Family];
      if not Item.Device.Codecs (Asked.Codec) then
         Refuse ("the graphics card does not decode " & (if Asked.Codec = H264 then "H.264" else "VP9"));
         return;
      end if;
      declare
         Depth : constant Unsigned_32 :=
           (case Asked.Depth is when 8 => Video_Component_Bit_Depth_8, when 10 => Video_Component_Bit_Depth_10,
                                when others => Video_Component_Bit_Depth_12);
      begin
         Item.Side_Profile := (Next => Asked.Profile, others => <>);
         Item.Profile :=
           (Next                  => Item.Side_Profile'Address,
            Video_Codec_Operation => (if Asked.Codec = H264 then Video_Codec_Operation_Decode_H264
                                      else Video_Codec_Operation_Decode_Vp9),
            Chroma_Subsampling    => Video_Chroma_Subsampling_420,
            Luma_Bit_Depth        => Depth,
            Chroma_Bit_Depth      => Depth,
            others                => <>);
         Item.Profiles := (Profile_Count => 1, Profiles => Item.Profile'Address, others => <>);
      end;
      Item.Format :=
        (case Asked.Depth is
            when 8      => Format_G8_B8r8_2plane_420_Unorm,
            when 10     => Format_G10x6_B10x6r10x6_2plane_420_Unorm_3pack16,
            when others => Format_G12x4_B12x4r12x4_2plane_420_Unorm_3pack16);

      Code := Item.Device.I.Get_Physical_Device_Video_Capabilities
        (Item.Device.Physical, Item.Profile'Address, Able'Address);
      if Code /= Success then
         Refuse ("the graphics card does not decode this profile, layout or depth");
         return;
      elsif Unsigned_32 (Asked.Width) not in Able.Min_Coded_Extent.Width .. Able.Max_Coded_Extent.Width
        or else Unsigned_32 (Asked.Height) not in Able.Min_Coded_Extent.Height .. Able.Max_Coded_Extent.Height
      then
         Refuse ("the graphics card does not decode pictures of" & Asked.Width'Image & " x" & Asked.Height'Image);
         return;
      end if;
      if Asked.Fewer and then Able.Max_Dpb_Slots > Active then
         Slots := Natural (Unsigned_32'Min (Unsigned_32 (Slots), Able.Max_Dpb_Slots));
      end if;
      if Unsigned_32 (Slots) > Able.Max_Dpb_Slots
        or else Active > Able.Max_Active_Reference_Pictures
      then
         Refuse ("the graphics card does not keep" & Asked.References'Image & " reference pictures"
                 & (if Asked.Fields then " of two fields" else ""));
         return;
      end if;
      Item.Slots := Slots;
      Item.Alignment := Unsigned_64'Max (1, Able.Min_Bitstream_Buffer_Size_Alignment);
      Item.Apart := (Able.Flags and Video_Capability_Separate_Reference_Images) /= 0;
      Item.Together := (Decoding.Flags and Video_Decode_Capability_Dpb_And_Output_Coincide) /= 0;
      if Item.Together and then not Offers (Item, Usage_Of_References (Item)) then
         Item.Together := False;
         if (Decoding.Flags and Video_Decode_Capability_Dpb_And_Output_Distinct) = 0 then
            Refuse ("pictures cannot be copied from the graphics card");
            return;
         end if;
      end if;
      if not Item.Together
        and then (not Offers (Item, Usage_Of_References (Item)) or else not Offers (Item, Usage_Of_Output))
      then
         Refuse ("the graphics card does not offer the pixel format of the video");
         return;
      end if;

      declare
         Version : aliased constant Extension_Properties := Able.Std_Header_Version;
         Info    : aliased constant Video_Session_Create_Info :=
           (Queue_Family_Index            => Item.Device.Decode_Family,
            Video_Profile                 => Item.Profile'Address,
            Picture_Format                => Item.Format,
            Max_Coded_Extent              => (Unsigned_32 (Asked.Width), Unsigned_32 (Asked.Height)),
            Reference_Picture_Format      => Item.Format,
            Max_Dpb_Slots                 => Unsigned_32 (Slots),
            Max_Active_Reference_Pictures => Active,
            Std_Header_Version            => Version'Address,
            others                        => <>);
         Made    : aliased Handle := 0;
      begin
         if not Good
           (Item, Item.Device.D.Create_Video_Session (Item.Device.Logical, Info'Address, Null_Place, Made'Address))
         then
            Refuse ("the graphics card refused the video");
            return;
         end if;
         Item.Video := Made;
      end;
      Bind_Memory (Item, Result);
      if Result = Fine then
         Make_Tools (Item, Result);
      end if;
      if Result = Fine and then not Item.Apart then
         Make (Item, Asked.Pictures, Usage_Of_References (Item), Item.Layers, Result);
      end if;
      --  All pictures now, so that too little memory shows before the first one is decoded.
      for K in 0 .. Asked.Pictures - 1 loop
         if Result = Fine and then Item.Apart then
            Make (Item, 1, Usage_Of_References (Item), Item.Pictures (K).Kept, Result);
         end if;
         if Result = Fine and then not Item.Together then
            Make (Item, 1, Usage_Of_Output, Item.Pictures (K).Shown, Result);
         end if;
         if Result = Fine then
            Stores.Provide
              (Item.Device.all, Item.Account, Luma_Bytes (Item) * 3 / 2, Back_Usage, Stores.From_Card,
               Item.Pictures (K).Back, Result);
         end if;
      end loop;
      --  And the room for the data of pictures: hardly any takes more than a third of its samples.
      for S of Item.Ring loop
         if Result = Fine then
            Stores.Provide
              (Item.Device.all, Item.Account,
               (Luma_Bytes (Item) / 2 + 65_536 + Item.Alignment - 1) / Item.Alignment * Item.Alignment,
               Buffer_Usage_Video_Decode_Src, Stores.To_Card, S.Data, Result, Item.Profiles'Address);
         end if;
      end loop;
      if Result /= Fine then
         Refuse
           ((if Result = No_Room then "too little memory for decoding on the graphics card"
             else "the graphics card could not be prepared"), Result);
      end if;
   end Open;

   procedure Set_Parameters (Item : in out Session; Detail : System.Address; Result : out Verdict) is
      Info : aliased constant Video_Session_Parameters_Create_Info :=
        (Next => Detail, Video_Session => Item.Video, others => <>);
      Made : aliased Handle := 0;
   begin
      if Item.Parameters /= 0 then
         Wait (Item, Item.Submitted, Result);
         if Result /= Fine then
            return;
         end if;
         Item.Device.D.Destroy_Video_Session_Parameters (Item.Device.Logical, Item.Parameters, Null_Place);
         Item.Parameters := 0;
      end if;
      if Good (Item, Item.Device.D.Create_Video_Session_Parameters
                 (Item.Device.Logical, Info'Address, Null_Place, Made'Address))
      then
         Item.Parameters := Made;
         Result := Fine;
      else
         Result := Worse (Item);
      end if;
   end Set_Parameters;

   ---------------------------------------------------------------------------------------------------------------
   --  The bitstream.

   --  Make sure that the current step has room for Size bytes, and keep the data that is in it.
   procedure Provide (Item : in out Session; Size : Unsigned_64; Result : out Verdict) is
      S    : Step renames Item.Ring (Item.Current);
      Next : Stores.Buffer;
      Full : constant Unsigned_64 := (Size + Item.Alignment - 1) / Item.Alignment * Item.Alignment;
   begin
      Result := Fine;
      if Full <= S.Data.Size then
         return;
      end if;
      Stores.Provide
        (Item.Device.all, Item.Account,
         (Full / 2 + Full + Item.Alignment - 1) / Item.Alignment * Item.Alignment,
         Buffer_Usage_Video_Decode_Src, Stores.To_Card, Next, Result, Item.Profiles'Address);
      if Result /= Fine then
         return;
      end if;
      if Item.Used > 0 then
         declare
            Old : Byte_Array (1 .. Byte_Offset (Item.Used)) with Import, Address => S.Data.Place;
            New_Data : Byte_Array (1 .. Byte_Offset (Item.Used)) with Import, Address => Next.Place;
         begin
            New_Data := Old;
         end;
      end if;
      Stores.Free (Item.Device.all, Item.Account, S.Data);
      S.Data := Next;
   end Provide;

   procedure Begin_Data (Item : in out Session; Result : out Verdict) is
   begin
      Item.Current := (Item.Current + 1) mod Ring_Size;
      Item.Used := 0;
      Wait (Item, Unsigned_64'Max (Item.Ring (Item.Current).Decoded, Item.Ring (Item.Current).Copied), Result);
   end Begin_Data;

   procedure Add_Data
     (Item       : in out Session;
      Data       : Byte_Array;
      Place      : out Unsigned_32;
      Result     : out Verdict;
      Start_Code : Boolean := True)
   is
      Before : constant Byte_Offset := (if Start_Code then 3 else 0);
      Size   : constant Unsigned_64 := Item.Used + Unsigned_64 (Before) + Unsigned_64 (Data'Length);
   begin
      Place := 0;
      if Size > 2 ** 30 then
         Result := Refused;
         return;
      end if;
      Provide (Item, Size, Result);
      if Result /= Fine then
         return;
      end if;
      declare
         Target : Byte_Array (0 .. Byte_Offset (Item.Ring (Item.Current).Data.Size) - 1)
           with Import, Address => Item.Ring (Item.Current).Data.Place;
         First  : constant Byte_Offset := Byte_Offset (Item.Used);
      begin
         if Start_Code then
            Target (First .. First + 2) := [0, 0, 1];
         end if;
         Target (First + Before .. First + Before - 1 + Data'Length) := Data;
      end;
      Place := Unsigned_32 (Item.Used);
      Item.Used := Size;
   end Add_Data;

   ---------------------------------------------------------------------------------------------------------------
   --  Decoding.

   function Image_Of (Item : Session; Picture : Picture_Id) return Image is
     (if Item.Apart then Item.Pictures (Picture).Kept else Item.Layers);
   function Layer_Of (Item : Session; Picture : Picture_Id) return Unsigned_32 is
     (if Item.Apart then 0 else Unsigned_32 (Picture));

   --  A change of layout; the two accesses are of the same stage.
   function Change
     (Object : Handle; Layer : Unsigned_32; From, To : Unsigned_32; Stage, Before, After : Unsigned_64)
      return Image_Memory_Barrier2
   is ((Src_Stage_Mask         => Stage,
        Src_Access_Mask        => Before,
        Dst_Stage_Mask         => Stage,
        Dst_Access_Mask        => After,
        Old_Layout             => From,
        New_Layout             => To,
        Src_Queue_Family_Index => Ignored_Family,
        Dst_Queue_Family_Index => Ignored_Family,
        Image                  => Object,
        Subresource_Range      => (Image_Aspect_Color, 0, 1, Layer, 1),
        others                 => <>));

   procedure Begin_Commands (Item : in out Session; Commands : System.Address; Result : out Verdict) is
      Info : aliased constant Command_Buffer_Begin_Info :=
        (Flags => Command_Buffer_Usage_One_Time_Submit, others => <>);
   begin
      Result :=
        (if Good (Item, Item.Device.D.Begin_Command_Buffer (Commands, Info'Address)) then Fine else Worse (Item));
   end Begin_Commands;

   --  End the commands and give them to a queue, after all that was given before.
   procedure Hand_Over
     (Item : in out Session; Queue, Commands : System.Address; Reaches : out Unsigned_64; Result : out Verdict)
   is
      Works : Boolean;
   begin
      Reaches := Item.Submitted;
      Works := Good (Item, Item.Device.D.End_Command_Buffer (Commands));
      if Works then
         Submit (Item.Device.all, Queue, Commands, Item.Order, Item.Submitted, Item.Submitted + 1, Works);
      end if;
      if Works then
         Item.Submitted := Item.Submitted + 1;
         Reaches := Item.Submitted;
         Result := Fine;
      else
         Result := Worse (Item);
      end if;
   end Hand_Over;

   procedure Decode
     (Item       : in out Session;
      Target     : Reference;
      Again      : Boolean;
      References : Reference_List;
      Detail     : System.Address;
      Result     : out Verdict)
   is
      D      : Calls.Device_Calls renames Item.Device.D;
      S      : Step renames Item.Ring (Item.Current);
      Pic    : Picture_State renames Item.Pictures (Target.Picture);

      Resources : aliased array (0 .. References'Length) of aliased Video_Picture_Resource_Info;
      Bound     : aliased array (0 .. References'Length) of aliased Video_Reference_Slot_Info;
      Own       : constant Natural := References'Length;
      Setup     : aliased Video_Reference_Slot_Info;
      Listed    : Boolean := False;

      Changes   : aliased array (0 .. 1) of aliased Image_Memory_Barrier2;
      Total     : Natural := 0;
      Range_End : constant Unsigned_64 := (Item.Used + Item.Alignment - 1) / Item.Alignment * Item.Alignment;

      function Extent_Of (R : Reference) return Extent2_D is
        ((Unsigned_32 (if R.Width = 0 then Item.Asked.Width else R.Width),
          Unsigned_32 (if R.Height = 0 then Item.Asked.Height else R.Height)));

      function Resource_Of (R : Reference) return Video_Picture_Resource_Info is
        ((Coded_Extent => Extent_Of (R), Base_Array_Layer => Layer_Of (Item, R.Picture),
          Image_View_Binding => Image_Of (Item, R.Picture).View, others => <>));
   begin
      --  The card may read up to the end of its unit.
      declare
         Data : Byte_Array (0 .. Byte_Offset (S.Data.Size) - 1) with Import, Address => S.Data.Place;
      begin
         Data (Byte_Offset (Item.Used) .. Byte_Offset (Range_End) - 1) := [others => 0];
      end;

      for K in 0 .. References'Length - 1 loop
         declare
            R : Reference renames References (References'First + K);
         begin
            Resources (K) := Resource_Of (R);
            Bound (K) :=
              (Next => R.Detail, Slot_Index => Integer_32 (R.Slot), Picture_Resource => Resources (K)'Address,
               others => <>);
            Listed := Listed or else R.Slot = Target.Slot;
         end;
      end loop;
      Resources (Own) := Resource_Of (Target);
      Setup :=
        (Next => Target.Detail, Slot_Index => Integer_32 (Target.Slot), Picture_Resource => Resources (Own)'Address,
         others => <>);
      Bound (Own) := Setup;
      --  It is not yet what the slot holds.
      Bound (Own).Slot_Index := -1;

      Begin_Commands (Item, S.Commands, Result);
      if Result /= Fine then
         return;
      end if;
      if not Again then
         Pic.Sent := False;
         Pic.Fields := 0;
         Changes (0) :=
           Change (Image_Of (Item, Target.Picture).Object, Layer_Of (Item, Target.Picture), Image_Layout_Undefined,
                   Image_Layout_Video_Decode_Dpb, Pipeline_Stage_2_Video_Decode, Access_2_None, Decode_Access);
         Total := 1;
         if not Item.Together then
            Changes (1) :=
              Change (Pic.Shown.Object, 0, Image_Layout_Undefined, Image_Layout_Video_Decode_Dst,
                      Pipeline_Stage_2_Video_Decode, Access_2_None, Access_2_Video_Decode_Write);
            Total := 2;
         end if;
      end if;
      declare
         Earlier : aliased constant Memory_Barrier2 :=
           (Src_Stage_Mask  => Pipeline_Stage_2_Video_Decode,
            Src_Access_Mask => Access_2_Video_Decode_Write,
            Dst_Stage_Mask  => Pipeline_Stage_2_Video_Decode,
            Dst_Access_Mask => Decode_Access,
            others          => <>);
         Info    : aliased constant Dependency_Info :=
           (Memory_Barrier_Count => 1, Memory_Barriers => Earlier'Address,
            Image_Memory_Barrier_Count => Unsigned_32 (Total), Image_Memory_Barriers => Changes'Address,
            others => <>);
      begin
         D.Cmd_Pipeline_Barrier2 (S.Commands, Info'Address);
      end;
      if Item.Questions /= 0 then
         D.Cmd_Reset_Query_Pool
           (S.Commands, Item.Questions, Unsigned_32 (2 * Target.Picture + Pic.Fields), 1);
      end if;
      declare
         Opening : aliased constant Video_Begin_Coding_Info :=
           (Video_Session            => Item.Video,
            Video_Session_Parameters => Item.Parameters,
            Reference_Slot_Count     =>
              (if Item.Asked.References = 0 then 0
               else Unsigned_32 (References'Length) + (if Listed then 0 else 1)),
            Reference_Slots          => Bound'Address,
            others                   => <>);
         Closing : aliased constant Video_End_Coding_Info := (others => <>);
         Clean   : aliased constant Video_Coding_Control_Info :=
           (Flags => Video_Coding_Control_Reset, others => <>);
         Shown   : constant Video_Picture_Resource_Info :=
           (if Item.Together then Resources (Own)
            else (Coded_Extent => Extent_Of (Target), Image_View_Binding => Pic.Shown.View, others => <>));
         Work    : aliased constant Video_Decode_Info :=
           (Next                 => Detail,
            Src_Buffer           => S.Data.Object,
            Src_Buffer_Range     => Range_End,
            Dst_Picture_Resource => Shown,
            Setup_Reference_Slot => (if Item.Asked.References = 0 then Null_Place else Setup'Address),
            Reference_Slot_Count => Unsigned_32 (References'Length),
            Reference_Slots      => Bound'Address,
            others               => <>);
      begin
         D.Cmd_Begin_Video_Coding (S.Commands, Opening'Address);
         if Item.Fresh then
            D.Cmd_Control_Video_Coding (S.Commands, Clean'Address);
         end if;
         if Item.Questions /= 0 then
            D.Cmd_Begin_Query (S.Commands, Item.Questions, Unsigned_32 (2 * Target.Picture + Pic.Fields), 0);
         end if;
         D.Cmd_Decode_Video (S.Commands, Work'Address);
         if Item.Questions /= 0 then
            D.Cmd_End_Query (S.Commands, Item.Questions, Unsigned_32 (2 * Target.Picture + Pic.Fields));
         end if;
         D.Cmd_End_Video_Coding (S.Commands, Closing'Address);
      end;
      Hand_Over (Item, Item.Device.Decode_Queue, S.Commands, S.Decoded, Result);
      if Result = Fine then
         Item.Fresh := False;
         Pic.Fields := Pic.Fields + 1;
      end if;
   end Decode;

   procedure Send_Back (Item : in out Session; Picture : Picture_Id; Result : out Verdict) is
      D      : Calls.Device_Calls renames Item.Device.D;
      Pic    : Picture_State renames Item.Pictures (Picture);
      S      : Step renames Item.Ring (Item.Current);
      Source : constant Handle := (if Item.Together then Image_Of (Item, Picture).Object else Pic.Shown.Object);
      Layer  : constant Unsigned_32 := (if Item.Together then Layer_Of (Item, Picture) else 0);
      Kept   : constant Unsigned_32 :=
        (if Item.Together then Image_Layout_Video_Decode_Dpb else Image_Layout_Video_Decode_Dst);
      Width  : constant Unsigned_32 := Unsigned_32 (Item.Asked.Width);
      Height : constant Unsigned_32 := Unsigned_32 (Item.Asked.Height);
      Parts  : aliased constant array (0 .. 1) of aliased Buffer_Image_Copy :=
        [(Buffer_Offset => 0, Image_Subresource => (Image_Aspect_Plane_0, 0, Layer, 1),
          Image_Extent => (Width, Height, 1), others => <>),
         (Buffer_Offset => Luma_Bytes (Item), Image_Subresource => (Image_Aspect_Plane_1, 0, Layer, 1),
          Image_Extent => (Width / 2, Height / 2, 1), others => <>)];

      procedure Turn_Around (From, To : Unsigned_32; Before, After : Unsigned_64; With_Buffer : Boolean) is
         One  : aliased constant Image_Memory_Barrier2 :=
           Change (Source, Layer, From, To, Pipeline_Stage_2_All_Transfer, Before, After);
         Read : aliased constant Memory_Barrier2 :=
           (Src_Stage_Mask  => Pipeline_Stage_2_All_Transfer,
            Src_Access_Mask => Access_2_Transfer_Write,
            Dst_Stage_Mask  => Pipeline_Stage_2_Host,
            Dst_Access_Mask => Access_2_Host_Read,
            others          => <>);
         Info : aliased constant Dependency_Info :=
           (Memory_Barrier_Count => (if With_Buffer then 1 else 0), Memory_Barriers => Read'Address,
            Image_Memory_Barrier_Count => 1, Image_Memory_Barriers => One'Address, others => <>);
      begin
         D.Cmd_Pipeline_Barrier2 (S.Copies, Info'Address);
      end Turn_Around;
   begin
      Result := Fine;
      if Pic.Sent then
         return;
      elsif Source = 0 or else Pic.Fields = 0 then
         Result := Refused;
         return;
      end if;
      --  The commands for copying are free when the step's last copy is done.
      Wait (Item, S.Copied, Result);
      if Result = Fine then
         Begin_Commands (Item, S.Copies, Result);
      end if;
      if Result /= Fine then
         return;
      end if;
      Turn_Around (Kept, Image_Layout_Transfer_Src_Optimal, Access_2_None, Access_2_Transfer_Read, False);
      D.Cmd_Copy_Image_To_Buffer
        (S.Copies, Source, Image_Layout_Transfer_Src_Optimal, Pic.Back.Object, 2, Parts'Address);
      Turn_Around (Image_Layout_Transfer_Src_Optimal, Kept, Access_2_None, Access_2_None, True);
      Hand_Over (Item, Item.Device.Compute_Queue, S.Copies, S.Copied, Result);
      Pic.Sent := Result = Fine;
      Pic.Ready := S.Copied;
   end Send_Back;

   procedure Fetch (Item : in out Session; Picture : Picture_Id; Samples : out System.Address; Result : out Verdict) is
      Pic : Picture_State renames Item.Pictures (Picture);
   begin
      Samples := Null_Place;
      Send_Back (Item, Picture, Result);
      if Result = Fine then
         Wait (Item, Pic.Ready, Result);
      end if;
      if Result = Fine and then Item.Questions /= 0 then
         declare
            Answers : aliased array (0 .. 1) of aliased Integer_32 := [others => 1];
         begin
            if not Good
              (Item, Item.Device.D.Get_Query_Pool_Results
                 (Item.Device.Logical, Item.Questions, Unsigned_32 (2 * Picture), Unsigned_32 (Pic.Fields), 8,
                  Answers'Address, 4, Query_Result_With_Status))
            then
               Result := Worse (Item);
            elsif (for some A of Answers => A <= 0) then
               Result := Damaged;
            end if;
         end;
      end if;
      if Result = Fine then
         Samples := Pic.Back.Place;
      end if;
   end Fetch;

   procedure Keep
     (Item    : in out Session;
      Picture : Picture_Id;
      Shape   : Kept_Pictures.Geometry;
      Kept    : out Buffers.Late_Access) is
   begin
      if not Kept_Pictures.Is_Made (Item.Spares) then
         Kept_Pictures.Make (Item.Spares, Item.Device, Item.Account);
      end if;
      Kept_Pictures.Take
        (Item.Spares, Item.Pictures (Picture).Back, Luma_Bytes (Item) * 3 / 2, Back_Usage, Shape, Kept);
      if Kept /= null then
         Item.Pictures (Picture).Sent := False;
      end if;
   end Keep;

end Videolib.Internal.Vulkan.Sessions;
