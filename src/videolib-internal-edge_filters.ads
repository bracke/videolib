with Interfaces;
with Videolib.Internal.Sample_Filters;

--  @summary
--  The loop filters of VP8 and VP9, eight samples of an edge at a time.
--  @description
--  The samples around an edge are copied to a small block, filtered there and copied back. As in
--  Videolib.Internal.Sample_Filters the bounds are checked per run of samples, and the arithmetic uses unsigned
--  types whose every bit pattern is a value, with an offset that keeps the intermediate results positive.
package Videolib.Internal.Edge_Filters is

   use Interfaces;

   subtype Pixel_Array is Sample_Filters.Pixel_Array;

   --  @enum Simple     the simple filter of VP8 (RFC 6386 section 15.2)
   --  @enum Macroblock the normal filter of VP8 between macroblocks (section 15.3)
   --  @enum Narrow     the normal filter of VP8 inside a macroblock, which is also the narrow filter of VP9
   --  @enum Flat_8     VP9: the 8-sample filter where the samples are flat, else the narrow one
   --  @enum Flat_16    VP9: the 16-sample filter where a wider range is flat too, else as Flat_8
   type Filter_Kind is (Simple, Macroblock, Narrow, Flat_8, Flat_16);

   subtype Threshold is Unsigned_16 range 0 .. 1_023;

   --  Filter Count samples along an edge. Q0 is the index of the first sample after the edge, Across the index step
   --  across the edge and Along the one to the next sample of the edge; one of the two is 1. Reads four samples
   --  on both sides of the edge, or eight for Flat_16, and writes no others.
   procedure Filter
     (Data          : in out Pixel_Array;
      Q0            : Natural;
      Across, Along : Positive;
      Count         : Positive;
      Kind          : Filter_Kind;
      Edge          : Threshold;
      Interior      : Threshold;
      Hev           : Threshold)
     with Pre => (Across = 1 or else Along = 1) and then Count in 4 | 8;

end Videolib.Internal.Edge_Filters;
