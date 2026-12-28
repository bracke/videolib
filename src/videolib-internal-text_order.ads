--  The order in which characters stand on a line, and the joined forms of Arabic letters.
package Videolib.Internal.Text_Order is

   subtype Code_Point is Natural range 0 .. 16#10FFFF#;

   type Code_Points is array (Positive range <>) of Code_Point;

   --  Even levels run from left to right and odd ones from right to left.
   subtype Level is Natural range 0 .. 3;
   type Levels is array (Positive range <>) of Level;
   type Places is array (Positive range <>) of Positive;

   --  Whether a character stands on or in the one before it.
   function Is_Mark (Code : Code_Point) return Boolean;

   --  Characters that are not seen, such as those that only join letters or change direction.
   function Is_Hidden (Code : Code_Point) return Boolean is
     (Code in 16#00AD# | 16#034F# | 16#061C# | 16#180E# | 16#200B# .. 16#200F# | 16#202A# .. 16#202E#
        | 16#2060# .. 16#206F# | 16#FE00# .. 16#FE0F# | 16#FEFF# | 16#E0000# .. 16#E0FFF#
        | 0 .. 8 | 16#0A# .. 16#1F# | 16#7F# .. 16#9F#);

   --  Whether a character is one of the wide ones that stay upright in vertical text.
   function Is_Upright (Code : Code_Point) return Boolean is
     (Code in 16#1100# .. 16#11FF# | 16#2E80# .. 16#A4CF# | 16#AC00# .. 16#D7FF# | 16#F900# .. 16#FAFF#
        | 16#FE30# .. 16#FE4F# | 16#FF00# .. 16#FF60# | 16#FFE0# .. 16#FFE6# | 16#1F000# .. 16#3FFFF#);

   --  Whether a line may be broken between two characters although there is no space.
   function Breaks_Between (Left, Right : Code_Point) return Boolean;

   --  The levels of a paragraph's characters: the Unicode bidirectional algorithm without its explicit
   --  directional formatting characters, which are ignored. The paragraph's own direction is that of its first
   --  letter.
   --  @param By_Letters False when the paragraph runs from left to right whatever its letters.
   function Levels_Of (Text : Code_Points; By_Letters : Boolean := True) return Levels
     with Post => Levels_Of'Result'First = Text'First and then Levels_Of'Result'Last = Text'Last;

   --  The indexes of a line's characters from left to right.
   function Order_Of (Line : Levels) return Places
     with Post => Order_Of'Result'Length = Line'Length;

   --  The character that stands for another in right-to-left text, such as a closing bracket for an opening one.
   function Mirrored (Code : Code_Point) return Code_Point;

   --  The Arabic letters replaced by the forms that they have next to one another; a letter that has become part
   --  of a ligature becomes 0.
   function Joined (Text : Code_Points) return Code_Points
     with Post => Joined'Result'First = Text'First and then Joined'Result'Last = Text'Last;

end Videolib.Internal.Text_Order;
