with Videolib.Internal.Encoders.AVC_Pictures;
with Videolib.Internal.Encoders.AVC_Writing;

--  @summary
--  Slices of H.264: how motion is predicted from neighbours, and the syntax of macroblocks (clauses 7.3.4 and 7.3.5)
--  with CAVLC and CABAC. A slice is a whole picture of frame macroblocks with one quantiser.
package Videolib.Internal.Encoders.AVC_Slices is

   use Videolib.Internal.Encoders.AVC_Pictures;

   type Slice_Kind is (P_Slice, B_Slice, I_Slice);

   type Weight_Table is array (Reference_Index, Reference_Index) of Integer range -1_023 .. 1_023;

   --  @field Lists The references: list 0 and, for B slices, list 1.
   --  @field Counts How many of them are in use.
   --  @field Large Whether blocks may be transformed by 8x8 samples.
   --  @field Weights Those of list 1 in 64ths for the mean of two predictions (clause 8.4.2.3.1, implicit mode).
   type Slice is limited record
      Kind       : Slice_Kind := I_Slice;
      QP         : QP_Range := 26;
      Arithmetic : Boolean := True;
      Large      : Boolean := True;
      Current    : Picture_Access;
      Lists      : Reference_List;
      Later      : Reference_List;
      Count      : Natural range 0 .. 4 := 0;
      Later_Count : Natural range 0 .. 4 := 0;
      Weights    : Weight_Table := [others => [others => 32]];
   end record;

   ---------------------------------------------------------------------------------------------------------------
   --  Motion prediction.

   Not_Available : constant := -2;

   type Near_References is array (List_Id, Integer range -1 .. 3, Integer range -1 .. 4) of Integer;
   type Near_Vectors is array (List_Id, Integer range -1 .. 3, Integer range -1 .. 4) of Vector;

   --  The motion around and in a macroblock, by rows and columns of 4x4 blocks.
   type Neighbourhood is record
      References : Near_References;
      Vectors    : Near_Vectors;
   end record;

   --  What is known before the macroblock is coded.
   procedure Load (N : out Neighbourhood; S : Slice; Address : Natural);

   procedure Assign
     (N : in out Neighbourhood; List : List_Id; X, Y : Natural; W, H : Positive; Reference : Integer; V : Vector);

   --  The prediction for a partition of the shape at block (X, Y), W blocks wide (clause 8.4.1.3).
   function Predicted
     (N : Neighbourhood; List : List_Id; Shape : Partition_Shape; X, Y : Natural; W : Positive; Reference : Natural)
      return Vector;

   --  The vector of P_Skip.
   function Skip_Vector (N : Neighbourhood) return Vector;

   type Reference_Pair is array (List_Id) of Integer;
   type Vector_Pair is array (List_Id) of Vector;
   type Quarter_Vectors is array (Quarter_Index) of Vector_Pair;

   --  Spatial direct prediction (clause 8.4.1.2.2): the references are the same for all quarters.
   procedure Predict_Direct
     (N : Neighbourhood; S : Slice; Address : Natural; References : out Reference_Pair; Vectors : out Quarter_Vectors);

   --  Fill in the differences of a macroblock from its shape, references and vectors.
   procedure Settle (M : in out Macroblock; S : Slice; Address : Natural);

   ---------------------------------------------------------------------------------------------------------------
   --  Syntax.

   --  The predicted mode of an Intra_4x4 block or, for its first block, of an Intra_8x8 one.
   function Predicted_Mode (S : Slice; Address : Natural; M : Macroblock; B : Block_Index) return Natural;

   --  mb_type counted from 0 for inter macroblocks, as in tables 7-13 and 7-14.
   function Inter_Type (S : Slice; M : Macroblock) return Natural;

   --  Set Pattern, Filled, Coded and Totals from the levels.
   procedure Note_Levels (M : in out Macroblock; Levels : Macroblock_Levels);

   --  What the macroblock costs, its flag for not being skipped included, with CABAC. For CAVLC as well this is
   --  what decisions are made by.
   function Cost_Of
     (S : Slice; Address : Natural; M : Macroblock; Levels : Macroblock_Levels; Costs : AVC_Writing.Bin_Costs)
      return AVC_Writing.Cost;

   --  The same without the levels and their flags.
   function Header_Cost
     (S : Slice; Address : Natural; M : Macroblock; Costs : AVC_Writing.Bin_Costs) return AVC_Writing.Cost;

   --  slice_data of the picture, up to the end of the unit. E has its contexts and leaves them as they are at the end.
   procedure Write
     (S : Slice; Levels : Level_Store; E : in out AVC_Writing.Arithmetic_Encoder; W : in out AVC_Writing.Bit_Writer);

end Videolib.Internal.Encoders.AVC_Slices;
