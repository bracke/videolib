with Interfaces;

--  @summary
--  Ogg pages (RFC 3533 section 6).
package Videolib.Internal.Ogg_Pages is

   use type Byte;
   use type Byte_Offset;
   use type Interfaces.Integer_64;

   Fixed_Bytes : constant := 27;

   --  The longest page: its header with 255 lacing values, and 255 segments of 255 bytes.
   Max_Page_Bytes : constant := Fixed_Bytes + 255 + 255 * 255;

   type Lacing_List is array (Natural range 0 .. 254) of Byte_Offset range 0 .. 255;

   --  @field Granule The position at the end of the last packet that ends on the page; -1 when none does.
   --  @field Lacing The lengths of the segments: a packet ends with the first that is shorter than 255 bytes.
   type Page is record
      Continued     : Boolean := False;
      First, Last   : Boolean := False;
      Granule       : Interfaces.Integer_64 := -1;
      Serial        : Interfaces.Unsigned_32 := 0;
      Sequence      : Interfaces.Unsigned_32 := 0;
      Segments      : Natural range 0 .. 255 := 0;
      Lacing        : Lacing_List := [others => 0];
      Header_Length : Byte_Offset range 0 .. Fixed_Bytes + 255 := 0;
      Body_Length   : Byte_Offset range 0 .. 255 * 255 := 0;
   end record;

   --  @enum Good A whole page with the right checksum.
   --  @enum Short The data ends within the page.
   --  @enum No_Page No page, or one of another version of the format.
   --  @enum Damaged A page whose checksum is wrong.
   type Outcome is (Good, Short, No_Page, Damaged);

   function Starts_Page (Data : Byte_Array; From : Byte_Offset) return Boolean;

   procedure Parse (Data : Byte_Array; From : Byte_Offset; Item : out Page; Result : out Outcome);

   function Length (Item : Page) return Byte_Offset is (Item.Header_Length + Item.Body_Length);

end Videolib.Internal.Ogg_Pages;
