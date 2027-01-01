with Videolib.Internal.Sample_Filters;

--  @summary
--  What decoding and encoding VP9 have in common: names, trees, the prediction of references, vectors and samples.
private package Videolib.Internal.Codecs.VP9.Shared is

   --  Symbol values (sections 3 and 7).
   Intra_Frame  : constant := 0;
   Last_Frame   : constant := 1;
   Golden_Frame : constant := 2;
   Altref_Frame : constant := 3;
   None         : constant := -1;

   Block_8x8     : constant := 3;
   Block_16x16   : constant := 6;
   Block_64x64   : constant := 12;

   DC_Pred    : constant := 0;
   V_Pred     : constant := 1;
   H_Pred     : constant := 2;
   D45_Pred   : constant := 3;
   D135_Pred  : constant := 4;
   D117_Pred  : constant := 5;
   D153_Pred  : constant := 6;
   D207_Pred  : constant := 7;
   D63_Pred   : constant := 8;
   TM_Pred    : constant := 9;
   Nearest_MV : constant := 10;
   Near_MV    : constant := 11;
   Zero_MV    : constant := 12;
   New_MV     : constant := 13;

   Tx_4x4   : constant := 0;
   Tx_8x8   : constant := 1;
   Tx_16x16 : constant := 2;
   Tx_32x32 : constant := 3;

   Tx_Mode_Select : constant := 4;
   Switchable     : constant := 4;

   Single_Reference      : constant := 0;
   Compound_Reference    : constant := 1;
   Reference_Mode_Select : constant := 2;

   Seg_Lvl_Alt_Q     : constant := 0;
   Seg_Lvl_Alt_L     : constant := 1;
   Seg_Lvl_Ref_Frame : constant := 2;
   Seg_Lvl_Skip      : constant := 3;

   ---------------------------------------------------------------------------------------------------------------
   --  Arithmetic of section 4.

   function Clip3 (Low, High, X : Integer) return Integer is
     (if X < Low then Low elsif X > High then High else X);

   --  Arithmetic shift right (floor (X / 2 ** N)), the ">>" of section 4.4.
   function Shift (X : Integer; N : Natural) return Integer is
     (if X >= 0 then X / 2 ** N else -((-X - 1) / 2 ** N) - 1)
   with Pre => N <= 30;

   function Round2 (X : Integer; N : Positive) return Integer is (Shift (X + 2 ** (N - 1), N))
   with Pre => N <= 30;

   ---------------------------------------------------------------------------------------------------------------
   --  Trees (section 9.3): positive entries are node indices, others negated leaf values.

   type Tree is array (Natural range <>) of Integer;
   type Prob_List is array (Natural range <>) of Prob;

   Partition_Tree      : constant Tree := [0, 2, -1, 4, -2, -3];
   Cols_Partition_Tree : constant Tree := [-1, -3];
   Rows_Partition_Tree : constant Tree := [-2, -3];
   Intra_Mode_Tree     : constant Tree :=
     [-DC_Pred, 2, -TM_Pred, 4, -V_Pred, 6, 8, 12, -H_Pred, 10, -D135_Pred, -D117_Pred, -D45_Pred, 14,
      -D63_Pred, 16, -D153_Pred, -D207_Pred];
   Segment_Tree        : constant Tree := [2, 4, 6, 8, 10, 12, 0, -1, -2, -3, -4, -5, -6, -7];
   Binary_Tree         : constant Tree := [0, -1];
   Tx_Size_32_Tree     : constant Tree := [0, 2, -1, 4, -2, -3];
   Tx_Size_16_Tree     : constant Tree := [0, 2, -1, -2];
   Tx_Size_8_Tree      : constant Tree := [0, -1];
   --  Leaves are inter_mode values: y_mode - NEARESTMV.
   Inter_Mode_Tree     : constant Tree := [-2, 2, 0, 4, -1, -3];
   Interp_Filter_Tree  : constant Tree := [0, 2, -1, -2];
   MV_Joint_Tree       : constant Tree := [0, 2, -1, 4, -2, -3];
   MV_Class_Tree       : constant Tree :=
     [0, 2, -1, 4, 6, 8, -2, -3, 10, 12, -4, -5, -6, 14, 16, 18, -7, -8, -9, -10];
   MV_Fr_Tree          : constant Tree := [0, 2, -1, 4, -2, -3];
   Token_Tree          : constant Tree :=
     [0, 2, -1, 4, 6, 10, -2, 8, -3, -4, 12, 14, -5, -6, 16, 18, -7, -8, -9, -10];
   Small_Token_Tree    : constant Tree := [0, 0, 0, 4, -1, -2];

   function Key_Mode_Row (Above_Mode, Left_Mode : Natural) return Prob_List is
     [for J in 0 .. 8 => Kf_Y_Mode_Probs (Above_Mode, Left_Mode, J)];
   function Key_UV_Mode_Row (Y_Mode : Natural) return Prob_List is [for J in 0 .. 8 => Kf_Uv_Mode_Probs (Y_Mode, J)];
   function Filter_Taps (Filter, Phase : Natural) return Sample_Filters.Tap_Set is
     [for T in Sample_Filters.Tap_Set'Range => Sample_Filters.Tap (Subpel_Filters (Filter, Phase, T))];

   --  Where a tile begins, in units of eight samples.
   function Tile_Offset (Tile : Natural; MIs : Natural; Log2 : Natural) return Natural is
     (Natural'Min (((Tile * ((MIs + 7) / 8)) / 2 ** Log2) * 8, MIs));

   --  The transform size of the chroma planes of a block (get_uv_tx_size of section 6.4.22): the largest one up to
   --  the luma size that fits the block there. Worked out from the sides, since some 4:2:2 and 4:4:0 blocks have
   --  a shape that is no block size.
   function Chroma_Tx_Size (MI_Size, Tx_Size : Natural; Format : Sample_Format) return Natural;

   ---------------------------------------------------------------------------------------------------------------
   --  A block and what is known about the ones above it and to its left.
   type Block_Place is record
      MI_Row, MI_Col              : Natural := 0;
      MI_Size                     : Natural := 0;
      Col_Start, Col_End          : Natural := 0;   --  the columns of the tile
      Avail_U, Avail_L            : Boolean := False;
      Left_Ref, Above_Ref         : Reference_Pair := [0, -1];
      Left_Intra, Above_Intra     : Boolean := True;
      Left_Single, Above_Single   : Boolean := True;
   end record;

   --  The contexts of the references of a block (section 9.3.2).
   function Comp_Mode_Context (Here : Block_Place; H : Frame_Header) return Natural;
   function Comp_Ref_Context (Here : Block_Place; H : Frame_Header) return Natural;
   function Single_Ref_P1_Context (Here : Block_Place) return Natural;
   function Single_Ref_P2_Context (Here : Block_Place) return Natural;

   --  Motion vector prediction (section 6.5): the vectors of blocks nearby, for the whole block with Block = -1 or for
   --  one of its quarters, and the context of its mode. Previous may be null if the header does not use it.
   procedure Find_MV_Refs
     (Here     : Block_Place;
      H        : Frame_Header;
      Grid     : Mode_Grid;
      Previous : Previous_Grid_Access;
      Ref      : Reference;
      Block    : Integer;
      List     : out MV_List;
      Context  : out Natural);

   --  Make them the predictions for the block.
   procedure Refine_MV_Refs (Here : Block_Place; H : Frame_Header; List : in out MV_List);

   --  Those for a quarter; Block_MVs holds the vectors of the quarters before it.
   procedure Append_Sub8x8_MVs
     (Here          : Block_Place;
      H             : Frame_Header;
      Grid          : Mode_Grid;
      Previous      : Previous_Grid_Access;
      Ref           : Reference;
      Block         : Natural;
      Block_MVs     : Sub_MV_Table;
      List          : Natural;
      Nearest, Near : out Motion_Vector);

   --  Whether eighths of a sample are coded next to this vector.
   function Use_MV_HP (V : Motion_Vector) return Boolean is (abs V.Row / 8 < 8 and then abs V.Col / 8 < 8);

   ---------------------------------------------------------------------------------------------------------------
   --  Intra prediction (section 8.5.1) of a square block from the samples above it, with the corner at -1, and to its
   --  left.
   type Sample_Block is array (0 .. 63, 0 .. 63) of Integer;
   type Above_Edge is array (-1 .. 63) of Integer;
   type Left_Edge is array (0 .. 31) of Integer;
   procedure Predict
     (Mode       : Natural;
      Log2       : Positive;
      Above      : Above_Edge;
      Left       : Left_Edge;
      Have_Left  : Boolean;
      Have_Above : Boolean;
      Depth      : Sample_Depth;
      Pred       : in out Sample_Block)
     with Pre => Log2 in 2 .. 5;

end Videolib.Internal.Codecs.VP9.Shared;
