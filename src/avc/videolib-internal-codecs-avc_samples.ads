with Interfaces;
with Videolib.Internal.Sample_Filters;

--  @summary
--  The sample processing of Rec. ITU-T H.264 for 8-bit samples: intra prediction (clause 8.3), fractional
--  sample interpolation and weighting (8.4.2), inverse transforms (8.5) and the edge filter (8.7.2).
--  @description
--  Blocks are addressed by the index of their first sample in a plane and the plane's stride.
package Videolib.Internal.Codecs.AVC_Samples is

   use Interfaces;

   subtype Pixel_Array is Sample_Filters.Pixel_Array;
   subtype Window is Sample_Filters.Window;

   ---------------------------------------------------------------------------------------------------------------
   --  Residuals. Values are kept in the range that conforming streams stay in, -2 ** 15 .. 2 ** 15 - 1, so that
   --  no transform can overflow.

   type Coefficient is new Integer_32;
   pragma Provide_Shift_Operators (Coefficient);
   type Residual is array (Natural range <>) of Coefficient;

   function Confined (Value : Integer_64) return Coefficient is
     (Coefficient (Integer_64'Max (-32_768, Integer_64'Min (32_767, Value))));

   --  Add the inverse transform of the 4x4 block at Blocks (From .. From + 15) to the plane and clear it.
   procedure Add_4x4
     (Blocks : in out Residual; From : Natural; Plane : in out Pixel_Array; At_Sample : Natural; Stride : Positive);

   --  The same for the 8x8 block at Blocks (From .. From + 63).
   procedure Add_8x8
     (Blocks : in out Residual; From : Natural; Plane : in out Pixel_Array; At_Sample : Natural; Stride : Positive);

   ---------------------------------------------------------------------------------------------------------------
   --  Intra prediction.

   --  The neighbours of an N x N block: the left column from its lowest sample up at 0 .. N - 1, the corner at
   --  N and the row above, twice N samples, from N + 1.
   subtype Edge_Index is Natural range 0 .. 24;
   type Edge_Samples is array (Edge_Index) of Natural range 0 .. 255;

   subtype Directional_Mode is Natural range 0 .. 8;

   --  Intra_4x4 and Intra_8x8 prediction for Size 4 and 8 (tables 8-2 and 8-3). For mode 2 (DC) the flags say
   --  which neighbours exist; the caller has checked that the other modes have theirs.
   procedure Predict_Directional
     (Mode       : Directional_Mode;
      Size       : Positive;
      Edge       : Edge_Samples;
      Has_Left   : Boolean;
      Has_Above  : Boolean;
      Plane      : in out Pixel_Array;
      At_Sample  : Natural;
      Stride     : Positive)
     with Pre => Size in 4 | 8;

   --  The reference sample filter of Intra_8x8 prediction (8.3.2.2.1).
   procedure Smooth_Edge (Edge : in out Edge_Samples; Has_Left, Has_Above, Has_Corner : Boolean);

   type Block_Mode is (Vertical, Horizontal, DC, Planar);

   --  Intra_16x16 prediction (Size 16, 8.3.3) and chroma prediction (Size 8, 8.3.4), whose DC mode works on
   --  4x4 blocks.
   procedure Predict_Block
     (Mode      : Block_Mode;
      Size      : Positive;
      Has_Left  : Boolean;
      Has_Above : Boolean;
      Plane     : in out Pixel_Array;
      At_Sample : Natural;
      Stride    : Positive)
     with Pre => Size in 8 | 16;

   ---------------------------------------------------------------------------------------------------------------
   --  Inter prediction. A Window holds a block from its first sample, rows Sample_Filters.Stride apart.

   type Plane_View (Data : not null access constant Pixel_Array) is record
      Stride : Positive := 1;
      Width  : Positive := 1;
      Height : Positive := 1;
   end record;

   subtype Block_Width is Positive range 1 .. 16;

   --  The luma block at (X, Y) in quarter samples (8.4.2.2.1), with samples outside the picture replaced by
   --  the nearest inside.
   procedure Interpolate_Luma
     (Source : Plane_View; X, Y : Integer; Width, Height : Block_Width; Result : in out Window)
     with Pre => X in -2 ** 20 .. 2 ** 20 and then Y in -2 ** 20 .. 2 ** 20;

   --  The chroma block at (X, Y) in eighths of a sample (8.4.2.2.2).
   procedure Interpolate_Chroma
     (Source : Plane_View; X, Y : Integer; Width, Height : Block_Width; Result : in out Window)
     with Pre => X in -2 ** 20 .. 2 ** 20 and then Y in -2 ** 20 .. 2 ** 20 and then Width <= 8
                 and then Height <= 8;

   --  Write one prediction, or the average of two (8.4.2.3.1).
   procedure Store
     (Block : Window; Width, Height : Block_Width; Plane : in out Pixel_Array; At_Sample : Natural;
      Stride : Positive);
   procedure Store_Average
     (A, B : Window; Width, Height : Block_Width; Plane : in out Pixel_Array; At_Sample : Natural;
      Stride : Positive);

   subtype Weight is Integer range -1_023 .. 1_023;
   subtype Offset is Integer range -128 .. 127;
   subtype Denominator is Natural range 0 .. 7;

   --  Explicit and implicit weighting (8.4.2.3.2) of one prediction and of two.
   procedure Store_Weighted
     (Block : Window; W : Weight; O : Offset; Log_WD : Denominator; Width, Height : Block_Width;
      Plane : in out Pixel_Array; At_Sample : Natural; Stride : Positive);
   procedure Store_Weighted
     (A, B : Window; W_A, W_B : Weight; O_A, O_B : Offset; Log_WD : Denominator; Width, Height : Block_Width;
      Plane : in out Pixel_Array; At_Sample : Natural; Stride : Positive);

   ---------------------------------------------------------------------------------------------------------------
   --  Deblocking.

   --  Filter Count samples along an edge. Q0 is the first sample behind the edge; Across steps over the edge
   --  and Along follows it. Strength is bS; Clip is tC0 for Strength below 4 (8.7.2.3 and 8.7.2.4).
   procedure Filter_Edge
     (Plane    : in out Pixel_Array;
      Q0       : Natural;
      Across   : Positive;
      Along    : Positive;
      Count    : Positive;
      Luma     : Boolean;
      Strength : Positive;
      Alpha    : Natural;
      Beta     : Natural;
      Clip     : Natural)
     with Pre => Strength <= 4;

end Videolib.Internal.Codecs.AVC_Samples;
