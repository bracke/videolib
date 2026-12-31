with Interfaces;
with System;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Vulkan.API;
with Videolib.Internal.Vulkan.Devices;

--  Buffers and images on the graphics card, charged to a memory account.
package Videolib.Internal.Vulkan.Stores is

   use Interfaces;

   --  Where a buffer is: on the card alone, or in memory that the processor writes to or reads from as well.
   type Home is (On_Card, To_Card, From_Card);

   type Buffer is record
      Object : API.Handle := 0;
      Memory : API.Handle := 0;
      Place  : System.Address := System.Null_Address;   --  for the processor
      Size   : Unsigned_64 := 0;
      Bytes  : Byte_Count := 0;                          --  charged
   end record;

   --  Make Area a buffer of at least Size bytes for Usage, keeping it where it is one already. Nobody may use the old
   --  one any more. Next is the address of a structure that extends the buffer's.
   procedure Provide
     (Device  : in out Devices.Device;
      Account : Memory_Budget.Account;
      Size    : Unsigned_64;
      Usage   : Unsigned_32;
      Where   : Home;
      Area    : in out Buffer;
      Result  : out Devices.Verdict;
      Next    : System.Address := System.Null_Address);

   procedure Free (Device : in out Devices.Device; Account : Memory_Budget.Account; Area : in out Buffer);

   --  Take memory that meets Needs, of a kind with all Wanted properties and, where there is a choice, the Liked ones.
   procedure Allocate
     (Device  : in out Devices.Device;
      Account : Memory_Budget.Account;
      Needs   : API.Memory_Requirements;
      Wanted  : Unsigned_32;
      Liked   : Unsigned_32;
      Memory  : out API.Handle;
      Bytes   : out Byte_Count;
      Result  : out Devices.Verdict);

   type Image is record
      Object : API.Handle := 0;
      Memory : API.Handle := 0;
      View   : API.Handle := 0;
      Bytes  : Byte_Count := 0;
   end record;

   --  Make an image as Info says, and a view of all its layers for View_Usage.
   procedure Make
     (Device     : in out Devices.Device;
      Account    : Memory_Budget.Account;
      Info       : API.Image_Create_Info;
      View_Usage : Unsigned_32;
      Area       : out Image;
      Result     : out Devices.Verdict);

   procedure Free (Device : in out Devices.Device; Account : Memory_Budget.Account; Area : in out Image);

end Videolib.Internal.Vulkan.Stores;
