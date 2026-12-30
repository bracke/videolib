with Interfaces;
with Videolib.Frames;
with Videolib.Internal.Buffers;
with Videolib.Pixel_Formats;

--  The samples of frames for encoders: planar and packed formats, cropped ones too, all look alike.
package Videolib.Internal.Picture_Samples is

   use Interfaces;

   type Colour_Model is (Gray, YCbCr, RGB);

   --  Y, Cb, Cr or G, B, R, and alpha; a gray picture has the first, and with alpha the fourth.
   subtype Component is Positive range 1 .. 4;

   type Present is array (Component) of Boolean;

   --  Where the samples of a component are.
   --  @field Plane The plane.
   --  @field Shift How many bytes of an element come before the sample.
   --  @field Step The bytes from one sample to the next.
   type Place is record
      Plane : Videolib.Pixel_Formats.Plane_Number := 1;
      Shift : Byte_Count := 0;
      Step  : Byte_Count := 1;
   end record;

   type Places is array (Component) of Place;

   --  What the samples of a pixel format are.
   --  @field Model The colour model.
   --  @field Has The components there are.
   --  @field Deep Whether a sample takes two bytes.
   --  @field Log2_H How many columns a chroma sample stands for, as a power of two.
   --  @field Log2_V How many rows, likewise.
   --  @field Where_Is Where the components are.
   type Shape is record
      Model    : Colour_Model := Gray;
      Has      : Present := [others => False];
      Deep     : Boolean := False;
      Log2_H   : Natural := 0;
      Log2_V   : Natural := 0;
      Where_Is : Places;
   end record;

   function Shape_Of (Format : Videolib.Pixel_Formats.Pixel_Format) return Shape;

   --  The columns and rows of a component in the visible part of a picture.
   function Columns (Info : Videolib.Frames.Frame_Info; S : Shape; C : Component) return Positive;
   function Rows (Info : Videolib.Frames.Frame_Info; S : Shape; C : Component) return Positive;

   --  Whether the visible part begins at a chroma sample.
   function Aligned (Info : Videolib.Frames.Frame_Info; S : Shape) return Boolean;

   type Sample_Row is array (Natural range <>) of Unsigned_16;

   --  The samples of a row of the visible part of a component, from column First on.
   --  @param Storage The storage of the frame.
   --  @param Info The frame's description.
   --  @param S The shape of its format.
   --  @param C The component.
   --  @param Row The row, from 0.
   --  @param First The first column wanted.
   --  @param Into The samples.
   procedure Read_Row
     (Storage : Buffers.Shared_Buffer;
      Info    : Videolib.Frames.Frame_Info;
      S       : Shape;
      C       : Component;
      Row     : Natural;
      First   : Natural;
      Into    : out Sample_Row);

end Videolib.Internal.Picture_Samples;
