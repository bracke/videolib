with System;
with Videolib.Internal.Vulkan.API;

--  The entry points of the Vulkan library, found by name at run time.
package Videolib.Internal.Vulkan.Calls is

   use Videolib.Internal.Vulkan.API;

   --  Those that need no instance.
   type Library_Calls is record
      Enumerate_Instance_Version          : Enumerate_Instance_Version_Call;
      Create_Instance                     : Create_Instance_Call;
      Enumerate_Instance_Layer_Properties : Enumerate_Instance_Layer_Properties_Call;
   end record;

   --  Those of an instance.
   type Instance_Calls is record
      Destroy_Instance                                  : Destroy_Instance_Call;
      Create_Debug_Utils_Messenger                      : Create_Debug_Utils_Messenger_Call;
      Destroy_Debug_Utils_Messenger                     : Destroy_Debug_Utils_Messenger_Call;
      Enumerate_Physical_Devices                        : Enumerate_Physical_Devices_Call;
      Get_Physical_Device_Properties2                   : Get_Physical_Device_Properties2_Call;
      Get_Physical_Device_Features2                     : Get_Physical_Device_Features2_Call;
      Get_Physical_Device_Memory_Properties             : Get_Physical_Device_Memory_Properties_Call;
      Get_Physical_Device_Queue_Family_Properties2      : Get_Physical_Device_Queue_Family_Properties2_Call;
      Enumerate_Device_Extension_Properties             : Enumerate_Device_Extension_Properties_Call;
      Get_Physical_Device_Image_Format_Properties2      : Get_Physical_Device_Image_Format_Properties2_Call;
      Get_Physical_Device_External_Semaphore_Properties : Get_Physical_Device_External_Semaphore_Properties_Call;
      Get_Physical_Device_Video_Capabilities            : Get_Physical_Device_Video_Capabilities_Call;
      Get_Physical_Device_Video_Format_Properties       : Get_Physical_Device_Video_Format_Properties_Call;
      Create_Device                                     : Create_Device_Call;
      Get_Device_Proc_Addr                              : Get_Device_Proc_Addr_Call;
   end record;

   --  Those of a device.
   type Device_Calls is record
      Destroy_Device                        : Destroy_Device_Call;
      Get_Device_Queue                      : Get_Device_Queue_Call;
      Device_Wait_Idle                      : Device_Wait_Idle_Call;
      Create_Command_Pool                   : Create_Command_Pool_Call;
      Destroy_Command_Pool                  : Destroy_Command_Pool_Call;
      Allocate_Command_Buffers              : Allocate_Command_Buffers_Call;
      Begin_Command_Buffer                  : Begin_Command_Buffer_Call;
      End_Command_Buffer                    : End_Command_Buffer_Call;
      Queue_Submit2                         : Queue_Submit2_Call;
      Create_Fence                          : Create_Fence_Call;
      Destroy_Fence                         : Destroy_Fence_Call;
      Wait_For_Fences                       : Wait_For_Fences_Call;
      Reset_Fences                          : Reset_Fences_Call;
      Create_Semaphore                      : Create_Semaphore_Call;
      Destroy_Semaphore                     : Destroy_Semaphore_Call;
      Wait_Semaphores                       : Wait_Semaphores_Call;
      Get_Semaphore_Counter_Value           : Get_Semaphore_Counter_Value_Call;
      Create_Buffer                         : Create_Buffer_Call;
      Destroy_Buffer                        : Destroy_Buffer_Call;
      Get_Buffer_Memory_Requirements        : Get_Buffer_Memory_Requirements_Call;
      Bind_Buffer_Memory                    : Bind_Buffer_Memory_Call;
      Create_Image                          : Create_Image_Call;
      Destroy_Image                         : Destroy_Image_Call;
      Get_Image_Memory_Requirements         : Get_Image_Memory_Requirements_Call;
      Bind_Image_Memory                     : Bind_Image_Memory_Call;
      Create_Image_View                     : Create_Image_View_Call;
      Destroy_Image_View                    : Destroy_Image_View_Call;
      Allocate_Memory                       : Allocate_Memory_Call;
      Free_Memory                           : Free_Memory_Call;
      Map_Memory                            : Map_Memory_Call;
      Unmap_Memory                          : Unmap_Memory_Call;
      Invalidate_Mapped_Memory_Ranges       : Invalidate_Mapped_Memory_Ranges_Call;
      Flush_Mapped_Memory_Ranges            : Flush_Mapped_Memory_Ranges_Call;
      Get_Memory_Fd                         : Get_Memory_Fd_Call;
      Get_Memory_Win32_Handle               : Get_Memory_Win32_Handle_Call;
      Get_Semaphore_Fd                      : Get_Semaphore_Fd_Call;
      Get_Semaphore_Win32_Handle            : Get_Semaphore_Win32_Handle_Call;
      Import_Semaphore_Fd                   : Import_Semaphore_Fd_Call;
      Cmd_Pipeline_Barrier2                 : Cmd_Pipeline_Barrier2_Call;
      Cmd_Copy_Buffer                       : Cmd_Copy_Buffer_Call;
      Cmd_Copy_Buffer_To_Image              : Cmd_Copy_Buffer_To_Image_Call;
      Cmd_Copy_Image_To_Buffer              : Cmd_Copy_Image_To_Buffer_Call;
      Create_Query_Pool                     : Create_Query_Pool_Call;
      Destroy_Query_Pool                    : Destroy_Query_Pool_Call;
      Cmd_Reset_Query_Pool                  : Cmd_Reset_Query_Pool_Call;
      Cmd_Begin_Query                       : Cmd_Begin_Query_Call;
      Cmd_End_Query                         : Cmd_End_Query_Call;
      Get_Query_Pool_Results                : Get_Query_Pool_Results_Call;
      Create_Video_Session                  : Create_Video_Session_Call;
      Destroy_Video_Session                 : Destroy_Video_Session_Call;
      Get_Video_Session_Memory_Requirements : Get_Video_Session_Memory_Requirements_Call;
      Bind_Video_Session_Memory             : Bind_Video_Session_Memory_Call;
      Create_Video_Session_Parameters       : Create_Video_Session_Parameters_Call;
      Destroy_Video_Session_Parameters      : Destroy_Video_Session_Parameters_Call;
      Update_Video_Session_Parameters       : Update_Video_Session_Parameters_Call;
      Cmd_Begin_Video_Coding                : Cmd_Begin_Video_Coding_Call;
      Cmd_End_Video_Coding                  : Cmd_End_Video_Coding_Call;
      Cmd_Control_Video_Coding              : Cmd_Control_Video_Coding_Call;
      Cmd_Decode_Video                      : Cmd_Decode_Video_Call;
      Cmd_Encode_Video                      : Cmd_Encode_Video_Call;
      Get_Encoded_Video_Session_Parameters  : Get_Encoded_Video_Session_Parameters_Call;
      Create_Shader_Module                  : Create_Shader_Module_Call;
      Destroy_Shader_Module                 : Destroy_Shader_Module_Call;
      Create_Descriptor_Set_Layout          : Create_Descriptor_Set_Layout_Call;
      Destroy_Descriptor_Set_Layout         : Destroy_Descriptor_Set_Layout_Call;
      Create_Pipeline_Layout                : Create_Pipeline_Layout_Call;
      Destroy_Pipeline_Layout               : Destroy_Pipeline_Layout_Call;
      Create_Compute_Pipelines              : Create_Compute_Pipelines_Call;
      Destroy_Pipeline                      : Destroy_Pipeline_Call;
      Create_Descriptor_Pool                : Create_Descriptor_Pool_Call;
      Destroy_Descriptor_Pool               : Destroy_Descriptor_Pool_Call;
      Allocate_Descriptor_Sets              : Allocate_Descriptor_Sets_Call;
      Update_Descriptor_Sets                : Update_Descriptor_Sets_Call;
      Cmd_Bind_Pipeline                     : Cmd_Bind_Pipeline_Call;
      Cmd_Bind_Descriptor_Sets              : Cmd_Bind_Descriptor_Sets_Call;
      Cmd_Push_Constants                    : Cmd_Push_Constants_Call;
      Cmd_Dispatch                          : Cmd_Dispatch_Call;
   end record;

   --  How a name is looked up: vkGetInstanceProcAddr or vkGetDeviceProcAddr. The name ends with a zero byte.
   type Finder is access function (Object : System.Address; Name : System.Address) return System.Address
     with Convention => C;

   --  Look up all entry points of a kind. Found tells whether all were there but those of extensions that need not be.
   procedure Load (Find : Finder; Table : out Library_Calls; Found : out Boolean);
   procedure Load (Find : Finder; Instance : System.Address; Table : out Instance_Calls; Found : out Boolean);
   procedure Load (Find : Finder; Device : System.Address; Table : out Device_Calls; Found : out Boolean);

end Videolib.Internal.Vulkan.Calls;
