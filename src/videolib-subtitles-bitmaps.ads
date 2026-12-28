private with Videolib.Tracks;

package Videolib.Subtitles.Bitmaps is

   --  @summary
   --  Pictures of palette samples, as picture subtitles have them.
   --  @description
   --  A Bitmap keeps its samples as runs, so that the thousands of a film take little memory; Unpack gives them
   --  back one by one.

   use type Byte_Offset;

   --  A colour with straight alpha.
   --  @field Red The red component.
   --  @field Green The green component.
   --  @field Blue The blue component.
   --  @field Alpha The opacity, 255 for opaque.
   type Colour is record
      Red, Green, Blue, Alpha : Byte := 0;
   end record;

   --  The colours of the 256 values a sample can have; values a format does not define are transparent.
   type Palette is array (Byte) of Colour;

   --  A picture of palette samples.
   type Bitmap is private;

   --  The width.
   --  @param Item The bitmap.
   --  @return Samples in a row; 0 for a default-initialised bitmap.
   function Width (Item : Bitmap) return Natural;

   --  The height.
   --  @param Item The bitmap.
   --  @return The number of rows.
   function Height (Item : Bitmap) return Natural;

   --  The palette.
   --  @param Item The bitmap.
   --  @return The colours.
   function Colours (Item : Bitmap) return Palette;

   --  What the bitmap takes.
   --  @param Item The bitmap.
   --  @return The bytes it holds beside a fixed part.
   function Stored_Bytes (Item : Bitmap) return Byte_Count;

   --  Make a bitmap.
   --  @param Samples The samples, row by row from the top.
   --  @param Wide The width.
   --  @param High The height.
   --  @param Shades The palette.
   --  @return The bitmap.
   function Pack (Samples : Byte_Array; Wide, High : Positive; Shades : Palette) return Bitmap
     with Pre => Samples'Length = Byte_Offset (Wide) * Byte_Offset (High);

   --  The samples, row by row from the top.
   --  @param Item The bitmap.
   --  @param Samples The samples.
   procedure Unpack (Item : Bitmap; Samples : out Byte_Array)
     with Pre => Samples'Length = Byte_Offset (Width (Item)) * Byte_Offset (Height (Item));

private

   --  Runs are three bytes: the value, then the length with its high byte first.
   type Bitmap is record
      Wide, High : Natural := 0;
      Shades     : Palette;
      Runs       : Videolib.Tracks.Byte_Vectors.Vector;
   end record;

   --  The width.
   --  @param Item The bitmap.
   --  @return Samples in a row; 0 for a default-initialised bitmap.
   function Width (Item : Bitmap) return Natural is (Item.Wide);
   --  The height.
   --  @param Item The bitmap.
   --  @return The number of rows.
   function Height (Item : Bitmap) return Natural is (Item.High);
   --  The palette.
   --  @param Item The bitmap.
   --  @return The colours.
   function Colours (Item : Bitmap) return Palette is (Item.Shades);
   --  What the bitmap takes.
   --  @param Item The bitmap.
   --  @return The bytes it holds beside a fixed part.
   function Stored_Bytes (Item : Bitmap) return Byte_Count is (Byte_Count (Item.Runs.Length));

end Videolib.Subtitles.Bitmaps;
