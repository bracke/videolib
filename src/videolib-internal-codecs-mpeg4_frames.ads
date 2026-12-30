with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Pictures;
with Videolib.Internal.Codecs.MPEG4_Texture;

--  @summary
--  A picture being decoded: what the syntaxes of MPEG-4 Part 2, H.263 and the formats made after them share.
package Videolib.Internal.Codecs.MPEG4_Frames is

   use MPEG4_Pictures;
   use MPEG4_Texture;

   --  Macroblocks are numbered in raster order. Segment is the number of the part being decoded, whose macroblocks
   --  are predicted from each other only.
   type Frame_State is record
      Pool       : Store;
      Target     : Slot := 0;
      References : Reference_Slots := [others => 0];
      Segment    : Natural := 0;
      Quantizer  : Positive range 1 .. 31 := 1;
      Style      : Motion_Style;
      MB         : Macroblock;
   end record;

   --  Forget the macroblocks of the target picture.
   procedure Start_Picture (F : in out Frame_State);

   procedure Change_Quantizer (F : in out Frame_State; By : Integer);

   --  Whether the macroblock Right columns and Down rows from Index is there and in the same segment.
   function Near (F : Frame_State; Index : Natural; Right, Down : Integer) return Boolean;

   --  The rules of a missing neighbour: MPEG-4 replaces one, H.263 the row above by the left one.
   type Prediction_Rules is (Rules_MPEG4, Rules_H263);

   --  The median prediction for 8x8 block Block of a macroblock; Own holds the vectors of its blocks before that.
   function Predicted_Vector
     (F : Frame_State; Index : Natural; Block : Quarter; Own : Vector_List; Rules : Prediction_Rules) return Vector;

   --  Record a macroblock's motion and clear its intra prediction.
   procedure Note_Motion (F : in out Frame_State; Index : Natural; Movement : Motion; Skipped : Boolean := False);

   --  Record an intra macroblock.
   procedure Note_Intra (F : in out Frame_State; Index : Natural);

   --  Predict a DC value; Above says whether from the block above or from the one to the left.
   procedure Predict_DC
     (F : Frame_State; Index : Natural; Block : Block_Number; Value : out Natural; Above : out Boolean);

   --  Add the prediction of the first row or column, rescaled to this macroblock's quantizer, and record the result.
   --  Everywhere: other segments are predicted from too.
   procedure Predict_AC
     (F      : in out Frame_State;
      Index  : Natural;
      Block  : Block_Number;
      Active : Boolean;
      Above  : Boolean;
      Levels : in out Level_Block;
      Everywhere : Boolean := False);

   --  Write macroblock MB to the target picture.
   procedure Finish_Macroblock (F : in out Frame_State; Index : Natural);

   --  A motion vector component: a prediction and a coded difference, with Code bits of range (fcode).
   procedure Read_Component
     (S : in out MPEG4_Bits.Bit_Source; Prediction : Integer; Code : Positive; Value : out Component;
      Valid : in out Boolean)
     with Pre => Code <= 7;

   procedure Read_Vector
     (S : in out MPEG4_Bits.Bit_Source; Prediction : Vector; Code : Positive; Value : out Vector;
      Valid : in out Boolean)
     with Pre => Code <= 7;

end Videolib.Internal.Codecs.MPEG4_Frames;
