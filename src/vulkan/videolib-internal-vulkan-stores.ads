with Interfaces;
with System;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Vulkan.API;
with Videolib.Internal.Vulkan.Devices;

--  Buffers on the graphics card, charged to a memory account.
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

end Videolib.Internal.Vulkan.Stores;
