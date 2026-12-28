with Ada.Containers.Ordered_Maps;
with Ada.Containers.Vectors;
with Ada.Finalization;
with Ada.Strings.Unbounded;
with Textrender.Fonts;
with Videolib.Internal.Text_Order;

--  The fonts that text may be drawn with, found by name, look and character.
package Videolib.Internal.Font_Sets is

   package Fonts renames Textrender.Fonts;
   subtype Code_Point is Videolib.Internal.Text_Order.Code_Point;

   --  What is used of a loaded font; lengths are in its own units.
   --  @field Up How far a line of it reaches above the baseline.
   --  @field Down How far below.
   type Measures is record
      Per_Em                             : Positive := 1_000;
      Up, Down                           : Natural := 1;
      Underline_At, Underline_Thickness  : Integer := 0;
      Strike_At, Strike_Thickness        : Integer := 0;
   end record;

   type Font_Set is new Ada.Finalization.Limited_Controlled with private;

   --  0 for no face.
   subtype Face_Id is Natural;

   --  Add a font held in memory, or each of a collection's.
   --  @param Good Whether it is a font.
   procedure Add_Memory (Item : in out Font_Set; Data : Byte_Array; Good : out Boolean);

   --  Add the fonts in a folder and its folders. They are read when they are first used.
   procedure Add_Folder (Item : in out Font_Set; Path : String);

   --  Add the folders in which the operating system keeps fonts.
   procedure Add_System_Folders (Item : in out Font_Set);

   function Count (Item : Font_Set) return Natural;

   --  The best face of a family, or of the family that stands for it, or of any.
   --  @param Family Its name, or sans-serif, serif, monospace, cursive or fantasy.
   --  @param Fallback The family to take when it is not there.
   --  @return 0 without any fonts.
   function Find
     (Item     : in out Font_Set;
      Family   : String;
      Fallback : String;
      Bold     : Boolean;
      Italic   : Boolean) return Face_Id;

   --  A face that has a character: Preferred, or another; 0 when none has it.
   function Find_For
     (Item : in out Font_Set; Preferred : Face_Id; Code : Code_Point; Bold, Italic : Boolean) return Face_Id;

   function Is_Bold (Item : Font_Set; Face : Face_Id) return Boolean;
   function Is_Italic (Item : Font_Set; Face : Face_Id) return Boolean;
   function Measures_Of (Item : in out Font_Set; Face : Face_Id) return Measures;

   --  Call Process with the loaded font.
   procedure Use_Font
     (Item : in out Font_Set; Face : Face_Id; Process : not null access procedure (Font : Fonts.Font))
     with Pre => Face in 1 .. Count (Item);

private

   use Ada.Strings.Unbounded;

   type Font_Access is access Fonts.Font;

   type Face is record
      Path            : Unbounded_String;
      Index           : Natural := 0;
      --  In lower case.
      Family, Full    : Unbounded_String;
      Bold, Italic    : Boolean := False;
      --  Neither light, medium, condensed nor the like.
      Plain           : Boolean := True;
      Mono            : Boolean := False;
      Embedded        : Boolean := False;
      Failed          : Boolean := False;
      Font            : Font_Access;
      Known           : Boolean := False;
      Sizes           : Measures;
   end record;

   package Face_Vectors is new Ada.Containers.Vectors (Positive, Face);

   --  Which face was found for a character, by its code, look and preferred face.
   type Query is record
      Code         : Code_Point;
      Preferred    : Face_Id;
      Bold, Italic : Boolean;
   end record;
   function "<" (Left, Right : Query) return Boolean is
     (if Left.Code /= Right.Code then Left.Code < Right.Code
      elsif Left.Preferred /= Right.Preferred then Left.Preferred < Right.Preferred
      elsif Left.Bold /= Right.Bold then Left.Bold < Right.Bold
      else Left.Italic < Right.Italic);
   package Answers is new Ada.Containers.Ordered_Maps (Query, Face_Id);

   type Font_Set is new Ada.Finalization.Limited_Controlled with record
      Faces    : Face_Vectors.Vector;
      Found    : Answers.Map;
   end record;

   overriding procedure Finalize (Item : in out Font_Set);

   function Count (Item : Font_Set) return Natural is (Natural (Item.Faces.Length));
   function Is_Bold (Item : Font_Set; Face : Face_Id) return Boolean is
     (Face in 1 .. Item.Faces.Last_Index and then Item.Faces (Face).Bold);
   function Is_Italic (Item : Font_Set; Face : Face_Id) return Boolean is
     (Face in 1 .. Item.Faces.Last_Index and then Item.Faces (Face).Italic);

end Videolib.Internal.Font_Sets;
