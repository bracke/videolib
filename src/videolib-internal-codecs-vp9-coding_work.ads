with Interfaces;
with Videolib.Internal.Codecs.VP9.Coding_Blocks;
with Videolib.Internal.Codecs.VP9.Shared;
with Videolib.Internal.Encoders.Motion;

--  @summary
--  What the parts of the VP9 encoder share: the picture being coded, its references, and what modes cost.
--  @description
--  The encoder keeps the state of a decoder for the stream it writes, so that the prediction of vectors, the
--  adaptation of probabilities and the loop filter are the decoder's own.
private package Videolib.Internal.Codecs.VP9.Coding_Work is

   use Coding_Blocks;
   use VP9.Shared;

   package Motion renames Videolib.Internal.Encoders.Motion;

   type Reference_Planes is array (Plane_Index) of Motion.Reference_Plane;
   type Reference_Access is access Reference_Planes;
   type Reference_Set is array (Last_Frame .. Altref_Frame) of Reference_Access;

   type Level_Access is access Level_List;
   type Plane_Levels is array (Plane_Index) of Level_Access;
   type End_List is array (Natural range <>) of Interfaces.Unsigned_16;
   type End_Access is access End_List;
   type Plane_Ends is array (Plane_Index) of End_Access;
   type Byte_Grid is array (Natural range <>, Natural range <>) of Interfaces.Unsigned_8;
   type Byte_Grid_Access is access Byte_Grid;

   --  Costs in 256ths of a bit, for the probabilities that a frame starts with.
   subtype Cost_Value is Interfaces.Unsigned_16;
   type Cost_Table_2 is array (Natural range <>, Natural range <>) of Cost_Value;
   type Cost_Table_3 is array (Natural range <>, Natural range <>, Natural range <>) of Cost_Value;

   --  Differences of vectors that are searched, in steps.
   Most_Difference : constant := 2_047;
   subtype Vector_Costs is Motion.Difference_Costs (0 .. 1, -Most_Difference .. Most_Difference);
   type Vector_Cost_Pair is array (Boolean) of Vector_Costs;

   --  @field Tx By the largest size, context and size.
   --  @field Vectors Those of the difference from the predicted vector, with eighths coded or not; for the search.
   type Mode_Costs is record
      Tokens        : Token_Costs;
      Y_Mode        : Cost_Table_2 (0 .. 3, 0 .. 9);
      UV_Mode       : Cost_Table_2 (0 .. 9, 0 .. 9);
      Inter_Mode    : Cost_Table_2 (0 .. 6, Nearest_MV .. New_MV);
      Interp_Filter : Cost_Table_2 (0 .. 3, 0 .. 2);
      Partition     : Cost_Table_2 (0 .. 15, 0 .. 3);
      Skip          : Cost_Table_2 (0 .. 2, 0 .. 1);
      Is_Inter      : Cost_Table_2 (0 .. 3, 0 .. 1);
      Comp_Mode     : Cost_Table_2 (0 .. 4, 0 .. 1);
      Comp_Ref      : Cost_Table_2 (0 .. 4, 0 .. 1);
      Single_Ref    : Cost_Table_3 (0 .. 4, 0 .. 1, 0 .. 1);
      Tx            : Cost_Table_3 (1 .. 3, 0 .. 1, 0 .. 3);
      Vectors       : Vector_Cost_Pair;
   end record;

   --  In key frames.
   function Key_Y_Costs return Cost_Table_3;
   function Key_UV_Costs return Cost_Table_2;

   procedure Set_Costs (P : Prob_Context; Key : Boolean; Costs : out Mode_Costs);

   --  The class, bits and fraction that code a component of a difference that is not zero.
   type Component is record
      Class, Whole, Fraction, Fine : Natural := 0;
   end record;
   function Parts_Of (Difference : Integer) return Component
     with Pre => Difference /= 0;

   --  What the difference of a vector from the predicted one costs.
   function Vector_Cost (P : Prob_Context; Difference : Motion_Vector; Eighths : Boolean) return Natural;

   ---------------------------------------------------------------------------------------------------------------

   --  @field Model The state of a decoder of the stream; Pool (0) is the picture being coded.
   --  @field Levels Those of a superblock follow each other, and in it those of a block of any size.
   --  @field Ends How many levels each transform block has, at its first 4x4 block.
   type Work_Frame is limited record
      Model    : VP9_Decoder;
      Refs     : Reference_Set;
      Levels   : Plane_Levels;
      Ends     : Plane_Ends;
      UV_Modes : Byte_Grid_Access;
      Costs    : Mode_Costs;
      Step     : Float := 1.0;
      DC, AC   : Positive := 8;
   end record;

   --  Bits of a number below 16 spread out.
   type Spread_Table is array (Natural range 0 .. 15) of Natural;
   Spread : constant Spread_Table :=
     [0, 1, 4, 5, 16, 17, 20, 21, 64, 65, 68, 69, 80, 81, 84, 85];

   --  The place of the 4x4 block at (X4, Y4) of a plane in Ends, and a 16th of that of its first level in Levels.
   function Place_Of (SB_Cols : Positive; Plane_Id : Plane_Index; X4, Y4 : Natural) return Natural is
     (if Plane_Id = 0
      then 256 * ((Y4 / 16) * SB_Cols + X4 / 16) + 2 * Spread (Y4 mod 16) + Spread (X4 mod 16)
      else 64 * ((Y4 / 8) * SB_Cols + X4 / 8) + 2 * Spread (Y4 mod 8) + Spread (X4 mod 8))
     with Inline;

end Videolib.Internal.Codecs.VP9.Coding_Work;
