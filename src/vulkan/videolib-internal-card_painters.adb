with Ada.Unchecked_Deallocation;
with Videolib.Internal.Vulkan.API;
with Videolib.Internal.Vulkan.Devices;
with Videolib.Internal.Vulkan.Host;
with Videolib.Internal.Vulkan.Painters;
with Videolib.Internal.Vulkan.Shown_Images;

package body Videolib.Internal.Card_Painters is

   package Painters renames Videolib.Internal.Vulkan.Painters;
   package Images renames Videolib.Internal.Vulkan.Shown_Images;
   package API renames Videolib.Internal.Vulkan.API;
   use Interfaces;
   use Videolib.Internal.Vulkan.Devices;

   type State is limited record
      Card : Painters.Painter;
   end record;
   procedure Free is new Ada.Unchecked_Deallocation (State, State_Access);

   function Status_Of (Result : Verdict) return Status_Code is
     (case Result is
         when Fine              => Ok,
         when Refused | Damaged => Unsupported_Feature,
         when No_Room           => Over_Limit,
         when In_Use            => Would_Block,
         when Lost              => Io_Error);

   procedure Open
     (Item    : in out Painter;
      Account : Memory_Budget.Account;
      Status  : out Status_Code;
      Reason  : out Ada.Strings.Unbounded.Unbounded_String)
   is
      Result : Verdict;
   begin
      Close (Item);
      Item.Inner := new State;
      Painters.Open (Item.Inner.Card, Account, Result, Reason);
      Status := Status_Of (Result);
      if Status /= Ok then
         Free (Item.Inner);
      end if;
   end Open;

   procedure Close (Item : in out Painter) is
   begin
      if Item.Inner /= null then
         Painters.Close (Item.Inner.Card);
         Free (Item.Inner);
      end if;
   end Close;

   function Is_Open (Item : Painter) return Boolean is (Item.Inner /= null);

   function Card_Name (Item : Painter) return String is
     (if Item.Inner = null then "" else Painters.Card_Name (Item.Inner.Card));

   function Paints (Format : Videolib.Pixel_Formats.Pixel_Format) return Boolean is (Painters.Paints (Format));

   procedure Paint
     (Item   : in out Painter;
      Frame  : Videolib.Frames.Frame;
      Plan   : Render_Plans.Plan;
      Chroma : Videolib.Rendering.Chroma_Filter;
      Orient : Boolean;
      Width  : Positive;
      Height : Positive;
      Pixels : out System.Address;
      Status : out Status_Code)
   is
      Result : Verdict;
      Unused : Images.Image_Access;
   begin
      Painters.Paint
        (Item.Inner.Card, Frame, Plan, Chroma, Orient, Width, Height, False, Pixels, Unused, Result);
      Status := Status_Of (Result);
   end Paint;

   type Picture_State is record
      Image : Images.Image_Access;
      Ready : Unsigned_64;
   end record;
   procedure Free is new Ada.Unchecked_Deallocation (Picture_State, Picture_Access);

   overriding procedure Adjust (Item : in out Picture) is
   begin
      if Item.Inner /= null then
         Item.Inner := new Picture_State'(Item.Inner.all);
         Images.Share (Item.Inner.Image);
      end if;
   end Adjust;

   overriding procedure Finalize (Item : in out Picture) is
   begin
      if Item.Inner /= null then
         Images.Release (Item.Inner.Image);
         Free (Item.Inner);
      end if;
   end Finalize;

   function Is_Null (Item : Picture) return Boolean is (Item.Inner = null);

   function Facts_Of (Item : Picture) return Facts is
      Image : Images.Image renames Item.Inner.Image.all;
      function To_Marks (From : API.Unsigned_8_16) return Marks is ([for K in Marks'Range => From (K - 1)]);
   begin
      return
        (Width        => Image.Width,
         Height       => Image.Height,
         Identity     => Image.Identity,
         Memory_Bytes => Image.Size,
         Ready        => Item.Inner.Ready,
         Card         => To_Marks (Image.Device.Device_UUID),
         Driver       => To_Marks (Image.Device.Driver_UUID),
         Has_Handles  => Videolib.Internal.Vulkan.Host.Has_Handles);
   end Facts_Of;

   procedure Promise (Item : Picture; Value : Interfaces.Unsigned_64; Taken : out Boolean) is
   begin
      Images.Promise (Item.Inner.Image, Value, Taken);
   end Promise;

   procedure Export
     (Item : Picture; Part : Shared_Part; Handle : out Interfaces.Integer_64; Good : out Boolean) is
   begin
      case Part is
         when Memory    => Images.Export_Memory (Item.Inner.Image, Handle, Good);
         when Semaphore => Images.Export_Semaphore (Item.Inner.Image, Handle, Good);
      end case;
   end Export;

   procedure Paint_Image
     (Item   : in out Painter;
      Frame  : Videolib.Frames.Frame;
      Plan   : Render_Plans.Plan;
      Chroma : Videolib.Rendering.Chroma_Filter;
      Orient : Boolean;
      Width  : Positive;
      Height : Positive;
      Image  : out Picture;
      Status : out Status_Code)
   is
      Result : Verdict;
      Unused : System.Address;
      Made   : Images.Image_Access;
   begin
      Image := (Ada.Finalization.Controlled with Inner => null);
      Painters.Paint (Item.Inner.Card, Frame, Plan, Chroma, Orient, Width, Height, True, Unused, Made, Result);
      Status := Status_Of (Result);
      if Result = Fine then
         Image.Inner := new Picture_State'(Made, Made.Ready);
      end if;
   end Paint_Image;

end Videolib.Internal.Card_Painters;
