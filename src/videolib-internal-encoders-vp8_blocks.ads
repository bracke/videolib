with Interfaces;
with Videolib.Internal.Codecs.VP8_Common;
with Videolib.Internal.Codecs.VP8_Tables;
with Videolib.Internal.Encoders.Bool_Writing;
with Videolib.Internal.Encoders.Motion;

--  @summary
--  Coefficients, modes and vectors of macroblocks on their way into a VP8 stream (RFC 6386), and what they cost.
--  @description
--  Costs are in 256ths of a bit.
package Videolib.Internal.Encoders.VP8_Blocks is

   use Interfaces;
   use Videolib.Internal.Codecs.VP8_Common;
   use Videolib.Internal.Codecs.VP8_Tables;
   use Videolib.Internal.Encoders.Bool_Writing;

   ---------------------------------------------------------------------------------------------------------------
   --  Transforms: their results are those that the decoder's transforms undo.

   procedure Forward_DCT (Residue : Block_Coeffs; Output : out Block_Coeffs);
   procedure Forward_WHT (Input : Block_Coeffs; Output : out Block_Coeffs);

   ---------------------------------------------------------------------------------------------------------------
   --  Quantisers.

   type Factor_Pair is array (Natural range 0 .. 1) of Positive;    --  for the first coefficient and the others
   type Quantiser is record
      Y1, Y2, UV : Factor_Pair := [others => 8];
   end record;

   function Quantiser_For (Index : Quant_Index) return Quantiser;

   --  The index whose step for luma is next to Step samples.
   function Index_For (Step : Long_Float) return Quant_Index;
   function Step_Of (Index : Quant_Index) return Long_Float;

   ---------------------------------------------------------------------------------------------------------------
   --  Levels: quantised coefficients in the order they are written in.

   type Level_List is array (Natural range 0 .. 15) of Integer_16;

   --  Which blocks: 0 .. 15 luma, 16 .. 23 chroma, 24 the first coefficients of luma.
   subtype Block_Index is Natural range 0 .. 24;
   Second_Order : constant Block_Index := 24;

   subtype End_Position is Natural range 0 .. 16;
   type Block_Levels is array (Block_Index) of Level_List;
   type Block_Ends is array (Block_Index) of End_Position;

   --  @field Ends The position after the last level that is not zero; 0 if there is none.
   type Macroblock_Levels is record
      Levels : Block_Levels;
      Ends   : Block_Ends := [others => 0];
   end record;

   --  Whether the blocks above and to the left had levels: four of luma, two of each chroma plane, and one for the
   --  first coefficients.
   type Context_Set is array (Natural range 0 .. 8) of Natural range 0 .. 1;

   type Block_Place is record
      Above, Left : Natural range 0 .. 8;
   end record;
   function Place_Of (Block : Block_Index) return Block_Place is
     (case Block is
         when 0 .. 15  => (Above => Block mod 4, Left => Block / 4),
         when 16 .. 23 => (Above => 4 + 2 * ((Block - 16) / 4) + Block mod 2,
                           Left => 4 + 2 * ((Block - 16) / 4) + Block / 2 mod 2),
         when 24       => (8, 8));

   function Kind_Of (Block : Block_Index; Has_Second : Boolean) return Block_Type is
     (if Block = Second_Order then 1 elsif Block >= 16 then 2 elsif Has_Second then 0 else 3);

   ---------------------------------------------------------------------------------------------------------------
   --  Tokens.

   Highest_Level : constant := 2_048;

   subtype Token is Natural range 0 .. 11;
   type Token_Costs is array (Token) of Natural;

   --  What tokens cost where a block may end, and after a zero, where it may not.
   type Cost_Set is array (Boolean, Block_Type, Band, Context) of Token_Costs;

   function Costs_For (Probs : Prob_Table) return Cost_Set;

   --  @param Square 16 times what a bit is worth in squared differences.
   --  @param Careful Whether to weigh bits against differences for every level.
   --  @param Bias How much of a step a coefficient needs to become a level, in 256ths, if not Careful.
   --  @param Back The coefficients that the decoder has.
   --  @param Bits What the tokens cost.
   procedure Quantise
     (Input   : Block_Coeffs;
      Kind    : Block_Type;
      Start   : Context;
      Factors : Factor_Pair;
      Costs   : Cost_Set;
      Square  : Integer_64;
      Careful : Boolean;
      Bias    : Natural;
      Levels  : out Level_List;
      Ending  : out End_Position;
      Back    : out Block_Coeffs;
      Bits    : out Natural);

   type Token_Counts is array (Block_Type, Band, Context, Token_Node) of Branch;

   procedure Count_Block
     (Levels : Level_List; Ending : End_Position; Kind : Block_Type; Start : Context; Counts : in out Token_Counts);
   procedure Write_Block
     (E : in out Bool_Encoder; Levels : Level_List; Ending : End_Position; Kind : Block_Type; Start : Context;
      Probs : Prob_Table);

   ---------------------------------------------------------------------------------------------------------------
   --  Trees.

   function Leaf_Cost (T : Tree; P : Prob_List; Leaf : Natural) return Natural;
   procedure Write_Leaf (E : in out Bool_Encoder; T : Tree; P : Prob_List; Leaf : Natural);

   generic
      with procedure Branched (Node : Natural; Value : Bin);
   procedure Follow (T : Tree; Leaf : Natural);

   ---------------------------------------------------------------------------------------------------------------
   --  Vectors.

   Longest : constant := 1_023;       --  a difference, in quarters

   subtype Vector_Costs is Motion.Difference_Costs (0 .. 1, -Longest .. Longest);
   function Costs_For (Probs : MV_Prob_Pair) return Vector_Costs;

   type Vector_Counts is array (Natural range 0 .. 1, Natural range 0 .. 18) of Branch;

   procedure Count_Difference (Row, Col : Integer; Counts : in out Vector_Counts);
   procedure Write_Difference (E : in out Bool_Encoder; Row, Col : Integer; Probs : MV_Prob_Pair);

   --  What the neighbours of a macroblock say about its vector (section 16.3).
   --  @field Best What a new vector is coded relative to.
   --  @field Probs The probabilities of its mode.
   type Surroundings is record
      Best, Nearest, Near : Motion_Vector;
      Probs               : Prob_List (0 .. 3) := [others => 128];
   end record;

   function Look_Around (Grid : MB_Grid; Row, Col : Natural) return Surroundings;

   --  The leaves of MV_Ref_Tree and Sub_MV_Tree.
   function Leaf_Of (Mode : MB_Mode) return Natural is
     (case Mode is when Zero_MV => 0, when Nearest_MV => 1, when Near_MV => 2, when New_MV => 3, when others => 4);

   --  The vectors to the left of and above the subblock B, and the probabilities of its mode.
   procedure Look_Around
     (Grid        : MB_Grid;
      Row, Col    : Natural;
      B           : Natural;
      M           : MB_Info;
      Left, Above : out Motion_Vector;
      Probs       : out Prob_List)
     with Pre => Probs'First = 0 and then Probs'Last = 2;

   --  How a subblock's vector is said best.
   function Sub_Leaf (V, Left, Above : Motion_Vector) return Natural is
     (if V = Left then 0 elsif V = Above then 1 elsif V = Motion_Vector'(0, 0) then 2 else 3);

   --  The first subblock of a part.
   function First_Of (Partition, Part : Natural) return Natural;

   --  The coarsest partition whose parts have one vector each, and whether B is the first subblock of one.
   function Partition_Of (M : MB_Info) return Natural;
   function Is_First (Partition, B : Natural) return Boolean is
     (First_Of (Partition, Partitions_Of (Partition, B)) = B);


end Videolib.Internal.Encoders.VP8_Blocks;
