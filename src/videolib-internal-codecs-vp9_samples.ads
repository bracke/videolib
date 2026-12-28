with Interfaces;
with Videolib.Internal.Edge_Filters;
with Videolib.Internal.Sample_Filters;

--  @summary
--  The sample types of the VP9 decoder: bytes for 8-bit video, and 16-bit words for 10 and 12 bits.
--  @description
--  The operations that differ between the two: interpolation, the mean of two predictions, and the loop filter.
--  Those of bytes are the shared routines on eight samples at once; those of words follow the specification (VP9
--  Bitstream and Decoding Process Specification v0.7, sections 8.5.2.4 and 8.8.5) one sample at a time.
package Videolib.Internal.Codecs.VP9_Samples is

   use Interfaces;

   subtype Pixel_Array is Sample_Filters.Pixel_Array;
   type Deep_Array is array (Natural range <>) of Unsigned_16;

   --  A bit depth above 8.
   subtype Deep_Depth is Positive range 9 .. 12;

   --  Interpolate Width * Rows samples, as Sample_Filters.Filter does; both arrays have the shape of its Window.
   procedure Filter
     (Source : Pixel_Array;
      From   : Natural;
      Step   : Positive;
      Taps   : Sample_Filters.Tap_Set;
      Depth  : Positive;
      Width  : Positive;
      Rows   : Positive;
      Result : in out Pixel_Array)
   with Inline;
   procedure Filter
     (Source : Deep_Array;
      From   : Natural;
      Step   : Positive;
      Taps   : Sample_Filters.Tap_Set;
      Depth  : Positive;
      Width  : Positive;
      Rows   : Positive;
      Result : in out Deep_Array)
   with Pre => Depth in Deep_Depth;

   --  The rounded mean of two predictions of the same shape, from their first samples.
   procedure Average (A, B : Pixel_Array; Width, Rows : Positive; Result : in out Pixel_Array)
   with Inline;
   procedure Average (A, B : Deep_Array; Width, Rows : Positive; Result : in out Deep_Array);

   --  The sample filtering process of Count samples along an edge of a deep plane; the thresholds are those of 8
   --  bits, and the kind one of Narrow, Flat_8 and Flat_16.
   procedure Filter_Edge
     (Data          : in out Deep_Array;
      Q0            : Natural;
      Across, Along : Positive;
      Count         : Positive;
      Kind          : Edge_Filters.Filter_Kind;
      Edge          : Edge_Filters.Threshold;
      Interior      : Edge_Filters.Threshold;
      Hev           : Edge_Filters.Threshold;
      Depth         : Deep_Depth)
   with Pre => Kind in Edge_Filters.Narrow | Edge_Filters.Flat_8 | Edge_Filters.Flat_16;

end Videolib.Internal.Codecs.VP9_Samples;
