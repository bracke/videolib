with Interfaces;
with Ada.Strings.Unbounded;
with System;
with Videolib.Frames;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Render_Plans;
with Videolib.Internal.Vulkan.API;
with Videolib.Internal.Vulkan.Devices;
with Videolib.Internal.Vulkan.Shown_Images;
with Videolib.Internal.Vulkan.Stores;
with Videolib.Pixel_Formats;
with Videolib.Rendering;

--  Conversion and scaling on the graphics card, by the programs of Shaders.
package Videolib.Internal.Vulkan.Painters is

   use Interfaces;
   use Videolib.Internal.Vulkan.Devices;

   type Painter is limited private;

   --  Open a painter, whose memory is charged to Account. Reason tells why it did not work.
   procedure Open
     (Item    : in out Painter;
      Account : Memory_Budget.Account;
      Result  : out Verdict;
      Reason  : out Ada.Strings.Unbounded.Unbounded_String);

   procedure Close (Item : in out Painter);
   function Is_Open (Item : Painter) return Boolean;
   function Card_Name (Item : Painter) return String;

   --  Whether the programs know the format: planar, of 8 to 16 bits.
   function Paints (Format : Videolib.Pixel_Formats.Pixel_Format) return Boolean is
     (Format in Videolib.Pixel_Formats.YUV420_8 .. Videolib.Pixel_Formats.YUV444_16
        | Videolib.Pixel_Formats.Gray_8 | Videolib.Pixel_Formats.Gray_16 | Videolib.Pixel_Formats.GBR_8);

   --  Convert a frame as Plan says to R, G, B, 255 quadruples of Width x Height, turned with Orient as the frame is
   --  shown. Without For_Image, Pixels is where they are, without gaps between rows, until the next call. With it they
   --  are in Image, which the caller then has to release; In_Use when all images are still in use. A frame decoded on
   --  the same card is taken from there.
   procedure Paint
     (Item    : in out Painter;
      Frame   : Videolib.Frames.Frame;
      Plan    : Render_Plans.Plan;
      Chroma  : Videolib.Rendering.Chroma_Filter;
      Orient  : Boolean;
      Width   : Positive;
      Height  : Positive;
      For_Image : Boolean;
      Pixels  : out System.Address;
      Image   : out Shown_Images.Image_Access;
      Result  : out Verdict)
     with Pre => Is_Open (Item) and then Paints (Videolib.Frames.Info (Frame).Layout.Format);

private
   type Program_Kind is (Converting, Going_Across, Going_Down);
   type Handles is array (Program_Kind) of aliased API.Handle;

   --  Images that were given out, to be painted again.
   Max_Images : constant := 8;
   type Image_List is array (Positive range 1 .. Max_Images) of Shown_Images.Image_Access;

   type Painter is limited record
      Device    : Devices.Device_Access := null;
      Account   : Memory_Budget.Account;
      Set_Kind  : API.Handle := 0;
      Layout    : API.Handle := 0;
      Programs  : Handles := [others => 0];
      Sets_Pool : API.Handle := 0;
      Sets      : Handles := [others => 0];
      Pool      : API.Handle := 0;
      Commands  : System.Address := System.Null_Address;
      Order     : API.Handle := 0;
      Submitted : Unsigned_64 := 0;
      Settings, Samples, Tables, Turned, Sums, Shown, Drawn : Stores.Buffer;
      Images    : Image_List := [others => null];
   end record;
end Videolib.Internal.Vulkan.Painters;
