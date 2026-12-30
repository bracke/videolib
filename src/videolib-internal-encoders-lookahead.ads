with Videolib.Internal.Encoders.Measures;
with Videolib.Internal.Encoders.Stills;
with Videolib.Internal.Worker_Pools;

--  @summary
--  What encoders learn about pictures before they encode them, from copies of half the size: how much a picture costs
--  by itself and predicted from an earlier one.
package Videolib.Internal.Encoders.Lookahead is

   --  Luma of half the size with a border.
   type Sketch is limited record
      Wide, High : Positive := 8;    --  whole blocks of eight samples
      Stride     : Positive := 8;
      Origin     : Natural := 0;
      Data       : Stills.Pixel_Access;
   end record;

   function Size_Of (Width, Height : Positive) return Byte_Count;
   procedure Allocate (S : in out Sketch; Width, Height : Positive);
   procedure Free (S : in out Sketch);
   procedure Draw (S : in out Sketch; From : Stills.Still);

   --  Sums over the blocks of transformed differences.
   --  @field Alone Predicted from neighbouring samples.
   --  @field Moved Predicted from Before or from neighbouring samples, whichever is less.
   --  @field Fresh How many blocks in a thousand are better predicted from neighbouring samples.
   type Costs is record
      Alone : Natural_64 := 0;
      Moved : Natural_64 := 0;
      Fresh : Natural := 0;
   end record;

   function Compare
     (This, Before : aliased Sketch; Pool : Worker_Pools.Pool_Access) return Costs
     with Pre => This.Wide = Before.Wide and then This.High = Before.High;

private

   subtype Pixel_Array is Measures.Pixel_Array;

end Videolib.Internal.Encoders.Lookahead;
