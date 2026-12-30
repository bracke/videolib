with Ada.Containers.Vectors;
with Interfaces;

--  @summary
--  Writes compute shaders in SPIR-V.
--  @description
--  A program is built by calling its operations in order: each function that computes something adds an instruction
--  and returns the name of its result. Values are signed 32-bit numbers, signed 64-bit numbers and truth values.
--  Buffers hold 32-bit words. The instructions and their numbers are those of the SPIR-V specification 1.3.
package Shader_Assembler is

   use Interfaces;

   package Word_Vectors is new Ada.Containers.Vectors (Positive, Unsigned_32);

   type Value is private;
   type Variable is private;
   type Program is limited private;

   --  Begin a program that runs for Side x Side pixels at a time and has Buffers storage buffers, bound to 0 and up.
   procedure Start (P : in out Program; Buffers : Positive; Side : Positive := 8);

   --  End it and give its words.
   procedure Finish (P : in out Program; Words : out Word_Vectors.Vector);

   --  The column and the row of the pixel that is computed.
   function Column (P : Program) return Value;
   function Row (P : Program) return Value;

   function Number (P : in out Program; Item : Integer) return Value;
   function Long_Number (P : in out Program; Item : Long_Long_Integer) return Value;

   --  Read and write the word of a buffer.
   function Load (P : in out Program; Buffer : Natural; Index : Value) return Value;
   procedure Store (P : in out Program; Buffer : Natural; Index : Value; Item : Value);

   --  32-bit operations. Down shifts the sign in, and Down_Bits zeros.
   function Add (P : in out Program; A, B : Value) return Value;
   function Subtract (P : in out Program; A, B : Value) return Value;
   function Multiply (P : in out Program; A, B : Value) return Value;
   function Both (P : in out Program; A, B : Value) return Value;
   function Either (P : in out Program; A, B : Value) return Value;
   function Up (P : in out Program; A, Bits : Value) return Value;
   function Down (P : in out Program; A, Bits : Value) return Value;
   function Down_Bits (P : in out Program; A, Bits : Value) return Value;
   function Least (P : in out Program; A, B : Value) return Value;
   function Most (P : in out Program; A, B : Value) return Value;
   --  The place of the highest bit set of a positive number.
   function Highest_Bit (P : in out Program; A : Value) return Value;

   --  64-bit operations; Quotient cuts off.
   function Long (P : in out Program; A : Value) return Value;
   function Short (P : in out Program; A : Value) return Value;
   function Long_Add (P : in out Program; A, B : Value) return Value;
   function Long_Subtract (P : in out Program; A, B : Value) return Value;
   function Long_Multiply (P : in out Program; A, B : Value) return Value;
   function Long_Quotient (P : in out Program; A, B : Value) return Value;
   function Long_Down (P : in out Program; A : Value; Bits : Natural) return Value;
   function Long_Least (P : in out Program; A, B : Value) return Value;
   function Long_Most (P : in out Program; A, B : Value) return Value;

   --  Comparisons of 32-bit numbers, and a choice by one between numbers of either size.
   function Equal (P : in out Program; A, B : Value) return Value;
   function Less (P : in out Program; A, B : Value) return Value;
   function Choose (P : in out Program; Condition, Yes, No : Value) return Value;

   --  Variables of the program.
   function Declare_Variable (P : in out Program; Is_Long : Boolean := False) return Variable;
   function Get (P : in out Program; Item : Variable) return Value;
   procedure Set (P : in out Program; Item : Variable; To : Value);

   --  What is added between Begin_If and End_If runs where Condition holds.
   procedure Begin_If (P : in out Program; Condition : Value);
   procedure End_If (P : in out Program);

   --  What is added between them runs with Index from 0 to Count - 1.
   procedure Begin_Loop (P : in out Program; Count : Value; Index : out Value);
   procedure End_Loop (P : in out Program);

private
   subtype Id is Unsigned_32;
   type Shape is (Whole, Long_Whole, Truth);
   type Value is record
      Name : Id := 0;
      Kind : Shape := Whole;
   end record;
   type Variable is record
      Name : Id := 0;
      Kind : Shape := Whole;
   end record;

   type Constant_Entry is record
      Item : Long_Long_Integer := 0;
      Kind : Shape := Whole;
      Name : Id := 0;
   end record;
   package Constant_Vectors is new Ada.Containers.Vectors (Positive, Constant_Entry);

   --  A condition or a loop that has not ended yet.
   type Open_Block is record
      Head, Merge, Next : Id := 0;
      Counter           : Variable;
   end record;
   package Block_Vectors is new Ada.Containers.Vectors (Positive, Open_Block);

   type Id_List is array (Natural range 0 .. 7) of Id;

   type Program is limited record
      Last      : Id := 0;
      Heading   : Word_Vectors.Vector;
      Marks     : Word_Vectors.Vector;
      Kinds     : Word_Vectors.Vector;
      Locals    : Word_Vectors.Vector;
      Code      : Word_Vectors.Vector;
      Constants : Constant_Vectors.Vector;
      Blocks    : Block_Vectors.Vector;
      Side      : Positive := 8;
      Nothing, Flag, Int, Big, Triple, Extended, Main, Function_Kind, Place_Input : Id := 0;
      To_Word, To_Int, To_Big : Id := 0;
      Buffers   : Id_List := [others => 0];
      X, Y      : Value;
   end record;
end Shader_Assembler;
