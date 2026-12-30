with Interfaces;
with Videolib.Cards;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Rendering;

private with Ada.Finalization;
private with Ada.Strings.Unbounded;
private with Videolib.Internal.Card_Painters;
private with Videolib.Internal.Memory_Budget;

package Videolib.Card_Rendering is

   --  @summary
   --  Rendering on the graphics card.
   --  @description
   --  A renderer converts, turns, scales and tone maps frames as Videolib.Rendering does, on the graphics card. It
   --  computes in the same whole numbers: pictures that are not scaled are the same byte for byte, and those that are
   --  differ by at most one in a value. What the card does not do is done on the processor: packed formats, formats
   --  with alpha, and everything where there is no card.
   --
   --  Render_Image leaves the picture on the card as an image that a user interface with a Vulkan device of its own on
   --  the same card draws without a copy. Frames decoded on the card (Videolib.Cards) never leave it then.

   --  A renderer. It may be used by one task at a time, and closes itself at the end of its life.
   type Renderer is limited private;

   --  Open a renderer.
   --  @param Item The renderer; one that is open is closed first.
   --  @param Status Ok, or with Require Unsupported_Feature when the card cannot be used and Over_Limit when its
   --  memory is beyond the limits; Reason tells why.
   --  @param Card Off to use the processor alone, Prefer to use the card where that is possible, or Require.
   --  @param Bounds The limits; Max_Session_Memory holds for the memory on the card, which is kept from picture to
   --  picture.
   procedure Open
     (Item   : in out Renderer;
      Status : out Status_Code;
      Card   : Videolib.Cards.Card_Use := Videolib.Cards.Prefer;
      Bounds : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits);

   --  Give everything back. A renderer that was never opened or was closed renders on the processor.
   --  @param Item The renderer.
   procedure Close (Item : in out Renderer);

   --  Whether the graphics card rendered the last picture or, before the first, is ready to.
   --  @param Item The renderer.
   --  @return True when it did.
   function On_Card (Item : Renderer) return Boolean;

   --  The names of the graphics card and its driver.
   --  @param Item The renderer.
   --  @return The names, or nothing when no card is used.
   function Card_Name (Item : Renderer) return String;

   --  Why the card was not used the last time that it was not.
   --  @param Item The renderer.
   --  @return The reason, or nothing.
   function Reason (Item : Renderer) return String;

   --  Render a frame into caller storage, as Videolib.Rendering.Render_To does.
   --  @param Item The renderer.
   --  @param Frame The frame; not null.
   --  @param Target The storage for R, G, B, A rows from the top; row R starts at Target'First + R * Target_Stride.
   --  @param Target_Stride Bytes between rows in Target.
   --  @param Report What was rendered, and the diagnostics.
   --  @param Status As for Videolib.Rendering.Render_To; with Require also Unsupported_Feature for what the card
   --  does not do, and Io_Error when it was lost.
   --  @param Options How to render.
   --  @param Bounds The limits of the picture.
   procedure Render_To
     (Item          : in out Renderer;
      Frame         : Videolib.Frames.Frame;
      Target        : in out Byte_Array;
      Target_Stride : Byte_Count;
      Report        : out Videolib.Rendering.Render_Report;
      Status        : out Status_Code;
      Options       : Videolib.Rendering.Render_Options := Videolib.Rendering.Default_Options;
      Bounds        : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
     with Pre => not Videolib.Frames.Is_Null (Frame);

   --  A rendered picture on the graphics card: a Vulkan image of format VK_FORMAT_R8G8B8A8_UNORM with one level, one
   --  layer and one sample, optimal tiling, exclusive sharing, and the usages transfer source, transfer destination
   --  and sampled. It has memory of its own (a dedicated allocation) and a timeline semaphore. Copies share the
   --  image; it is rendered to again only when all are released and the time promised with Drawn_Until was reached.
   type Card_Image is private;

   --  What identifies a card or a driver, as deviceUUID and driverUUID of VkPhysicalDeviceIDProperties.
   type Card_Mark is array (Positive range 1 .. 16) of Interfaces.Unsigned_8;

   --  What a drawing program needs to import an image.
   --  @field Width The width in pixels.
   --  @field Height The height.
   --  @field Identity The number of the image, which no other one of the program has: an image that is rendered to
   --  again has the same, so that it needs to be imported only once.
   --  @field Memory_Bytes The size of its memory.
   --  @field Ready The value of the semaphore from which on the picture is there. It is reached already when
   --  Render_Image returns.
   --  @field Card The card: only a device of the same one can import the image.
   --  @field Driver The driver, which has to be the same as well.
   --  @field Has_Handles Whether handles are Windows handles (OPAQUE_WIN32) and not file descriptors (OPAQUE_FD).
   type Image_Facts is record
      Width        : Natural := 0;
      Height       : Natural := 0;
      Identity     : Natural_64 := 0;
      Memory_Bytes : Interfaces.Unsigned_64 := 0;
      Ready        : Interfaces.Unsigned_64 := 0;
      Card         : Card_Mark := [others => 0];
      Driver       : Card_Mark := [others => 0];
      Has_Handles  : Boolean := False;
   end record;

   --  Render a frame to an image on the card. There is no way to do this on the processor.
   --  @param Item The renderer.
   --  @param Frame The frame; not null.
   --  @param Image The picture, in layout VK_IMAGE_LAYOUT_GENERAL and released to VK_QUEUE_FAMILY_EXTERNAL; null
   --  when Status is not Ok.
   --  @param Report What was rendered, and the diagnostics.
   --  @param Status As for Videolib.Rendering.Render_To; Unsupported_Feature when the card is not used or does not
   --  do it, Would_Block when eight images are in use, and Io_Error when the card was lost.
   --  @param Options How to render.
   --  @param Bounds The limits of the picture.
   procedure Render_Image
     (Item    : in out Renderer;
      Frame   : Videolib.Frames.Frame;
      Image   : out Card_Image;
      Report  : out Videolib.Rendering.Render_Report;
      Status  : out Status_Code;
      Options : Videolib.Rendering.Render_Options := Videolib.Rendering.Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
     with Pre => not Videolib.Frames.Is_Null (Frame);

   --  Whether there is no image.
   --  @param Item The image.
   --  @return True for an image that was never rendered or was released.
   function Is_Null (Item : Card_Image) return Boolean;

   --  What is needed to import the image.
   --  @param Item The image; not null.
   --  @return The facts.
   function Facts (Item : Card_Image) return Image_Facts
     with Pre => not Is_Null (Item);

   --  Make a handle to the memory of the image, for VkImportMemoryFdInfoKHR or VkImportMemoryWin32HandleInfoKHR. It
   --  belongs to the caller; importing a file descriptor hands it to the driver.
   --  @param Item The image; not null.
   --  @param Handle The file descriptor or Windows handle.
   --  @param Status Ok or Io_Error.
   procedure Export_Memory (Item : Card_Image; Handle : out Interfaces.Integer_64; Status : out Status_Code)
     with Pre => not Is_Null (Item);

   --  Make a handle to the timeline semaphore of the image, as Export_Memory does to its memory.
   --  @param Item The image; not null.
   --  @param Handle The file descriptor or Windows handle.
   --  @param Status Ok or Io_Error.
   procedure Export_Semaphore (Item : Card_Image; Handle : out Interfaces.Integer_64; Status : out Status_Code)
     with Pre => not Is_Null (Item);

   --  Promise that the caller's drawing sets the semaphore to Value when it has finished with the image. The image is
   --  then not rendered to before, even when all its copies are released. Without a promise the last copy has to
   --  stay until the drawing is done.
   --  @param Item The image; not null.
   --  @param Value The value, above Ready of its Facts.
   --  @param Status Ok, or Invalid_Argument for a value that is not above Ready or more than 2 ** 30 above it.
   procedure Drawn_Until (Item : Card_Image; Value : Interfaces.Unsigned_64; Status : out Status_Code)
     with Pre => not Is_Null (Item);

   --  Give this copy back; Item becomes null.
   --  @param Item The image.
   procedure Release (Item : in out Card_Image);

private
   type Card_Image is record
      Inner : Videolib.Internal.Card_Painters.Picture;
   end record;

   type Renderer is new Ada.Finalization.Limited_Controlled with record
      Card    : Videolib.Cards.Card_Use := Videolib.Cards.Off;
      Used    : Boolean := False;
      Account : Videolib.Internal.Memory_Budget.Account;
      Painter : Videolib.Internal.Card_Painters.Painter;
      Reason  : Ada.Strings.Unbounded.Unbounded_String;
   end record;

   --  Releases what the renderer holds on the card.
   --  @param Item The renderer being finalized.
   overriding procedure Finalize (Item : in out Renderer);
end Videolib.Card_Rendering;
