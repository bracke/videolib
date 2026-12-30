with Interfaces;
with Ada.Unchecked_Conversion;
with Videolib.Internal.Codecs.Theora_Tables;

--  @summary
--  The inverse transform that VP3, Theora and VP6 share.
--  @description
--  Theora specification, 7.9.3: exact in 16 bits, whatever the values.
package Videolib.Internal.Codecs.VP3_Transform is

   use Interfaces;
   use Theora_Tables;

   type Value_Block is array (Place) of Integer_32;

   function To_Unsigned is new Ada.Unchecked_Conversion (Integer_32, Unsigned_32);
   function To_Signed is new Ada.Unchecked_Conversion (Unsigned_32, Integer_32);

   function Down (Value : Integer_32; Count : Natural) return Integer_32 is
     (To_Signed (Shift_Right_Arithmetic (To_Unsigned (Value), Count)));
   pragma Inline_Always (Down);

   --  The low 16 bits as a signed number.
   function Short (Value : Integer_32) return Integer_32 is
     (To_Signed (Shift_Right_Arithmetic (Shift_Left (To_Unsigned (Value), 16), 16)));
   pragma Inline_Always (Short);

   function Times (Factor, Value : Integer_32) return Integer_32 is (Down (Factor * Value, 16));
   pragma Inline_Always (Times);

   --  Transform a block of levels, in natural order, into samples or differences.
   procedure Transform (V : in out Value_Block);

end Videolib.Internal.Codecs.VP3_Transform;
