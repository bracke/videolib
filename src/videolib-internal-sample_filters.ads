with Ada.Unchecked_Conversion;
with Interfaces;

--  @summary
--  Block filters shared by the VP8 and VP9 inter prediction.
--  @description
--  A block and its surroundings are copied to a window of fixed size and filtered there in runs of 8 or 16
--  samples. The bounds of a run are checked when it is taken from the window; its samples and sums are
--  unsigned types whose every bit pattern is a value, so that the compiler can use vector instructions with
--  all of its checks enabled. Samples of a window that were never written are read only into results that are
--  not part of the block.
package Videolib.Internal.Sample_Filters is

   use Interfaces;

   type Pixel_Array is array (Natural range <>) of Unsigned_8;

   --  Rows of a window start this far apart: 64 samples, 7 more for the filter, and the rest of a run.
   Stride : constant := 96;

   --  64 rows and 7 more for the filter.
   Last_Row : constant := 70;

   subtype Window is Pixel_Array (0 .. Stride * (Last_Row + 1) - 1);

   --  Eight filter taps modulo 2 ** 16. Their sum is 128, the positive ones add up to at most 184 and the
   --  negative ones to at least -56.
   type Tap_Set is array (0 .. 7) of Unsigned_16;

   function Tap (Value : Integer) return Unsigned_16 is (Unsigned_16 (Value mod 2 ** 16))
     with Pre => Value in -128 .. 128;

   --  The smaller and the larger of two values below 2 ** 15, compared as signed numbers: the baseline vector
   --  instructions of x86-64 have no unsigned comparison of 16-bit values.
   function Lesser (A, B : Unsigned_16) return Unsigned_16
     with Inline_Always;
   function Greater (A, B : Unsigned_16) return Unsigned_16
     with Inline_Always;

   --  All ones if Value > Limit (both below 2 ** 15), else 0.
   function Beyond (Value, Limit : Unsigned_16) return Unsigned_16
     with Inline_Always;

   --  Filter Rows rows of Width samples: the result at row R and column C is the sum of Taps (T) times the source
   --  sample at From + R * Stride + C + T * Step, plus 64, divided by 128 (rounding down) and clamped to a byte.
   --  Step is 1 for the horizontal and Stride for the vertical filter.
   procedure Filter
     (Source : Window;
      From   : Natural;
      Step   : Positive;
      Taps   : Tap_Set;
      Width  : Positive;
      Rows   : Positive;
      Result : in out Window)
     with Pre => Width <= 64 and then Rows <= Last_Row + 1 and then Step in 1 | Stride and then From <= 4 * Stride;

   --  The same from any array to another, without a window. Rows of Source are Source_Stride apart and Step is 1 or
   --  that; Width is a multiple of four, and no other samples of Result are written. Samples up to seven after the
   --  last that the filter needs must be there.
   procedure Filter
     (Source        : Pixel_Array;
      From          : Natural;
      Source_Stride : Positive;
      Step          : Positive;
      Taps          : Tap_Set;
      Width         : Positive;
      Rows          : Positive;
      Result        : in out Pixel_Array;
      To            : Natural;
      Result_Stride : Positive)
     with Pre => Width <= 64 and then Width mod 4 = 0;

   --  Result := (A + B + 1) / 2 for Rows rows of Width samples; A starts at From_A and B at From_B.
   procedure Average
     (A, B           : Window;
      From_A, From_B : Natural;
      Width          : Positive;
      Rows           : Positive;
      Result         : in out Window)
     with Pre => Width <= 64 and then Rows <= Last_Row + 1 and then From_A <= 4 * Stride
                 and then From_B <= 4 * Stride;

private

   function Signed is new Ada.Unchecked_Conversion (Unsigned_16, Integer_16);
   function Unsigned is new Ada.Unchecked_Conversion (Integer_16, Unsigned_16);

   function Lesser (A, B : Unsigned_16) return Unsigned_16 is
     (Unsigned (Integer_16'Min (Signed (A), Signed (B))));
   function Greater (A, B : Unsigned_16) return Unsigned_16 is
     (Unsigned (Integer_16'Max (Signed (A), Signed (B))));
   function Beyond (Value, Limit : Unsigned_16) return Unsigned_16 is
     (if Signed (Value) > Signed (Limit) then 16#FFFF# else 0);

end Videolib.Internal.Sample_Filters;
