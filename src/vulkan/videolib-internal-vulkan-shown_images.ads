with Interfaces;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Vulkan.API;
with Videolib.Internal.Vulkan.Devices;

--  Finished pictures as images on the graphics card that another device, such as that of a user interface, can draw.
--  Each has a semaphore, a timeline: the painter sets it to Ready when the picture is there, and who draws may promise
--  to set it to a later value when the drawing is done. An image is painted again only when nobody holds it and that
--  value was reached.
package Videolib.Internal.Vulkan.Shown_Images is

   use Interfaces;

   Image_Usage : constant Unsigned_32 :=
     API.Image_Usage_Transfer_Dst or API.Image_Usage_Transfer_Src or API.Image_Usage_Sampled;

   type Image is limited record
      Device   : Devices.Device_Access := null;
      Account  : Memory_Budget.Account;
      Object   : API.Handle := 0;
      Memory   : API.Handle := 0;
      Order    : API.Handle := 0;
      Size     : Unsigned_64 := 0;     --  of the memory
      Charged  : Byte_Count := 0;
      Width    : Positive := 1;
      Height   : Positive := 1;
      Identity : Natural_64 := 0;      --  no two images of a program have the same
      Ready    : Unsigned_64 := 0;
      Door     : Devices.Turn;         --  for what follows
      Users    : Natural := 0;
      Until_Value : Unsigned_64 := 0;  --  promised by who draws
   end record;
   type Image_Access is access Image;

   --  Make an image, with one user. Result is Refused when the card does not share images.
   procedure Make
     (Item    : out Image_Access;
      Device  : not null Devices.Device_Access;
      Account : Memory_Budget.Account;
      Width   : Positive;
      Height  : Positive;
      Result  : out Devices.Verdict);

   --  Have an image that somebody has, and give it back; the last user frees it. Item becomes null.
   procedure Share (Item : not null Image_Access);
   procedure Release (Item : in out Image_Access);

   --  Whether the caller is the only user and everything drawn from it is done.
   function Is_Idle (Item : not null Image_Access) return Boolean;

   --  Take the promise that the timeline will reach Value when the drawing is done. False when Value is not after
   --  Ready, or absurd.
   procedure Promise (Item : not null Image_Access; Value : Unsigned_64; Taken : out Boolean);

   --  A new handle to the memory or the semaphore, which belongs to the caller: a file descriptor or a Windows handle.
   procedure Export_Memory (Item : not null Image_Access; Handle : out Integer_64; Good : out Boolean);
   procedure Export_Semaphore (Item : not null Image_Access; Handle : out Integer_64; Good : out Boolean);

end Videolib.Internal.Vulkan.Shown_Images;
