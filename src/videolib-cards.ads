with Ada.Strings.Unbounded;

package Videolib.Cards is

   --  @summary
   --  Decoding and encoding on the graphics card.
   --  @description
   --  A graphics card can decode and encode video with little work for the processor. videolib uses it through the
   --  system's Vulkan library when the application asks for it; without a card, a driver or this part of videolib
   --  (VIDEOLIB_VULKAN=disabled) the processor does it as it always does.

   --  Whether to decode or encode on the graphics card.
   --  @enum Off Use the processor.
   --  @enum Prefer Do on the card what it can, and everything else on the processor.
   --  @enum Require Refuse with the reason what the card cannot do.
   type Card_Use is (Off, Prefer, Require);

   --  What the graphics card of this computer does for videolib.
   --  @field Found Whether there is a card that does anything of it.
   --  @field Name The name of the card.
   --  @field Driver The name and version of its driver.
   --  @field Decodes_AVC Whether it decodes H.264. Single videos may still ask for more than it can.
   --  @field Decodes_VP9 Whether it decodes VP9.
   --  @field Encodes_AVC Whether it encodes H.264 (Videolib.Encoders). Single videos may still ask for more than it
   --  can.
   --  @field Renders Whether it converts and scales pictures (Videolib.Card_Rendering).
   --  @field Shares_Images Whether it hands rendered images to other parts of a program (Videolib.Card_Rendering).
   --  @field Reason Why it does not decode video, or why there is none.
   type Card_Report is record
      Found         : Boolean := False;
      Name          : Ada.Strings.Unbounded.Unbounded_String;
      Driver        : Ada.Strings.Unbounded.Unbounded_String;
      Decodes_AVC   : Boolean := False;
      Decodes_VP9   : Boolean := False;
      Encodes_AVC   : Boolean := False;
      Renders       : Boolean := False;
      Shares_Images : Boolean := False;
      Reason        : Ada.Strings.Unbounded.Unbounded_String;
   end record;

   --  Ask for the graphics card. This may take a moment, since the driver is opened unless something uses it already.
   --  @return What it does.
   function Report return Card_Report;

end Videolib.Cards;
