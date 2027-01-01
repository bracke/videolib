with Interfaces;
with Videolib.Internal.Codecs.VP9_Transforms;
with Videolib.Internal.Encoders.Bool_Writing;

--  @summary
--  Blocks of coefficients for the VP9 encoder: transforms, what tokens cost, and the choice of levels.
--  @description
--  Transforms are worked out in floating point: they decide what is coded, not what a decoder makes of it, which is
--  the integer arithmetic of VP9_Transforms.
private package Videolib.Internal.Codecs.VP9.Coding_Blocks is

   use type Interfaces.Integer_16;

   package Bool_Writing renames Videolib.Internal.Encoders.Bool_Writing;

   subtype Tx_Range is Natural range 0 .. 3;
   subtype Coefficient_Index is Natural range 0 .. 1_023;

   type Residual is array (Natural range <>) of Float;
   subtype Residual_Block is Residual (Coefficient_Index);

   --  Differences of Source and Prediction, 4 * 2 ** Tx samples wide and high.
   procedure Subtract
     (Source     : Pixel_Array;
      At_S       : Natural;
      Stride_S   : Positive;
      Prediction : Pixel_Array;
      At_P       : Natural;
      Stride_P   : Positive;
      Tx         : Tx_Range;
      Result     : in out Residual_Block);

   --  The transform of a square block in place, in the scale of the levels times the steps of the quantiser: 8 times
   --  that which keeps the sum of squares, or 4 times for 32x32.
   procedure Forward (Block : in out Residual_Block; Tx : Tx_Range; Kind : VP9_Transforms.Transform_Type);

   ---------------------------------------------------------------------------------------------------------------
   --  Tokens.

   --  Which coefficients follow each other, and the two whose tokens are the context of each.
   type Position_List is array (Coefficient_Index) of Interfaces.Unsigned_16;
   type Scan_Order is record
      Position, First, Second : Position_List := [others => 0];
   end record;
   type Scan_Access is access constant Scan_Order;

   function Scan_Of (Tx : Tx_Range; Kind : VP9_Transforms.Transform_Type) return not null Scan_Access;

   --  The transform type of a luma block of an intra mode, or DCT_DCT for inter modes.
   function Kind_Of (Tx : Tx_Range; Mode : Natural) return VP9_Transforms.Transform_Type is
     (if Tx = 3 then VP9_Transforms.DCT_DCT
      else VP9_Transforms.Transform_Type'Val (Mode2txfm_Map (Mode)));

   subtype Level is Interfaces.Integer_16;
   type Level_List is array (Natural range <>) of Level;

   --  The largest magnitude that is chosen; category 6 goes beyond.
   Most_Level : constant := 16_383;

   subtype Token is Natural range 0 .. 10;
   function Token_Of (Magnitude : Natural) return Token is
     (case Magnitude is
         when 0 .. 4   => Magnitude,
         when 5 .. 6   => 5,
         when 7 .. 10  => 6,
         when 11 .. 18 => 7,
         when 19 .. 34 => 8,
         when 35 .. 66 => 9,
         when others   => 10)
     with Inline;

   function Band_Of (Tx : Tx_Range; Count : Natural) return Natural is
     (if Tx = 0 then Coefband_4x4 (Count) else Coefband_8x8plus (Count))
     with Inline;

   --  The probability of a node of the token tree from the third on.
   function Pareto (Node : Natural; Value : Prob) return Prob;

   --  What a token costs in 256ths of a bit, by transform size, plane type, reference type, band, context, whether
   --  "more" is coded before it, and token, of which 11 is the end.
   type Token_Costs is
     array (Tx_Range, Natural range 0 .. 1, Natural range 0 .. 1, Natural range 0 .. 5, Natural range 0 .. 5,
            Boolean, Natural range 0 .. 11) of Interfaces.Unsigned_16;
   procedure Set_Costs (P : Prob_Context; Costs : out Token_Costs);

   --  @field DC, AC The steps.
   --  @field Lambda What a 256th of a bit is worth, in squared coefficients.
   type Quantiser is record
      DC, AC : Positive := 8;
      Lambda : Float := 0.0;
   end record;

   --  Choose levels, in the order of Scan, for Block, which stays as it is.
   --  @param Start The context of the first.
   --  @param Ending How many levels there are up to the last that is not zero.
   --  @param Error The sum of squared errors in the scale of Block.
   --  @param Bits What the block costs in 256ths of a bit.
   procedure Quantise
     (Block   : Residual_Block;
      Tx      : Tx_Range;
      Scan    : Scan_Order;
      Costs   : Token_Costs;
      Chroma  : Boolean;
      Inter   : Boolean;
      Start   : Natural;
      Q       : Quantiser;
      Levels  : in out Level_List;
      First   : Natural;
      Ending  : out Natural;
      Error   : out Float;
      Bits    : out Natural);

   --  Add what a decoder makes of levels to a prediction.
   procedure Add
     (Levels : Level_List;
      First  : Natural;
      Ending : Positive;
      Tx     : Tx_Range;
      Kind   : VP9_Transforms.Transform_Type;
      Scan   : Scan_Order;
      DC, AC : Positive;
      Pixels : in out Pixel_Array;
      At_P   : Natural;
      Stride : Positive);

end Videolib.Internal.Codecs.VP9.Coding_Blocks;
