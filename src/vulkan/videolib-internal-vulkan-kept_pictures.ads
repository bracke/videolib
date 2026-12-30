with Interfaces;
with System;
with Videolib.Internal.Buffers;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Vulkan.Devices;
with Videolib.Internal.Vulkan.Stores;
with Videolib.Pixel_Formats;

--  Decoded pictures that stay on the graphics card behind the frames made of them. Whoever reads the samples of such a
--  frame gets them copied to memory then; a painter takes them from where they are.
package Videolib.Internal.Vulkan.Kept_Pictures is

   use Interfaces;

   --  How the samples lie: luma, then Cb and Cr side by side, from byte Luma and byte Chroma on with Stride bytes
   --  from row to row. The frame has Layout, planar; samples of more than 8 bits are shifted up by Shift.
   type Geometry is record
      Layout : Videolib.Pixel_Formats.Frame_Layout;
      Luma   : Unsigned_64 := 0;
      Chroma : Unsigned_64 := 0;
      Stride : Unsigned_64 := 0;
      Shift  : Natural := 0;
   end record;

   type Kept_Picture is limited new Buffers.Late_Source with private;

   overriding procedure Fill (From : in out Kept_Picture; Target : in out Byte_Array);

   --  Copy samples that lie as Shape says to a frame.
   procedure Copy (Samples : System.Address; Shape : Geometry; Target : in out Byte_Array);

   function Device_Of (Item : Kept_Picture) return Devices.Device_Access;
   function Area_Of (Item : Kept_Picture) return Stores.Buffer;
   function Shape_Of (Item : Kept_Picture) return Geometry;

   --  The buffers that pictures gave back, kept for the next ones, and what they are charged to. A pool lives until
   --  its decoder left it and the last picture is gone.
   type Pool is limited private;
   type Pool_Access is access Pool;

   function Is_Made (Item : Pool_Access) return Boolean is (Item /= null);
   procedure Make (Item : out Pool_Access; Device : Devices.Device_Access; Account : Memory_Budget.Account);
   procedure Leave (Item : in out Pool_Access);

   --  Make a picture of Area, and Area a buffer of Size bytes for Usage that is free. Kept is null, and Area as
   --  before, when too many pictures are kept or half of the memory allowed is in use.
   procedure Take
     (Item  : not null Pool_Access;
      Area  : in out Stores.Buffer;
      Size  : Unsigned_64;
      Usage : Unsigned_32;
      Shape : Geometry;
      Kept  : out Buffers.Late_Access);

private
   --  The most pictures kept, and the most buffers that wait for one.
   Max_Lent  : constant := 12;
   Max_Spare : constant := 4;

   type Buffer_List is array (Positive range 1 .. Max_Spare) of Stores.Buffer;

   type Pool is limited record
      Door    : Devices.Turn;
      Device  : Devices.Device_Access := null;
      Account : Memory_Budget.Account;
      Left    : Boolean := False;
      Lent    : Natural := 0;
      Spare   : Buffer_List;
      Count   : Natural range 0 .. Max_Spare := 0;
   end record;

   type Kept_Picture is limited new Buffers.Late_Source with record
      Home  : Pool_Access := null;
      Area  : Stores.Buffer;
      Shape : Geometry;
   end record;
   overriding procedure Finalize (Item : in out Kept_Picture);
end Videolib.Internal.Vulkan.Kept_Pictures;
