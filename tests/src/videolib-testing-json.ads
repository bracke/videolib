private with Ada.Containers.Vectors;
private with Ada.Strings.Unbounded;

--  @summary
--  A small JSON reader for test oracles.
--  @description
--  Parses RFC 8259 JSON text into a read-only tree: objects, arrays, strings (escapes decoded, \u escapes
--  as UTF-8), numbers, true, false and null. Numbers and literals keep their text. Used to read the GPAC box
--  dumps published with the MPEG file format conformance files.
package Videolib.Testing.JSON is

   --  The kind of a value.
   --  @enum Null_Value null.
   --  @enum Boolean_Value true or false.
   --  @enum Number_Value a number.
   --  @enum String_Value a string.
   --  @enum Array_Value an array.
   --  @enum Object_Value an object.
   type Value_Kind is (Null_Value, Boolean_Value, Number_Value, String_Value, Array_Value, Object_Value);

   --  A value of a document; No_Value for none.
   type Value_Id is new Natural;

   No_Value : constant Value_Id := 0;

   type Document is limited private;

   --  Parse Text.
   --  @param Text The JSON text.
   --  @param Doc The document.
   --  @param Valid Whether Text is well-formed.
   procedure Parse (Text : String; Doc : out Document; Valid : out Boolean);

   --  The top-level value.
   --  @param Doc The document.
   --  @return The value.
   function Root (Doc : Document) return Value_Id;

   --  The kind of a value.
   --  @param Doc The document.
   --  @param V The value.
   --  @return Its kind.
   function Kind (Doc : Document; V : Value_Id) return Value_Kind;

   --  The text of a string, number or literal.
   --  @param Doc The document.
   --  @param V The value.
   --  @return The text.
   function Text (Doc : Document; V : Value_Id) return String;

   --  The number of elements of an array or members of an object.
   --  @param Doc The document.
   --  @param V The value.
   --  @return The count.
   function Count (Doc : Document; V : Value_Id) return Natural;

   --  The I-th element of an array or member value of an object, from 1.
   --  @param Doc The document.
   --  @param V The value.
   --  @param I The position.
   --  @return The element.
   function Item (Doc : Document; V : Value_Id; I : Positive) return Value_Id;

   --  The key of the I-th member of an object.
   --  @param Doc The document.
   --  @param V The object.
   --  @param I The position.
   --  @return The key.
   function Key (Doc : Document; V : Value_Id; I : Positive) return String;

   --  The value of the member Name of an object, or No_Value.
   --  @param Doc The document.
   --  @param V The object.
   --  @param Name The key.
   --  @return The member value.
   function Member (Doc : Document; V : Value_Id; Name : String) return Value_Id;

private

   use Ada.Strings.Unbounded;

   package Id_Vectors is new Ada.Containers.Vectors (Positive, Value_Id);

   type Node is record
      Kind     : Value_Kind := Null_Value;
      Text     : Unbounded_String;
      Key      : Unbounded_String;
      Children : Id_Vectors.Vector;
   end record;

   package Node_Vectors is new Ada.Containers.Vectors (Positive, Node);

   type Document is limited record
      Nodes : Node_Vectors.Vector;
      Top   : Value_Id := No_Value;
   end record;

end Videolib.Testing.JSON;
