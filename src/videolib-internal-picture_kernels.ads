with Videolib.Filters;
with Videolib.Frames;
with Videolib.Internal.Filter_Rows;

--  @summary
--  The filters that weigh a neighbourhood of samples: scaling, blurring and sharpening.
--  @description
--  Rows are weighed first and their results kept with six more bits; then columns are, and the sum is rounded.
--  Weights are multiples of 1/16384 that add up to one. Beyond an edge the sample at the edge counts.
package Videolib.Internal.Picture_Kernels is

   subtype Workspace is Filter_Rows.Workspace;

   --  Another size. A sample aspect ratio that is known changes so that the picture keeps its shape.
   procedure Scale
     (Item          : Videolib.Frames.Frame;
      Width, Height : Positive;
      Kernel        : Videolib.Filters.Scale_Kernel;
      Space         : in out Workspace;
      Result        : out Videolib.Frames.Frame;
      Status        : out Status_Code);

   --  A Gaussian blur; Radius is the standard deviation in 1/16 luma sample.
   procedure Blur
     (Item   : Videolib.Frames.Frame;
      Radius : Positive;
      Space  : in out Workspace;
      Result : out Videolib.Frames.Frame;
      Status : out Status_Code);

   --  Luma, or every colour of an RGB picture, plus Amount / 256 of its difference from its blurred picture.
   procedure Sharpen
     (Item   : Videolib.Frames.Frame;
      Radius : Positive;
      Amount : Videolib.Filters.Factor;
      Space  : in out Workspace;
      Result : out Videolib.Frames.Frame;
      Status : out Status_Code);

end Videolib.Internal.Picture_Kernels;
