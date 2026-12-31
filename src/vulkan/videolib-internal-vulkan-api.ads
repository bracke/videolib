with Interfaces;
with Interfaces.C;
with System;

--  The parts of Vulkan that videolib calls: constants, structures and entry points as the interface's registry defines
--  them (docs/STANDARDS.md). Names follow the registry without its prefixes: Video_Decode_Info is VkVideoDecodeInfoKHR,
--  a pointer is a System.Address and has no "p" before its name. Structures state their kind by default, and everything
--  else is zero. A Std_ structure is one of the video codec headers; its flags are the constants before it.
package Videolib.Internal.Vulkan.API is

   use Interfaces;

   --  A buffer, image, video session or other object that is no pointer; 0 is none.
   subtype Handle is Unsigned_64;
   subtype Result_Code is Integer_32;

   Success : constant Result_Code := 0;
   Not_Ready : constant Result_Code := 1;
   Timeout : constant Result_Code := 2 ** 1;
   Incomplete : constant Result_Code := 5;
   Error_Device_Lost : constant Result_Code := -4;
   Error_Out_Of_Host_Memory : constant Result_Code := -1;
   Error_Out_Of_Device_Memory : constant Result_Code := -2;
   Error_Incompatible_Driver : constant Result_Code := -9;
   Error_Extension_Not_Present : constant Result_Code := -7;
   Error_Video_Profile_Operation_Not_Supported : constant Result_Code := -1_000_023_002;
   Error_Video_Profile_Format_Not_Supported : constant Result_Code := -1_000_023_003;
   Error_Video_Picture_Layout_Not_Supported : constant Result_Code := -1_000_023_001;
   Error_Video_Profile_Codec_Not_Supported : constant Result_Code := -1_000_023_004;
   Physical_Device_Type_Integrated_Gpu : constant Unsigned_32 := 1;
   Physical_Device_Type_Discrete_Gpu : constant Unsigned_32 := 2;
   Physical_Device_Type_Cpu : constant Unsigned_32 := 4;
   Queue_Graphics : constant Unsigned_32 := 1;
   Queue_Compute : constant Unsigned_32 := 2 ** 1;
   Queue_Transfer : constant Unsigned_32 := 2 ** 2;
   Queue_Video_Decode : constant Unsigned_32 := 2 ** 5;
   Video_Codec_Operation_Decode_H264 : constant Unsigned_32 := 1;
   Video_Codec_Operation_Decode_Vp9 : constant Unsigned_32 := 2 ** 3;
   Video_Chroma_Subsampling_Monochrome : constant Unsigned_32 := 1;
   Video_Chroma_Subsampling_420 : constant Unsigned_32 := 2 ** 1;
   Video_Chroma_Subsampling_422 : constant Unsigned_32 := 2 ** 2;
   Video_Chroma_Subsampling_444 : constant Unsigned_32 := 2 ** 3;
   Video_Component_Bit_Depth_8 : constant Unsigned_32 := 1;
   Video_Component_Bit_Depth_10 : constant Unsigned_32 := 2 ** 2;
   Video_Component_Bit_Depth_12 : constant Unsigned_32 := 2 ** 4;
   Video_Capability_Separate_Reference_Images : constant Unsigned_32 := 2 ** 1;
   Video_Decode_Capability_Dpb_And_Output_Coincide : constant Unsigned_32 := 1;
   Video_Decode_Capability_Dpb_And_Output_Distinct : constant Unsigned_32 := 2 ** 1;
   Video_Decode_H264_Picture_Layout_Progressive : constant Unsigned_32 := 0;
   Video_Decode_H264_Picture_Layout_Interlaced_Interleaved_Lines : constant Unsigned_32 := 1;
   Video_Decode_H264_Picture_Layout_Interlaced_Separate_Planes : constant Unsigned_32 := 2 ** 1;
   Video_Coding_Control_Reset : constant Unsigned_32 := 1;
   Video_Decode_Usage_Default : constant Unsigned_32 := 0;
   Image_Usage_Transfer_Src : constant Unsigned_32 := 1;
   Image_Usage_Sampled : constant Unsigned_32 := 2 ** 2;
   Image_Usage_Storage : constant Unsigned_32 := 2 ** 3;
   Image_Usage_Video_Decode_Dst : constant Unsigned_32 := 2 ** 10;
   Image_Usage_Video_Decode_Dpb : constant Unsigned_32 := 2 ** 12;
   Image_Create_Mutable_Format : constant Unsigned_32 := 2 ** 3;
   Image_Create_Extended_Usage : constant Unsigned_32 := 2 ** 8;
   Image_Type_2d : constant Unsigned_32 := 1;
   Image_Tiling_Optimal : constant Unsigned_32 := 0;
   Image_View_Type_2d : constant Unsigned_32 := 1;
   Image_View_Type_2d_Array : constant Unsigned_32 := 5;
   Sample_Count_1 : constant Unsigned_32 := 1;
   Sharing_Mode_Exclusive : constant Unsigned_32 := 0;
   Sharing_Mode_Concurrent : constant Unsigned_32 := 1;
   Image_Layout_Undefined : constant Unsigned_32 := 0;
   Image_Layout_General : constant Unsigned_32 := 1;
   Image_Layout_Transfer_Src_Optimal : constant Unsigned_32 := 6;
   Image_Layout_Shader_Read_Only_Optimal : constant Unsigned_32 := 5;
   Image_Layout_Video_Decode_Dst : constant Unsigned_32 := 1_000_024_000;
   Image_Layout_Video_Decode_Dpb : constant Unsigned_32 := 1_000_024_002;
   Image_Aspect_Color : constant Unsigned_32 := 1;
   Image_Aspect_Plane_0 : constant Unsigned_32 := 2 ** 4;
   Image_Aspect_Plane_1 : constant Unsigned_32 := 2 ** 5;
   Format_R8_Unorm : constant Unsigned_32 := 9;
   Format_R8g8_Unorm : constant Unsigned_32 := 16;
   Format_R16_Unorm : constant Unsigned_32 := 70;
   Format_R16g16_Unorm : constant Unsigned_32 := 77;
   Format_R8g8b8a8_Unorm : constant Unsigned_32 := 37;
   Format_G8_B8r8_2plane_420_Unorm : constant Unsigned_32 := 1_000_156_003;
   Format_G10x6_B10x6r10x6_2plane_420_Unorm_3pack16 : constant Unsigned_32 := 1_000_156_013;
   Format_G12x4_B12x4r12x4_2plane_420_Unorm_3pack16 : constant Unsigned_32 := 1_000_156_023;
   Buffer_Usage_Transfer_Dst : constant Unsigned_32 := 2 ** 1;
   Buffer_Usage_Storage_Buffer : constant Unsigned_32 := 2 ** 5;
   Buffer_Usage_Video_Decode_Src : constant Unsigned_32 := 2 ** 13;
   Buffer_Create_Video_Profile_Independent : constant Unsigned_32 := 2 ** 6;
   Image_Create_Video_Profile_Independent : constant Unsigned_32 := 2 ** 20;
   Memory_Property_Device_Local : constant Unsigned_32 := 1;
   Memory_Property_Host_Visible : constant Unsigned_32 := 2 ** 1;
   Memory_Property_Host_Coherent : constant Unsigned_32 := 2 ** 2;
   Memory_Property_Host_Cached : constant Unsigned_32 := 2 ** 3;
   Command_Pool_Create_Reset_Command_Buffer : constant Unsigned_32 := 2 ** 1;
   Command_Buffer_Level_Primary : constant Unsigned_32 := 0;
   Command_Buffer_Usage_One_Time_Submit : constant Unsigned_32 := 1;
   Semaphore_Type_Timeline : constant Unsigned_32 := 1;
   Fence_Create_Signaled : constant Unsigned_32 := 1;
   Pipeline_Stage_2_None : constant Unsigned_64 := 0;
   Pipeline_Stage_2_All_Commands : constant Unsigned_64 := 2 ** 16;
   Pipeline_Stage_2_Video_Decode : constant Unsigned_64 := 2 ** 26;
   Pipeline_Stage_2_All_Transfer : constant Unsigned_64 := 2 ** 12;
   Pipeline_Stage_2_Compute_Shader : constant Unsigned_64 := 2 ** 11;
   Pipeline_Stage_2_Host : constant Unsigned_64 := 2 ** 14;
   Access_2_None : constant Unsigned_64 := 0;
   Access_2_Video_Decode_Read : constant Unsigned_64 := 2 ** 35;
   Access_2_Video_Decode_Write : constant Unsigned_64 := 2 ** 36;
   Access_2_Transfer_Read : constant Unsigned_64 := 2 ** 11;
   Access_2_Transfer_Write : constant Unsigned_64 := 2 ** 12;
   Access_2_Shader_Storage_Read : constant Unsigned_64 := 2 ** 33;
   Access_2_Shader_Storage_Write : constant Unsigned_64 := 2 ** 34;
   Access_2_Shader_Sampled_Read : constant Unsigned_64 := 2 ** 32;
   Access_2_Host_Read : constant Unsigned_64 := 2 ** 13;
   Access_2_Memory_Read : constant Unsigned_64 := 2 ** 15;
   Access_2_Memory_Write : constant Unsigned_64 := 2 ** 16;
   Query_Type_Result_Status_Only : constant Unsigned_32 := 1_000_023_000;
   Query_Result_With_Status : constant Unsigned_32 := 2 ** 4;
   Query_Result_Wait : constant Unsigned_32 := 2 ** 1;
   Query_Result_Status_Complete : constant Unsigned_32 := 1;
   Query_Result_Status_Error : constant Unsigned_32 := -1;
   Descriptor_Type_Sampled_Image : constant Unsigned_32 := 2;
   Descriptor_Type_Storage_Image : constant Unsigned_32 := 3;
   Descriptor_Type_Storage_Buffer : constant Unsigned_32 := 7;
   Shader_Stage_Compute : constant Unsigned_32 := 2 ** 5;
   Pipeline_Bind_Point_Compute : constant Unsigned_32 := 1;
   Debug_Utils_Message_Severity_Warning : constant Unsigned_32 := 2 ** 8;
   Debug_Utils_Message_Severity_Error : constant Unsigned_32 := 2 ** 12;
   Debug_Utils_Message_Type_General : constant Unsigned_32 := 1;
   Debug_Utils_Message_Type_Validation : constant Unsigned_32 := 2 ** 1;
   Image_Usage_Transfer_Dst : constant Unsigned_32 := 2 ** 1;
   Image_Layout_Transfer_Dst_Optimal : constant Unsigned_32 := 7;
   Buffer_Usage_Transfer_Src : constant Unsigned_32 := 1;
   External_Memory_Handle_Type_Opaque_Fd : constant Unsigned_32 := 1;
   External_Memory_Handle_Type_Opaque_Win32 : constant Unsigned_32 := 2;
   External_Semaphore_Handle_Type_Opaque_Fd : constant Unsigned_32 := 1;
   External_Semaphore_Handle_Type_Opaque_Win32 : constant Unsigned_32 := 2;
   External_Memory_Feature_Exportable : constant Unsigned_32 := 2 ** 1;
   External_Semaphore_Feature_Exportable : constant Unsigned_32 := 1;
   External_Memory_Feature_Dedicated_Only : constant Unsigned_32 := 1;
   Queue_Video_Encode : constant Unsigned_32 := 2 ** 6;
   Video_Codec_Operation_Encode_H264 : constant Unsigned_32 := 2 ** 16;
   Image_Usage_Video_Encode_Src : constant Unsigned_32 := 2 ** 14;
   Image_Usage_Video_Encode_Dpb : constant Unsigned_32 := 2 ** 15;
   Image_Layout_Video_Encode_Src : constant Unsigned_32 := 1_000_299_001;
   Image_Layout_Video_Encode_Dpb : constant Unsigned_32 := 1_000_299_002;
   Buffer_Usage_Video_Encode_Dst : constant Unsigned_32 := 2 ** 15;
   Pipeline_Stage_2_Video_Encode : constant Unsigned_64 := 2 ** 27;
   Access_2_Video_Encode_Read : constant Unsigned_64 := 2 ** 37;
   Access_2_Video_Encode_Write : constant Unsigned_64 := 2 ** 38;
   Query_Type_Video_Encode_Feedback : constant Unsigned_32 := 1_000_299_000;
   Video_Encode_Feedback_Bitstream_Buffer_Offset : constant Unsigned_32 := 1;
   Video_Encode_Feedback_Bitstream_Bytes_Written : constant Unsigned_32 := 2 ** 1;
   Video_Encode_Rate_Control_Mode_Disabled : constant Unsigned_32 := 1;
   Video_Encode_Rate_Control_Mode_Cbr : constant Unsigned_32 := 2 ** 1;
   Video_Encode_Rate_Control_Mode_Vbr : constant Unsigned_32 := 2 ** 2;
   Video_Coding_Control_Encode_Rate_Control : constant Unsigned_32 := 2 ** 1;
   Video_Coding_Control_Encode_Quality_Level : constant Unsigned_32 := 2 ** 2;
   Video_Encode_Tuning_Mode_Default : constant Unsigned_32 := 0;
   Video_Encode_Tuning_Mode_High_Quality : constant Unsigned_32 := 1;
   Video_Encode_Usage_Recording : constant Unsigned_32 := 2 ** 2;
   Video_Encode_Content_Default : constant Unsigned_32 := 0;
   Video_Encode_H264_Rate_Control_Regular_Gop : constant Unsigned_32 := 2 ** 1;
   Video_Encode_H264_Rate_Control_Reference_Pattern_Flat : constant Unsigned_32 := 2 ** 2;
   Video_Encode_H264_Capability_Hrd_Compliance : constant Unsigned_32 := 1;
   Video_Encode_H264_Std_Transform_8x8_Mode_Flag_Set : constant Unsigned_32 := 2 ** 9;
   Video_Encode_H264_Std_Entropy_Coding_Mode_Flag_Set : constant Unsigned_32 := 2 ** 12;
   Video_Encode_H264_Std_Deblocking_Filter_Enabled : constant Unsigned_32 := 2 ** 16;

   type Extent2_D is record
      Width  : Unsigned_32 := 0;
      Height : Unsigned_32 := 0;
   end record with Convention => C;

   type Extent3_D is record
      Width  : Unsigned_32 := 0;
      Height : Unsigned_32 := 0;
      Depth  : Unsigned_32 := 0;
   end record with Convention => C;

   type Offset2_D is record
      X : Integer_32 := 0;
      Y : Integer_32 := 0;
   end record with Convention => C;

   type Offset3_D is record
      X : Integer_32 := 0;
      Y : Integer_32 := 0;
      Z : Integer_32 := 0;
   end record with Convention => C;

   type Application_Info is record
      Structure_Type      : Unsigned_32 := 0;
      Next                : System.Address := System.Null_Address;
      Application_Name    : System.Address := System.Null_Address;
      Application_Version : Unsigned_32 := 0;
      Engine_Name         : System.Address := System.Null_Address;
      Engine_Version      : Unsigned_32 := 0;
      Api_Version         : Unsigned_32 := 0;
   end record with Convention => C;

   type Instance_Create_Info is record
      Structure_Type          : Unsigned_32 := 1;
      Next                    : System.Address := System.Null_Address;
      Flags                   : Unsigned_32 := 0;
      Application_Info        : System.Address := System.Null_Address;
      Enabled_Layer_Count     : Unsigned_32 := 0;
      Enabled_Layer_Names     : System.Address := System.Null_Address;
      Enabled_Extension_Count : Unsigned_32 := 0;
      Enabled_Extension_Names : System.Address := System.Null_Address;
   end record with Convention => C;

   type Debug_Utils_Messenger_Create_Info is record
      Structure_Type    : Unsigned_32 := 1_000_128_004;
      Next              : System.Address := System.Null_Address;
      Flags             : Unsigned_32 := 0;
      Message_Severity  : Unsigned_32 := 0;
      Message_Type      : Unsigned_32 := 0;
      Pfn_User_Callback : System.Address := System.Null_Address;
      User_Data         : System.Address := System.Null_Address;
   end record with Convention => C;

   type Debug_Utils_Messenger_Callback_Data is record
      Structure_Type      : Unsigned_32 := 1_000_128_003;
      Next                : System.Address := System.Null_Address;
      Flags               : Unsigned_32 := 0;
      Message_Id_Name     : System.Address := System.Null_Address;
      Message_Id_Number   : Integer_32 := 0;
      Message             : System.Address := System.Null_Address;
      Queue_Label_Count   : Unsigned_32 := 0;
      Queue_Labels        : System.Address := System.Null_Address;
      Cmd_Buf_Label_Count : Unsigned_32 := 0;
      Cmd_Buf_Labels      : System.Address := System.Null_Address;
      Object_Count        : Unsigned_32 := 0;
      Objects             : System.Address := System.Null_Address;
   end record with Convention => C;

   type Unsigned_8_256 is array (0 .. 255) of Unsigned_8 with Convention => C;
   type Layer_Properties is record
      Layer_Name             : Unsigned_8_256 := [others => 0];
      Spec_Version           : Unsigned_32 := 0;
      Implementation_Version : Unsigned_32 := 0;
      Description            : Unsigned_8_256 := [others => 0];
   end record with Convention => C;

   type Unsigned_32_3 is array (0 .. 2) of Unsigned_32 with Convention => C;
   type Unsigned_32_2 is array (0 .. 1) of Unsigned_32 with Convention => C;
   type IEEE_Float_32_2 is array (0 .. 1) of IEEE_Float_32 with Convention => C;
   type Physical_Device_Limits is record
      Max_Image_Dimension1_D                                : Unsigned_32 := 0;
      Max_Image_Dimension2_D                                : Unsigned_32 := 0;
      Max_Image_Dimension3_D                                : Unsigned_32 := 0;
      Max_Image_Dimension_Cube                              : Unsigned_32 := 0;
      Max_Image_Array_Layers                                : Unsigned_32 := 0;
      Max_Texel_Buffer_Elements                             : Unsigned_32 := 0;
      Max_Uniform_Buffer_Range                              : Unsigned_32 := 0;
      Max_Storage_Buffer_Range                              : Unsigned_32 := 0;
      Max_Push_Constants_Size                               : Unsigned_32 := 0;
      Max_Memory_Allocation_Count                           : Unsigned_32 := 0;
      Max_Sampler_Allocation_Count                          : Unsigned_32 := 0;
      Buffer_Image_Granularity                              : Unsigned_64 := 0;
      Sparse_Address_Space_Size                             : Unsigned_64 := 0;
      Max_Bound_Descriptor_Sets                             : Unsigned_32 := 0;
      Max_Per_Stage_Descriptor_Samplers                     : Unsigned_32 := 0;
      Max_Per_Stage_Descriptor_Uniform_Buffers              : Unsigned_32 := 0;
      Max_Per_Stage_Descriptor_Storage_Buffers              : Unsigned_32 := 0;
      Max_Per_Stage_Descriptor_Sampled_Images               : Unsigned_32 := 0;
      Max_Per_Stage_Descriptor_Storage_Images               : Unsigned_32 := 0;
      Max_Per_Stage_Descriptor_Input_Attachments            : Unsigned_32 := 0;
      Max_Per_Stage_Resources                               : Unsigned_32 := 0;
      Max_Descriptor_Set_Samplers                           : Unsigned_32 := 0;
      Max_Descriptor_Set_Uniform_Buffers                    : Unsigned_32 := 0;
      Max_Descriptor_Set_Uniform_Buffers_Dynamic            : Unsigned_32 := 0;
      Max_Descriptor_Set_Storage_Buffers                    : Unsigned_32 := 0;
      Max_Descriptor_Set_Storage_Buffers_Dynamic            : Unsigned_32 := 0;
      Max_Descriptor_Set_Sampled_Images                     : Unsigned_32 := 0;
      Max_Descriptor_Set_Storage_Images                     : Unsigned_32 := 0;
      Max_Descriptor_Set_Input_Attachments                  : Unsigned_32 := 0;
      Max_Vertex_Input_Attributes                           : Unsigned_32 := 0;
      Max_Vertex_Input_Bindings                             : Unsigned_32 := 0;
      Max_Vertex_Input_Attribute_Offset                     : Unsigned_32 := 0;
      Max_Vertex_Input_Binding_Stride                       : Unsigned_32 := 0;
      Max_Vertex_Output_Components                          : Unsigned_32 := 0;
      Max_Tessellation_Generation_Level                     : Unsigned_32 := 0;
      Max_Tessellation_Patch_Size                           : Unsigned_32 := 0;
      Max_Tessellation_Control_Per_Vertex_Input_Components  : Unsigned_32 := 0;
      Max_Tessellation_Control_Per_Vertex_Output_Components : Unsigned_32 := 0;
      Max_Tessellation_Control_Per_Patch_Output_Components  : Unsigned_32 := 0;
      Max_Tessellation_Control_Total_Output_Components      : Unsigned_32 := 0;
      Max_Tessellation_Evaluation_Input_Components          : Unsigned_32 := 0;
      Max_Tessellation_Evaluation_Output_Components         : Unsigned_32 := 0;
      Max_Geometry_Shader_Invocations                       : Unsigned_32 := 0;
      Max_Geometry_Input_Components                         : Unsigned_32 := 0;
      Max_Geometry_Output_Components                        : Unsigned_32 := 0;
      Max_Geometry_Output_Vertices                          : Unsigned_32 := 0;
      Max_Geometry_Total_Output_Components                  : Unsigned_32 := 0;
      Max_Fragment_Input_Components                         : Unsigned_32 := 0;
      Max_Fragment_Output_Attachments                       : Unsigned_32 := 0;
      Max_Fragment_Dual_Src_Attachments                     : Unsigned_32 := 0;
      Max_Fragment_Combined_Output_Resources                : Unsigned_32 := 0;
      Max_Compute_Shared_Memory_Size                        : Unsigned_32 := 0;
      Max_Compute_Work_Group_Count                          : Unsigned_32_3 := [others => 0];
      Max_Compute_Work_Group_Invocations                    : Unsigned_32 := 0;
      Max_Compute_Work_Group_Size                           : Unsigned_32_3 := [others => 0];
      Sub_Pixel_Precision_Bits                              : Unsigned_32 := 0;
      Sub_Texel_Precision_Bits                              : Unsigned_32 := 0;
      Mipmap_Precision_Bits                                 : Unsigned_32 := 0;
      Max_Draw_Indexed_Index_Value                          : Unsigned_32 := 0;
      Max_Draw_Indirect_Count                               : Unsigned_32 := 0;
      Max_Sampler_Lod_Bias                                  : IEEE_Float_32 := 0.0;
      Max_Sampler_Anisotropy                                : IEEE_Float_32 := 0.0;
      Max_Viewports                                         : Unsigned_32 := 0;
      Max_Viewport_Dimensions                               : Unsigned_32_2 := [others => 0];
      Viewport_Bounds_Range                                 : IEEE_Float_32_2 := [others => 0.0];
      Viewport_Sub_Pixel_Bits                               : Unsigned_32 := 0;
      Min_Memory_Map_Alignment                              : Interfaces.C.size_t := 0;
      Min_Texel_Buffer_Offset_Alignment                     : Unsigned_64 := 0;
      Min_Uniform_Buffer_Offset_Alignment                   : Unsigned_64 := 0;
      Min_Storage_Buffer_Offset_Alignment                   : Unsigned_64 := 0;
      Min_Texel_Offset                                      : Integer_32 := 0;
      Max_Texel_Offset                                      : Unsigned_32 := 0;
      Min_Texel_Gather_Offset                               : Integer_32 := 0;
      Max_Texel_Gather_Offset                               : Unsigned_32 := 0;
      Min_Interpolation_Offset                              : IEEE_Float_32 := 0.0;
      Max_Interpolation_Offset                              : IEEE_Float_32 := 0.0;
      Sub_Pixel_Interpolation_Offset_Bits                   : Unsigned_32 := 0;
      Max_Framebuffer_Width                                 : Unsigned_32 := 0;
      Max_Framebuffer_Height                                : Unsigned_32 := 0;
      Max_Framebuffer_Layers                                : Unsigned_32 := 0;
      Framebuffer_Color_Sample_Counts                       : Unsigned_32 := 0;
      Framebuffer_Depth_Sample_Counts                       : Unsigned_32 := 0;
      Framebuffer_Stencil_Sample_Counts                     : Unsigned_32 := 0;
      Framebuffer_No_Attachments_Sample_Counts              : Unsigned_32 := 0;
      Max_Color_Attachments                                 : Unsigned_32 := 0;
      Sampled_Image_Color_Sample_Counts                     : Unsigned_32 := 0;
      Sampled_Image_Integer_Sample_Counts                   : Unsigned_32 := 0;
      Sampled_Image_Depth_Sample_Counts                     : Unsigned_32 := 0;
      Sampled_Image_Stencil_Sample_Counts                   : Unsigned_32 := 0;
      Storage_Image_Sample_Counts                           : Unsigned_32 := 0;
      Max_Sample_Mask_Words                                 : Unsigned_32 := 0;
      Timestamp_Compute_And_Graphics                        : Unsigned_32 := 0;
      Timestamp_Period                                      : IEEE_Float_32 := 0.0;
      Max_Clip_Distances                                    : Unsigned_32 := 0;
      Max_Cull_Distances                                    : Unsigned_32 := 0;
      Max_Combined_Clip_And_Cull_Distances                  : Unsigned_32 := 0;
      Discrete_Queue_Priorities                             : Unsigned_32 := 0;
      Point_Size_Range                                      : IEEE_Float_32_2 := [others => 0.0];
      Line_Width_Range                                      : IEEE_Float_32_2 := [others => 0.0];
      Point_Size_Granularity                                : IEEE_Float_32 := 0.0;
      Line_Width_Granularity                                : IEEE_Float_32 := 0.0;
      Strict_Lines                                          : Unsigned_32 := 0;
      Standard_Sample_Locations                             : Unsigned_32 := 0;
      Optimal_Buffer_Copy_Offset_Alignment                  : Unsigned_64 := 0;
      Optimal_Buffer_Copy_Row_Pitch_Alignment               : Unsigned_64 := 0;
      Non_Coherent_Atom_Size                                : Unsigned_64 := 0;
   end record with Convention => C;

   type Physical_Device_Sparse_Properties is record
      Residency_Standard2_D_Block_Shape             : Unsigned_32 := 0;
      Residency_Standard2_D_Multisample_Block_Shape : Unsigned_32 := 0;
      Residency_Standard3_D_Block_Shape             : Unsigned_32 := 0;
      Residency_Aligned_Mip_Size                    : Unsigned_32 := 0;
      Residency_Non_Resident_Strict                 : Unsigned_32 := 0;
   end record with Convention => C;

   type Unsigned_8_16 is array (0 .. 15) of Unsigned_8 with Convention => C;
   type Physical_Device_Properties is record
      Api_Version         : Unsigned_32 := 0;
      Driver_Version      : Unsigned_32 := 0;
      Vendor_ID           : Unsigned_32 := 0;
      Device_ID           : Unsigned_32 := 0;
      Device_Type         : Unsigned_32 := 0;
      Device_Name         : Unsigned_8_256 := [others => 0];
      Pipeline_Cache_UUID : Unsigned_8_16 := [others => 0];
      Limits              : Physical_Device_Limits;
      Sparse_Properties   : Physical_Device_Sparse_Properties;
   end record with Convention => C;

   type Conformance_Version is record
      Major    : Unsigned_8 := 0;
      Minor    : Unsigned_8 := 0;
      Subminor : Unsigned_8 := 0;
      Patch    : Unsigned_8 := 0;
   end record with Convention => C;

   type Physical_Device_Driver_Properties is record
      Structure_Type          : Unsigned_32 := 1_000_196_000;
      Next                    : System.Address := System.Null_Address;
      Driver_ID               : Unsigned_32 := 0;
      Driver_Name             : Unsigned_8_256 := [others => 0];
      Driver_Info             : Unsigned_8_256 := [others => 0];
      Own_Conformance_Version : Conformance_Version;
   end record with Convention => C;

   type Physical_Device_Properties2 is record
      Structure_Type : Unsigned_32 := 1_000_059_001;
      Next           : System.Address := System.Null_Address;
      Properties     : Physical_Device_Properties;
   end record with Convention => C;

   type Extension_Properties is record
      Extension_Name : Unsigned_8_256 := [others => 0];
      Spec_Version   : Unsigned_32 := 0;
   end record with Convention => C;

   type Queue_Family_Properties is record
      Queue_Flags                    : Unsigned_32 := 0;
      Queue_Count                    : Unsigned_32 := 0;
      Timestamp_Valid_Bits           : Unsigned_32 := 0;
      Min_Image_Transfer_Granularity : Extent3_D;
   end record with Convention => C;

   type Queue_Family_Properties2 is record
      Structure_Type              : Unsigned_32 := 1_000_059_005;
      Next                        : System.Address := System.Null_Address;
      Own_Queue_Family_Properties : Queue_Family_Properties;
   end record with Convention => C;

   type Queue_Family_Video_Properties is record
      Structure_Type         : Unsigned_32 := 1_000_023_012;
      Next                   : System.Address := System.Null_Address;
      Video_Codec_Operations : Unsigned_32 := 0;
   end record with Convention => C;

   type Queue_Family_Query_Result_Status_Properties is record
      Structure_Type              : Unsigned_32 := 1_000_023_016;
      Next                        : System.Address := System.Null_Address;
      Query_Result_Status_Support : Unsigned_32 := 0;
   end record with Convention => C;

   type Memory_Type is record
      Property_Flags : Unsigned_32 := 0;
      Heap_Index     : Unsigned_32 := 0;
   end record with Convention => C;

   type Memory_Heap is record
      Size  : Unsigned_64 := 0;
      Flags : Unsigned_32 := 0;
   end record with Convention => C;

   type Memory_Type_32 is array (0 .. 31) of Memory_Type with Convention => C;
   type Memory_Heap_16 is array (0 .. 15) of Memory_Heap with Convention => C;
   type Physical_Device_Memory_Properties is record
      Memory_Type_Count : Unsigned_32 := 0;
      Memory_Types      : Memory_Type_32 := [others => <>];
      Memory_Heap_Count : Unsigned_32 := 0;
      Memory_Heaps      : Memory_Heap_16 := [others => <>];
   end record with Convention => C;

   type Physical_Device_Features is record
      Robust_Buffer_Access                         : Unsigned_32 := 0;
      Full_Draw_Index_Uint32                       : Unsigned_32 := 0;
      Image_Cube_Array                             : Unsigned_32 := 0;
      Independent_Blend                            : Unsigned_32 := 0;
      Geometry_Shader                              : Unsigned_32 := 0;
      Tessellation_Shader                          : Unsigned_32 := 0;
      Sample_Rate_Shading                          : Unsigned_32 := 0;
      Dual_Src_Blend                               : Unsigned_32 := 0;
      Logic_Op                                     : Unsigned_32 := 0;
      Multi_Draw_Indirect                          : Unsigned_32 := 0;
      Draw_Indirect_First_Instance                 : Unsigned_32 := 0;
      Depth_Clamp                                  : Unsigned_32 := 0;
      Depth_Bias_Clamp                             : Unsigned_32 := 0;
      Fill_Mode_Non_Solid                          : Unsigned_32 := 0;
      Depth_Bounds                                 : Unsigned_32 := 0;
      Wide_Lines                                   : Unsigned_32 := 0;
      Large_Points                                 : Unsigned_32 := 0;
      Alpha_To_One                                 : Unsigned_32 := 0;
      Multi_Viewport                               : Unsigned_32 := 0;
      Sampler_Anisotropy                           : Unsigned_32 := 0;
      Texture_Compression_ETC2                     : Unsigned_32 := 0;
      Texture_Compression_ASTC_LDR                 : Unsigned_32 := 0;
      Texture_Compression_BC                       : Unsigned_32 := 0;
      Occlusion_Query_Precise                      : Unsigned_32 := 0;
      Pipeline_Statistics_Query                    : Unsigned_32 := 0;
      Vertex_Pipeline_Stores_And_Atomics           : Unsigned_32 := 0;
      Fragment_Stores_And_Atomics                  : Unsigned_32 := 0;
      Shader_Tessellation_And_Geometry_Point_Size  : Unsigned_32 := 0;
      Shader_Image_Gather_Extended                 : Unsigned_32 := 0;
      Shader_Storage_Image_Extended_Formats        : Unsigned_32 := 0;
      Shader_Storage_Image_Multisample             : Unsigned_32 := 0;
      Shader_Storage_Image_Read_Without_Format     : Unsigned_32 := 0;
      Shader_Storage_Image_Write_Without_Format    : Unsigned_32 := 0;
      Shader_Uniform_Buffer_Array_Dynamic_Indexing : Unsigned_32 := 0;
      Shader_Sampled_Image_Array_Dynamic_Indexing  : Unsigned_32 := 0;
      Shader_Storage_Buffer_Array_Dynamic_Indexing : Unsigned_32 := 0;
      Shader_Storage_Image_Array_Dynamic_Indexing  : Unsigned_32 := 0;
      Shader_Clip_Distance                         : Unsigned_32 := 0;
      Shader_Cull_Distance                         : Unsigned_32 := 0;
      Shader_Float64                               : Unsigned_32 := 0;
      Shader_Int64                                 : Unsigned_32 := 0;
      Shader_Int16                                 : Unsigned_32 := 0;
      Shader_Resource_Residency                    : Unsigned_32 := 0;
      Shader_Resource_Min_Lod                      : Unsigned_32 := 0;
      Sparse_Binding                               : Unsigned_32 := 0;
      Sparse_Residency_Buffer                      : Unsigned_32 := 0;
      Sparse_Residency_Image2_D                    : Unsigned_32 := 0;
      Sparse_Residency_Image3_D                    : Unsigned_32 := 0;
      Sparse_Residency2_Samples                    : Unsigned_32 := 0;
      Sparse_Residency4_Samples                    : Unsigned_32 := 0;
      Sparse_Residency8_Samples                    : Unsigned_32 := 0;
      Sparse_Residency16_Samples                   : Unsigned_32 := 0;
      Sparse_Residency_Aliased                     : Unsigned_32 := 0;
      Variable_Multisample_Rate                    : Unsigned_32 := 0;
      Inherited_Queries                            : Unsigned_32 := 0;
   end record with Convention => C;

   type Physical_Device_Features2 is record
      Structure_Type : Unsigned_32 := 1_000_059_000;
      Next           : System.Address := System.Null_Address;
      Features       : Physical_Device_Features;
   end record with Convention => C;

   type Physical_Device_Synchronization2_Features is record
      Structure_Type   : Unsigned_32 := 1_000_314_007;
      Next             : System.Address := System.Null_Address;
      Synchronization2 : Unsigned_32 := 0;
   end record with Convention => C;

   type Physical_Device_Timeline_Semaphore_Features is record
      Structure_Type     : Unsigned_32 := 1_000_207_000;
      Next               : System.Address := System.Null_Address;
      Timeline_Semaphore : Unsigned_32 := 0;
   end record with Convention => C;

   type Physical_Device_Video_Maintenance1_Features is record
      Structure_Type     : Unsigned_32 := 1_000_515_000;
      Next               : System.Address := System.Null_Address;
      Video_Maintenance1 : Unsigned_32 := 0;
   end record with Convention => C;

   type Device_Queue_Create_Info is record
      Structure_Type     : Unsigned_32 := 2;
      Next               : System.Address := System.Null_Address;
      Flags              : Unsigned_32 := 0;
      Queue_Family_Index : Unsigned_32 := 0;
      Queue_Count        : Unsigned_32 := 0;
      Queue_Priorities   : System.Address := System.Null_Address;
   end record with Convention => C;

   type Device_Create_Info is record
      Structure_Type          : Unsigned_32 := 3;
      Next                    : System.Address := System.Null_Address;
      Flags                   : Unsigned_32 := 0;
      Queue_Create_Info_Count : Unsigned_32 := 0;
      Queue_Create_Infos      : System.Address := System.Null_Address;
      Enabled_Layer_Count     : Unsigned_32 := 0;
      Enabled_Layer_Names     : System.Address := System.Null_Address;
      Enabled_Extension_Count : Unsigned_32 := 0;
      Enabled_Extension_Names : System.Address := System.Null_Address;
      Enabled_Features        : System.Address := System.Null_Address;
   end record with Convention => C;

   type Video_Profile_Info is record
      Structure_Type        : Unsigned_32 := 1_000_023_000;
      Next                  : System.Address := System.Null_Address;
      Video_Codec_Operation : Unsigned_32 := 0;
      Chroma_Subsampling    : Unsigned_32 := 0;
      Luma_Bit_Depth        : Unsigned_32 := 0;
      Chroma_Bit_Depth      : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Profile_List_Info is record
      Structure_Type : Unsigned_32 := 1_000_023_013;
      Next           : System.Address := System.Null_Address;
      Profile_Count  : Unsigned_32 := 0;
      Profiles       : System.Address := System.Null_Address;
   end record with Convention => C;

   type Video_Capabilities is record
      Structure_Type                        : Unsigned_32 := 1_000_023_001;
      Next                                  : System.Address := System.Null_Address;
      Flags                                 : Unsigned_32 := 0;
      Min_Bitstream_Buffer_Offset_Alignment : Unsigned_64 := 0;
      Min_Bitstream_Buffer_Size_Alignment   : Unsigned_64 := 0;
      Picture_Access_Granularity            : Extent2_D;
      Min_Coded_Extent                      : Extent2_D;
      Max_Coded_Extent                      : Extent2_D;
      Max_Dpb_Slots                         : Unsigned_32 := 0;
      Max_Active_Reference_Pictures         : Unsigned_32 := 0;
      Std_Header_Version                    : Extension_Properties;
   end record with Convention => C;

   type Video_Decode_Capabilities is record
      Structure_Type : Unsigned_32 := 1_000_024_001;
      Next           : System.Address := System.Null_Address;
      Flags          : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Decode_Usage_Info is record
      Structure_Type    : Unsigned_32 := 1_000_024_002;
      Next              : System.Address := System.Null_Address;
      Video_Usage_Hints : Unsigned_32 := 0;
   end record with Convention => C;

   type Physical_Device_Video_Format_Info is record
      Structure_Type : Unsigned_32 := 1_000_023_014;
      Next           : System.Address := System.Null_Address;
      Image_Usage    : Unsigned_32 := 0;
   end record with Convention => C;

   type Component_Mapping is record
      R : Unsigned_32 := 0;
      G : Unsigned_32 := 0;
      B : Unsigned_32 := 0;
      A : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Format_Properties is record
      Structure_Type        : Unsigned_32 := 1_000_023_015;
      Next                  : System.Address := System.Null_Address;
      Format                : Unsigned_32 := 0;
      Own_Component_Mapping : Component_Mapping;
      Image_Create_Flags    : Unsigned_32 := 0;
      Image_Type            : Unsigned_32 := 0;
      Image_Tiling          : Unsigned_32 := 0;
      Image_Usage_Flags     : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Session_Create_Info is record
      Structure_Type                : Unsigned_32 := 1_000_023_005;
      Next                          : System.Address := System.Null_Address;
      Queue_Family_Index            : Unsigned_32 := 0;
      Flags                         : Unsigned_32 := 0;
      Video_Profile                 : System.Address := System.Null_Address;
      Picture_Format                : Unsigned_32 := 0;
      Max_Coded_Extent              : Extent2_D;
      Reference_Picture_Format      : Unsigned_32 := 0;
      Max_Dpb_Slots                 : Unsigned_32 := 0;
      Max_Active_Reference_Pictures : Unsigned_32 := 0;
      Std_Header_Version            : System.Address := System.Null_Address;
   end record with Convention => C;

   type Memory_Requirements is record
      Size             : Unsigned_64 := 0;
      Alignment        : Unsigned_64 := 0;
      Memory_Type_Bits : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Session_Memory_Requirements is record
      Structure_Type          : Unsigned_32 := 1_000_023_003;
      Next                    : System.Address := System.Null_Address;
      Memory_Bind_Index       : Unsigned_32 := 0;
      Own_Memory_Requirements : Memory_Requirements;
   end record with Convention => C;

   type Bind_Video_Session_Memory_Info is record
      Structure_Type    : Unsigned_32 := 1_000_023_004;
      Next              : System.Address := System.Null_Address;
      Memory_Bind_Index : Unsigned_32 := 0;
      Memory            : Handle := 0;
      Memory_Offset     : Unsigned_64 := 0;
      Memory_Size       : Unsigned_64 := 0;
   end record with Convention => C;

   type Video_Session_Parameters_Create_Info is record
      Structure_Type                    : Unsigned_32 := 1_000_023_006;
      Next                              : System.Address := System.Null_Address;
      Flags                             : Unsigned_32 := 0;
      Video_Session_Parameters_Template : Handle := 0;
      Video_Session                     : Handle := 0;
   end record with Convention => C;

   type Video_Session_Parameters_Update_Info is record
      Structure_Type        : Unsigned_32 := 1_000_023_007;
      Next                  : System.Address := System.Null_Address;
      Update_Sequence_Count : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Picture_Resource_Info is record
      Structure_Type     : Unsigned_32 := 1_000_023_002;
      Next               : System.Address := System.Null_Address;
      Coded_Offset       : Offset2_D;
      Coded_Extent       : Extent2_D;
      Base_Array_Layer   : Unsigned_32 := 0;
      Image_View_Binding : Handle := 0;
   end record with Convention => C;

   type Video_Reference_Slot_Info is record
      Structure_Type   : Unsigned_32 := 1_000_023_011;
      Next             : System.Address := System.Null_Address;
      Slot_Index       : Integer_32 := 0;
      Picture_Resource : System.Address := System.Null_Address;
   end record with Convention => C;

   type Video_Begin_Coding_Info is record
      Structure_Type           : Unsigned_32 := 1_000_023_008;
      Next                     : System.Address := System.Null_Address;
      Flags                    : Unsigned_32 := 0;
      Video_Session            : Handle := 0;
      Video_Session_Parameters : Handle := 0;
      Reference_Slot_Count     : Unsigned_32 := 0;
      Reference_Slots          : System.Address := System.Null_Address;
   end record with Convention => C;

   type Video_End_Coding_Info is record
      Structure_Type : Unsigned_32 := 1_000_023_009;
      Next           : System.Address := System.Null_Address;
      Flags          : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Coding_Control_Info is record
      Structure_Type : Unsigned_32 := 1_000_023_010;
      Next           : System.Address := System.Null_Address;
      Flags          : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Decode_Info is record
      Structure_Type       : Unsigned_32 := 1_000_024_000;
      Next                 : System.Address := System.Null_Address;
      Flags                : Unsigned_32 := 0;
      Src_Buffer           : Handle := 0;
      Src_Buffer_Offset    : Unsigned_64 := 0;
      Src_Buffer_Range     : Unsigned_64 := 0;
      Dst_Picture_Resource : Video_Picture_Resource_Info;
      Setup_Reference_Slot : System.Address := System.Null_Address;
      Reference_Slot_Count : Unsigned_32 := 0;
      Reference_Slots      : System.Address := System.Null_Address;
   end record with Convention => C;

   type Video_Decode_H264_Profile_Info is record
      Structure_Type  : Unsigned_32 := 1_000_040_003;
      Next            : System.Address := System.Null_Address;
      Std_Profile_Idc : Unsigned_32 := 0;
      Picture_Layout  : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Decode_H264_Capabilities is record
      Structure_Type           : Unsigned_32 := 1_000_040_000;
      Next                     : System.Address := System.Null_Address;
      Max_Level_Idc            : Unsigned_32 := 0;
      Field_Offset_Granularity : Offset2_D;
   end record with Convention => C;

   type Video_Decode_H264_Session_Parameters_Create_Info is record
      Structure_Type      : Unsigned_32 := 1_000_040_004;
      Next                : System.Address := System.Null_Address;
      Max_Std_SPS_Count   : Unsigned_32 := 0;
      Max_Std_PPS_Count   : Unsigned_32 := 0;
      Parameters_Add_Info : System.Address := System.Null_Address;
   end record with Convention => C;

   type Video_Decode_H264_Session_Parameters_Add_Info is record
      Structure_Type : Unsigned_32 := 1_000_040_005;
      Next           : System.Address := System.Null_Address;
      Std_SPS_Count  : Unsigned_32 := 0;
      Std_SP_Ss      : System.Address := System.Null_Address;
      Std_PPS_Count  : Unsigned_32 := 0;
      Std_PP_Ss      : System.Address := System.Null_Address;
   end record with Convention => C;

   type Video_Decode_H264_Picture_Info is record
      Structure_Type   : Unsigned_32 := 1_000_040_001;
      Next             : System.Address := System.Null_Address;
      Std_Picture_Info : System.Address := System.Null_Address;
      Slice_Count      : Unsigned_32 := 0;
      Slice_Offsets    : System.Address := System.Null_Address;
   end record with Convention => C;

   type Video_Decode_H264_Dpb_Slot_Info is record
      Structure_Type     : Unsigned_32 := 1_000_040_006;
      Next               : System.Address := System.Null_Address;
      Std_Reference_Info : System.Address := System.Null_Address;
   end record with Convention => C;

   type Video_Decode_VP9_Profile_Info is record
      Structure_Type : Unsigned_32 := 1_000_514_003;
      Next           : System.Address := System.Null_Address;
      Std_Profile    : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Decode_VP9_Capabilities is record
      Structure_Type : Unsigned_32 := 1_000_514_001;
      Next           : System.Address := System.Null_Address;
      Max_Level      : Unsigned_32 := 0;
   end record with Convention => C;

   type Integer_32_3 is array (0 .. 2) of Integer_32 with Convention => C;
   type Video_Decode_VP9_Picture_Info is record
      Structure_Type              : Unsigned_32 := 1_000_514_002;
      Next                        : System.Address := System.Null_Address;
      Std_Picture_Info            : System.Address := System.Null_Address;
      Reference_Name_Slot_Indices : Integer_32_3 := [others => 0];
      Uncompressed_Header_Offset  : Unsigned_32 := 0;
      Compressed_Header_Offset    : Unsigned_32 := 0;
      Tiles_Offset                : Unsigned_32 := 0;
   end record with Convention => C;

   type Physical_Device_Video_Decode_VP9_Features is record
      Structure_Type   : Unsigned_32 := 1_000_514_000;
      Next             : System.Address := System.Null_Address;
      Video_Decode_VP9 : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Encode_Capabilities is record
      Structure_Type                   : Unsigned_32 := 1_000_299_003;
      Next                             : System.Address := System.Null_Address;
      Flags                            : Unsigned_32 := 0;
      Rate_Control_Modes               : Unsigned_32 := 0;
      Max_Rate_Control_Layers          : Unsigned_32 := 0;
      Max_Bitrate                      : Unsigned_64 := 0;
      Max_Quality_Levels               : Unsigned_32 := 0;
      Encode_Input_Picture_Granularity : Extent2_D;
      Supported_Encode_Feedback_Flags  : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Encode_Usage_Info is record
      Structure_Type      : Unsigned_32 := 1_000_299_004;
      Next                : System.Address := System.Null_Address;
      Video_Usage_Hints   : Unsigned_32 := 0;
      Video_Content_Hints : Unsigned_32 := 0;
      Tuning_Mode         : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Encode_Info is record
      Structure_Type                     : Unsigned_32 := 1_000_299_000;
      Next                               : System.Address := System.Null_Address;
      Flags                              : Unsigned_32 := 0;
      Dst_Buffer                         : Handle := 0;
      Dst_Buffer_Offset                  : Unsigned_64 := 0;
      Dst_Buffer_Range                   : Unsigned_64 := 0;
      Src_Picture_Resource               : Video_Picture_Resource_Info;
      Setup_Reference_Slot               : System.Address := System.Null_Address;
      Reference_Slot_Count               : Unsigned_32 := 0;
      Reference_Slots                    : System.Address := System.Null_Address;
      Preceding_Externally_Encoded_Bytes : Unsigned_32 := 0;
   end record with Convention => C;

   type Query_Pool_Video_Encode_Feedback_Create_Info is record
      Structure_Type        : Unsigned_32 := 1_000_299_005;
      Next                  : System.Address := System.Null_Address;
      Encode_Feedback_Flags : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Encode_Rate_Control_Layer_Info is record
      Structure_Type         : Unsigned_32 := 1_000_299_002;
      Next                   : System.Address := System.Null_Address;
      Average_Bitrate        : Unsigned_64 := 0;
      Max_Bitrate            : Unsigned_64 := 0;
      Frame_Rate_Numerator   : Unsigned_32 := 0;
      Frame_Rate_Denominator : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Encode_Rate_Control_Info is record
      Structure_Type                    : Unsigned_32 := 1_000_299_001;
      Next                              : System.Address := System.Null_Address;
      Flags                             : Unsigned_32 := 0;
      Rate_Control_Mode                 : Unsigned_32 := 0;
      Layer_Count                       : Unsigned_32 := 0;
      Layers                            : System.Address := System.Null_Address;
      Virtual_Buffer_Size_In_Ms         : Unsigned_32 := 0;
      Initial_Virtual_Buffer_Size_In_Ms : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Encode_Quality_Level_Info is record
      Structure_Type : Unsigned_32 := 1_000_299_008;
      Next           : System.Address := System.Null_Address;
      Quality_Level  : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Encode_Session_Parameters_Get_Info is record
      Structure_Type           : Unsigned_32 := 1_000_299_009;
      Next                     : System.Address := System.Null_Address;
      Video_Session_Parameters : Handle := 0;
   end record with Convention => C;

   type Video_Encode_Session_Parameters_Feedback_Info is record
      Structure_Type : Unsigned_32 := 1_000_299_010;
      Next           : System.Address := System.Null_Address;
      Has_Overrides  : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Encode_H264_Profile_Info is record
      Structure_Type  : Unsigned_32 := 1_000_038_007;
      Next            : System.Address := System.Null_Address;
      Std_Profile_Idc : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Encode_H264_Capabilities is record
      Structure_Type                       : Unsigned_32 := 1_000_038_000;
      Next                                 : System.Address := System.Null_Address;
      Flags                                : Unsigned_32 := 0;
      Max_Level_Idc                        : Unsigned_32 := 0;
      Max_Slice_Count                      : Unsigned_32 := 0;
      Max_P_Picture_L0_Reference_Count     : Unsigned_32 := 0;
      Max_B_Picture_L0_Reference_Count     : Unsigned_32 := 0;
      Max_L1_Reference_Count               : Unsigned_32 := 0;
      Max_Temporal_Layer_Count             : Unsigned_32 := 0;
      Expect_Dyadic_Temporal_Layer_Pattern : Unsigned_32 := 0;
      Min_Qp                               : Integer_32 := 0;
      Max_Qp                               : Integer_32 := 0;
      Prefers_Gop_Remaining_Frames         : Unsigned_32 := 0;
      Requires_Gop_Remaining_Frames        : Unsigned_32 := 0;
      Std_Syntax_Flags                     : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Encode_H264_Session_Create_Info is record
      Structure_Type    : Unsigned_32 := 1_000_038_010;
      Next              : System.Address := System.Null_Address;
      Use_Max_Level_Idc : Unsigned_32 := 0;
      Max_Level_Idc     : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Encode_H264_Session_Parameters_Create_Info is record
      Structure_Type      : Unsigned_32 := 1_000_038_001;
      Next                : System.Address := System.Null_Address;
      Max_Std_SPS_Count   : Unsigned_32 := 0;
      Max_Std_PPS_Count   : Unsigned_32 := 0;
      Parameters_Add_Info : System.Address := System.Null_Address;
   end record with Convention => C;

   type Video_Encode_H264_Session_Parameters_Add_Info is record
      Structure_Type : Unsigned_32 := 1_000_038_002;
      Next           : System.Address := System.Null_Address;
      Std_SPS_Count  : Unsigned_32 := 0;
      Std_SP_Ss      : System.Address := System.Null_Address;
      Std_PPS_Count  : Unsigned_32 := 0;
      Std_PP_Ss      : System.Address := System.Null_Address;
   end record with Convention => C;

   type Video_Encode_H264_Session_Parameters_Get_Info is record
      Structure_Type : Unsigned_32 := 1_000_038_012;
      Next           : System.Address := System.Null_Address;
      Write_Std_SPS  : Unsigned_32 := 0;
      Write_Std_PPS  : Unsigned_32 := 0;
      Std_SPS_Id     : Unsigned_32 := 0;
      Std_PPS_Id     : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Encode_H264_Session_Parameters_Feedback_Info is record
      Structure_Type        : Unsigned_32 := 1_000_038_013;
      Next                  : System.Address := System.Null_Address;
      Has_Std_SPS_Overrides : Unsigned_32 := 0;
      Has_Std_PPS_Overrides : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Encode_H264_Nalu_Slice_Info is record
      Structure_Type   : Unsigned_32 := 1_000_038_005;
      Next             : System.Address := System.Null_Address;
      Constant_Qp      : Integer_32 := 0;
      Std_Slice_Header : System.Address := System.Null_Address;
   end record with Convention => C;

   type Video_Encode_H264_Picture_Info is record
      Structure_Type         : Unsigned_32 := 1_000_038_003;
      Next                   : System.Address := System.Null_Address;
      Nalu_Slice_Entry_Count : Unsigned_32 := 0;
      Nalu_Slice_Entries     : System.Address := System.Null_Address;
      Std_Picture_Info       : System.Address := System.Null_Address;
      Generate_Prefix_Nalu   : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Encode_H264_Dpb_Slot_Info is record
      Structure_Type     : Unsigned_32 := 1_000_038_004;
      Next               : System.Address := System.Null_Address;
      Std_Reference_Info : System.Address := System.Null_Address;
   end record with Convention => C;

   type Video_Encode_H264_Qp is record
      Qp_I : Integer_32 := 0;
      Qp_P : Integer_32 := 0;
      Qp_B : Integer_32 := 0;
   end record with Convention => C;

   type Video_Encode_H264_Frame_Size is record
      Frame_I_Size : Unsigned_32 := 0;
      Frame_P_Size : Unsigned_32 := 0;
      Frame_B_Size : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Encode_H264_Rate_Control_Info is record
      Structure_Type            : Unsigned_32 := 1_000_038_008;
      Next                      : System.Address := System.Null_Address;
      Flags                     : Unsigned_32 := 0;
      Gop_Frame_Count           : Unsigned_32 := 0;
      Idr_Period                : Unsigned_32 := 0;
      Consecutive_B_Frame_Count : Unsigned_32 := 0;
      Temporal_Layer_Count      : Unsigned_32 := 0;
   end record with Convention => C;

   type Video_Encode_H264_Rate_Control_Layer_Info is record
      Structure_Type     : Unsigned_32 := 1_000_038_009;
      Next               : System.Address := System.Null_Address;
      Use_Min_Qp         : Unsigned_32 := 0;
      Min_Qp             : Video_Encode_H264_Qp;
      Use_Max_Qp         : Unsigned_32 := 0;
      Max_Qp             : Video_Encode_H264_Qp;
      Use_Max_Frame_Size : Unsigned_32 := 0;
      Max_Frame_Size     : Video_Encode_H264_Frame_Size;
   end record with Convention => C;

   type Video_Encode_H264_Gop_Remaining_Frame_Info is record
      Structure_Type           : Unsigned_32 := 1_000_038_006;
      Next                     : System.Address := System.Null_Address;
      Use_Gop_Remaining_Frames : Unsigned_32 := 0;
      Gop_Remaining_I          : Unsigned_32 := 0;
      Gop_Remaining_P          : Unsigned_32 := 0;
      Gop_Remaining_B          : Unsigned_32 := 0;
   end record with Convention => C;

   type Memory_Allocate_Info is record
      Structure_Type    : Unsigned_32 := 5;
      Next              : System.Address := System.Null_Address;
      Allocation_Size   : Unsigned_64 := 0;
      Memory_Type_Index : Unsigned_32 := 0;
   end record with Convention => C;

   type Memory_Dedicated_Allocate_Info is record
      Structure_Type : Unsigned_32 := 1_000_127_001;
      Next           : System.Address := System.Null_Address;
      Image          : Handle := 0;
      Buffer         : Handle := 0;
   end record with Convention => C;

   type Mapped_Memory_Range is record
      Structure_Type : Unsigned_32 := 6;
      Next           : System.Address := System.Null_Address;
      Memory         : Handle := 0;
      Offset         : Unsigned_64 := 0;
      Size           : Unsigned_64 := 0;
   end record with Convention => C;

   type Buffer_Create_Info is record
      Structure_Type           : Unsigned_32 := 12;
      Next                     : System.Address := System.Null_Address;
      Flags                    : Unsigned_32 := 0;
      Size                     : Unsigned_64 := 0;
      Usage                    : Unsigned_32 := 0;
      Sharing_Mode             : Unsigned_32 := 0;
      Queue_Family_Index_Count : Unsigned_32 := 0;
      Queue_Family_Indices     : System.Address := System.Null_Address;
   end record with Convention => C;

   type Image_Create_Info is record
      Structure_Type           : Unsigned_32 := 14;
      Next                     : System.Address := System.Null_Address;
      Flags                    : Unsigned_32 := 0;
      Image_Type               : Unsigned_32 := 0;
      Format                   : Unsigned_32 := 0;
      Extent                   : Extent3_D;
      Mip_Levels               : Unsigned_32 := 0;
      Array_Layers             : Unsigned_32 := 0;
      Samples                  : Unsigned_32 := 0;
      Tiling                   : Unsigned_32 := 0;
      Usage                    : Unsigned_32 := 0;
      Sharing_Mode             : Unsigned_32 := 0;
      Queue_Family_Index_Count : Unsigned_32 := 0;
      Queue_Family_Indices     : System.Address := System.Null_Address;
      Initial_Layout           : Unsigned_32 := 0;
   end record with Convention => C;

   type Image_Subresource_Range is record
      Aspect_Mask      : Unsigned_32 := 0;
      Base_Mip_Level   : Unsigned_32 := 0;
      Level_Count      : Unsigned_32 := 0;
      Base_Array_Layer : Unsigned_32 := 0;
      Layer_Count      : Unsigned_32 := 0;
   end record with Convention => C;

   type Image_View_Usage_Create_Info is record
      Structure_Type : Unsigned_32 := 1_000_117_002;
      Next           : System.Address := System.Null_Address;
      Usage          : Unsigned_32 := 0;
   end record with Convention => C;

   type Image_View_Create_Info is record
      Structure_Type    : Unsigned_32 := 15;
      Next              : System.Address := System.Null_Address;
      Flags             : Unsigned_32 := 0;
      Image             : Handle := 0;
      View_Type         : Unsigned_32 := 0;
      Format            : Unsigned_32 := 0;
      Components        : Component_Mapping;
      Subresource_Range : Image_Subresource_Range;
   end record with Convention => C;

   type Image_Subresource_Layers is record
      Aspect_Mask      : Unsigned_32 := 0;
      Mip_Level        : Unsigned_32 := 0;
      Base_Array_Layer : Unsigned_32 := 0;
      Layer_Count      : Unsigned_32 := 0;
   end record with Convention => C;

   type Buffer_Image_Copy is record
      Buffer_Offset       : Unsigned_64 := 0;
      Buffer_Row_Length   : Unsigned_32 := 0;
      Buffer_Image_Height : Unsigned_32 := 0;
      Image_Subresource   : Image_Subresource_Layers;
      Image_Offset        : Offset3_D;
      Image_Extent        : Extent3_D;
   end record with Convention => C;

   type Command_Pool_Create_Info is record
      Structure_Type     : Unsigned_32 := 39;
      Next               : System.Address := System.Null_Address;
      Flags              : Unsigned_32 := 0;
      Queue_Family_Index : Unsigned_32 := 0;
   end record with Convention => C;

   type Command_Buffer_Allocate_Info is record
      Structure_Type       : Unsigned_32 := 40;
      Next                 : System.Address := System.Null_Address;
      Command_Pool         : Handle := 0;
      Level                : Unsigned_32 := 0;
      Command_Buffer_Count : Unsigned_32 := 0;
   end record with Convention => C;

   type Command_Buffer_Begin_Info is record
      Structure_Type   : Unsigned_32 := 42;
      Next             : System.Address := System.Null_Address;
      Flags            : Unsigned_32 := 0;
      Inheritance_Info : System.Address := System.Null_Address;
   end record with Convention => C;

   type Fence_Create_Info is record
      Structure_Type : Unsigned_32 := 8;
      Next           : System.Address := System.Null_Address;
      Flags          : Unsigned_32 := 0;
   end record with Convention => C;

   type Semaphore_Type_Create_Info is record
      Structure_Type : Unsigned_32 := 1_000_207_002;
      Next           : System.Address := System.Null_Address;
      Semaphore_Type : Unsigned_32 := 0;
      Initial_Value  : Unsigned_64 := 0;
   end record with Convention => C;

   type Semaphore_Create_Info is record
      Structure_Type : Unsigned_32 := 9;
      Next           : System.Address := System.Null_Address;
      Flags          : Unsigned_32 := 0;
   end record with Convention => C;

   type Semaphore_Submit_Info is record
      Structure_Type : Unsigned_32 := 1_000_314_005;
      Next           : System.Address := System.Null_Address;
      Semaphore      : Handle := 0;
      Value          : Unsigned_64 := 0;
      Stage_Mask     : Unsigned_64 := 0;
      Device_Index   : Unsigned_32 := 0;
   end record with Convention => C;

   type Command_Buffer_Submit_Info is record
      Structure_Type : Unsigned_32 := 1_000_314_006;
      Next           : System.Address := System.Null_Address;
      Command_Buffer : System.Address := System.Null_Address;
      Device_Mask    : Unsigned_32 := 0;
   end record with Convention => C;

   type Submit_Info2 is record
      Structure_Type              : Unsigned_32 := 1_000_314_004;
      Next                        : System.Address := System.Null_Address;
      Flags                       : Unsigned_32 := 0;
      Wait_Semaphore_Info_Count   : Unsigned_32 := 0;
      Wait_Semaphore_Infos        : System.Address := System.Null_Address;
      Command_Buffer_Info_Count   : Unsigned_32 := 0;
      Command_Buffer_Infos        : System.Address := System.Null_Address;
      Signal_Semaphore_Info_Count : Unsigned_32 := 0;
      Signal_Semaphore_Infos      : System.Address := System.Null_Address;
   end record with Convention => C;

   type Semaphore_Wait_Info is record
      Structure_Type  : Unsigned_32 := 1_000_207_004;
      Next            : System.Address := System.Null_Address;
      Flags           : Unsigned_32 := 0;
      Semaphore_Count : Unsigned_32 := 0;
      Semaphores      : System.Address := System.Null_Address;
      Values          : System.Address := System.Null_Address;
   end record with Convention => C;

   type Image_Memory_Barrier2 is record
      Structure_Type         : Unsigned_32 := 1_000_314_002;
      Next                   : System.Address := System.Null_Address;
      Src_Stage_Mask         : Unsigned_64 := 0;
      Src_Access_Mask        : Unsigned_64 := 0;
      Dst_Stage_Mask         : Unsigned_64 := 0;
      Dst_Access_Mask        : Unsigned_64 := 0;
      Old_Layout             : Unsigned_32 := 0;
      New_Layout             : Unsigned_32 := 0;
      Src_Queue_Family_Index : Unsigned_32 := 0;
      Dst_Queue_Family_Index : Unsigned_32 := 0;
      Image                  : Handle := 0;
      Subresource_Range      : Image_Subresource_Range;
   end record with Convention => C;

   type Buffer_Memory_Barrier2 is record
      Structure_Type         : Unsigned_32 := 1_000_314_001;
      Next                   : System.Address := System.Null_Address;
      Src_Stage_Mask         : Unsigned_64 := 0;
      Src_Access_Mask        : Unsigned_64 := 0;
      Dst_Stage_Mask         : Unsigned_64 := 0;
      Dst_Access_Mask        : Unsigned_64 := 0;
      Src_Queue_Family_Index : Unsigned_32 := 0;
      Dst_Queue_Family_Index : Unsigned_32 := 0;
      Buffer                 : Handle := 0;
      Offset                 : Unsigned_64 := 0;
      Size                   : Unsigned_64 := 0;
   end record with Convention => C;

   type Memory_Barrier2 is record
      Structure_Type  : Unsigned_32 := 1_000_314_000;
      Next            : System.Address := System.Null_Address;
      Src_Stage_Mask  : Unsigned_64 := 0;
      Src_Access_Mask : Unsigned_64 := 0;
      Dst_Stage_Mask  : Unsigned_64 := 0;
      Dst_Access_Mask : Unsigned_64 := 0;
   end record with Convention => C;

   type Dependency_Info is record
      Structure_Type              : Unsigned_32 := 1_000_314_003;
      Next                        : System.Address := System.Null_Address;
      Dependency_Flags            : Unsigned_32 := 0;
      Memory_Barrier_Count        : Unsigned_32 := 0;
      Memory_Barriers             : System.Address := System.Null_Address;
      Buffer_Memory_Barrier_Count : Unsigned_32 := 0;
      Buffer_Memory_Barriers      : System.Address := System.Null_Address;
      Image_Memory_Barrier_Count  : Unsigned_32 := 0;
      Image_Memory_Barriers       : System.Address := System.Null_Address;
   end record with Convention => C;

   type Query_Pool_Create_Info is record
      Structure_Type      : Unsigned_32 := 11;
      Next                : System.Address := System.Null_Address;
      Flags               : Unsigned_32 := 0;
      Query_Type          : Unsigned_32 := 0;
      Query_Count         : Unsigned_32 := 0;
      Pipeline_Statistics : Unsigned_32 := 0;
   end record with Convention => C;

   type Buffer_Copy is record
      Src_Offset : Unsigned_64 := 0;
      Dst_Offset : Unsigned_64 := 0;
      Size       : Unsigned_64 := 0;
   end record with Convention => C;

   type External_Memory_Image_Create_Info is record
      Structure_Type : Unsigned_32 := 1_000_072_001;
      Next           : System.Address := System.Null_Address;
      Handle_Types   : Unsigned_32 := 0;
   end record with Convention => C;

   type Export_Memory_Allocate_Info is record
      Structure_Type : Unsigned_32 := 1_000_072_002;
      Next           : System.Address := System.Null_Address;
      Handle_Types   : Unsigned_32 := 0;
   end record with Convention => C;

   type Import_Memory_Fd_Info is record
      Structure_Type : Unsigned_32 := 1_000_074_000;
      Next           : System.Address := System.Null_Address;
      Handle_Type    : Unsigned_32 := 0;
      Fd             : Integer_32 := 0;
   end record with Convention => C;

   type Memory_Get_Fd_Info is record
      Structure_Type : Unsigned_32 := 1_000_074_002;
      Next           : System.Address := System.Null_Address;
      Memory         : Handle := 0;
      Handle_Type    : Unsigned_32 := 0;
   end record with Convention => C;

   type Memory_Get_Win32_Handle_Info is record
      Structure_Type : Unsigned_32 := 1_000_073_003;
      Next           : System.Address := System.Null_Address;
      Memory         : Handle := 0;
      Handle_Type    : Unsigned_32 := 0;
   end record with Convention => C;

   type Export_Semaphore_Create_Info is record
      Structure_Type : Unsigned_32 := 1_000_077_000;
      Next           : System.Address := System.Null_Address;
      Handle_Types   : Unsigned_32 := 0;
   end record with Convention => C;

   type Import_Semaphore_Fd_Info is record
      Structure_Type : Unsigned_32 := 1_000_079_000;
      Next           : System.Address := System.Null_Address;
      Semaphore      : Handle := 0;
      Flags          : Unsigned_32 := 0;
      Handle_Type    : Unsigned_32 := 0;
      Fd             : Integer_32 := 0;
   end record with Convention => C;

   type Semaphore_Get_Fd_Info is record
      Structure_Type : Unsigned_32 := 1_000_079_001;
      Next           : System.Address := System.Null_Address;
      Semaphore      : Handle := 0;
      Handle_Type    : Unsigned_32 := 0;
   end record with Convention => C;

   type Semaphore_Get_Win32_Handle_Info is record
      Structure_Type : Unsigned_32 := 1_000_078_003;
      Next           : System.Address := System.Null_Address;
      Semaphore      : Handle := 0;
      Handle_Type    : Unsigned_32 := 0;
   end record with Convention => C;

   type Unsigned_8_8 is array (0 .. 7) of Unsigned_8 with Convention => C;
   type Physical_Device_ID_Properties is record
      Structure_Type    : Unsigned_32 := 1_000_071_004;
      Next              : System.Address := System.Null_Address;
      Device_UUID       : Unsigned_8_16 := [others => 0];
      Driver_UUID       : Unsigned_8_16 := [others => 0];
      Device_LUID       : Unsigned_8_8 := [others => 0];
      Device_Node_Mask  : Unsigned_32 := 0;
      Device_LUID_Valid : Unsigned_32 := 0;
   end record with Convention => C;

   type Physical_Device_External_Image_Format_Info is record
      Structure_Type : Unsigned_32 := 1_000_071_000;
      Next           : System.Address := System.Null_Address;
      Handle_Type    : Unsigned_32 := 0;
   end record with Convention => C;

   type Physical_Device_Image_Format_Info2 is record
      Structure_Type : Unsigned_32 := 1_000_059_004;
      Next           : System.Address := System.Null_Address;
      Format         : Unsigned_32 := 0;
      Kind           : Unsigned_32 := 0;
      Tiling         : Unsigned_32 := 0;
      Usage          : Unsigned_32 := 0;
      Flags          : Unsigned_32 := 0;
   end record with Convention => C;

   type External_Memory_Properties is record
      External_Memory_Features          : Unsigned_32 := 0;
      Export_From_Imported_Handle_Types : Unsigned_32 := 0;
      Compatible_Handle_Types           : Unsigned_32 := 0;
   end record with Convention => C;

   type External_Image_Format_Properties is record
      Structure_Type                 : Unsigned_32 := 1_000_071_001;
      Next                           : System.Address := System.Null_Address;
      Own_External_Memory_Properties : External_Memory_Properties;
   end record with Convention => C;

   type Image_Format_Properties is record
      Max_Extent        : Extent3_D;
      Max_Mip_Levels    : Unsigned_32 := 0;
      Max_Array_Layers  : Unsigned_32 := 0;
      Sample_Counts     : Unsigned_32 := 0;
      Max_Resource_Size : Unsigned_64 := 0;
   end record with Convention => C;

   type Image_Format_Properties2 is record
      Structure_Type              : Unsigned_32 := 1_000_059_003;
      Next                        : System.Address := System.Null_Address;
      Own_Image_Format_Properties : Image_Format_Properties;
   end record with Convention => C;

   type Physical_Device_External_Semaphore_Info is record
      Structure_Type : Unsigned_32 := 1_000_076_000;
      Next           : System.Address := System.Null_Address;
      Handle_Type    : Unsigned_32 := 0;
   end record with Convention => C;

   type External_Semaphore_Properties is record
      Structure_Type                    : Unsigned_32 := 1_000_076_001;
      Next                              : System.Address := System.Null_Address;
      Export_From_Imported_Handle_Types : Unsigned_32 := 0;
      Compatible_Handle_Types           : Unsigned_32 := 0;
      External_Semaphore_Features       : Unsigned_32 := 0;
   end record with Convention => C;

   type Shader_Module_Create_Info is record
      Structure_Type : Unsigned_32 := 16;
      Next           : System.Address := System.Null_Address;
      Flags          : Unsigned_32 := 0;
      Code_Size      : Interfaces.C.size_t := 0;
      Code           : System.Address := System.Null_Address;
   end record with Convention => C;

   type Descriptor_Set_Layout_Binding is record
      Binding            : Unsigned_32 := 0;
      Descriptor_Type    : Unsigned_32 := 0;
      Descriptor_Count   : Unsigned_32 := 0;
      Stage_Flags        : Unsigned_32 := 0;
      Immutable_Samplers : System.Address := System.Null_Address;
   end record with Convention => C;

   type Descriptor_Set_Layout_Create_Info is record
      Structure_Type : Unsigned_32 := 32;
      Next           : System.Address := System.Null_Address;
      Flags          : Unsigned_32 := 0;
      Binding_Count  : Unsigned_32 := 0;
      Bindings       : System.Address := System.Null_Address;
   end record with Convention => C;

   type Push_Constant_Range is record
      Stage_Flags : Unsigned_32 := 0;
      Offset      : Unsigned_32 := 0;
      Size        : Unsigned_32 := 0;
   end record with Convention => C;

   type Pipeline_Layout_Create_Info is record
      Structure_Type            : Unsigned_32 := 30;
      Next                      : System.Address := System.Null_Address;
      Flags                     : Unsigned_32 := 0;
      Set_Layout_Count          : Unsigned_32 := 0;
      Set_Layouts               : System.Address := System.Null_Address;
      Push_Constant_Range_Count : Unsigned_32 := 0;
      Push_Constant_Ranges      : System.Address := System.Null_Address;
   end record with Convention => C;

   type Pipeline_Shader_Stage_Create_Info is record
      Structure_Type      : Unsigned_32 := 18;
      Next                : System.Address := System.Null_Address;
      Flags               : Unsigned_32 := 0;
      Stage               : Unsigned_32 := 0;
      Module              : Handle := 0;
      Name                : System.Address := System.Null_Address;
      Specialization_Info : System.Address := System.Null_Address;
   end record with Convention => C;

   type Compute_Pipeline_Create_Info is record
      Structure_Type       : Unsigned_32 := 29;
      Next                 : System.Address := System.Null_Address;
      Flags                : Unsigned_32 := 0;
      Stage                : Pipeline_Shader_Stage_Create_Info;
      Layout               : Handle := 0;
      Base_Pipeline_Handle : Handle := 0;
      Base_Pipeline_Index  : Integer_32 := 0;
   end record with Convention => C;

   type Descriptor_Pool_Size is record
      Kind             : Unsigned_32 := 0;
      Descriptor_Count : Unsigned_32 := 0;
   end record with Convention => C;

   type Descriptor_Pool_Create_Info is record
      Structure_Type  : Unsigned_32 := 33;
      Next            : System.Address := System.Null_Address;
      Flags           : Unsigned_32 := 0;
      Max_Sets        : Unsigned_32 := 0;
      Pool_Size_Count : Unsigned_32 := 0;
      Pool_Sizes      : System.Address := System.Null_Address;
   end record with Convention => C;

   type Descriptor_Set_Allocate_Info is record
      Structure_Type       : Unsigned_32 := 34;
      Next                 : System.Address := System.Null_Address;
      Descriptor_Pool      : Handle := 0;
      Descriptor_Set_Count : Unsigned_32 := 0;
      Set_Layouts          : System.Address := System.Null_Address;
   end record with Convention => C;

   type Descriptor_Image_Info is record
      Sampler      : Handle := 0;
      Image_View   : Handle := 0;
      Image_Layout : Unsigned_32 := 0;
   end record with Convention => C;

   type Descriptor_Buffer_Info is record
      Buffer : Handle := 0;
      Offset : Unsigned_64 := 0;
      Span   : Unsigned_64 := 0;
   end record with Convention => C;

   type Write_Descriptor_Set is record
      Structure_Type    : Unsigned_32 := 35;
      Next              : System.Address := System.Null_Address;
      Dst_Set           : Handle := 0;
      Dst_Binding       : Unsigned_32 := 0;
      Dst_Array_Element : Unsigned_32 := 0;
      Descriptor_Count  : Unsigned_32 := 0;
      Descriptor_Type   : Unsigned_32 := 0;
      Image_Info        : System.Address := System.Null_Address;
      Buffer_Info       : System.Address := System.Null_Address;
      Texel_Buffer_View : System.Address := System.Null_Address;
   end record with Convention => C;

   subtype Std_H264_Sps_Flags is Unsigned_32;
   H264_Sps_Flags_Constraint_Set0_Flag : constant Unsigned_32 := 2 ** 0;
   H264_Sps_Flags_Constraint_Set1_Flag : constant Unsigned_32 := 2 ** 1;
   H264_Sps_Flags_Constraint_Set2_Flag : constant Unsigned_32 := 2 ** 2;
   H264_Sps_Flags_Constraint_Set3_Flag : constant Unsigned_32 := 2 ** 3;
   H264_Sps_Flags_Constraint_Set4_Flag : constant Unsigned_32 := 2 ** 4;
   H264_Sps_Flags_Constraint_Set5_Flag : constant Unsigned_32 := 2 ** 5;
   H264_Sps_Flags_Direct_8x8_Inference_Flag : constant Unsigned_32 := 2 ** 6;
   H264_Sps_Flags_Mb_Adaptive_Frame_Field_Flag : constant Unsigned_32 := 2 ** 7;
   H264_Sps_Flags_Frame_Mbs_Only_Flag : constant Unsigned_32 := 2 ** 8;
   H264_Sps_Flags_Delta_Pic_Order_Always_Zero_Flag : constant Unsigned_32 := 2 ** 9;
   H264_Sps_Flags_Separate_Colour_Plane_Flag : constant Unsigned_32 := 2 ** 10;
   H264_Sps_Flags_Gaps_In_Frame_Num_Value_Allowed_Flag : constant Unsigned_32 := 2 ** 11;
   H264_Sps_Flags_Qpprime_Y_Zero_Transform_Bypass_Flag : constant Unsigned_32 := 2 ** 12;
   H264_Sps_Flags_Frame_Cropping_Flag : constant Unsigned_32 := 2 ** 13;
   H264_Sps_Flags_Seq_Scaling_Matrix_Present_Flag : constant Unsigned_32 := 2 ** 14;
   H264_Sps_Flags_Vui_Parameters_Present_Flag : constant Unsigned_32 := 2 ** 15;

   type Unsigned_8_6_16 is array (0 .. 5, 0 .. 15) of Unsigned_8 with Convention => C;
   type Unsigned_8_6_64 is array (0 .. 5, 0 .. 63) of Unsigned_8 with Convention => C;
   type Std_H264_Scaling_Lists is record
      Scaling_List_Present_Mask       : Unsigned_16 := 0;
      Use_Default_Scaling_Matrix_Mask : Unsigned_16 := 0;
      Scaling_List4x4                 : Unsigned_8_6_16 := [others => [others => 0]];
      Scaling_List8x8                 : Unsigned_8_6_64 := [others => [others => 0]];
   end record with Convention => C;

   type Std_H264_Sequence_Parameter_Set is record
      Flags                                 : Std_H264_Sps_Flags := 0;
      Profile_Idc                           : Unsigned_32 := 0;
      Level_Idc                             : Unsigned_32 := 0;
      Chroma_Format_Idc                     : Unsigned_32 := 0;
      Seq_Parameter_Set_Id                  : Unsigned_8 := 0;
      Bit_Depth_Luma_Minus8                 : Unsigned_8 := 0;
      Bit_Depth_Chroma_Minus8               : Unsigned_8 := 0;
      Log2_Max_Frame_Num_Minus4             : Unsigned_8 := 0;
      Pic_Order_Cnt_Type                    : Unsigned_32 := 0;
      Offset_For_Non_Ref_Pic                : Integer_32 := 0;
      Offset_For_Top_To_Bottom_Field        : Integer_32 := 0;
      Log2_Max_Pic_Order_Cnt_Lsb_Minus4     : Unsigned_8 := 0;
      Num_Ref_Frames_In_Pic_Order_Cnt_Cycle : Unsigned_8 := 0;
      Max_Num_Ref_Frames                    : Unsigned_8 := 0;
      Reserved1                             : Unsigned_8 := 0;
      Pic_Width_In_Mbs_Minus1               : Unsigned_32 := 0;
      Pic_Height_In_Map_Units_Minus1        : Unsigned_32 := 0;
      Frame_Crop_Left_Offset                : Unsigned_32 := 0;
      Frame_Crop_Right_Offset               : Unsigned_32 := 0;
      Frame_Crop_Top_Offset                 : Unsigned_32 := 0;
      Frame_Crop_Bottom_Offset              : Unsigned_32 := 0;
      Reserved2                             : Unsigned_32 := 0;
      Offset_For_Ref_Frame                  : System.Address := System.Null_Address;
      Scaling_Lists                         : System.Address := System.Null_Address;
      Sequence_Parameter_Set_Vui            : System.Address := System.Null_Address;
   end record with Convention => C;

   subtype Std_H264_Pps_Flags is Unsigned_32;
   H264_Pps_Flags_Transform_8x8_Mode_Flag : constant Unsigned_32 := 2 ** 0;
   H264_Pps_Flags_Redundant_Pic_Cnt_Present_Flag : constant Unsigned_32 := 2 ** 1;
   H264_Pps_Flags_Constrained_Intra_Pred_Flag : constant Unsigned_32 := 2 ** 2;
   H264_Pps_Flags_Deblocking_Filter_Control_Present_Flag : constant Unsigned_32 := 2 ** 3;
   H264_Pps_Flags_Weighted_Pred_Flag : constant Unsigned_32 := 2 ** 4;
   H264_Pps_Flags_Bottom_Field_Pic_Order_In_Frame_Present_Flag : constant Unsigned_32 := 2 ** 5;
   H264_Pps_Flags_Entropy_Coding_Mode_Flag : constant Unsigned_32 := 2 ** 6;
   H264_Pps_Flags_Pic_Scaling_Matrix_Present_Flag : constant Unsigned_32 := 2 ** 7;

   type Std_H264_Picture_Parameter_Set is record
      Flags                                : Std_H264_Pps_Flags := 0;
      Seq_Parameter_Set_Id                 : Unsigned_8 := 0;
      Pic_Parameter_Set_Id                 : Unsigned_8 := 0;
      Num_Ref_Idx_L0_Default_Active_Minus1 : Unsigned_8 := 0;
      Num_Ref_Idx_L1_Default_Active_Minus1 : Unsigned_8 := 0;
      Weighted_Bipred_Idc                  : Unsigned_32 := 0;
      Pic_Init_Qp_Minus26                  : Integer_8 := 0;
      Pic_Init_Qs_Minus26                  : Integer_8 := 0;
      Chroma_Qp_Index_Offset               : Integer_8 := 0;
      Second_Chroma_Qp_Index_Offset        : Integer_8 := 0;
      Scaling_Lists                        : System.Address := System.Null_Address;
   end record with Convention => C;

   subtype Std_Decode_H264_Picture_Info_Flags is Unsigned_32;
   Decode_H264_Picture_Info_Flags_Field_Pic_Flag : constant Unsigned_32 := 2 ** 0;
   Decode_H264_Picture_Info_Flags_Is_Intra : constant Unsigned_32 := 2 ** 1;
   Decode_H264_Picture_Info_Flags_Idr_Pic_Flag : constant Unsigned_32 := 2 ** 2;
   Decode_H264_Picture_Info_Flags_Bottom_Field_Flag : constant Unsigned_32 := 2 ** 3;
   Decode_H264_Picture_Info_Flags_Is_Reference : constant Unsigned_32 := 2 ** 4;
   Decode_H264_Picture_Info_Flags_Complementary_Field_Pair : constant Unsigned_32 := 2 ** 5;

   type Integer_32_2 is array (0 .. 1) of Integer_32 with Convention => C;
   type Std_Decode_H264_Picture_Info is record
      Flags                : Std_Decode_H264_Picture_Info_Flags := 0;
      Seq_Parameter_Set_Id : Unsigned_8 := 0;
      Pic_Parameter_Set_Id : Unsigned_8 := 0;
      Reserved1            : Unsigned_8 := 0;
      Reserved2            : Unsigned_8 := 0;
      Frame_Num            : Unsigned_16 := 0;
      Idr_Pic_Id           : Unsigned_16 := 0;
      Pic_Order_Cnt        : Integer_32_2 := [others => 0];
   end record with Convention => C;

   subtype Std_Decode_H264_Reference_Info_Flags is Unsigned_32;
   Decode_H264_Reference_Info_Flags_Top_Field_Flag : constant Unsigned_32 := 2 ** 0;
   Decode_H264_Reference_Info_Flags_Bottom_Field_Flag : constant Unsigned_32 := 2 ** 1;
   Decode_H264_Reference_Info_Flags_Used_For_Long_Term_Reference : constant Unsigned_32 := 2 ** 2;
   Decode_H264_Reference_Info_Flags_Is_Non_Existing : constant Unsigned_32 := 2 ** 3;

   type Std_Decode_H264_Reference_Info is record
      Flags         : Std_Decode_H264_Reference_Info_Flags := 0;
      Frame_Num     : Unsigned_16 := 0;
      Reserved      : Unsigned_16 := 0;
      Pic_Order_Cnt : Integer_32_2 := [others => 0];
   end record with Convention => C;

   type Unsigned_32_32 is array (0 .. 31) of Unsigned_32 with Convention => C;
   type Unsigned_8_32 is array (0 .. 31) of Unsigned_8 with Convention => C;
   type Std_H264_Hrd_Parameters is record
      Cpb_Cnt_Minus1                          : Unsigned_8 := 0;
      Bit_Rate_Scale                          : Unsigned_8 := 0;
      Cpb_Size_Scale                          : Unsigned_8 := 0;
      Reserved1                               : Unsigned_8 := 0;
      Bit_Rate_Value_Minus1                   : Unsigned_32_32 := [others => 0];
      Cpb_Size_Value_Minus1                   : Unsigned_32_32 := [others => 0];
      Cbr_Flag                                : Unsigned_8_32 := [others => 0];
      Initial_Cpb_Removal_Delay_Length_Minus1 : Unsigned_32 := 0;
      Cpb_Removal_Delay_Length_Minus1         : Unsigned_32 := 0;
      Dpb_Output_Delay_Length_Minus1          : Unsigned_32 := 0;
      Time_Offset_Length                      : Unsigned_32 := 0;
   end record with Convention => C;

   subtype Std_H264_Sps_Vui_Flags is Unsigned_32;
   H264_Sps_Vui_Flags_Aspect_Ratio_Info_Present_Flag : constant Unsigned_32 := 2 ** 0;
   H264_Sps_Vui_Flags_Overscan_Info_Present_Flag : constant Unsigned_32 := 2 ** 1;
   H264_Sps_Vui_Flags_Overscan_Appropriate_Flag : constant Unsigned_32 := 2 ** 2;
   H264_Sps_Vui_Flags_Video_Signal_Type_Present_Flag : constant Unsigned_32 := 2 ** 3;
   H264_Sps_Vui_Flags_Video_Full_Range_Flag : constant Unsigned_32 := 2 ** 4;
   H264_Sps_Vui_Flags_Color_Description_Present_Flag : constant Unsigned_32 := 2 ** 5;
   H264_Sps_Vui_Flags_Chroma_Loc_Info_Present_Flag : constant Unsigned_32 := 2 ** 6;
   H264_Sps_Vui_Flags_Timing_Info_Present_Flag : constant Unsigned_32 := 2 ** 7;
   H264_Sps_Vui_Flags_Fixed_Frame_Rate_Flag : constant Unsigned_32 := 2 ** 8;
   H264_Sps_Vui_Flags_Bitstream_Restriction_Flag : constant Unsigned_32 := 2 ** 9;
   H264_Sps_Vui_Flags_Nal_Hrd_Parameters_Present_Flag : constant Unsigned_32 := 2 ** 10;
   H264_Sps_Vui_Flags_Vcl_Hrd_Parameters_Present_Flag : constant Unsigned_32 := 2 ** 11;

   type Std_H264_Sequence_Parameter_Set_Vui is record
      Flags                               : Std_H264_Sps_Vui_Flags := 0;
      Aspect_Ratio_Idc                    : Unsigned_32 := 0;
      Sar_Width                           : Unsigned_16 := 0;
      Sar_Height                          : Unsigned_16 := 0;
      Video_Format                        : Unsigned_8 := 0;
      Colour_Primaries                    : Unsigned_8 := 0;
      Transfer_Characteristics            : Unsigned_8 := 0;
      Matrix_Coefficients                 : Unsigned_8 := 0;
      Num_Units_In_Tick                   : Unsigned_32 := 0;
      Time_Scale                          : Unsigned_32 := 0;
      Max_Num_Reorder_Frames              : Unsigned_8 := 0;
      Max_Dec_Frame_Buffering             : Unsigned_8 := 0;
      Chroma_Sample_Loc_Type_Top_Field    : Unsigned_8 := 0;
      Chroma_Sample_Loc_Type_Bottom_Field : Unsigned_8 := 0;
      Reserved1                           : Unsigned_32 := 0;
      Hrd_Parameters                      : System.Address := System.Null_Address;
   end record with Convention => C;

   subtype Std_Encode_H264_Slice_Header_Flags is Unsigned_32;
   Encode_H264_Slice_Header_Flags_Direct_Spatial_Mv_Pred_Flag : constant Unsigned_32 := 2 ** 0;
   Encode_H264_Slice_Header_Flags_Num_Ref_Idx_Active_Override_Flag : constant Unsigned_32 := 2 ** 1;

   type Std_Encode_H264_Slice_Header is record
      Flags                         : Std_Encode_H264_Slice_Header_Flags := 0;
      First_Mb_In_Slice             : Unsigned_32 := 0;
      Slice_Type                    : Unsigned_32 := 0;
      Slice_Alpha_C0_Offset_Div2    : Integer_8 := 0;
      Slice_Beta_Offset_Div2        : Integer_8 := 0;
      Slice_Qp_Delta                : Integer_8 := 0;
      Reserved1                     : Unsigned_8 := 0;
      Cabac_Init_Idc                : Unsigned_32 := 0;
      Disable_Deblocking_Filter_Idc : Unsigned_32 := 0;
      Weight_Table                  : System.Address := System.Null_Address;
   end record with Convention => C;

   subtype Std_Encode_H264_Picture_Info_Flags is Unsigned_32;
   Encode_H264_Picture_Info_Flags_Idr_Pic_Flag : constant Unsigned_32 := 2 ** 0;
   Encode_H264_Picture_Info_Flags_Is_Reference : constant Unsigned_32 := 2 ** 1;
   Encode_H264_Picture_Info_Flags_No_Output_Of_Prior_Pics_Flag : constant Unsigned_32 := 2 ** 2;
   Encode_H264_Picture_Info_Flags_Long_Term_Reference_Flag : constant Unsigned_32 := 2 ** 3;
   Encode_H264_Picture_Info_Flags_Adaptive_Ref_Pic_Marking_Mode_Flag : constant Unsigned_32 := 2 ** 4;

   type Unsigned_8_3 is array (0 .. 2) of Unsigned_8 with Convention => C;
   type Std_Encode_H264_Picture_Info is record
      Flags                : Std_Encode_H264_Picture_Info_Flags := 0;
      Seq_Parameter_Set_Id : Unsigned_8 := 0;
      Pic_Parameter_Set_Id : Unsigned_8 := 0;
      Idr_Pic_Id           : Unsigned_16 := 0;
      Primary_Pic_Type     : Unsigned_32 := 0;
      Frame_Num            : Unsigned_32 := 0;
      Pic_Order_Cnt        : Integer_32 := 0;
      Temporal_Id          : Unsigned_8 := 0;
      Reserved1            : Unsigned_8_3 := [others => 0];
      Ref_Lists            : System.Address := System.Null_Address;
   end record with Convention => C;

   subtype Std_Encode_H264_Reference_Info_Flags is Unsigned_32;
   Encode_H264_Reference_Info_Flags_Used_For_Long_Term_Reference : constant Unsigned_32 := 2 ** 0;

   type Std_Encode_H264_Reference_Info is record
      Flags               : Std_Encode_H264_Reference_Info_Flags := 0;
      Primary_Pic_Type    : Unsigned_32 := 0;
      Frame_Num           : Unsigned_32 := 0;
      Pic_Order_Cnt       : Integer_32 := 0;
      Long_Term_Pic_Num   : Unsigned_16 := 0;
      Long_Term_Frame_Idx : Unsigned_16 := 0;
      Temporal_Id         : Unsigned_8 := 0;
   end record with Convention => C;

   subtype Std_Encode_H264_Reference_Lists_Info_Flags is Unsigned_32;
   Encode_H264_Reference_Lists_Info_Flags_Ref_Pic_List_Modification_Flag_L0 : constant Unsigned_32 := 2 ** 0;
   Encode_H264_Reference_Lists_Info_Flags_Ref_Pic_List_Modification_Flag_L1 : constant Unsigned_32 := 2 ** 1;

   type Std_Encode_H264_Ref_List_Mod_Entry is record
      Modification_Of_Pic_Nums_Idc : Unsigned_32 := 0;
      Abs_Diff_Pic_Num_Minus1      : Unsigned_16 := 0;
      Long_Term_Pic_Num            : Unsigned_16 := 0;
   end record with Convention => C;

   type Unsigned_8_7 is array (0 .. 6) of Unsigned_8 with Convention => C;
   type Std_Encode_H264_Reference_Lists_Info is record
      Flags                        : Std_Encode_H264_Reference_Lists_Info_Flags := 0;
      Num_Ref_Idx_L0_Active_Minus1 : Unsigned_8 := 0;
      Num_Ref_Idx_L1_Active_Minus1 : Unsigned_8 := 0;
      Ref_Pic_List0                : Unsigned_8_32 := [others => 0];
      Ref_Pic_List1                : Unsigned_8_32 := [others => 0];
      Ref_List0_Mod_Op_Count       : Unsigned_8 := 0;
      Ref_List1_Mod_Op_Count       : Unsigned_8 := 0;
      Ref_Pic_Marking_Op_Count     : Unsigned_8 := 0;
      Reserved1                    : Unsigned_8_7 := [others => 0];
      Ref_List0_Mod_Operations     : System.Address := System.Null_Address;
      Ref_List1_Mod_Operations     : System.Address := System.Null_Address;
      Ref_Pic_Marking_Operations   : System.Address := System.Null_Address;
   end record with Convention => C;

   subtype Std_VP9_Color_Config_Flags is Unsigned_32;
   VP9_Color_Config_Flags_Color_Range : constant Unsigned_32 := 2 ** 0;

   type Std_VP9_Color_Config is record
      Flags         : Std_VP9_Color_Config_Flags := 0;
      Bit_Depth     : Unsigned_8 := 0;
      Subsampling_X : Unsigned_8 := 0;
      Subsampling_Y : Unsigned_8 := 0;
      Reserved1     : Unsigned_8 := 0;
      Color_Space   : Unsigned_32 := 0;
   end record with Convention => C;

   subtype Std_VP9_Loop_Filter_Flags is Unsigned_32;
   VP9_Loop_Filter_Flags_Loop_Filter_Delta_Enabled : constant Unsigned_32 := 2 ** 0;
   VP9_Loop_Filter_Flags_Loop_Filter_Delta_Update : constant Unsigned_32 := 2 ** 1;

   type Integer_8_4 is array (0 .. 3) of Integer_8 with Convention => C;
   type Integer_8_2 is array (0 .. 1) of Integer_8 with Convention => C;
   type Std_VP9_Loop_Filter is record
      Flags                   : Std_VP9_Loop_Filter_Flags := 0;
      Loop_Filter_Level       : Unsigned_8 := 0;
      Loop_Filter_Sharpness   : Unsigned_8 := 0;
      Update_Ref_Delta        : Unsigned_8 := 0;
      Loop_Filter_Ref_Deltas  : Integer_8_4 := [others => 0];
      Update_Mode_Delta       : Unsigned_8 := 0;
      Loop_Filter_Mode_Deltas : Integer_8_2 := [others => 0];
   end record with Convention => C;

   subtype Std_VP9_Segmentation_Flags is Unsigned_32;
   VP9_Segmentation_Flags_Segmentation_Update_Map : constant Unsigned_32 := 2 ** 0;
   VP9_Segmentation_Flags_Segmentation_Temporal_Update : constant Unsigned_32 := 2 ** 1;
   VP9_Segmentation_Flags_Segmentation_Update_Data : constant Unsigned_32 := 2 ** 2;
   VP9_Segmentation_Flags_Segmentation_Abs_Or_Delta_Update : constant Unsigned_32 := 2 ** 3;

   type Integer_16_8_4 is array (0 .. 7, 0 .. 3) of Integer_16 with Convention => C;
   type Std_VP9_Segmentation is record
      Flags                   : Std_VP9_Segmentation_Flags := 0;
      Segmentation_Tree_Probs : Unsigned_8_7 := [others => 0];
      Segmentation_Pred_Prob  : Unsigned_8_3 := [others => 0];
      Feature_Enabled         : Unsigned_8_8 := [others => 0];
      Feature_Data            : Integer_16_8_4 := [others => [others => 0]];
   end record with Convention => C;

   subtype Std_Decode_VP9_Picture_Info_Flags is Unsigned_32;
   Decode_VP9_Picture_Info_Flags_Error_Resilient_Mode : constant Unsigned_32 := 2 ** 0;
   Decode_VP9_Picture_Info_Flags_Intra_Only : constant Unsigned_32 := 2 ** 1;
   Decode_VP9_Picture_Info_Flags_Allow_High_Precision_Mv : constant Unsigned_32 := 2 ** 2;
   Decode_VP9_Picture_Info_Flags_Refresh_Frame_Context : constant Unsigned_32 := 2 ** 3;
   Decode_VP9_Picture_Info_Flags_Frame_Parallel_Decoding_Mode : constant Unsigned_32 := 2 ** 4;
   Decode_VP9_Picture_Info_Flags_Segmentation_Enabled : constant Unsigned_32 := 2 ** 5;
   Decode_VP9_Picture_Info_Flags_Show_Frame : constant Unsigned_32 := 2 ** 6;
   Decode_VP9_Picture_Info_Flags_Use_Prev_Frame_Mvs : constant Unsigned_32 := 2 ** 7;

   type Unsigned_16_3 is array (0 .. 2) of Unsigned_16 with Convention => C;
   type Std_Decode_VP9_Picture_Info is record
      Flags                    : Std_Decode_VP9_Picture_Info_Flags := 0;
      Profile                  : Unsigned_32 := 0;
      Frame_Type               : Unsigned_32 := 0;
      Frame_Context_Idx        : Unsigned_8 := 0;
      Reset_Frame_Context      : Unsigned_8 := 0;
      Refresh_Frame_Flags      : Unsigned_8 := 0;
      Ref_Frame_Sign_Bias_Mask : Unsigned_8 := 0;
      Interpolation_Filter     : Unsigned_32 := 0;
      Base_Q_Idx               : Unsigned_8 := 0;
      Delta_Q_Y_Dc             : Integer_8 := 0;
      Delta_Q_Uv_Dc            : Integer_8 := 0;
      Delta_Q_Uv_Ac            : Integer_8 := 0;
      Tile_Cols_Log2           : Unsigned_8 := 0;
      Tile_Rows_Log2           : Unsigned_8 := 0;
      Reserved1                : Unsigned_16_3 := [others => 0];
      Color_Config             : System.Address := System.Null_Address;
      Loop_Filter              : System.Address := System.Null_Address;
      Segmentation             : System.Address := System.Null_Address;
   end record with Convention => C;

   type Enumerate_Instance_Version_Call is access function
     (Api_Version : System.Address) return Result_Code
     with Convention => C;
   type Create_Instance_Call is access function
     (Create_Info : System.Address;
      Allocator   : System.Address;
      Instance    : System.Address) return Result_Code
     with Convention => C;
   type Enumerate_Instance_Layer_Properties_Call is access function
     (Property_Count : System.Address;
      Properties     : System.Address) return Result_Code
     with Convention => C;
   type Destroy_Instance_Call is access procedure
     (Instance  : System.Address;
      Allocator : System.Address)
     with Convention => C;
   type Create_Debug_Utils_Messenger_Call is access function
     (Instance    : System.Address;
      Create_Info : System.Address;
      Allocator   : System.Address;
      Messenger   : System.Address) return Result_Code
     with Convention => C;
   type Destroy_Debug_Utils_Messenger_Call is access procedure
     (Instance  : System.Address;
      Messenger : Handle;
      Allocator : System.Address)
     with Convention => C;
   type Enumerate_Physical_Devices_Call is access function
     (Instance              : System.Address;
      Physical_Device_Count : System.Address;
      Physical_Devices      : System.Address) return Result_Code
     with Convention => C;
   type Get_Physical_Device_Properties2_Call is access procedure
     (Physical_Device : System.Address;
      Properties      : System.Address)
     with Convention => C;
   type Get_Physical_Device_Features2_Call is access procedure
     (Physical_Device : System.Address;
      Features        : System.Address)
     with Convention => C;
   type Get_Physical_Device_Memory_Properties_Call is access procedure
     (Physical_Device   : System.Address;
      Memory_Properties : System.Address)
     with Convention => C;
   type Get_Physical_Device_Queue_Family_Properties2_Call is access procedure
     (Physical_Device             : System.Address;
      Queue_Family_Property_Count : System.Address;
      Queue_Family_Properties     : System.Address)
     with Convention => C;
   type Enumerate_Device_Extension_Properties_Call is access function
     (Physical_Device : System.Address;
      Layer_Name      : System.Address;
      Property_Count  : System.Address;
      Properties      : System.Address) return Result_Code
     with Convention => C;
   type Get_Physical_Device_Image_Format_Properties2_Call is access function
     (Physical_Device         : System.Address;
      Image_Format_Info       : System.Address;
      Image_Format_Properties : System.Address) return Result_Code
     with Convention => C;
   type Get_Physical_Device_External_Semaphore_Properties_Call is access procedure
     (Physical_Device               : System.Address;
      External_Semaphore_Info       : System.Address;
      External_Semaphore_Properties : System.Address)
     with Convention => C;
   type Get_Physical_Device_Video_Capabilities_Call is access function
     (Physical_Device : System.Address;
      Video_Profile   : System.Address;
      Capabilities    : System.Address) return Result_Code
     with Convention => C;
   type Get_Physical_Device_Video_Format_Properties_Call is access function
     (Physical_Device             : System.Address;
      Video_Format_Info           : System.Address;
      Video_Format_Property_Count : System.Address;
      Video_Format_Properties     : System.Address) return Result_Code
     with Convention => C;
   type Create_Device_Call is access function
     (Physical_Device : System.Address;
      Create_Info     : System.Address;
      Allocator       : System.Address;
      Device          : System.Address) return Result_Code
     with Convention => C;
   type Get_Device_Proc_Addr_Call is access function
     (Device : System.Address;
      Name   : System.Address) return System.Address
     with Convention => C;
   type Destroy_Device_Call is access procedure
     (Device    : System.Address;
      Allocator : System.Address)
     with Convention => C;
   type Get_Device_Queue_Call is access procedure
     (Device             : System.Address;
      Queue_Family_Index : Unsigned_32;
      Queue_Index        : Unsigned_32;
      Queue              : System.Address)
     with Convention => C;
   type Device_Wait_Idle_Call is access function
     (Device : System.Address) return Result_Code
     with Convention => C;
   type Create_Command_Pool_Call is access function
     (Device       : System.Address;
      Create_Info  : System.Address;
      Allocator    : System.Address;
      Command_Pool : System.Address) return Result_Code
     with Convention => C;
   type Destroy_Command_Pool_Call is access procedure
     (Device       : System.Address;
      Command_Pool : Handle;
      Allocator    : System.Address)
     with Convention => C;
   type Allocate_Command_Buffers_Call is access function
     (Device          : System.Address;
      Allocate_Info   : System.Address;
      Command_Buffers : System.Address) return Result_Code
     with Convention => C;
   type Begin_Command_Buffer_Call is access function
     (Command_Buffer : System.Address;
      Begin_Info     : System.Address) return Result_Code
     with Convention => C;
   type End_Command_Buffer_Call is access function
     (Command_Buffer : System.Address) return Result_Code
     with Convention => C;
   type Queue_Submit2_Call is access function
     (Queue        : System.Address;
      Submit_Count : Unsigned_32;
      Submits      : System.Address;
      Fence        : Handle) return Result_Code
     with Convention => C;
   type Create_Fence_Call is access function
     (Device      : System.Address;
      Create_Info : System.Address;
      Allocator   : System.Address;
      Fence       : System.Address) return Result_Code
     with Convention => C;
   type Destroy_Fence_Call is access procedure
     (Device    : System.Address;
      Fence     : Handle;
      Allocator : System.Address)
     with Convention => C;
   type Wait_For_Fences_Call is access function
     (Device      : System.Address;
      Fence_Count : Unsigned_32;
      Fences      : System.Address;
      Wait_All    : Unsigned_32;
      Timeout     : Unsigned_64) return Result_Code
     with Convention => C;
   type Reset_Fences_Call is access function
     (Device      : System.Address;
      Fence_Count : Unsigned_32;
      Fences      : System.Address) return Result_Code
     with Convention => C;
   type Create_Semaphore_Call is access function
     (Device      : System.Address;
      Create_Info : System.Address;
      Allocator   : System.Address;
      Semaphore   : System.Address) return Result_Code
     with Convention => C;
   type Destroy_Semaphore_Call is access procedure
     (Device    : System.Address;
      Semaphore : Handle;
      Allocator : System.Address)
     with Convention => C;
   type Wait_Semaphores_Call is access function
     (Device    : System.Address;
      Wait_Info : System.Address;
      Timeout   : Unsigned_64) return Result_Code
     with Convention => C;
   type Get_Semaphore_Counter_Value_Call is access function
     (Device    : System.Address;
      Semaphore : Handle;
      Value     : System.Address) return Result_Code
     with Convention => C;
   type Create_Buffer_Call is access function
     (Device      : System.Address;
      Create_Info : System.Address;
      Allocator   : System.Address;
      Buffer      : System.Address) return Result_Code
     with Convention => C;
   type Destroy_Buffer_Call is access procedure
     (Device    : System.Address;
      Buffer    : Handle;
      Allocator : System.Address)
     with Convention => C;
   type Get_Buffer_Memory_Requirements_Call is access procedure
     (Device              : System.Address;
      Buffer              : Handle;
      Memory_Requirements : System.Address)
     with Convention => C;
   type Bind_Buffer_Memory_Call is access function
     (Device        : System.Address;
      Buffer        : Handle;
      Memory        : Handle;
      Memory_Offset : Unsigned_64) return Result_Code
     with Convention => C;
   type Create_Image_Call is access function
     (Device      : System.Address;
      Create_Info : System.Address;
      Allocator   : System.Address;
      Image       : System.Address) return Result_Code
     with Convention => C;
   type Destroy_Image_Call is access procedure
     (Device    : System.Address;
      Image     : Handle;
      Allocator : System.Address)
     with Convention => C;
   type Get_Image_Memory_Requirements_Call is access procedure
     (Device              : System.Address;
      Image               : Handle;
      Memory_Requirements : System.Address)
     with Convention => C;
   type Bind_Image_Memory_Call is access function
     (Device        : System.Address;
      Image         : Handle;
      Memory        : Handle;
      Memory_Offset : Unsigned_64) return Result_Code
     with Convention => C;
   type Create_Image_View_Call is access function
     (Device      : System.Address;
      Create_Info : System.Address;
      Allocator   : System.Address;
      View        : System.Address) return Result_Code
     with Convention => C;
   type Destroy_Image_View_Call is access procedure
     (Device     : System.Address;
      Image_View : Handle;
      Allocator  : System.Address)
     with Convention => C;
   type Allocate_Memory_Call is access function
     (Device        : System.Address;
      Allocate_Info : System.Address;
      Allocator     : System.Address;
      Memory        : System.Address) return Result_Code
     with Convention => C;
   type Free_Memory_Call is access procedure
     (Device    : System.Address;
      Memory    : Handle;
      Allocator : System.Address)
     with Convention => C;
   type Map_Memory_Call is access function
     (Device : System.Address;
      Memory : Handle;
      Offset : Unsigned_64;
      Size   : Unsigned_64;
      Flags  : Unsigned_32;
      Data   : System.Address) return Result_Code
     with Convention => C;
   type Unmap_Memory_Call is access procedure
     (Device : System.Address;
      Memory : Handle)
     with Convention => C;
   type Invalidate_Mapped_Memory_Ranges_Call is access function
     (Device             : System.Address;
      Memory_Range_Count : Unsigned_32;
      Memory_Ranges      : System.Address) return Result_Code
     with Convention => C;
   type Flush_Mapped_Memory_Ranges_Call is access function
     (Device             : System.Address;
      Memory_Range_Count : Unsigned_32;
      Memory_Ranges      : System.Address) return Result_Code
     with Convention => C;
   type Get_Memory_Fd_Call is access function
     (Device      : System.Address;
      Get_Fd_Info : System.Address;
      Fd          : System.Address) return Result_Code
     with Convention => C;
   type Get_Memory_Win32_Handle_Call is access function
     (Device                : System.Address;
      Get_Win32_Handle_Info : System.Address;
      Handle                : System.Address) return Result_Code
     with Convention => C;
   type Get_Semaphore_Fd_Call is access function
     (Device      : System.Address;
      Get_Fd_Info : System.Address;
      Fd          : System.Address) return Result_Code
     with Convention => C;
   type Get_Semaphore_Win32_Handle_Call is access function
     (Device                : System.Address;
      Get_Win32_Handle_Info : System.Address;
      Handle                : System.Address) return Result_Code
     with Convention => C;
   type Import_Semaphore_Fd_Call is access function
     (Device                   : System.Address;
      Import_Semaphore_Fd_Info : System.Address) return Result_Code
     with Convention => C;
   type Cmd_Pipeline_Barrier2_Call is access procedure
     (Command_Buffer  : System.Address;
      Dependency_Info : System.Address)
     with Convention => C;
   type Cmd_Copy_Buffer_Call is access procedure
     (Command_Buffer : System.Address;
      Src_Buffer     : Handle;
      Dst_Buffer     : Handle;
      Region_Count   : Unsigned_32;
      Regions        : System.Address)
     with Convention => C;
   type Cmd_Copy_Buffer_To_Image_Call is access procedure
     (Command_Buffer   : System.Address;
      Src_Buffer       : Handle;
      Dst_Image        : Handle;
      Dst_Image_Layout : Unsigned_32;
      Region_Count     : Unsigned_32;
      Regions          : System.Address)
     with Convention => C;
   type Cmd_Copy_Image_To_Buffer_Call is access procedure
     (Command_Buffer   : System.Address;
      Src_Image        : Handle;
      Src_Image_Layout : Unsigned_32;
      Dst_Buffer       : Handle;
      Region_Count     : Unsigned_32;
      Regions          : System.Address)
     with Convention => C;
   type Create_Query_Pool_Call is access function
     (Device      : System.Address;
      Create_Info : System.Address;
      Allocator   : System.Address;
      Query_Pool  : System.Address) return Result_Code
     with Convention => C;
   type Destroy_Query_Pool_Call is access procedure
     (Device     : System.Address;
      Query_Pool : Handle;
      Allocator  : System.Address)
     with Convention => C;
   type Cmd_Reset_Query_Pool_Call is access procedure
     (Command_Buffer : System.Address;
      Query_Pool     : Handle;
      First_Query    : Unsigned_32;
      Query_Count    : Unsigned_32)
     with Convention => C;
   type Cmd_Begin_Query_Call is access procedure
     (Command_Buffer : System.Address;
      Query_Pool     : Handle;
      Query          : Unsigned_32;
      Flags          : Unsigned_32)
     with Convention => C;
   type Cmd_End_Query_Call is access procedure
     (Command_Buffer : System.Address;
      Query_Pool     : Handle;
      Query          : Unsigned_32)
     with Convention => C;
   type Get_Query_Pool_Results_Call is access function
     (Device      : System.Address;
      Query_Pool  : Handle;
      First_Query : Unsigned_32;
      Query_Count : Unsigned_32;
      Data_Size   : Interfaces.C.size_t;
      Data        : System.Address;
      Stride      : Unsigned_64;
      Flags       : Unsigned_32) return Result_Code
     with Convention => C;
   type Create_Video_Session_Call is access function
     (Device        : System.Address;
      Create_Info   : System.Address;
      Allocator     : System.Address;
      Video_Session : System.Address) return Result_Code
     with Convention => C;
   type Destroy_Video_Session_Call is access procedure
     (Device        : System.Address;
      Video_Session : Handle;
      Allocator     : System.Address)
     with Convention => C;
   type Get_Video_Session_Memory_Requirements_Call is access function
     (Device                    : System.Address;
      Video_Session             : Handle;
      Memory_Requirements_Count : System.Address;
      Memory_Requirements       : System.Address) return Result_Code
     with Convention => C;
   type Bind_Video_Session_Memory_Call is access function
     (Device                         : System.Address;
      Video_Session                  : Handle;
      Bind_Session_Memory_Info_Count : Unsigned_32;
      Bind_Session_Memory_Infos      : System.Address) return Result_Code
     with Convention => C;
   type Create_Video_Session_Parameters_Call is access function
     (Device                   : System.Address;
      Create_Info              : System.Address;
      Allocator                : System.Address;
      Video_Session_Parameters : System.Address) return Result_Code
     with Convention => C;
   type Destroy_Video_Session_Parameters_Call is access procedure
     (Device                   : System.Address;
      Video_Session_Parameters : Handle;
      Allocator                : System.Address)
     with Convention => C;
   type Update_Video_Session_Parameters_Call is access function
     (Device                   : System.Address;
      Video_Session_Parameters : Handle;
      Update_Info              : System.Address) return Result_Code
     with Convention => C;
   type Cmd_Begin_Video_Coding_Call is access procedure
     (Command_Buffer : System.Address;
      Begin_Info     : System.Address)
     with Convention => C;
   type Cmd_End_Video_Coding_Call is access procedure
     (Command_Buffer  : System.Address;
      End_Coding_Info : System.Address)
     with Convention => C;
   type Cmd_Control_Video_Coding_Call is access procedure
     (Command_Buffer      : System.Address;
      Coding_Control_Info : System.Address)
     with Convention => C;
   type Cmd_Decode_Video_Call is access procedure
     (Command_Buffer : System.Address;
      Decode_Info    : System.Address)
     with Convention => C;
   type Cmd_Encode_Video_Call is access procedure
     (Command_Buffer : System.Address;
      Encode_Info    : System.Address)
     with Convention => C;
   type Get_Encoded_Video_Session_Parameters_Call is access function
     (Device                        : System.Address;
      Video_Session_Parameters_Info : System.Address;
      Feedback_Info                 : System.Address;
      Data_Size                     : System.Address;
      Data                          : System.Address) return Result_Code
     with Convention => C;
   type Create_Shader_Module_Call is access function
     (Device        : System.Address;
      Create_Info   : System.Address;
      Allocator     : System.Address;
      Shader_Module : System.Address) return Result_Code
     with Convention => C;
   type Destroy_Shader_Module_Call is access procedure
     (Device        : System.Address;
      Shader_Module : Handle;
      Allocator     : System.Address)
     with Convention => C;
   type Create_Descriptor_Set_Layout_Call is access function
     (Device      : System.Address;
      Create_Info : System.Address;
      Allocator   : System.Address;
      Set_Layout  : System.Address) return Result_Code
     with Convention => C;
   type Destroy_Descriptor_Set_Layout_Call is access procedure
     (Device                : System.Address;
      Descriptor_Set_Layout : Handle;
      Allocator             : System.Address)
     with Convention => C;
   type Create_Pipeline_Layout_Call is access function
     (Device          : System.Address;
      Create_Info     : System.Address;
      Allocator       : System.Address;
      Pipeline_Layout : System.Address) return Result_Code
     with Convention => C;
   type Destroy_Pipeline_Layout_Call is access procedure
     (Device          : System.Address;
      Pipeline_Layout : Handle;
      Allocator       : System.Address)
     with Convention => C;
   type Create_Compute_Pipelines_Call is access function
     (Device            : System.Address;
      Pipeline_Cache    : Handle;
      Create_Info_Count : Unsigned_32;
      Create_Infos      : System.Address;
      Allocator         : System.Address;
      Pipelines         : System.Address) return Result_Code
     with Convention => C;
   type Destroy_Pipeline_Call is access procedure
     (Device    : System.Address;
      Pipeline  : Handle;
      Allocator : System.Address)
     with Convention => C;
   type Create_Descriptor_Pool_Call is access function
     (Device          : System.Address;
      Create_Info     : System.Address;
      Allocator       : System.Address;
      Descriptor_Pool : System.Address) return Result_Code
     with Convention => C;
   type Destroy_Descriptor_Pool_Call is access procedure
     (Device          : System.Address;
      Descriptor_Pool : Handle;
      Allocator       : System.Address)
     with Convention => C;
   type Allocate_Descriptor_Sets_Call is access function
     (Device          : System.Address;
      Allocate_Info   : System.Address;
      Descriptor_Sets : System.Address) return Result_Code
     with Convention => C;
   type Update_Descriptor_Sets_Call is access procedure
     (Device                 : System.Address;
      Descriptor_Write_Count : Unsigned_32;
      Descriptor_Writes      : System.Address;
      Descriptor_Copy_Count  : Unsigned_32;
      Descriptor_Copies      : System.Address)
     with Convention => C;
   type Cmd_Bind_Pipeline_Call is access procedure
     (Command_Buffer      : System.Address;
      Pipeline_Bind_Point : Unsigned_32;
      Pipeline            : Handle)
     with Convention => C;
   type Cmd_Bind_Descriptor_Sets_Call is access procedure
     (Command_Buffer       : System.Address;
      Pipeline_Bind_Point  : Unsigned_32;
      Layout               : Handle;
      First_Set            : Unsigned_32;
      Descriptor_Set_Count : Unsigned_32;
      Descriptor_Sets      : System.Address;
      Dynamic_Offset_Count : Unsigned_32;
      Dynamic_Offsets      : System.Address)
     with Convention => C;
   type Cmd_Push_Constants_Call is access procedure
     (Command_Buffer : System.Address;
      Layout         : Handle;
      Stage_Flags    : Unsigned_32;
      Offset         : Unsigned_32;
      Size           : Unsigned_32;
      Values         : System.Address)
     with Convention => C;
   type Cmd_Dispatch_Call is access procedure
     (Command_Buffer : System.Address;
      Group_Count_X  : Unsigned_32;
      Group_Count_Y  : Unsigned_32;
      Group_Count_Z  : Unsigned_32)
     with Convention => C;

end Videolib.Internal.Vulkan.API;
