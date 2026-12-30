with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

package Videolib.Internal.Network.Markup is

   --  @summary
   --  The part of XML that manifests are written in.
   --  @description
   --  Elements, attributes and text, in UTF-8. Prefixes are cut off names, except that of an attribute, which is kept.
   --  Comments and processing instructions are skipped. A document type declaration is refused, so that there are no
   --  entities but the five that XML itself has, and depth and size are bounded.

   use Ada.Strings.Unbounded;

   --  Bounds of a document.
   Max_Depth      : constant := 64;
   Max_Elements   : constant := 500_000;
   Max_Attributes : constant := 256;

   type Attribute is record
      Name  : Unbounded_String;
      Value : Unbounded_String;
   end record;
   package Attribute_Vectors is new Ada.Containers.Vectors (Positive, Attribute);

   --  An element: its attributes from First on in the document, its first child and next sibling, 0 for none, and the
   --  text directly in it.
   type Element is record
      Name        : Unbounded_String;
      First       : Positive := 1;
      Count       : Natural := 0;
      Child       : Natural := 0;
      Sibling     : Natural := 0;
      Text        : Unbounded_String;
   end record;
   package Element_Vectors is new Ada.Containers.Vectors (Positive, Element);

   --  A document; the root is element 1.
   type Document is record
      Elements   : Element_Vectors.Vector;
      Attributes : Attribute_Vectors.Vector;
   end record;

   --  Read a document: Ok, Unknown_Format when it does not begin like XML, Malformed, Unsupported_Feature for a
   --  document type or another character set than UTF-8, or Over_Limit.
   procedure Parse (Text : String; Item : out Document; Status : out Videolib.Status_Code);

   function Name (Item : Document; Node : Positive) return String;
   function Text (Item : Document; Node : Positive) return String;
   function Has (Item : Document; Node : Positive; Attribute : String) return Boolean;

   --  The value of an attribute, or Default without it.
   function Value (Item : Document; Node : Positive; Attribute : String; Default : String := "") return String;

   --  The first child of a name, 0 for none; and the next sibling after Node of that name.
   function Child (Item : Document; Node : Positive; Name : String) return Natural;
   function Next (Item : Document; Node : Positive; Name : String) return Natural;

end Videolib.Internal.Network.Markup;
