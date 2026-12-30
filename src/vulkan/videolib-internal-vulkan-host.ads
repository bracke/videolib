with System;

--  The system's Vulkan library, opened by name so that a computer without one loses nothing but the graphics card.
package Videolib.Internal.Vulkan.Host is

   --  The address of vkGetInstanceProcAddr, or null when there is no Vulkan library. The library is opened once and
   --  stays open until the program ends: a driver that is unloaded may have threads that still run.
   function Entry_Point return System.Address;

   --  Whether programs share things by Windows handles rather than by file descriptors.
   function Has_Handles return Boolean;

end Videolib.Internal.Vulkan.Host;
