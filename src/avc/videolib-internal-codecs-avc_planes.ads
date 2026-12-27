with Interfaces;
with Videolib.Internal.Codecs.AVC_Samples;
with Videolib.Internal.Sample_Filters;
pragma Elaborate_All (Videolib.Internal.Codecs.AVC_Samples);

--  @summary
--  The sample types of the AVC decoder: bytes for 8-bit video, and 16-bit words for 9 and 10 bits.
package Videolib.Internal.Codecs.AVC_Planes is

   use Interfaces;

   subtype Pixel_Array is Sample_Filters.Pixel_Array;
   type Deep_Array is array (Natural range <>) of Unsigned_16;

   function Pixel_Top (Unused_Depth : Positive) return Integer is (255);
   function Deep_Top (Depth : Positive) return Integer is (2 ** Depth - 1);

   --  The operations that AVC_Samples needs, for each type.
   procedure Filter
     (Source : Pixel_Array; From : Natural; Step, Depth, Width, Rows : Positive; Result : in out Pixel_Array);
   procedure Filter
     (Source : Deep_Array; From : Natural; Step, Depth, Width, Rows : Positive; Result : in out Deep_Array);
   procedure Average
     (A, B : Deep_Array; From_A, From_B : Natural; Width, Rows : Positive; Result : in out Deep_Array);

   package Pixel_Samples is new AVC_Samples
     (Unsigned_8, Pixel_Array, Pixel_Top, Sample_Filters.Stride, Sample_Filters.Last_Row + 1, Filter,
      Sample_Filters.Average);
   package Deep_Samples is new AVC_Samples (Unsigned_16, Deep_Array, Deep_Top, 32, 22, Filter, Average);

end Videolib.Internal.Codecs.AVC_Planes;
