with Ada.Unchecked_Conversion;

package body Videolib.Internal.Vulkan.Calls is

   use type System.Address;

   function Look_Up (Find : Finder; Object : System.Address; Name : String) return System.Address is
      Text : aliased constant String := Name & Character'Val (0);
   begin
      return Find (Object, Text'Address);
   end Look_Up;

   --  Look up one entry point. A Needed one that is missing makes Found False.
   generic
      type Call is private;
   procedure Take
     (Find : Finder; Object : System.Address; Name : String; Needed : Boolean; Item : out Call; Found : in out Boolean);

   procedure Take
     (Find : Finder; Object : System.Address; Name : String; Needed : Boolean; Item : out Call; Found : in out Boolean)
   is
      function To_Call is new Ada.Unchecked_Conversion (System.Address, Call);
      Place : constant System.Address := Look_Up (Find, Object, Name);
   begin
      Item := To_Call (Place);
      Found := Found and then (not Needed or else Place /= System.Null_Address);
   end Take;

   procedure Take_It is new Take (Enumerate_Instance_Version_Call);
   procedure Take_It is new Take (Create_Instance_Call);
   procedure Take_It is new Take (Enumerate_Instance_Layer_Properties_Call);
   procedure Take_It is new Take (Destroy_Instance_Call);
   procedure Take_It is new Take (Create_Debug_Utils_Messenger_Call);
   procedure Take_It is new Take (Destroy_Debug_Utils_Messenger_Call);
   procedure Take_It is new Take (Enumerate_Physical_Devices_Call);
   procedure Take_It is new Take (Get_Physical_Device_Properties2_Call);
   procedure Take_It is new Take (Get_Physical_Device_Features2_Call);
   procedure Take_It is new Take (Get_Physical_Device_Memory_Properties_Call);
   procedure Take_It is new Take (Get_Physical_Device_Queue_Family_Properties2_Call);
   procedure Take_It is new Take (Enumerate_Device_Extension_Properties_Call);
   procedure Take_It is new Take (Get_Physical_Device_Image_Format_Properties2_Call);
   procedure Take_It is new Take (Get_Physical_Device_External_Semaphore_Properties_Call);
   procedure Take_It is new Take (Get_Physical_Device_Video_Capabilities_Call);
   procedure Take_It is new Take (Get_Physical_Device_Video_Format_Properties_Call);
   procedure Take_It is new Take (Create_Device_Call);
   procedure Take_It is new Take (Get_Device_Proc_Addr_Call);
   procedure Take_It is new Take (Destroy_Device_Call);
   procedure Take_It is new Take (Get_Device_Queue_Call);
   procedure Take_It is new Take (Device_Wait_Idle_Call);
   procedure Take_It is new Take (Create_Command_Pool_Call);
   procedure Take_It is new Take (Destroy_Command_Pool_Call);
   procedure Take_It is new Take (Allocate_Command_Buffers_Call);
   procedure Take_It is new Take (Begin_Command_Buffer_Call);
   procedure Take_It is new Take (End_Command_Buffer_Call);
   procedure Take_It is new Take (Queue_Submit2_Call);
   procedure Take_It is new Take (Create_Fence_Call);
   procedure Take_It is new Take (Destroy_Fence_Call);
   procedure Take_It is new Take (Wait_For_Fences_Call);
   procedure Take_It is new Take (Reset_Fences_Call);
   procedure Take_It is new Take (Create_Semaphore_Call);
   procedure Take_It is new Take (Destroy_Semaphore_Call);
   procedure Take_It is new Take (Wait_Semaphores_Call);
   procedure Take_It is new Take (Get_Semaphore_Counter_Value_Call);
   procedure Take_It is new Take (Create_Buffer_Call);
   procedure Take_It is new Take (Destroy_Buffer_Call);
   procedure Take_It is new Take (Get_Buffer_Memory_Requirements_Call);
   procedure Take_It is new Take (Bind_Buffer_Memory_Call);
   procedure Take_It is new Take (Create_Image_Call);
   procedure Take_It is new Take (Destroy_Image_Call);
   procedure Take_It is new Take (Get_Image_Memory_Requirements_Call);
   procedure Take_It is new Take (Bind_Image_Memory_Call);
   procedure Take_It is new Take (Create_Image_View_Call);
   procedure Take_It is new Take (Destroy_Image_View_Call);
   procedure Take_It is new Take (Allocate_Memory_Call);
   procedure Take_It is new Take (Free_Memory_Call);
   procedure Take_It is new Take (Map_Memory_Call);
   procedure Take_It is new Take (Unmap_Memory_Call);
   procedure Take_It is new Take (Invalidate_Mapped_Memory_Ranges_Call);
   procedure Take_It is new Take (Flush_Mapped_Memory_Ranges_Call);
   procedure Take_It is new Take (Get_Memory_Fd_Call);
   procedure Take_It is new Take (Get_Memory_Win32_Handle_Call);
   procedure Take_It is new Take (Get_Semaphore_Fd_Call);
   procedure Take_It is new Take (Get_Semaphore_Win32_Handle_Call);
   procedure Take_It is new Take (Import_Semaphore_Fd_Call);
   procedure Take_It is new Take (Cmd_Pipeline_Barrier2_Call);
   procedure Take_It is new Take (Cmd_Copy_Buffer_Call);
   procedure Take_It is new Take (Cmd_Copy_Buffer_To_Image_Call);
   procedure Take_It is new Take (Cmd_Copy_Image_To_Buffer_Call);
   procedure Take_It is new Take (Create_Query_Pool_Call);
   procedure Take_It is new Take (Destroy_Query_Pool_Call);
   procedure Take_It is new Take (Cmd_Reset_Query_Pool_Call);
   procedure Take_It is new Take (Cmd_Begin_Query_Call);
   procedure Take_It is new Take (Cmd_End_Query_Call);
   procedure Take_It is new Take (Get_Query_Pool_Results_Call);
   procedure Take_It is new Take (Create_Video_Session_Call);
   procedure Take_It is new Take (Destroy_Video_Session_Call);
   procedure Take_It is new Take (Get_Video_Session_Memory_Requirements_Call);
   procedure Take_It is new Take (Bind_Video_Session_Memory_Call);
   procedure Take_It is new Take (Create_Video_Session_Parameters_Call);
   procedure Take_It is new Take (Destroy_Video_Session_Parameters_Call);
   procedure Take_It is new Take (Update_Video_Session_Parameters_Call);
   procedure Take_It is new Take (Cmd_Begin_Video_Coding_Call);
   procedure Take_It is new Take (Cmd_End_Video_Coding_Call);
   procedure Take_It is new Take (Cmd_Control_Video_Coding_Call);
   procedure Take_It is new Take (Cmd_Decode_Video_Call);
   procedure Take_It is new Take (Cmd_Encode_Video_Call);
   procedure Take_It is new Take (Get_Encoded_Video_Session_Parameters_Call);
   procedure Take_It is new Take (Create_Shader_Module_Call);
   procedure Take_It is new Take (Destroy_Shader_Module_Call);
   procedure Take_It is new Take (Create_Descriptor_Set_Layout_Call);
   procedure Take_It is new Take (Destroy_Descriptor_Set_Layout_Call);
   procedure Take_It is new Take (Create_Pipeline_Layout_Call);
   procedure Take_It is new Take (Destroy_Pipeline_Layout_Call);
   procedure Take_It is new Take (Create_Compute_Pipelines_Call);
   procedure Take_It is new Take (Destroy_Pipeline_Call);
   procedure Take_It is new Take (Create_Descriptor_Pool_Call);
   procedure Take_It is new Take (Destroy_Descriptor_Pool_Call);
   procedure Take_It is new Take (Allocate_Descriptor_Sets_Call);
   procedure Take_It is new Take (Update_Descriptor_Sets_Call);
   procedure Take_It is new Take (Cmd_Bind_Pipeline_Call);
   procedure Take_It is new Take (Cmd_Bind_Descriptor_Sets_Call);
   procedure Take_It is new Take (Cmd_Push_Constants_Call);
   procedure Take_It is new Take (Cmd_Dispatch_Call);

   procedure Load (Find : Finder; Table : out Library_Calls; Found : out Boolean) is
   begin
      Found := True;
      Take_It (Find, System.Null_Address, "vkEnumerateInstanceVersion", True, Table.Enumerate_Instance_Version, Found);
      Take_It (Find, System.Null_Address, "vkCreateInstance", True, Table.Create_Instance, Found);
      Take_It
        (Find, System.Null_Address, "vkEnumerateInstanceLayerProperties", False,
         Table.Enumerate_Instance_Layer_Properties, Found);
   end Load;

   procedure Load (Find : Finder; Instance : System.Address; Table : out Instance_Calls; Found : out Boolean) is
   begin
      Found := True;
      Take_It (Find, Instance, "vkDestroyInstance", True, Table.Destroy_Instance, Found);
      Take_It (Find, Instance, "vkCreateDebugUtilsMessengerEXT", False, Table.Create_Debug_Utils_Messenger, Found);
      Take_It (Find, Instance, "vkDestroyDebugUtilsMessengerEXT", False, Table.Destroy_Debug_Utils_Messenger, Found);
      Take_It (Find, Instance, "vkEnumeratePhysicalDevices", True, Table.Enumerate_Physical_Devices, Found);
      Take_It (Find, Instance, "vkGetPhysicalDeviceProperties2", True, Table.Get_Physical_Device_Properties2, Found);
      Take_It (Find, Instance, "vkGetPhysicalDeviceFeatures2", True, Table.Get_Physical_Device_Features2, Found);
      Take_It
        (Find, Instance, "vkGetPhysicalDeviceMemoryProperties", True,
         Table.Get_Physical_Device_Memory_Properties, Found);
      Take_It
        (Find, Instance, "vkGetPhysicalDeviceQueueFamilyProperties2", True,
         Table.Get_Physical_Device_Queue_Family_Properties2, Found);
      Take_It
        (Find, Instance, "vkEnumerateDeviceExtensionProperties", True,
         Table.Enumerate_Device_Extension_Properties, Found);
      Take_It
        (Find, Instance, "vkGetPhysicalDeviceImageFormatProperties2", True,
         Table.Get_Physical_Device_Image_Format_Properties2, Found);
      Take_It
        (Find, Instance, "vkGetPhysicalDeviceExternalSemaphoreProperties", True,
         Table.Get_Physical_Device_External_Semaphore_Properties, Found);
      Take_It
        (Find, Instance, "vkGetPhysicalDeviceVideoCapabilitiesKHR", False,
         Table.Get_Physical_Device_Video_Capabilities, Found);
      Take_It
        (Find, Instance, "vkGetPhysicalDeviceVideoFormatPropertiesKHR", False,
         Table.Get_Physical_Device_Video_Format_Properties, Found);
      Take_It (Find, Instance, "vkCreateDevice", True, Table.Create_Device, Found);
      Take_It (Find, Instance, "vkGetDeviceProcAddr", True, Table.Get_Device_Proc_Addr, Found);
   end Load;

   procedure Load (Find : Finder; Device : System.Address; Table : out Device_Calls; Found : out Boolean) is
   begin
      Found := True;
      Take_It (Find, Device, "vkDestroyDevice", True, Table.Destroy_Device, Found);
      Take_It (Find, Device, "vkGetDeviceQueue", True, Table.Get_Device_Queue, Found);
      Take_It (Find, Device, "vkDeviceWaitIdle", True, Table.Device_Wait_Idle, Found);
      Take_It (Find, Device, "vkCreateCommandPool", True, Table.Create_Command_Pool, Found);
      Take_It (Find, Device, "vkDestroyCommandPool", True, Table.Destroy_Command_Pool, Found);
      Take_It (Find, Device, "vkAllocateCommandBuffers", True, Table.Allocate_Command_Buffers, Found);
      Take_It (Find, Device, "vkBeginCommandBuffer", True, Table.Begin_Command_Buffer, Found);
      Take_It (Find, Device, "vkEndCommandBuffer", True, Table.End_Command_Buffer, Found);
      Take_It (Find, Device, "vkQueueSubmit2", True, Table.Queue_Submit2, Found);
      Take_It (Find, Device, "vkCreateFence", True, Table.Create_Fence, Found);
      Take_It (Find, Device, "vkDestroyFence", True, Table.Destroy_Fence, Found);
      Take_It (Find, Device, "vkWaitForFences", True, Table.Wait_For_Fences, Found);
      Take_It (Find, Device, "vkResetFences", True, Table.Reset_Fences, Found);
      Take_It (Find, Device, "vkCreateSemaphore", True, Table.Create_Semaphore, Found);
      Take_It (Find, Device, "vkDestroySemaphore", True, Table.Destroy_Semaphore, Found);
      Take_It (Find, Device, "vkWaitSemaphores", True, Table.Wait_Semaphores, Found);
      Take_It (Find, Device, "vkGetSemaphoreCounterValue", True, Table.Get_Semaphore_Counter_Value, Found);
      Take_It (Find, Device, "vkCreateBuffer", True, Table.Create_Buffer, Found);
      Take_It (Find, Device, "vkDestroyBuffer", True, Table.Destroy_Buffer, Found);
      Take_It (Find, Device, "vkGetBufferMemoryRequirements", True, Table.Get_Buffer_Memory_Requirements, Found);
      Take_It (Find, Device, "vkBindBufferMemory", True, Table.Bind_Buffer_Memory, Found);
      Take_It (Find, Device, "vkCreateImage", True, Table.Create_Image, Found);
      Take_It (Find, Device, "vkDestroyImage", True, Table.Destroy_Image, Found);
      Take_It (Find, Device, "vkGetImageMemoryRequirements", True, Table.Get_Image_Memory_Requirements, Found);
      Take_It (Find, Device, "vkBindImageMemory", True, Table.Bind_Image_Memory, Found);
      Take_It (Find, Device, "vkCreateImageView", True, Table.Create_Image_View, Found);
      Take_It (Find, Device, "vkDestroyImageView", True, Table.Destroy_Image_View, Found);
      Take_It (Find, Device, "vkAllocateMemory", True, Table.Allocate_Memory, Found);
      Take_It (Find, Device, "vkFreeMemory", True, Table.Free_Memory, Found);
      Take_It (Find, Device, "vkMapMemory", True, Table.Map_Memory, Found);
      Take_It (Find, Device, "vkUnmapMemory", True, Table.Unmap_Memory, Found);
      Take_It (Find, Device, "vkInvalidateMappedMemoryRanges", True, Table.Invalidate_Mapped_Memory_Ranges, Found);
      Take_It (Find, Device, "vkFlushMappedMemoryRanges", True, Table.Flush_Mapped_Memory_Ranges, Found);
      Take_It (Find, Device, "vkGetMemoryFdKHR", False, Table.Get_Memory_Fd, Found);
      Take_It (Find, Device, "vkGetMemoryWin32HandleKHR", False, Table.Get_Memory_Win32_Handle, Found);
      Take_It (Find, Device, "vkGetSemaphoreFdKHR", False, Table.Get_Semaphore_Fd, Found);
      Take_It (Find, Device, "vkGetSemaphoreWin32HandleKHR", False, Table.Get_Semaphore_Win32_Handle, Found);
      Take_It (Find, Device, "vkImportSemaphoreFdKHR", False, Table.Import_Semaphore_Fd, Found);
      Take_It (Find, Device, "vkCmdPipelineBarrier2", True, Table.Cmd_Pipeline_Barrier2, Found);
      Take_It (Find, Device, "vkCmdCopyBuffer", True, Table.Cmd_Copy_Buffer, Found);
      Take_It (Find, Device, "vkCmdCopyBufferToImage", True, Table.Cmd_Copy_Buffer_To_Image, Found);
      Take_It (Find, Device, "vkCmdCopyImageToBuffer", True, Table.Cmd_Copy_Image_To_Buffer, Found);
      Take_It (Find, Device, "vkCreateQueryPool", True, Table.Create_Query_Pool, Found);
      Take_It (Find, Device, "vkDestroyQueryPool", True, Table.Destroy_Query_Pool, Found);
      Take_It (Find, Device, "vkCmdResetQueryPool", True, Table.Cmd_Reset_Query_Pool, Found);
      Take_It (Find, Device, "vkCmdBeginQuery", True, Table.Cmd_Begin_Query, Found);
      Take_It (Find, Device, "vkCmdEndQuery", True, Table.Cmd_End_Query, Found);
      Take_It (Find, Device, "vkGetQueryPoolResults", True, Table.Get_Query_Pool_Results, Found);
      Take_It (Find, Device, "vkCreateVideoSessionKHR", False, Table.Create_Video_Session, Found);
      Take_It (Find, Device, "vkDestroyVideoSessionKHR", False, Table.Destroy_Video_Session, Found);
      Take_It
        (Find, Device, "vkGetVideoSessionMemoryRequirementsKHR", False,
         Table.Get_Video_Session_Memory_Requirements, Found);
      Take_It (Find, Device, "vkBindVideoSessionMemoryKHR", False, Table.Bind_Video_Session_Memory, Found);
      Take_It (Find, Device, "vkCreateVideoSessionParametersKHR", False, Table.Create_Video_Session_Parameters, Found);
      Take_It
        (Find, Device, "vkDestroyVideoSessionParametersKHR", False,
         Table.Destroy_Video_Session_Parameters, Found);
      Take_It (Find, Device, "vkUpdateVideoSessionParametersKHR", False, Table.Update_Video_Session_Parameters, Found);
      Take_It (Find, Device, "vkCmdBeginVideoCodingKHR", False, Table.Cmd_Begin_Video_Coding, Found);
      Take_It (Find, Device, "vkCmdEndVideoCodingKHR", False, Table.Cmd_End_Video_Coding, Found);
      Take_It (Find, Device, "vkCmdControlVideoCodingKHR", False, Table.Cmd_Control_Video_Coding, Found);
      Take_It (Find, Device, "vkCmdDecodeVideoKHR", False, Table.Cmd_Decode_Video, Found);
      Take_It (Find, Device, "vkCmdEncodeVideoKHR", False, Table.Cmd_Encode_Video, Found);
      Take_It
        (Find, Device, "vkGetEncodedVideoSessionParametersKHR", False,
         Table.Get_Encoded_Video_Session_Parameters, Found);
      Take_It (Find, Device, "vkCreateShaderModule", True, Table.Create_Shader_Module, Found);
      Take_It (Find, Device, "vkDestroyShaderModule", True, Table.Destroy_Shader_Module, Found);
      Take_It (Find, Device, "vkCreateDescriptorSetLayout", True, Table.Create_Descriptor_Set_Layout, Found);
      Take_It (Find, Device, "vkDestroyDescriptorSetLayout", True, Table.Destroy_Descriptor_Set_Layout, Found);
      Take_It (Find, Device, "vkCreatePipelineLayout", True, Table.Create_Pipeline_Layout, Found);
      Take_It (Find, Device, "vkDestroyPipelineLayout", True, Table.Destroy_Pipeline_Layout, Found);
      Take_It (Find, Device, "vkCreateComputePipelines", True, Table.Create_Compute_Pipelines, Found);
      Take_It (Find, Device, "vkDestroyPipeline", True, Table.Destroy_Pipeline, Found);
      Take_It (Find, Device, "vkCreateDescriptorPool", True, Table.Create_Descriptor_Pool, Found);
      Take_It (Find, Device, "vkDestroyDescriptorPool", True, Table.Destroy_Descriptor_Pool, Found);
      Take_It (Find, Device, "vkAllocateDescriptorSets", True, Table.Allocate_Descriptor_Sets, Found);
      Take_It (Find, Device, "vkUpdateDescriptorSets", True, Table.Update_Descriptor_Sets, Found);
      Take_It (Find, Device, "vkCmdBindPipeline", True, Table.Cmd_Bind_Pipeline, Found);
      Take_It (Find, Device, "vkCmdBindDescriptorSets", True, Table.Cmd_Bind_Descriptor_Sets, Found);
      Take_It (Find, Device, "vkCmdPushConstants", True, Table.Cmd_Push_Constants, Found);
      Take_It (Find, Device, "vkCmdDispatch", True, Table.Cmd_Dispatch, Found);
   end Load;

end Videolib.Internal.Vulkan.Calls;
