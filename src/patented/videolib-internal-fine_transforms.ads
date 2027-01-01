with Interfaces;

--  @summary
--  The inverse 8x8 cosine transform in the precision that production codecs need.
--  @description
--  Integer arithmetic with 20 binary digits after the point, so every machine gives the same samples. It is well
--  within the accuracy that SMPTE RDD 36, Annex A asks for, and rounds only once.
package Videolib.Internal.Fine_Transforms is

   use Interfaces;

   --  Eight rows of eight values, the lowest vertical frequency or the top row first.
   type Block is array (Natural range 0 .. 63) of Integer_32;

   --  The largest amount of a coefficient; larger ones are taken as this.
   Largest : constant := 2 ** 20;

   --  Transform a block: Item becomes the transform of Item, divided by 2 ** Drop and rounded.
   --  @param Item The coefficients, then the values.
   --  @param Drop How many binary digits the values lose against the coefficients.
   procedure Inverse (Item : in out Block; Drop : Integer)
   with Pre => Drop in -8 .. 16;

end Videolib.Internal.Fine_Transforms;
