with Ada.Strings.Unbounded;
with Interfaces;
with System;
private with Ada.Finalization;
with Videolib.Frames;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Render_Plans;
with Videolib.Pixel_Formats;
with Videolib.Rendering;

--  @summary
--  Conversion and scaling on the graphics card, where videolib is built with it.
--  @description
--  Built with VIDEOLIB_VULKAN=disabled, no painter opens.
package Videolib.Internal.Card_Painters is

   type Painter is limited private;

   --  Open a painter, whose memory is charged to Account. Ok, Unsupported_Feature when the card or its driver cannot
   --  do it, or Over_Limit; Reason tells why.
   procedure Open
     (Item    : in out Painter;
      Account : Memory_Budget.Account;
      Status  : out Status_Code;
      Reason  : out Ada.Strings.Unbounded.Unbounded_String);

   --  Close it. Closing a painter that is not open does nothing.
   procedure Close (Item : in out Painter);

   function Is_Open (Item : Painter) return Boolean;

   --  The names of the card and its driver.
   function Card_Name (Item : Painter) return String;

   --  Whether the card converts frames of the format.
   function Paints (Format : Videolib.Pixel_Formats.Pixel_Format) return Boolean;

   --  Convert a frame as Plan says to R, G, B, 255 quadruples of Width x Height, turned with Orient as the frame is
   --  shown. Pixels is where they are, without gaps between rows, until the next call. Ok, Over_Limit for memory,
   --  Unsupported_Feature for a picture that is too large for the card, or Io_Error when the card is lost.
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
     with Pre => Is_Open (Item) and then Paints (Videolib.Frames.Info (Frame).Layout.Format);

   --  A finished picture as an image on the card that another device can draw, shared by its copies. While there is a
   --  copy, and until the time promised, it is not painted again.
   type Picture is tagged private;

   --  What another device has to know of it.
   type Marks is array (1 .. 16) of Interfaces.Unsigned_8;
   type Facts is record
      Width, Height : Natural := 0;
      Identity      : Natural_64 := 0;
      Memory_Bytes  : Interfaces.Unsigned_64 := 0;
      Ready         : Interfaces.Unsigned_64 := 0;
      Card, Driver  : Marks := [others => 0];
      Has_Handles   : Boolean := False;
   end record;

   function Is_Null (Item : Picture) return Boolean;
   function Facts_Of (Item : Picture) return Facts with Pre => not Is_Null (Item);
   procedure Promise (Item : Picture; Value : Interfaces.Unsigned_64; Taken : out Boolean)
     with Pre => not Is_Null (Item);

   --  A new handle to the memory or to the semaphore of the picture, which belongs to the caller.
   type Shared_Part is (Memory, Semaphore);
   procedure Export
     (Item : Picture; Part : Shared_Part; Handle : out Interfaces.Integer_64; Good : out Boolean)
     with Pre => not Is_Null (Item);

   --  As Paint, to an image. Would_Block when all images are still in use, and Unsupported_Feature also when the card
   --  does not share images.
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
     with Pre => Is_Open (Item) and then Paints (Videolib.Frames.Info (Frame).Layout.Format);

private
   type Picture_State;
   type Picture_Access is access Picture_State;
   type Picture is new Ada.Finalization.Controlled with record
      Inner : Picture_Access := null;
   end record;
   overriding procedure Adjust (Item : in out Picture);
   overriding procedure Finalize (Item : in out Picture);

   type State;
   type State_Access is access State;
   type Painter is limited record
      Inner : State_Access := null;
   end record;
end Videolib.Internal.Card_Painters;
