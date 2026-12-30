with Interfaces;

--  At most 256 colours for a picture. A picture that has no more keeps them exactly. Otherwise its colours are put into
--  cells of 4 x 4 x 4 levels, boxes of cells are split where that lowers the squared error most until there are enough,
--  and the colours are then moved to the middle of what is nearest to them. All of it is integer arithmetic.
package Videolib.Internal.Colour_Reduction is

   type Colour is record
      Red, Green, Blue : Byte := 0;
   end record;

   --  Four bytes for a pixel: red, green, blue, and 0 for one that is transparent.
   subtype Pixels is Byte_Array;

   type Index_Array is array (Natural range <>) of Byte;
   type Palette is array (Byte) of Colour;

   --  Working storage, about 13 MiB, to be used again for the next picture.
   type Workspace is limited private;
   Workspace_Bytes : constant := 13 * 2 ** 20;

   procedure Free (Item : in out Workspace);

   --  Choose colours for a picture and say which each pixel gets.
   --  @param Item The working storage.
   --  @param Source The pixels, row by row.
   --  @param Width The pixels in a row.
   --  @param Rounds How often the colours are moved to the middle of what is nearest to them.
   --  @param Dither Whether what a pixel lacks is made up for by its neighbours (Floyd and Steinberg's weights, rows
   --  alternately from the left and from the right). Not done where the colours are exact.
   --  @param Colours The colours.
   --  @param Count How many there are, the transparent one included.
   --  @param Transparent Whether colour 0 stands for transparent pixels.
   --  @param Into For each pixel the number of its colour, from 0.
   procedure Reduce
     (Item        : in out Workspace;
      Source      : Pixels;
      Width       : Positive;
      Rounds      : Natural;
      Dither      : Boolean;
      Colours     : out Palette;
      Count       : out Positive;
      Transparent : out Boolean;
      Into        : out Index_Array)
     with Pre => Source'Length = 4 * Into'Length and then Into'Length mod Width = 0;

private

   use Interfaces;

   subtype Cell_Number is Natural range 0 .. 2 ** 18 - 1;

   type Sum is record
      Count, Red, Green, Blue : Integer_64 := 0;
   end record;

   type Sum_Array is array (Cell_Number) of Sum;
   type Order_Array is array (Cell_Number) of Cell_Number;

   --  The colour nearest to a cell; -1 where that is not known yet.
   type Nearest_Array is array (Cell_Number) of Integer_16;

   type Storage is record
      Sums    : Sum_Array;
      Used    : Order_Array := [others => 0];   --  the cells that have pixels
      Sorted  : Order_Array := [others => 0];
      Nearest : Nearest_Array := [others => -1];
      Cells   : Natural := 0;
   end record;

   type Storage_Access is access Storage;

   type Workspace is limited record
      Data : Storage_Access;
   end record;

end Videolib.Internal.Colour_Reduction;
