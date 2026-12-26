with Interfaces;

--  @summary
--  Sample arithmetic over whole rows, in blocks of samples.
--  @description
--  Each row is processed as fixed-size blocks: the bounds of a block are checked when it is taken from its row,
--  and inside a block the indexes are static and the samples unsigned types whose every bit pattern is a value.
--  The compiler can then use vector instructions with all of its checks enabled. What is left of a row
--  after its last whole block gives the same results.
package Videolib.Internal.Row_Kernels is

   use Interfaces;

   --  Weighted sample sums; every kernel stays below 2 ** 16.
   type Word_Array is array (Byte_Offset range <>) of Unsigned_16;

   --  Sum (I) := A (I) * WA + B (I) * WB, for rows of equal length and weights in quarters.
   procedure Blend (A, B : Byte_Array; WA, WB : Unsigned_16; Sum : out Word_Array)
     with Pre => A'Length = B'Length and then Sum'Length = A'Length and then WA <= 4 and then WB <= 4
                 and then WA + WB = 4;

   --  The weights, in quarters, with which a doubled row is made: the even output 2C takes sample C - 1 and
   --  C, the odd output 2C + 1 sample C and C + 1.
   type Doubling is record
      Even_Before, Even_Here, Odd_Here, Odd_After : Unsigned_16 := 0;
   end record;

   --  Twice as many samples as Sum has between its first and its last element, which repeat the row's edges:
   --  each a sum of two weighted neighbours, rounded and divided by 16.
   procedure Double (Sum : Word_Array; Weights : Doubling; Result : out Byte_Array)
     with Pre => Sum'Length >= 2 and then Result'Length = 2 * (Sum'Length - 2);

   --  Result (I) := (4 * Sum (I) + 8) / 16.
   procedure Settle (Sum : Word_Array; Result : out Byte_Array)
     with Pre => Result'Length = Sum'Length;

   --  A YCbCr to RGB conversion of 8-bit samples in units of 1/65536: R = Y * Luma + Cr * R_Cr + R_Base and so
   --  on, modulo 2 ** 32. The bases include the offsets, the rounding half and 2 ** 29, which keeps every sum
   --  positive.
   type Matrix_Terms is record
      Luma                                   : Unsigned_32 := 0;
      R_Cr, G_Cb, G_Cr, B_Cb                 : Unsigned_32 := 0;
      R_Base, G_Base, B_Base                 : Unsigned_32 := 0;
   end record;

   --  Convert a row to R, G, B, 255 quadruples, each clamped to a byte.
   procedure To_RGBA (Y, Cb, Cr : Byte_Array; Terms : Matrix_Terms; Pixels : out Byte_Array)
     with Pre => Cb'Length = Y'Length and then Cr'Length = Y'Length and then Pixels'Length = 4 * Y'Length;

end Videolib.Internal.Row_Kernels;
