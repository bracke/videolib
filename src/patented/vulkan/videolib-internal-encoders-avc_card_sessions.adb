with System.Storage_Elements;
with Videolib.Colour;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Muxing;
with Videolib.Internal.Vulkan.Calls;
with Videolib.Internal.Vulkan.Kept_Pictures;
with Videolib.Pixel_Formats;

package body Videolib.Internal.Encoders.AVC_Card_Sessions is

   use Videolib.Internal.Vulkan.API;
   use Videolib.Internal.Vulkan.Devices;
   use type System.Address;
   use type Byte;
   use type Byte_Offset;
   use type Videolib.Pixel_Formats.Frame_Layout;
   use type Buffers.Late_Access;
   package Calls renames Videolib.Internal.Vulkan.Calls;
   package Kept_Pictures renames Videolib.Internal.Vulkan.Kept_Pictures;

   Null_Place : System.Address renames System.Null_Address;

   Ignored_Family : constant Unsigned_32 := Unsigned_32'Last;

   --  How long to wait for the card, in nanoseconds. One that takes longer hangs.
   Patience : constant := 10_000_000_000;

   Encode_Access : constant Unsigned_64 := Access_2_Video_Encode_Read or Access_2_Video_Encode_Write;
   Source_Usage  : constant Unsigned_32 := Image_Usage_Video_Encode_Src or Image_Usage_Transfer_Dst;

   --  The kinds of slices and pictures as the interface numbers them.
   Slice_P : constant := 0;
   Slice_B : constant := 1;
   Slice_I : constant := 2;
   Picture_IDR : constant := 5;

   No_Reference : constant := 16#FF#;

   function Wide (Item : Session) return Unsigned_32 is (Unsigned_32 (16 * Item.Shape.Width_MBs));
   function High (Item : Session) return Unsigned_32 is (Unsigned_32 (16 * Item.Shape.Height_MBs));
   function Luma_Bytes (Item : Session) return Unsigned_64 is (Unsigned_64 (Wide (Item)) * Unsigned_64 (High (Item)));

   function Worse (Item : Session) return Verdict is
     (if Item.Device /= null and then Item.Device.Lost then Lost else Refused);

   function Good (Item : Session; Code : Result_Code) return Boolean is
      Works : Boolean;
   begin
      Judge (Item.Device.all, Code, Works);
      return Works;
   end Good;

   procedure Wait (Item : in out Session; Line : Handle; Value : Unsigned_64; Result : out Verdict) is
      Order : aliased constant Handle := Line;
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
   begin
      if Item.Device = null then
         return;
      end if;
      Settle (Item.Device.all, Item.Copied, Item.Copy_Count);
      Settle (Item.Device.all, Item.Done, Item.Encode_Count);
      for S of Item.Steps loop
         Stores.Free (Item.Device.all, Item.Account, S.Upload);
         Stores.Free (Item.Device.all, Item.Account, S.Source);
         Stores.Free (Item.Device.all, Item.Account, S.Data);
         S := (others => <>);
      end loop;
      Stores.Free (Item.Device.all, Item.Account, Item.Kept);
      declare
         D : Calls.Device_Calls renames Item.Device.D;
         L : constant System.Address := Item.Device.Logical;
      begin
         if Item.Copy_Pool /= 0 then
            D.Destroy_Command_Pool (L, Item.Copy_Pool, Null_Place);
         end if;
         if Item.Encode_Pool /= 0 then
            D.Destroy_Command_Pool (L, Item.Encode_Pool, Null_Place);
         end if;
         if Item.Questions /= 0 then
            D.Destroy_Query_Pool (L, Item.Questions, Null_Place);
         end if;
         if Item.Copied /= 0 then
            D.Destroy_Semaphore (L, Item.Copied, Null_Place);
         end if;
         if Item.Done /= 0 then
            D.Destroy_Semaphore (L, Item.Done, Null_Place);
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
      Item.Memory_Bytes := 0;
      Item.Copy_Pool := 0;
      Item.Encode_Pool := 0;
      Item.Questions := 0;
      Item.Copied := 0;
      Item.Done := 0;
      Item.Parameters := 0;
      Item.Video := 0;
      Item.Copy_Count := 0;
      Item.Encode_Count := 0;
      Item.Fresh := True;
      Item.First := 0;
      Item.Count := 0;
      Item.Number := 0;
      Item.Key_Number := 0;
      Item.Age := 0;
      Item.Slots := [others => (others => <>)];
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

   procedure Make
     (Item : in out Session; Layers : Positive; Usage : Unsigned_32; Area : out Stores.Image; Result : out Verdict)
   is
      Shared : constant Boolean :=
        (Usage and Image_Usage_Transfer_Dst) /= 0
        and then Item.Device.Encode_Family /= Item.Device.Compute_Family;
      Info   : constant Image_Create_Info :=
        (Next                     => Item.Profiles'Address,
         Image_Type               => Image_Type_2d,
         Format                   => Item.Format,
         Extent                   => (Wide (Item), High (Item), 1),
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
   begin
      Stores.Make
        (Item.Device.all, Item.Account, Info, Usage and (Image_Usage_Video_Encode_Src or Image_Usage_Video_Encode_Dpb),
         Area, Result);
   end Make;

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
         Stores.Allocate
           (Item.Device.all, Item.Account, Needs (K).Own_Memory_Requirements, 0, Memory_Property_Device_Local,
            Item.Memories (K), Bytes, Result);
         if Result /= Fine then
            return;
         end if;
         Item.Memory_Bytes := Item.Memory_Bytes + Bytes;
         Binds (K) :=
           (Memory_Bind_Index => Needs (K).Memory_Bind_Index, Memory => Item.Memories (K), Memory_Offset => 0,
            Memory_Size => Needs (K).Own_Memory_Requirements.Size, others => <>);
      end loop;
      Result :=
        (if Count = 0 or else Good (Item, D.Bind_Video_Session_Memory (L, Item.Video, Count, Binds'Address)) then Fine
         else Worse (Item));
   end Bind_Memory;

   --  The command buffers, the timelines and the questions about the packets.
   procedure Make_Tools (Item : in out Session; Result : out Verdict) is
      D : Calls.Device_Calls renames Item.Device.D;
      L : constant System.Address := Item.Device.Logical;

      type Command_Array is array (Step_Index) of aliased System.Address;

      procedure Make_Pool (Family : Unsigned_32; Pool : out Handle; List : out Command_Array; Works : out Boolean) is
         Info  : aliased constant Command_Pool_Create_Info :=
           (Flags => Command_Pool_Create_Reset_Command_Buffer, Queue_Family_Index => Family, others => <>);
         Made  : aliased Handle := 0;
         Named : aliased Command_Array := [others => Null_Place];
      begin
         Works := Good (Item, D.Create_Command_Pool (L, Info'Address, Null_Place, Made'Address));
         Pool := Made;
         if Works then
            declare
               Asked : aliased constant Command_Buffer_Allocate_Info :=
                 (Command_Pool => Made, Level => Command_Buffer_Level_Primary, Command_Buffer_Count => Most_Under_Way,
                  others => <>);
            begin
               Works := Good (Item, D.Allocate_Command_Buffers (L, Asked'Address, Named'Address));
            end;
         end if;
         List := Named;
      end Make_Pool;

      procedure Make_Line (Line : out Handle; Works : out Boolean) is
         Kind : aliased constant Semaphore_Type_Create_Info :=
           (Semaphore_Type => Semaphore_Type_Timeline, others => <>);
         Info : aliased constant Semaphore_Create_Info := (Next => Kind'Address, others => <>);
         Made : aliased Handle := 0;
      begin
         Works := Good (Item, D.Create_Semaphore (L, Info'Address, Null_Place, Made'Address));
         Line := Made;
      end Make_Line;

      Encoding, Copying : Command_Array;
      Works : Boolean;
   begin
      Make_Line (Item.Copied, Works);
      if Works then
         Make_Line (Item.Done, Works);
      end if;
      if Works then
         Make_Pool (Item.Device.Encode_Family, Item.Encode_Pool, Encoding, Works);
      end if;
      if Works then
         Make_Pool (Item.Device.Compute_Family, Item.Copy_Pool, Copying, Works);
      end if;
      if Works then
         for K in Step_Index loop
            Item.Steps (K).Commands := Encoding (K);
            Item.Steps (K).Copies := Copying (K);
         end loop;
         declare
            Asked : aliased constant Query_Pool_Video_Encode_Feedback_Create_Info :=
              (Next                  => Item.Profile'Address,
               Encode_Feedback_Flags => Video_Encode_Feedback_Bitstream_Buffer_Offset
                                        or Video_Encode_Feedback_Bitstream_Bytes_Written,
               others                => <>);
            Info  : aliased constant Query_Pool_Create_Info :=
              (Next => Asked'Address, Query_Type => Query_Type_Video_Encode_Feedback, Query_Count => Most_Under_Way,
               others => <>);
            Made  : aliased Handle := 0;
         begin
            Works := Good (Item, D.Create_Query_Pool (L, Info'Address, Null_Place, Made'Address));
            Item.Questions := Made;
         end;
      end if;
      Result := (if Works then Fine else Worse (Item));
   end Make_Tools;

   --  Tell the session of the parameter sets.
   procedure Make_Sets (Item : in out Session; Transform_8x8 : Boolean; Result : out Verdict) is
      use Videolib.Colour;
      use Videolib.Internal.Encoders.AVC_Headers;
      Want   : Plan renames Item.Want;
      Like   : Videolib.Frames.Frame_Info renames Item.Like;
      C      : constant Colour_Description := Stills.Colours_Of (Like);
      Right  : constant Natural := 8 * Item.Shape.Width_MBs - Like.Visible_Width / 2;
      Bottom : constant Natural := 8 * Item.Shape.Height_MBs - Like.Visible_Height / 2;
      Site   : constant Unsigned_8 := Unsigned_8 (Site_Of (C));

      function Flag (Is_Set : Boolean; Bit : Unsigned_32) return Unsigned_32 is (if Is_Set then Bit else 0);

      Told : aliased constant Std_H264_Sequence_Parameter_Set_Vui :=
        (Flags                    =>
           Flag (Has_Aspect (Like), H264_Sps_Vui_Flags_Aspect_Ratio_Info_Present_Flag)
           or H264_Sps_Vui_Flags_Video_Signal_Type_Present_Flag
           or Flag (C.Sample_Range = Full_Range, H264_Sps_Vui_Flags_Video_Full_Range_Flag)
           or H264_Sps_Vui_Flags_Color_Description_Present_Flag
           or Flag (Site > 0, H264_Sps_Vui_Flags_Chroma_Loc_Info_Present_Flag)
           or Flag (Is_Timed (Want), H264_Sps_Vui_Flags_Timing_Info_Present_Flag)
           or H264_Sps_Vui_Flags_Bitstream_Restriction_Flag,
         Aspect_Ratio_Idc         => (if Has_Aspect (Like) then 255 else 0),
         Sar_Width                => (if Has_Aspect (Like) then Unsigned_16 (Like.Sample_Aspect.Numerator) else 0),
         Sar_Height               => (if Has_Aspect (Like) then Unsigned_16 (Like.Sample_Aspect.Denominator) else 0),
         Video_Format             => 5,
         Colour_Primaries         => Unsigned_8 (Muxing.Code_Of (C.Primaries)),
         Transfer_Characteristics => Unsigned_8 (Muxing.Code_Of (C.Transfer)),
         Matrix_Coefficients      => Unsigned_8 (Muxing.Code_Of (C.Matrix)),
         Num_Units_In_Tick        => (if Is_Timed (Want) then Unsigned_32 (Want.Rate.Denominator) else 0),
         Time_Scale               => (if Is_Timed (Want) then 2 * Unsigned_32 (Want.Rate.Numerator) else 0),
         Max_Num_Reorder_Frames   => Unsigned_8 (Item.Shape.Reordering),
         Max_Dec_Frame_Buffering  => Unsigned_8 (Item.Shape.Most_References),
         Chroma_Sample_Loc_Type_Top_Field    => Site,
         Chroma_Sample_Loc_Type_Bottom_Field => Site,
         others                   => <>);
      Sequence : aliased constant Std_H264_Sequence_Parameter_Set :=
        (Flags                             =>
           Flag (Want.Profile = Baseline, H264_Sps_Flags_Constraint_Set0_Flag)
           or Flag (Want.Profile /= High, H264_Sps_Flags_Constraint_Set1_Flag)
           or H264_Sps_Flags_Direct_8x8_Inference_Flag or H264_Sps_Flags_Frame_Mbs_Only_Flag
           or Flag (Right > 0 or else Bottom > 0, H264_Sps_Flags_Frame_Cropping_Flag)
           or H264_Sps_Flags_Vui_Parameters_Present_Flag,
         Profile_Idc                       => Unsigned_32 (Profile_Code (Want.Profile)),
         Level_Idc                         => Level_Code (Item.Level),
         Chroma_Format_Idc                 => 1,
         Log2_Max_Frame_Num_Minus4         => Number_Bits - 4,
         Log2_Max_Pic_Order_Cnt_Lsb_Minus4 => Order_Bits - 4,
         Max_Num_Ref_Frames                => Unsigned_8 (Item.Shape.Most_References),
         Pic_Width_In_Mbs_Minus1           => Unsigned_32 (Item.Shape.Width_MBs - 1),
         Pic_Height_In_Map_Units_Minus1    => Unsigned_32 (Item.Shape.Height_MBs - 1),
         Frame_Crop_Right_Offset           => Unsigned_32 (Right),
         Frame_Crop_Bottom_Offset          => Unsigned_32 (Bottom),
         Sequence_Parameter_Set_Vui        => Told'Address,
         others                            => <>);
      Pictures : aliased constant Std_H264_Picture_Parameter_Set :=
        (Flags  =>
           H264_Pps_Flags_Deblocking_Filter_Control_Present_Flag
           or Flag (Want.Profile /= Baseline, H264_Pps_Flags_Entropy_Coding_Mode_Flag)
           or Flag (Transform_8x8, H264_Pps_Flags_Transform_8x8_Mode_Flag),
         others => <>);
      Added    : aliased constant Video_Encode_H264_Session_Parameters_Add_Info :=
        (Std_SPS_Count => 1, Std_SP_Ss => Sequence'Address, Std_PPS_Count => 1, Std_PP_Ss => Pictures'Address,
         others => <>);
      Detail   : aliased constant Video_Encode_H264_Session_Parameters_Create_Info :=
        (Next => Item.Quality'Address, Max_Std_SPS_Count => 1, Max_Std_PPS_Count => 1,
         Parameters_Add_Info => Added'Address, others => <>);
      Info     : aliased constant Video_Session_Parameters_Create_Info :=
        (Next => Detail'Address, Video_Session => Item.Video, others => <>);
      Made     : aliased Handle := 0;
   begin
      Result :=
        (if Good (Item, Item.Device.D.Create_Video_Session_Parameters
                    (Item.Device.Logical, Info'Address, Null_Place, Made'Address))
         then Fine else Worse (Item));
      Item.Parameters := (if Result = Fine then Made else 0);
   end Make_Sets;

   --  How the card shall spend bits. A plan without a rate is one for thirty pictures a second.
   procedure Set_Rate (Item : in out Session; Modes : Unsigned_32) is
      Group : constant Unsigned_32 := Unsigned_32 (Item.Want.Key_Interval);
   begin
      if Item.Want.Bit_Rate = 0 then
         Item.Rate := (Rate_Control_Mode => Video_Encode_Rate_Control_Mode_Disabled, others => <>);
         return;
      end if;
      Item.Layer_Side := (others => <>);
      Item.Layer :=
        (Next                   => Item.Layer_Side'Address,
         Average_Bitrate        => Unsigned_64 (Item.Want.Bit_Rate),
         Max_Bitrate            => Unsigned_64 (Item.Want.Bit_Rate),
         Frame_Rate_Numerator   => Unsigned_32 (Item.Want.Rate.Numerator),
         Frame_Rate_Denominator => Unsigned_32 (Item.Want.Rate.Denominator),
         others                 => <>);
      Item.Rate_Side :=
        (Flags                     => Video_Encode_H264_Rate_Control_Regular_Gop,
         Gop_Frame_Count           => Group,
         Idr_Period                => Group,
         Consecutive_B_Frame_Count => (if Item.Shape.Between then 2 else 0),
         Temporal_Layer_Count      => 1,
         others                    => <>);
      Item.Rate :=
        (Next                              => Item.Rate_Side'Address,
         Rate_Control_Mode                 =>
           (if (Modes and Video_Encode_Rate_Control_Mode_Vbr) /= 0 then Video_Encode_Rate_Control_Mode_Vbr
            else Video_Encode_Rate_Control_Mode_Cbr),
         Layer_Count                       => 1,
         Layers                            => Item.Layer'Address,
         Virtual_Buffer_Size_In_Ms         => 1_000,
         Initial_Virtual_Buffer_Size_In_Ms => 500,
         others                            => <>);
      if Item.Rate.Rate_Control_Mode = Video_Encode_Rate_Control_Mode_Vbr then
         Item.Layer.Max_Bitrate := Item.Layer.Max_Bitrate + Item.Layer.Max_Bitrate / 2;
      end if;
   end Set_Rate;

   procedure Open
     (Item    : in out Session;
      Want    : Plan;
      Like    : Videolib.Frames.Frame_Info;
      Account : Memory_Budget.Account;
      Result  : out Devices.Verdict;
      Reason  : out Unbounded_String)
   is
      Of_H264 : aliased Video_Encode_H264_Capabilities;
      Encodes : aliased Video_Encode_Capabilities := (Next => Of_H264'Address, others => <>);
      Able    : aliased Video_Capabilities := (Next => Encodes'Address, others => <>);

      procedure Refuse (Text : String; Why : Verdict := Refused) is
      begin
         Result := (if Item.Device /= null and then Item.Device.Lost then Lost else Why);
         Reason := To_Unbounded_String (Text);
         Close (Item);
      end Refuse;

      Slots, Active, Level : Natural;
      Bytes : Unsigned_64;
   begin
      Close (Item);
      Result := Refused;
      Acquire (Item.Device, Reason, Encoding);
      if Item.Device = null then
         return;
      end if;
      Item.Account := Account;
      Item.Want := Want;
      Item.Like := Like;
      Item.Shape := (Width_MBs => (Like.Visible_Width + 15) / 16, Height_MBs => (Like.Visible_Height + 15) / 16,
                     others => <>);
      Item.Families := [Item.Device.Encode_Family, Item.Device.Compute_Family];
      Item.Format := Format_G8_B8r8_2plane_420_Unorm;
      Item.Use_Of :=
        (Video_Usage_Hints => Video_Encode_Usage_Recording, Tuning_Mode => Video_Encode_Tuning_Mode_High_Quality,
         others => <>);
      Item.Of_Codec :=
        (Next => Item.Use_Of'Address, Std_Profile_Idc => Unsigned_32 (AVC_Headers.Profile_Code (Want.Profile)),
         others => <>);
      Item.Profile :=
        (Next                  => Item.Of_Codec'Address,
         Video_Codec_Operation => Video_Codec_Operation_Encode_H264,
         Chroma_Subsampling    => Video_Chroma_Subsampling_420,
         Luma_Bit_Depth        => Video_Component_Bit_Depth_8,
         Chroma_Bit_Depth      => Video_Component_Bit_Depth_8,
         others                => <>);
      Item.Profiles := (Profile_Count => 1, Profiles => Item.Profile'Address, others => <>);

      if Item.Device.I.Get_Physical_Device_Video_Capabilities
        (Item.Device.Physical, Item.Profile'Address, Able'Address) /= Success
      then
         Refuse ("the graphics card does not encode this profile of H.264");
         return;
      elsif Wide (Item) not in Able.Min_Coded_Extent.Width .. Able.Max_Coded_Extent.Width
        or else High (Item) not in Able.Min_Coded_Extent.Height .. Able.Max_Coded_Extent.Height
        or else Encodes.Encode_Input_Picture_Granularity.Width > 16
        or else Encodes.Encode_Input_Picture_Granularity.Height > 16
      then
         Refuse ("the graphics card does not encode pictures of" & Like.Visible_Width'Image & " x"
                 & Like.Visible_Height'Image);
         return;
      elsif (Encodes.Rate_Control_Modes
             and (if Want.Bit_Rate = 0 then Video_Encode_Rate_Control_Mode_Disabled
                  else Video_Encode_Rate_Control_Mode_Cbr or Video_Encode_Rate_Control_Mode_Vbr)) = 0
        or else Unsigned_64 (Want.Bit_Rate) > Encodes.Max_Bitrate
      then
         Refuse (if Want.Bit_Rate = 0 then "the graphics card does not encode with a constant quality"
                 else "the graphics card does not keep to such a bit rate");
         return;
      elsif (Encodes.Supported_Encode_Feedback_Flags and Video_Encode_Feedback_Bitstream_Bytes_Written) = 0
        or else Of_H264.Max_Qp not in 1 .. 51 or else Of_H264.Min_Qp not in 0 .. Of_H264.Max_Qp
        or else Of_H264.Requires_Gop_Remaining_Frames /= 0
      then
         Refuse ("the graphics card encodes in a way that videolib does not use");
         return;
      end if;
      Item.Alignment := Unsigned_64'Max (1, Able.Min_Bitstream_Buffer_Size_Alignment);
      Item.Lowest := Natural (Of_H264.Min_Qp);
      Item.Highest := Natural (Of_H264.Max_Qp);

      --  What pictures are predicted from.
      Slots := Natural (Unsigned_32'Min (Able.Max_Dpb_Slots, Most_Slots));
      Active := Natural (Unsigned_32'Min (Able.Max_Active_Reference_Pictures, 2));
      if Slots < 2 or else Active < 1 or else Of_H264.Max_P_Picture_L0_Reference_Count < 1 then
         Refuse ("the graphics card does not predict pictures from others");
         return;
      end if;
      Item.Can.Between :=
        Want.Between > 0 and then Want.Profile /= Baseline and then Slots = 3 and then Active = 2
        and then Of_H264.Max_B_Picture_L0_Reference_Count > 0 and then Of_H264.Max_L1_Reference_Count > 0;
      Item.Can.References :=
        Natural'Min (Natural'Min (Slots - 1, Active),
                     Natural (Unsigned_32'Min (Of_H264.Max_P_Picture_L0_Reference_Count, 2)));
      if Want.Effort_Level = Fast then
         Item.Can.References := 1;
      end if;
      loop
         Item.Shape.Most_References := (if Item.Can.Between then 2 else Item.Can.References);
         Item.Shape.Between := Item.Can.Between;
         Item.Shape.Reordering := (if Item.Can.Between then 1 else 0);
         Level := AVC_Headers.Level_For (Want, Item.Shape);
         exit when Level > 0 or else Item.Shape.Most_References = 1;
         Item.Can := (References => 1, Between => False);
      end loop;
      if Level = 0 then
         Refuse ("no level of H.264 allows this size, frame rate and bit rate");
         return;
      end if;
      Item.Level := Level;
      if not Offers (Item, Source_Usage) or else not Offers (Item, Image_Usage_Video_Encode_Dpb) then
         Refuse ("the graphics card does not offer the pixel format of the video");
         return;
      end if;

      declare
         Most    : constant Unsigned_32 := Unsigned_32'Max (Encodes.Max_Quality_Levels, 1) - 1;
         Version : aliased constant Extension_Properties := Able.Std_Header_Version;
         Info    : aliased constant Video_Session_Create_Info :=
           (Queue_Family_Index            => Item.Device.Encode_Family,
            Video_Profile                 => Item.Profile'Address,
            Picture_Format                => Item.Format,
            Max_Coded_Extent              => (Wide (Item), High (Item)),
            Reference_Picture_Format      => Item.Format,
            Max_Dpb_Slots                 => Unsigned_32 (Item.Shape.Most_References + 1),
            Max_Active_Reference_Pictures => Unsigned_32 (Item.Shape.Most_References),
            Std_Header_Version            => Version'Address,
            others                        => <>);
         Made    : aliased Handle := 0;
      begin
         Item.Quality :=
           (Quality_Level =>
              (case Want.Effort_Level is when Fast => 0, when Normal => (Most + 1) / 2, when Best => Most),
            others        => <>);
         if not Good
           (Item, Item.Device.D.Create_Video_Session (Item.Device.Logical, Info'Address, Null_Place, Made'Address))
         then
            Refuse ("the graphics card refused the video");
            return;
         end if;
         Item.Video := Made;
      end;
      Set_Rate (Item, Encodes.Rate_Control_Modes);
      Bind_Memory (Item, Result);
      if Result = Fine then
         Make_Sets
           (Item,
            Want.Profile = High
            and then (Of_H264.Std_Syntax_Flags and Video_Encode_H264_Std_Transform_8x8_Mode_Flag_Set) /= 0,
            Result);
      end if;
      if Result = Fine then
         Make_Tools (Item, Result);
      end if;
      if Result = Fine then
         Make (Item, Item.Shape.Most_References + 1, Image_Usage_Video_Encode_Dpb, Item.Kept, Result);
      end if;
      --  All of it now, so that too little memory shows before the first picture. A packet hardly ever takes more than
      --  its samples.
      Bytes := (Luma_Bytes (Item) * 3 / 2 + 65_536 + Item.Alignment - 1) / Item.Alignment * Item.Alignment;
      for S of Item.Steps loop
         if Result = Fine then
            Make (Item, 1, Source_Usage, S.Source, Result);
         end if;
         if Result = Fine then
            Stores.Provide
              (Item.Device.all, Item.Account, Luma_Bytes (Item) * 3 / 2, Buffer_Usage_Transfer_Src, Stores.To_Card,
               S.Upload, Result);
         end if;
         if Result = Fine then
            Stores.Provide
              (Item.Device.all, Item.Account, Bytes, Buffer_Usage_Video_Encode_Dst, Stores.From_Card, S.Data, Result,
               Item.Profiles'Address);
         end if;
      end loop;
      if Result /= Fine then
         Refuse
           ((if Result = No_Room then "too little memory for encoding on the graphics card"
             else "the graphics card could not be prepared"), Result);
      end if;
   end Open;

   ---------------------------------------------------------------------------------------------------------------
   --  What comes back.

   --  Call Process with each NAL unit of a stream in which start codes stand before them.
   procedure Split (Data : Byte_Array; Process : not null access procedure (Unit : Byte_Array)) is
      function Is_Start (K : Byte_Offset) return Boolean is
        (K + 2 <= Data'Last and then Data (K) = 0 and then Data (K + 1) = 0 and then Data (K + 2) = 1);
      First : Byte_Offset := Data'First;
      Last  : Byte_Offset;
   begin
      while First <= Data'Last and then not Is_Start (First) loop
         First := First + 1;
      end loop;
      while First <= Data'Last loop
         First := First + 3;
         Last := First;
         while Last <= Data'Last and then not Is_Start (Last) loop
            Last := Last + 1;
         end loop;
         declare
            Finish : Byte_Offset := Last - 1;
         begin
            --  No unit ends with a byte of zero.
            while Finish >= First and then Data (Finish) = 0 loop
               Finish := Finish - 1;
            end loop;
            if Finish >= First then
               Process (Data (First .. Finish));
            end if;
         end;
         First := Last;
      end loop;
   end Split;

   procedure Read_Sets
     (Item     : in out Session;
      Sequence : in out Byte_Lists.Byte_List;
      Pictures : in out Byte_Lists.Byte_List;
      Result   : out Devices.Verdict)
   is
      Detail : aliased constant Video_Encode_H264_Session_Parameters_Get_Info :=
        (Write_Std_SPS => 1, Write_Std_PPS => 1, others => <>);
      Asked  : aliased constant Video_Encode_Session_Parameters_Get_Info :=
        (Next => Detail'Address, Video_Session_Parameters => Item.Parameters, others => <>);
      Data   : aliased Byte_Array (1 .. 4_096) := [others => 0];
      Size   : aliased Unsigned_64 := Data'Length;

      procedure Sort (Unit : Byte_Array) is
      begin
         case Unit (Unit'First) mod 32 is
            when 7      => Sequence.Add (Unit);
            when 8      => Pictures.Add (Unit);
            when others => null;
         end case;
      end Sort;
   begin
      Sequence.Clear;
      Pictures.Clear;
      if Item.Device.D.Get_Encoded_Video_Session_Parameters
        (Item.Device.Logical, Asked'Address, Null_Place, Size'Address, Data'Address) /= Success
        or else Size > Data'Length
      then
         Result := Worse (Item);
         return;
      end if;
      Split (Data (1 .. Byte_Offset (Size)), Sort'Access);
      Result := (if Sequence.Length < 4 or else Pictures.Length < 2 then Refused else Fine);
   end Read_Sets;

   procedure Collect (Item : in out Session; Data : in out Byte_Lists.Byte_List; Result : out Devices.Verdict) is
      S       : Step renames Item.Steps (Item.First);
      Answers : aliased array (0 .. 2) of aliased Unsigned_32 := [0, 0, 1];
      Number  : constant Unsigned_32 := Unsigned_32 (Item.First);

      procedure Add (Unit : Byte_Array) is
      begin
         Data.Add_BE (Unit'Length, 4);
         Data.Add (Unit);
      end Add;
   begin
      Wait (Item, Item.Done, S.Encoded, Result);
      if Result = Fine
        and then not Good
          (Item, Item.Device.D.Get_Query_Pool_Results
             (Item.Device.Logical, Item.Questions, Number, 1, 12, Answers'Address, 12,
              (if Item.Device.Encode_Answers then Query_Result_With_Status else Query_Result_Wait)))
      then
         Result := Worse (Item);
      end if;
      if Result = Fine
        and then (Answers (2) /= Query_Result_Status_Complete or else Answers (1) = 0
                  or else Unsigned_64 (Answers (0)) + Unsigned_64 (Answers (1)) > S.Data.Size)
      then
         Result := Damaged;
      end if;
      if Result = Fine then
         declare
            Written : Byte_Array (1 .. Byte_Offset (Answers (1)))
              with Import, Address => System.Storage_Elements."+"
                (S.Data.Place, System.Storage_Elements.Storage_Offset (Answers (0)));
            --  Reading from what the card wrote may be slow: once is enough.
            Mine : Bytes_Access := new Byte_Array'(Written);
         begin
            Split (Mine.all, Add'Access);
            Free (Mine);
         end;
      end if;
      S.Storage.Clear;
      Item.First := (Item.First + 1) mod Most_Under_Way;
      Item.Count := Item.Count - 1;
   end Collect;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures.

   function Is_Here (Item : Session; Frame : Videolib.Frames.Frame) return Boolean is
      Info    : constant Videolib.Frames.Frame_Info := Frame.Info;
      Storage : constant Buffers.Shared_Buffer := Frame_Bridge.Storage (Frame);
      Source  : constant Buffers.Late_Access := Storage.Source_Of;
   begin
      if Source = null or else Source.all not in Kept_Pictures.Kept_Picture
        or else Kept_Pictures.Device_Of (Kept_Pictures.Kept_Picture (Source.all)) /= Item.Device
        or else Info.Crop_Left /= 0 or else Info.Crop_Top /= 0
      then
         return False;
      end if;
      declare
         Shape : constant Kept_Pictures.Geometry := Kept_Pictures.Shape_Of (Kept_Pictures.Kept_Picture (Source.all));
      begin
         return
           Shape.Layout = Info.Layout and then Info.Layout.Bit_Depth = 8
           and then Shape.Luma = 0 and then Shape.Stride >= Unsigned_64 (Wide (Item)) and then Shape.Stride mod 2 = 0
           and then Shape.Chroma mod 4 = 0
           and then Shape.Chroma >= Shape.Stride * Unsigned_64 (High (Item));
      end;
   end Is_Here;

   --  A change of layout.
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

   --  Lay the samples of Picture out as the card has them: luma, then Cb and Cr side by side.
   procedure Fill (Item : Session; S : Step; Picture : Stills.Still) is
      Count  : constant Byte_Offset := Byte_Offset (Luma_Bytes (Item));
      Target : Byte_Array (0 .. Count * 3 / 2 - 1) with Import, Address => S.Upload.Place;
      W      : constant Natural := Natural (Wide (Item));
   begin
      for Row in 0 .. Natural (High (Item)) - 1 loop
         for X in 0 .. W - 1 loop
            Target (Byte_Offset (Row * W + X)) := Byte (Picture.Planes (0) (Row * Picture.Wide + X));
         end loop;
      end loop;
      for Row in 0 .. Natural (High (Item)) / 2 - 1 loop
         for X in 0 .. W / 2 - 1 loop
            Target (Count + Byte_Offset (Row * W + 2 * X)) := Byte (Picture.Planes (1) (Row * (Picture.Wide / 2) + X));
            Target (Count + Byte_Offset (Row * W + 2 * X + 1)) :=
              Byte (Picture.Planes (2) (Row * (Picture.Wide / 2) + X));
         end loop;
      end loop;
   end Fill;

   --  Copy the samples of a step from Area to its image.
   procedure Copy
     (Item : in out Session; S : in out Step; Area : Handle; Luma, Chroma, Stride : Unsigned_64; Result : out Verdict)
   is
      D     : Calls.Device_Calls renames Item.Device.D;
      Parts : aliased constant array (0 .. 1) of aliased Buffer_Image_Copy :=
        [(Buffer_Offset => Luma, Buffer_Row_Length => Unsigned_32 (Stride),
          Image_Subresource => (Image_Aspect_Plane_0, 0, 0, 1), Image_Extent => (Wide (Item), High (Item), 1),
          others => <>),
         (Buffer_Offset => Chroma, Buffer_Row_Length => Unsigned_32 (Stride / 2),
          Image_Subresource => (Image_Aspect_Plane_1, 0, 0, 1),
          Image_Extent => (Wide (Item) / 2, High (Item) / 2, 1), others => <>)];

      procedure Turn_Around (From, To : Unsigned_32; Before, After : Unsigned_64) is
         One  : aliased constant Image_Memory_Barrier2 :=
           Change (S.Source.Object, 0, From, To, Pipeline_Stage_2_All_Transfer, Before, After);
         Read : aliased constant Memory_Barrier2 :=
           (Src_Stage_Mask  => Pipeline_Stage_2_All_Commands,
            Src_Access_Mask => Access_2_Memory_Write,
            Dst_Stage_Mask  => Pipeline_Stage_2_All_Transfer,
            Dst_Access_Mask => Access_2_Transfer_Read,
            others          => <>);
         Info : aliased constant Dependency_Info :=
           (Memory_Barrier_Count => 1, Memory_Barriers => Read'Address,
            Image_Memory_Barrier_Count => 1, Image_Memory_Barriers => One'Address, others => <>);
      begin
         D.Cmd_Pipeline_Barrier2 (S.Copies, Info'Address);
      end Turn_Around;

      Works : Boolean;
   begin
      Begin_Commands (Item, S.Copies, Result);
      if Result /= Fine then
         return;
      end if;
      Turn_Around (Image_Layout_Undefined, Image_Layout_Transfer_Dst_Optimal, Access_2_None, Access_2_Transfer_Write);
      D.Cmd_Copy_Buffer_To_Image
        (S.Copies, Area, S.Source.Object, Image_Layout_Transfer_Dst_Optimal, 2, Parts'Address);
      Turn_Around
        (Image_Layout_Transfer_Dst_Optimal, Image_Layout_Video_Encode_Src, Access_2_Transfer_Write, Access_2_None);
      Works := Good (Item, D.End_Command_Buffer (S.Copies));
      if Works then
         Submit (Item.Device.all, Item.Device.Compute_Queue, S.Copies, Item.Copied, Item.Copy_Count,
                 Item.Copy_Count + 1, Works);
      end if;
      if Works then
         Item.Copy_Count := Item.Copy_Count + 1;
      else
         Result := Worse (Item);
      end if;
   end Copy;

   procedure Encode
     (Item    : in out Session;
      Part    : Role;
      Order   : Natural;
      QP      : Natural;
      Frame   : Videolib.Frames.Frame;
      Picture : Stills.Still;
      Result  : out Devices.Verdict)
   is
      Current : constant Step_Index := (Item.First + Item.Count) mod Most_Under_Way;
      S       : Step renames Item.Steps (Current);
      D       : Calls.Device_Calls renames Item.Device.D;
      Slots   : constant Natural := Item.Shape.Most_References + 1;
      subtype Used_Slot is Slot_Index range 0 .. Slots - 1;

      --  The held slot that is best by Better, but not Besides; -1 if there is none.
      function Best
        (Better : not null access function (Left, Right : Slot_State) return Boolean; Besides : Integer := -1)
         return Integer
      is
         Found : Integer := -1;
      begin
         for K in Used_Slot loop
            if Item.Slots (K).Held and then K /= Besides
              and then (Found < 0 or else Better (Item.Slots (K), Item.Slots (Found)))
            then
               Found := K;
            end if;
         end loop;
         return Found;
      end Best;

      function Is_Later (Left, Right : Slot_State) return Boolean is (Left.Age > Right.Age);
      function Is_Earlier (Left, Right : Slot_State) return Boolean is (Left.Age < Right.Age);

      Target : Used_Slot := 0;
      Ahead, Behind : Integer := -1;        --  what the picture is predicted from

      Resources : aliased array (Slot_Index) of aliased Video_Picture_Resource_Info;
      Known     : aliased array (Slot_Index) of aliased Std_Encode_H264_Reference_Info;
      Details   : aliased array (Slot_Index) of aliased Video_Encode_H264_Dpb_Slot_Info;
      Bound     : aliased array (Slot_Index) of aliased Video_Reference_Slot_Info;
      Total     : Natural := 0;
      Read_From : aliased array (0 .. 1) of aliased Video_Reference_Slot_Info;
      Read      : Natural := 0;
      Setup     : aliased Video_Reference_Slot_Info;
      Lists     : aliased Std_Encode_H264_Reference_Lists_Info :=
        (Ref_Pic_List0 => [others => No_Reference], Ref_Pic_List1 => [others => No_Reference], others => <>);

      procedure Name (Slot : Slot_Index; State : Slot_State) is
      begin
         Resources (Slot) :=
           (Coded_Extent => (Wide (Item), High (Item)), Base_Array_Layer => Unsigned_32 (Slot),
            Image_View_Binding => Item.Kept.View, others => <>);
         Known (Slot) :=
           (Primary_Pic_Type =>
              (if State.Key then Picture_IDR
               elsif State.Order = Order and then Part = Between then Slice_B
               else Slice_P),
            Frame_Num        => Unsigned_32 (State.Number),
            Pic_Order_Cnt    => Integer_32 (2 * State.Order),
            others           => <>);
         Details (Slot) := (Std_Reference_Info => Known (Slot)'Address, others => <>);
      end Name;

      function Named (Slot : Slot_Index) return Video_Reference_Slot_Info is
        ((Next => Details (Slot)'Address, Slot_Index => Integer_32 (Slot), Picture_Resource => Resources (Slot)'Address,
          others => <>));

      procedure Refer (Slot : Slot_Index) is
      begin
         Read_From (Read) := Named (Slot);
         Read := Read + 1;
      end Refer;

      Kind    : constant Unsigned_32 :=
        (case Part is when Key => Slice_I, when Forward => Slice_P, when Between => Slice_B);
      New_One : Slot_State;
      Works   : Boolean;
   begin
      --  Its samples.
      if Is_Here (Item, Frame) then
         S.Storage := Frame_Bridge.Storage (Frame);
         declare
            Source : constant Buffers.Late_Access := S.Storage.Source_Of;
            Shape  : constant Kept_Pictures.Geometry :=
              Kept_Pictures.Shape_Of (Kept_Pictures.Kept_Picture (Source.all));
         begin
            Copy (Item, S, Kept_Pictures.Area_Of (Kept_Pictures.Kept_Picture (Source.all)).Object, Shape.Luma,
                  Shape.Chroma, Shape.Stride, Result);
         end;
      else
         Fill (Item, S, Picture);
         Copy (Item, S, S.Upload.Object, 0, Luma_Bytes (Item), Unsigned_64 (Wide (Item)), Result);
      end if;
      if Result = Fine then
         Begin_Commands (Item, S.Commands, Result);
      end if;
      if Result /= Fine then
         return;
      end if;

      --  Its references.
      if Part = Key then
         Item.Slots := [others => (others => <>)];
         Item.Number := 0;
      end if;
      New_One := (Held => True, Key => Part = Key, Number => Item.Number, Order => Order, Age => Item.Age);
      for K in Used_Slot loop
         if not Item.Slots (K).Held then
            Target := K;
         end if;
      end loop;
      for K in Used_Slot loop
         if Item.Slots (K).Held then
            Name (K, Item.Slots (K));
            Bound (Total) := Named (K);
            Total := Total + 1;
         end if;
      end loop;
      Name (Target, New_One);
      Setup := Named (Target);
      Bound (Total) := Setup;
      --  It is not yet what the slot holds.
      Bound (Total).Slot_Index := -1;
      Total := Total + 1;
      case Part is
         when Key =>
            null;
         when Forward =>
            Behind := Best (Is_Later'Access);
            Refer (Behind);
            Lists.Ref_Pic_List0 (0) := Unsigned_8 (Behind);
            if Item.Can.References > 1 then
               Ahead := Best (Is_Later'Access, Besides => Behind);
               if Ahead >= 0 then
                  Refer (Ahead);
                  Lists.Ref_Pic_List0 (1) := Unsigned_8 (Ahead);
                  Lists.Num_Ref_Idx_L0_Active_Minus1 := 1;
               end if;
            end if;
         when Between =>
            Ahead := Best (Is_Later'Access);
            Behind := Best (Is_Later'Access, Besides => Ahead);
            Refer (Behind);
            Refer (Ahead);
            Lists.Ref_Pic_List0 (0) := Unsigned_8 (Behind);
            Lists.Ref_Pic_List1 (0) := Unsigned_8 (Ahead);
      end case;

      declare
         Before  : aliased constant Memory_Barrier2 :=
           (Src_Stage_Mask  => Pipeline_Stage_2_Video_Encode,
            Src_Access_Mask => Access_2_Video_Encode_Write,
            Dst_Stage_Mask  => Pipeline_Stage_2_Video_Encode,
            Dst_Access_Mask => Encode_Access,
            others          => <>);
         Fresh   : aliased constant Image_Memory_Barrier2 :=
           Change (Item.Kept.Object, Unsigned_32 (Target), Image_Layout_Undefined, Image_Layout_Video_Encode_Dpb,
                   Pipeline_Stage_2_Video_Encode, Access_2_None, Encode_Access);
         Info    : aliased constant Dependency_Info :=
           (Memory_Barrier_Count => 1, Memory_Barriers => Before'Address,
            Image_Memory_Barrier_Count => 1, Image_Memory_Barriers => Fresh'Address, others => <>);
         Header  : aliased constant Std_Encode_H264_Slice_Header :=
           (Flags      =>
              (if Part = Between then Encode_H264_Slice_Header_Flags_Direct_Spatial_Mv_Pred_Flag else 0)
              or (if Lists.Num_Ref_Idx_L0_Active_Minus1 > 0
                  then Encode_H264_Slice_Header_Flags_Num_Ref_Idx_Active_Override_Flag else 0),
            Slice_Type => Kind,
            others     => <>);
         Slice   : aliased constant Video_Encode_H264_Nalu_Slice_Info :=
           (Constant_Qp      =>
              (if Item.Want.Bit_Rate > 0 then 0
               else Integer_32 (Integer'Max (Item.Lowest, Integer'Min (Item.Highest, QP)))),
            Std_Slice_Header => Header'Address,
            others           => <>);
         Told    : aliased constant Std_Encode_H264_Picture_Info :=
           (Flags            =>
              (if Part = Key then Encode_H264_Picture_Info_Flags_Idr_Pic_Flag else 0)
              or (if Part /= Between then Encode_H264_Picture_Info_Flags_Is_Reference else 0),
            Idr_Pic_Id       => Unsigned_16 (Item.Key_Number),
            Primary_Pic_Type => (if Part = Key then Picture_IDR else Kind),
            Frame_Num        => Unsigned_32 (Item.Number),
            Pic_Order_Cnt    => Integer_32 (2 * Order),
            Ref_Lists        => (if Part = Key then Null_Place else Lists'Address),
            others           => <>);
         Detail  : aliased constant Video_Encode_H264_Picture_Info :=
           (Nalu_Slice_Entry_Count => 1, Nalu_Slice_Entries => Slice'Address, Std_Picture_Info => Told'Address,
            others => <>);
         Work    : aliased constant Video_Encode_Info :=
           (Next                 => Detail'Address,
            Dst_Buffer           => S.Data.Object,
            Dst_Buffer_Range     => S.Data.Size / Item.Alignment * Item.Alignment,
            Src_Picture_Resource =>
              (Coded_Extent => (Wide (Item), High (Item)), Image_View_Binding => S.Source.View, others => <>),
            Setup_Reference_Slot => Setup'Address,
            Reference_Slot_Count => Unsigned_32 (Read),
            Reference_Slots      => (if Read = 0 then Null_Place else Read_From'Address),
            others               => <>);
         Opening : aliased constant Video_Begin_Coding_Info :=
           (Next                     => (if Item.Fresh then Null_Place else Item.Rate'Address),
            Video_Session            => Item.Video,
            Video_Session_Parameters => Item.Parameters,
            Reference_Slot_Count     => Unsigned_32 (Total),
            Reference_Slots          => Bound'Address,
            others                   => <>);
         Closing : aliased constant Video_End_Coding_Info := (others => <>);
         Level   : aliased Video_Encode_Quality_Level_Info := Item.Quality;
         Control : aliased Video_Coding_Control_Info :=
           (Flags => Video_Coding_Control_Reset or Video_Coding_Control_Encode_Rate_Control
                     or Video_Coding_Control_Encode_Quality_Level,
            others => <>);
      begin
         Level.Next := Item.Rate'Address;
         Control.Next := Level'Address;
         D.Cmd_Pipeline_Barrier2 (S.Commands, Info'Address);
         D.Cmd_Reset_Query_Pool (S.Commands, Item.Questions, Unsigned_32 (Current), 1);
         D.Cmd_Begin_Video_Coding (S.Commands, Opening'Address);
         if Item.Fresh then
            D.Cmd_Control_Video_Coding (S.Commands, Control'Address);
         end if;
         D.Cmd_Begin_Query (S.Commands, Item.Questions, Unsigned_32 (Current), 0);
         D.Cmd_Encode_Video (S.Commands, Work'Address);
         D.Cmd_End_Query (S.Commands, Item.Questions, Unsigned_32 (Current));
         D.Cmd_End_Video_Coding (S.Commands, Closing'Address);
      end;
      Works := Good (Item, D.End_Command_Buffer (S.Commands));
      if Works then
         Submit (Item.Device.all, Item.Device.Encode_Queue, S.Commands, Item.Done, Item.Encode_Count,
                 Item.Encode_Count + 1, Works, Besides => Item.Copied, Besides_After => Item.Copy_Count);
      end if;
      if not Works then
         Result := Worse (Item);
         return;
      end if;
      Item.Encode_Count := Item.Encode_Count + 1;
      S.Encoded := Item.Encode_Count;
      Item.Count := Item.Count + 1;
      Item.Fresh := False;
      if Part = Key then
         Item.Key_Number := (Item.Key_Number + 1) mod 2;
      end if;
      if Part /= Between then
         Item.Slots (Target) := New_One;
         Item.Age := Item.Age + 1;
         Item.Number := (Item.Number + 1) mod 2 ** AVC_Headers.Number_Bits;
         --  The oldest one makes room.
         if (for all K in Used_Slot => Item.Slots (K).Held) then
            Item.Slots (Best (Is_Earlier'Access)) := (others => <>);
         end if;
      end if;
   end Encode;

end Videolib.Internal.Encoders.AVC_Card_Sessions;
