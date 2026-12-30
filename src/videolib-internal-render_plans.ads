with Videolib.Colour;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Internal.Tone_Curves;
with Videolib.Rendering;

--  @summary
--  What the renderers on the processor and on the graphics card have in common.
--  @description
--  The decisions about a frame before a sample is converted: its colour, whether it is tone mapped, and which chroma
--  samples belong to a position.
package Videolib.Internal.Render_Plans is

   --  Where chroma samples sit along one subsampled axis, in luma sample units.
   --  @enum Cosited_First Chroma sample C at luma 2C.
   --  @enum Centred Chroma sample C at luma 2C + 1/2.
   --  @enum Cosited_Second Chroma sample C at luma 2C + 1.
   type Siting is (Cosited_First, Centred, Cosited_Second);

   --  The two chroma samples a luma position reads and their weights in quarters.
   type Tap is record
      I0, I1 : Natural := 0;
      W0, W1 : Natural := 4;
   end record;

   function Tap_For
     (P : Natural; Shift : Natural; Where : Siting; Count : Positive; Filter : Videolib.Rendering.Chroma_Filter)
      return Tap;

   --  The horizontal and vertical siting of a chroma location (H.273 chroma_sample_loc_type); an unsignalled
   --  location is type 0, the H.273 default.
   procedure Sitings (Location : Videolib.Colour.Chroma_Location; Across, Down : out Siting);

   --  How the colours of a frame are converted. With Mapped the conversion gives codes for Curve.
   type Plan is limited record
      Desc   : Videolib.Colour.Colour_Description;
      Conv   : Videolib.Colour.Conversion;
      Curve  : Tone_Curves.Curve;
      Mapped : Boolean := False;
   end record;

   --  Decide it. Wide asks for 16-bit values, which are never tone mapped. Report gets the diagnostics and the colour.
   procedure Prepare
     (Info    : Videolib.Frames.Frame_Info;
      Options : Videolib.Rendering.Render_Options;
      Wide    : Boolean;
      Item    : in out Plan;
      Report  : in out Videolib.Rendering.Render_Report;
      Status  : out Status_Code);

   procedure Fail
     (Report : in out Videolib.Rendering.Render_Report; Code : Videolib.Diagnostics.Diagnostic_Code; Detail : String);

end Videolib.Internal.Render_Plans;
