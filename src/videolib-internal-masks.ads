with Ada.Containers.Vectors;
with Ada.Finalization;

--  Shapes of straight lines, and the coverage of pixels by them.
package Videolib.Internal.Masks is

   type Point is record
      X, Y : Float := 0.0;
   end record;

   --  A closed shape is points in a row; Last marks the end of each. Shapes up to one marked by Group are filled
   --  apart from the others, which is faster; within a group a hole is a shape that turns the other way.
   type Vertex is record
      Place : Point;
      Last  : Boolean := False;
      Group : Boolean := False;
   end record;

   package Vertex_Vectors is new Ada.Containers.Vectors (Positive, Vertex);

   subtype Outline is Vertex_Vectors.Vector;

   --  The most points that one shape may have.
   Max_Points : constant := 4_000_000;

   --  Coordinates are kept in this range.
   Far : constant := 1.0E6;

   --  Start, go on, and end a contour; curves become lines that are no further off than a tenth of a pixel
   --  when they are magnified by Zoom.
   type Pen is limited record
      Now, First : Point;
      Open       : Boolean := False;
      Zoom       : Float := 1.0;
   end record;

   procedure Move (Item : in out Outline; By : in out Pen; To : Point);
   procedure Draw_Line (Item : in out Outline; By : in out Pen; To : Point);
   procedure Draw_Curve (Item : in out Outline; By : in out Pen; Control, To : Point);
   procedure Draw_Curve (Item : in out Outline; By : in out Pen; Control_1, Control_2, To : Point);
   procedure Close (Item : in out Outline; By : in out Pen);

   --  What follows is another group.
   procedure End_Group (Item : in out Outline);

   --  A rectangle.
   procedure Add_Box (Item : in out Outline; Left, Top, Right, Bottom : Float);

   --  What is within an ellipse's half axes of the lines of Source, as pieces that overlap.
   procedure Add_Stroke (Item : in out Outline; Source : Outline; Wide, High : Float);

   --  The smallest rectangle around a shape.
   procedure Get_Extent (Item : Outline; Low, High : out Point; Found : out Boolean);

   type Coverage is array (Natural range <>) of Byte;
   type Coverage_Access is access Coverage;

   --  The coverage, 0 to 255, of a rectangle of pixels in rows.
   type Mask is new Ada.Finalization.Limited_Controlled with record
      Left, Top    : Integer := 0;
      Wide, High   : Natural := 0;
      Data         : Coverage_Access;
   end record;

   overriding procedure Finalize (Item : in out Mask);

   procedure Free (Item : in out Mask);

   --  An empty mask of a rectangle, for Fill to merge shapes into.
   procedure Open (Item : in out Mask; Left, Top, Right, Bottom : Integer)
     with Pre => Left < Right and then Top < Bottom;

   --  Fill a shape, a point being inside when it is wound around at all.
   --  @param Item Its coverage; no larger than the window needs.
   --  @param Source The shape.
   --  @param Left The window: nothing outside is kept.
   --  @param Top Its top.
   --  @param Right Its right, excluded.
   --  @param Bottom Its bottom, excluded.
   --  @param Margin Empty pixels to add on each side, for blurring.
   --  @param Merge Keep what is in Item, which has the window's size, and add to it.
   procedure Fill
     (Item                     : in out Mask;
      Source                   : Outline;
      Left, Top, Right, Bottom : Integer;
      Margin                   : Natural := 0;
      Merge                    : Boolean := False)
     with Pre => Left <= Right and then Top <= Bottom and then Margin <= 1_000;

   --  Blur with a Gaussian of a standard deviation in pixels.
   procedure Blur (Item : in out Mask; Deviation : Float);

   --  Blur by [1 2 1] in both directions.
   procedure Soften (Item : in out Mask);

   --  What Fill has to do between two rows of pixels, in crossings of lines and rows gone over.
   function Effort (Source : Outline; Top, Bottom : Integer) return Long_Long_Integer;

   --  The coverage of a pixel; 0 outside.
   function Value (Item : Mask; X, Y : Integer) return Byte is
     (if Item.Data = null or else X < Item.Left or else Y < Item.Top or else X - Item.Left >= Item.Wide
        or else Y - Item.Top >= Item.High then 0
      else Item.Data ((Y - Item.Top) * Item.Wide + X - Item.Left));

end Videolib.Internal.Masks;
