with Interfaces;

--  @summary
--  Checked 64-bit and 128-bit integer helpers.
--  @description
--  Every helper reports overflow through Ok instead of wrapping or raising. Multiply-divide is exact for
--  operands below 2**127 by forming the 256-bit product.
package Videolib.Internal.Checked
  with Preelaborate, SPARK_Mode
is
   use type Interfaces.Unsigned_128;

   --  A signed 128-bit integer for exact intermediates.
   subtype Wide is Interfaces.Integer_128;

   --  An unsigned 128-bit integer.
   subtype Unsigned_Wide is Interfaces.Unsigned_128;

   --  Add two counts.
   procedure Add (Left, Right : Byte_Count; Result : out Byte_Count; Ok : in out Boolean);

   --  Multiply two counts.
   procedure Multiply (Left, Right : Byte_Count; Result : out Byte_Count; Ok : in out Boolean);

   --  Add two naturals.
   procedure Add (Left, Right : Natural_64; Result : out Natural_64; Ok : in out Boolean);

   --  Multiply two naturals.
   procedure Multiply (Left, Right : Natural_64; Result : out Natural_64; Ok : in out Boolean);

   --  Floor (X * Y / Z) and the remainder, for X, Y, Z below 2**127 and Z positive. Ok is set False when the
   --  quotient does not fit 127 bits.
   procedure Multiply_Divide
     (X, Y, Z   : Unsigned_Wide;
      Quotient  : out Unsigned_Wide;
      Remainder : out Unsigned_Wide;
      Ok        : in out Boolean)
     with Pre => Z > 0 and then X < 2 ** 127 and then Y < 2 ** 127 and then Z < 2 ** 127;

   --  Whether Offset + Length stays within Limit (all non-negative), without overflow.
   function Fits (Offset, Length, Limit : Byte_Count) return Boolean is
     (Offset <= Limit and then Length <= Limit - Offset);

end Videolib.Internal.Checked;
