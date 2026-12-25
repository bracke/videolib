with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

--  @summary
--  GIF87a and GIF89a animations, written from first principles, and their expected composition.
--  @description
--  Encode writes the block stream of the GIF89a specification: header, logical screen descriptor, optional
--  global colour table, repetition application extension, then for each image its extensions, image
--  descriptor, optional local colour table and image data, and the trailer. Image data uses LZW with a clear
--  code before every few literal codes, so that no string table entry is ever needed and the code width never
--  grows: a valid code stream that any conforming decoder reads, independent of the decoder under test.
--
--  Compose computes the expected frames from the same description by the rules of GIF89a section 23: the
--  canvas starts as the background colour (opaque) when the global colour table holds the background index
--  and as transparent black otherwise; pixels equal to the transparent index leave the canvas unchanged;
--  after a frame is shown, disposal 2 restores its rectangle to the background and disposal 3 restores the
--  canvas from before the frame; other disposals keep it.
package Videolib_Fixtures.GIF is

   --  A palette colour.
   --  @field R Red.
   --  @field G Green.
   --  @field B Blue.
   type RGB is record
      R, G, B : Natural range 0 .. 255 := 0;
   end record;

   --  A colour table; its length must be a power of two from 2 to 256.
   package Colour_Vectors is new Ada.Containers.Vectors (Natural, RGB);

   --  Palette indices of an image, row-major in display order.
   package Index_Vectors is new Ada.Containers.Vectors (Natural, Natural);

   --  One image and what precedes it.
   --  @field Left The column of the image within the logical screen.
   --  @field Top The row of the image.
   --  @field Width The image width.
   --  @field Height The image height.
   --  @field Interlaced Whether rows are stored in the four interlace passes.
   --  @field Local A local colour table, or empty for the global one.
   --  @field Pixels Width x Height palette indices.
   --  @field Control Whether a graphic control extension precedes the image.
   --  @field Disposal The disposal method (0 to 3).
   --  @field Delay_CS The delay in centiseconds.
   --  @field Transparent Whether a transparent index is given.
   --  @field Transparent_Index The transparent index.
   --  @field Comment A comment extension before the image, if not empty.
   --  @field Plain_Text Whether a graphic control and a plain text extension precede the image's own.
   --  @field Application Whether an unknown application extension precedes the image.
   --  @field Truncate_Codes Whether the image data stops after half the pixels without an end code (the
   --  sub-block framing stays intact).
   type Image is record
      Left, Top         : Natural := 0;
      Width, Height     : Positive := 1;
      Interlaced        : Boolean := False;
      Local             : Colour_Vectors.Vector;
      Pixels            : Index_Vectors.Vector;
      Control           : Boolean := True;
      Disposal          : Natural range 0 .. 7 := 0;
      Delay_CS          : Natural range 0 .. 65_535 := 0;
      Transparent       : Boolean := False;
      Transparent_Index : Natural range 0 .. 255 := 0;
      Comment           : Ada.Strings.Unbounded.Unbounded_String;
      Plain_Text        : Boolean := False;
      Application       : Boolean := False;
      Truncate_Codes    : Boolean := False;
   end record;

   --  Images in stream order.
   package Image_Vectors is new Ada.Containers.Vectors (Positive, Image);

   --  The repetition extension written.
   --  @enum No_Loop None.
   --  @enum Count_Loop NETSCAPE2.0 with Loop_Count.
   --  @enum Forever_Loop NETSCAPE2.0 with a count of 0.
   type Loop_Mode is (No_Loop, Count_Loop, Forever_Loop);

   --  A whole animation.
   --  @field GIF87 Whether the header says GIF87a.
   --  @field Width The logical screen width.
   --  @field Height The logical screen height.
   --  @field Global The global colour table, or empty.
   --  @field Background The background colour index.
   --  @field Aspect The pixel aspect ratio byte.
   --  @field Looping The repetition extension.
   --  @field Loop_Count The count for Count_Loop.
   --  @field Images The images.
   --  @field Trailer Whether the trailer is written.
   --  @field Flood Empty comment extensions written before the first image.
   type Animation is record
      GIF87      : Boolean := False;
      Width      : Positive := 1;
      Height     : Positive := 1;
      Global     : Colour_Vectors.Vector;
      Background : Natural range 0 .. 255 := 0;
      Aspect     : Natural range 0 .. 255 := 0;
      Looping    : Loop_Mode := No_Loop;
      Loop_Count : Natural range 0 .. 65_535 := 0;
      Images     : Image_Vectors.Vector;
      Trailer    : Boolean := True;
      Flood      : Natural := 0;
   end record;

   --  The GIF stream.
   --  @param A The animation.
   --  @return The bytes.
   function Encode (A : Animation) return Byte_Array;

   --  One composed frame: straight RGBA, 4 bytes per pixel, row-major.
   package Canvas_Vectors is new Ada.Containers.Vectors (Positive, Byte_Vectors.Vector, Byte_Vectors."=");

   --  The expected composed frames, one per image.
   --  @param A The animation.
   --  @return The frames.
   function Compose (A : Animation) return Canvas_Vectors.Vector;

   --  A palette of Size colours computed from the index (Size a power of two).
   --  @param Size The length.
   --  @param Seed Varies the colours.
   --  @return The palette.
   function Ramp (Size : Positive; Seed : Natural := 0) return Colour_Vectors.Vector;

   --  Indices for a Width x Height image from a closed-form pattern modulo Colours.
   --  @param Width The width.
   --  @param Height The height.
   --  @param Colours The palette length.
   --  @param Seed Varies the pattern.
   --  @return The indices.
   function Index_Pattern (Width, Height, Colours : Positive; Seed : Natural := 0) return Index_Vectors.Vector;

end Videolib_Fixtures.GIF;
