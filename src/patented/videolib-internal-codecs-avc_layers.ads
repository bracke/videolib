with Interfaces;
with Videolib.Internal.Codecs.AVC_Syntax;

--  @summary
--  Coefficients and residuals of scalable AVC video (Annex F of Rec. ITU-T H.264): clause F.8.5.
--  @description
--  The profiles of Annex F have 8-bit 4:2:0 video only. The 384 values of a macroblock are those of its luma blocks in
--  raster order, then of the four blocks of Cb and of Cr; each block, of 4x4 or for luma of 8x8 values, is in raster
--  order as well.
package Videolib.Internal.Codecs.AVC_Layers is

   use Interfaces;

   subtype Value_Index is Natural range 0 .. 383;
   type Value_List is array (Natural range <>) of Integer_32;
   subtype Value_Set is Value_List (Value_Index);

   --  cTrafo.
   type Transform_Kind is (Of_4x4, Of_8x8, Of_16x16, Of_PCM);

   subtype QP_Value is Natural range 0 .. 51;
   --  Of Y, Cb and Cr.
   type QP_Set is array (AVC_Syntax.Plane_Index) of QP_Value;

   --  LevelScale4x4 for intra Y, Cb, Cr and inter Y, Cb, Cr, and LevelScale8x8 for intra and inter Y, by QP mod 6.
   type Scales_4x4 is array (Natural range 0 .. 5, Natural range 0 .. 5, Natural range 0 .. 15) of Natural;
   type Scales_8x8 is array (Natural range 0 .. 1, Natural range 0 .. 5, Natural range 0 .. 63) of Natural;
   type Scale_Set is record
      Small : Scales_4x4;
      Large : Scales_8x8;
   end record;

   --  The scales that a slice with these parameter sets uses (8.5.9).
   function Scales_Of
     (Sequence : AVC_Syntax.Sequence_Parameters; Pictures : AVC_Syntax.Picture_Parameters) return Scale_Set;

   --  Bring levels quantised with Before to the quantisers Now (F.8.5.2).
   procedure Rescale (Levels : in out Value_Set; Before, Now : QP_Set);

   --  Scale the levels that a layer sends and join them to those of the layer below (F.8.5.1).
   --  @param Levels The sums of levels; meaningful after a layer with Level_Prediction.
   --  @param Values The scaled coefficients.
   --  @param Sent What the slice holds: levels at their places, or the samples of an I_PCM macroblock.
   --  @param Kind The transform.
   --  @param Intra Whether the macroblock counts as an intra one.
   --  @param QP Its quantisers.
   --  @param Scales The scales of its slice.
   --  @param Refines refinementFlag: whether what the layer below left counts.
   --  @param Level_Prediction tcoeff_level_prediction_flag: levels are added up, else scaled coefficients.
   --  @param Base_Mode base_mode_flag of the macroblock.
   procedure Refine
     (Levels           : in out Value_Set;
      Values           : in out Value_Set;
      Sent             : Value_Set;
      Kind             : Transform_Kind;
      Intra            : Boolean;
      QP               : QP_Set;
      Scales           : Scale_Set;
      Refines          : Boolean;
      Level_Prediction : Boolean;
      Base_Mode        : Boolean);

   --  A residual or the samples of an I_PCM macroblock: 16 x 16 values of Y, then 8 x 8 of Cb and of Cr, by lines.
   subtype Residual_Set is Value_List (Value_Index);

   --  The inverse transform (F.8.5.3).
   procedure Transform (Values : Value_Set; Kind : Transform_Kind; Result : out Residual_Set);

end Videolib.Internal.Codecs.AVC_Layers;
