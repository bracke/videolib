with Videolib.Internal.Codecs.VP9_Tables;
with Videolib.Internal.Worker_Pools;
with Videolib.Internal.Codecs.VP9_Samples;

--  @summary
--  VP9 decoder (VP9 Bitstream and Decoding Process Specification v0.7).
--  @description
--  Decodes every profile of VP9: 8 bits (0 and 1), 10 and 12 bits (2 and 3), 4:2:0 (0 and 2), and 4:2:2, 4:4:0,
--  4:4:4 and RGB (1 and 3): key, inter and intra-only frames, superframes (Annex B), the eight reference slots
--  with sign bias, single and compound prediction, scaled references, the four interpolation filters, all block
--  and transform sizes (DCT, ADST and lossless Walsh-Hadamard), segmentation, loop filter levels with mode and
--  reference deltas, tiles, the four probability contexts with backward adaptation, hidden frames and
--  show_existing_frame. Output is cropped to the coded frame size; a packet presents at most one picture, the
--  last shown frame of its superframe. RGB is delivered as 4:4:4 planes G, B and R with the identity matrix.
--  Inter frames need initialized references: after Configure or Reset, frames that reference an empty slot are
--  refused with Codec_Missing_Reference.
package Videolib.Internal.Codecs.VP9 is

   --  The decoder state.
   type VP9_Decoder is new Codec_Decoder with private;

   overriding procedure Configure
     (Codec  : in out VP9_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code);

   overriding procedure Decode
     (Codec  : in out VP9_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Codec  : in out VP9_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Reset (Codec : in out VP9_Decoder; Env : in out Environment);

   overriding procedure Close (Codec : in out VP9_Decoder);

   --  Tile columns are decoded, and superblock rows filtered behind them, in parallel when a pool is given.
   --  @param Codec The decoder.
   --  @return True.
   overriding function Uses_Workers (Codec : VP9_Decoder) return Boolean is (True);

   --  Profiles 0 and 2 go to the graphics card where that is asked for and possible, from one key frame on.
   --  @param Codec The decoder.
   --  @return True.
   overriding function Uses_Card (Codec : VP9_Decoder) return Boolean is (True);

private

   use VP9_Tables;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures.

   subtype Pixel_Array is VP9_Samples.Pixel_Array;
   type Pixel_Access is access Pixel_Array;
   subtype Deep_Array is VP9_Samples.Deep_Array;
   type Deep_Access is access Deep_Array;

   --  One plane, allocated to whole 64x64 superblocks (its chroma equivalent): bytes in Data for 8-bit video, or
   --  words in Deep for 10 and 12 bits.
   type Plane is record
      Data   : Pixel_Access;
      Deep   : Deep_Access;
      Stride : Natural := 0;
      Rows   : Natural := 0;
   end record;

   type Plane_Index is range 0 .. 2;
   type Plane_Set is array (Plane_Index) of Plane;

   --  How samples are coded: their bits, and whether chroma is halved in each direction.
   subtype Sample_Depth is Positive range 8 .. 12;
   type Sample_Format is record
      Depth   : Sample_Depth := 8;
      Shift_X : Natural range 0 .. 1 := 1;
      Shift_Y : Natural range 0 .. 1 := 1;
   end record;

   --  A decoded picture: its planes and their format, its frame size and colour signalling, and the number of
   --  reference slots that hold it.
   type Picture is record
      Planes       : Plane_Set;
      Format       : Sample_Format;
      Width        : Natural := 0;
      Height       : Natural := 0;
      Colour_Space : Natural range 0 .. 7 := 0;
      Colour_Range : Natural range 0 .. 1 := 0;
      Users        : Natural := 0;
      Bytes        : Byte_Count := 0;
   end record;

   --  Eight slots plus the frame being decoded.
   type Buffer_Index is range 0 .. 8;
   type Picture_Pool is array (Buffer_Index) of Picture;

   type Slot_Index is range 0 .. 7;
   type Slot_Entry is record
      Valid  : Boolean := False;
      Buffer : Buffer_Index := 0;
   end record;
   type Slot_Table is array (Slot_Index) of Slot_Entry;

   ---------------------------------------------------------------------------------------------------------------
   --  Probability contexts (section 10.5) and symbol counts (section 8.3).

   type Prob_Context is record
      Tx            : Default_Tx_Probs_Table := Default_Tx_Probs;
      Coef          : Default_Coef_Probs_Table := Default_Coef_Probs;
      Skip          : Default_Skip_Prob_Table := Default_Skip_Prob;
      Inter_Mode    : Default_Inter_Mode_Probs_Table := Default_Inter_Mode_Probs;
      Interp_Filter : Default_Interp_Filter_Probs_Table := Default_Interp_Filter_Probs;
      Is_Inter      : Default_Is_Inter_Prob_Table := Default_Is_Inter_Prob;
      Comp_Mode     : Default_Comp_Mode_Prob_Table := Default_Comp_Mode_Prob;
      Single_Ref    : Default_Single_Ref_Prob_Table := Default_Single_Ref_Prob;
      Comp_Ref      : Default_Comp_Ref_Prob_Table := Default_Comp_Ref_Prob;
      Y_Mode        : Default_Y_Mode_Probs_Table := Default_Y_Mode_Probs;
      UV_Mode       : Default_Uv_Mode_Probs_Table := Default_Uv_Mode_Probs;
      Partition     : Default_Partition_Probs_Table := Default_Partition_Probs;
      MV_Joint      : Default_Mv_Joint_Probs_Table := Default_Mv_Joint_Probs;
      MV_Sign       : Default_Mv_Sign_Prob_Table := Default_Mv_Sign_Prob;
      MV_Class      : Default_Mv_Class_Probs_Table := Default_Mv_Class_Probs;
      MV_Class0_Bit : Default_Mv_Class0_Bit_Prob_Table := Default_Mv_Class0_Bit_Prob;
      MV_Bits       : Default_Mv_Bits_Prob_Table := Default_Mv_Bits_Prob;
      MV_Class0_Fr  : Default_Mv_Class0_Fr_Probs_Table := Default_Mv_Class0_Fr_Probs;
      MV_Fr         : Default_Mv_Fr_Probs_Table := Default_Mv_Fr_Probs;
      MV_Class0_Hp  : Default_Mv_Class0_Hp_Prob_Table := Default_Mv_Class0_Hp_Prob;
      MV_Hp         : Default_Mv_Hp_Prob_Table := Default_Mv_Hp_Prob;
   end record;

   type Context_Store is array (0 .. 3) of Prob_Context;

   type Counts_Intra_Mode is array (0 .. 3, 0 .. 9) of Natural_64;
   type Counts_UV_Mode is array (0 .. 9, 0 .. 9) of Natural_64;
   type Counts_Partition is array (0 .. 15, 0 .. 3) of Natural_64;
   type Counts_Interp_Filter is array (0 .. 3, 0 .. 2) of Natural_64;
   type Counts_Inter_Mode is array (0 .. 6, 0 .. 3) of Natural_64;
   type Counts_Tx_Size is array (0 .. 3, 0 .. 1, 0 .. 3) of Natural_64;
   type Counts_Context_Pairs is array (Natural range <>, Natural range <>) of Natural_64;
   type Counts_Single_Ref is array (0 .. 4, 0 .. 1, 0 .. 1) of Natural_64;
   type Counts_MV_Joint is array (0 .. 3) of Natural_64;
   type Counts_MV_Class is array (0 .. 1, 0 .. 10) of Natural_64;
   type Counts_MV_Class0_Fr is array (0 .. 1, 0 .. 1, 0 .. 3) of Natural_64;
   type Counts_MV_Bits is array (0 .. 1, 0 .. 9, 0 .. 1) of Natural_64;
   type Counts_MV_Fr is array (0 .. 1, 0 .. 3) of Natural_64;
   type Counts_Token is array (0 .. 3, 0 .. 1, 0 .. 1, 0 .. 5, 0 .. 5, 0 .. 2) of Natural_64;
   type Counts_More_Coefs is array (0 .. 3, 0 .. 1, 0 .. 1, 0 .. 5, 0 .. 5, 0 .. 1) of Natural_64;

   type Symbol_Counts is record
      Intra_Mode    : Counts_Intra_Mode := [others => [others => 0]];
      UV_Mode       : Counts_UV_Mode := [others => [others => 0]];
      Partition     : Counts_Partition := [others => [others => 0]];
      Interp_Filter : Counts_Interp_Filter := [others => [others => 0]];
      Inter_Mode    : Counts_Inter_Mode := [others => [others => 0]];
      Tx_Size       : Counts_Tx_Size := [others => [others => [others => 0]]];
      Is_Inter      : Counts_Context_Pairs (0 .. 3, 0 .. 1) := [others => [others => 0]];
      Comp_Mode     : Counts_Context_Pairs (0 .. 4, 0 .. 1) := [others => [others => 0]];
      Single_Ref    : Counts_Single_Ref := [others => [others => [others => 0]]];
      Comp_Ref      : Counts_Context_Pairs (0 .. 4, 0 .. 1) := [others => [others => 0]];
      Skip          : Counts_Context_Pairs (0 .. 2, 0 .. 1) := [others => [others => 0]];
      MV_Joint      : Counts_MV_Joint := [others => 0];
      MV_Sign       : Counts_Context_Pairs (0 .. 1, 0 .. 1) := [others => [others => 0]];
      MV_Class      : Counts_MV_Class := [others => [others => 0]];
      MV_Class0_Bit : Counts_Context_Pairs (0 .. 1, 0 .. 1) := [others => [others => 0]];
      MV_Class0_Fr  : Counts_MV_Class0_Fr := [others => [others => [others => 0]]];
      MV_Class0_Hp  : Counts_Context_Pairs (0 .. 1, 0 .. 1) := [others => [others => 0]];
      MV_Bits       : Counts_MV_Bits := [others => [others => [others => 0]]];
      MV_Fr         : Counts_MV_Fr := [others => [others => 0]];
      MV_Hp         : Counts_Context_Pairs (0 .. 1, 0 .. 1) := [others => [others => 0]];
      Token         : Counts_Token := [others => [others => [others => [others => [others => [others => 0]]]]]];
      More_Coefs    : Counts_More_Coefs :=
        [others => [others => [others => [others => [others => [others => 0]]]]]];
   end record;

   ---------------------------------------------------------------------------------------------------------------
   --  Mode information, kept per 8x8 block (section 6.4.4).

   --  A motion vector in eighths of a luma sample: Row is component 0, Col component 1.
   type Motion_Vector is record
      Row : Integer := 0;
      Col : Integer := 0;
   end record;

   --  NONE is -1; INTRA_FRAME 0; LAST_FRAME 1; GOLDEN_FRAME 2; ALTREF_FRAME 3.
   subtype Reference is Integer range -1 .. 3;
   type Reference_Pair is array (0 .. 1) of Reference;

   type MV_List is array (0 .. 1) of Motion_Vector;
   type Sub_MV_Table is array (0 .. 1, 0 .. 3) of Motion_Vector;
   type Sub_Mode_Array is array (0 .. 3) of Natural range 0 .. 13;

   type Mode_Info is record
      Skip      : Boolean := False;
      Tx_Size   : Natural range 0 .. 3 := 0;
      MI_Size   : Natural range 0 .. 12 := 0;
      Y_Mode    : Natural range 0 .. 13 := 0;
      Segment   : Natural range 0 .. 7 := 0;
      Refs      : Reference_Pair := [0, -1];
      Filter    : Natural range 0 .. 3 := 0;
      Sub_MVs   : Sub_MV_Table := [others => [others => (0, 0)]];
      Sub_Modes : Sub_Mode_Array := [others => 0];
   end record;

   type Mode_Grid is array (Natural range <>, Natural range <>) of Mode_Info;
   type Mode_Grid_Access is access Mode_Grid;

   --  What a later frame may use of a decoded one: its references and motion vectors.
   type Previous_Info is record
      Refs : Reference_Pair := [0, -1];
      MVs  : MV_List;
   end record;
   type Previous_Grid is array (Natural range <>, Natural range <>) of Previous_Info;
   type Previous_Grid_Access is access Previous_Grid;

   type Segment_Grid is array (Natural range <>, Natural range <>) of Natural range 0 .. 7;
   type Segment_Grid_Access is access Segment_Grid;

   type Context_Line is array (Natural range <>) of Natural;
   type Context_Line_Access is access Context_Line;
   type Plane_Context_Lines is array (Plane_Index) of Context_Line_Access;

   ---------------------------------------------------------------------------------------------------------------
   --  Header values (section 6.2 and 6.3).

   type Ref_Index_Array is array (1 .. 3) of Slot_Index;
   type Sign_Bias_Array is array (0 .. 3) of Natural range 0 .. 1;
   type Feature_Flags is array (0 .. 7, 0 .. 3) of Boolean;
   type Feature_Values is array (0 .. 7, 0 .. 3) of Integer;
   type Tree_Probs is array (0 .. 6) of Prob;
   type Pred_Probs is array (0 .. 2) of Prob;
   type Ref_Deltas is array (0 .. 3) of Integer;
   type Mode_Deltas is array (0 .. 1) of Integer;
   type Var_Refs is array (0 .. 1) of Reference;

   type Frame_Header is record
      Profile         : Natural range 0 .. 3 := 0;
      Show_Existing   : Boolean := False;
      Show_Index      : Slot_Index := 0;
      Key             : Boolean := False;
      Last_Was_Key    : Boolean := False;
      Show_Frame      : Boolean := False;
      Error_Resilient : Boolean := False;
      Intra_Only      : Boolean := False;
      Is_Intra        : Boolean := False;
      Reset_Context   : Natural range 0 .. 3 := 0;
      Refresh_Flags   : Natural range 0 .. 255 := 0;
      Ref_Index       : Ref_Index_Array := [others => 0];
      Sign_Bias       : Sign_Bias_Array := [others => 0];
      Allow_HP        : Boolean := False;
      Interp_Filter   : Natural range 0 .. 4 := 0;
      Refresh_Context : Boolean := False;
      Parallel_Mode   : Boolean := False;
      Context_Index   : Natural range 0 .. 3 := 0;
      Coded_Context   : Natural range 0 .. 3 := 0;   --  as it is in the header
      Width           : Natural := 0;
      Height          : Natural := 0;
      Format          : Sample_Format;
      Colour_Space    : Natural range 0 .. 7 := 0;
      Colour_Range    : Natural range 0 .. 1 := 0;
      MI_Cols         : Natural := 0;
      MI_Rows         : Natural := 0;
      SB_Cols         : Natural := 0;
      SB_Rows         : Natural := 0;
      Filter_Level    : Natural range 0 .. 63 := 0;
      Sharpness       : Natural range 0 .. 7 := 0;
      --  Which loop filter deltas and whether segment features come with this frame.
      Delta_Update    : Boolean := False;
      Ref_Update      : Natural range 0 .. 15 := 0;
      Mode_Update     : Natural range 0 .. 3 := 0;
      Seg_Update_Data : Boolean := False;
      Base_Q          : Natural range 0 .. 255 := 0;
      Delta_Y_DC      : Integer := 0;
      Delta_UV_DC     : Integer := 0;
      Delta_UV_AC     : Integer := 0;
      Lossless        : Boolean := False;
      Tile_Cols_Log2  : Natural := 0;
      Tile_Rows_Log2  : Natural := 0;
      Header_Size     : Natural := 0;
      Tx_Mode         : Natural range 0 .. 4 := 0;
      Reference_Mode  : Natural range 0 .. 2 := 0;
      Comp_Fixed_Ref  : Reference := 0;
      Comp_Var_Ref    : Var_Refs := [others => 0];
      Use_Prev_MVs    : Boolean := False;
   end record;

   --  What one tile decoding part owns: its left contexts (cleared at each superblock row of a tile) and the
   --  symbols it counted, summed over the parts for adaptation (section 8.4.2).
   type Tile_Context is record
      Counts        : Symbol_Counts;
      Left_Nonzero  : Plane_Context_Lines;
      Left_Part     : Context_Line_Access;
      Left_Seg_Pred : Context_Line_Access;
   end record;

   --  One context per task that may decode tiles at once.
   Max_Contexts : constant := Worker_Pools.Max_Helpers + 1;
   type Tile_Context_Array is array (0 .. Max_Contexts - 1) of Tile_Context;

   --  What Videolib.Internal.Codecs.VP9.Card keeps of a video that the graphics card decodes.
   type Card_State is abstract tagged limited null record;
   type Card_Access is access all Card_State'Class;

   type VP9_Decoder is new Codec_Decoder with record
      Track          : Videolib.Tracks.Track_Info;
      Account        : Memory_Budget.Account;
      Pool           : Picture_Pool;
      Slots          : Slot_Table;
      Current        : Buffer_Index := 0;
      Header         : Frame_Header;
      --  Probabilities: the four saved contexts and the ones of the frame being decoded.
      Saved          : Context_Store;
      Probs          : Prob_Context;
      Counts         : Symbol_Counts;
      --  State that persists between frames (sections 6.2.8 and 6.2.11).
      Delta_Enabled  : Boolean := False;
      Ref_Delta      : Ref_Deltas := [1, 0, -1, -1];
      Mode_Delta     : Mode_Deltas := [0, 0];
      Seg_Enabled    : Boolean := False;
      Seg_Update_Map : Boolean := False;
      Seg_Temporal   : Boolean := False;
      Seg_Abs        : Boolean := False;
      Seg_Tree       : Tree_Probs := [others => 255];
      Seg_Pred       : Pred_Probs := [others => 255];
      Feature_On     : Feature_Flags := [others => [others => False]];
      Feature_Data   : Feature_Values := [others => [others => 0]];
      Last_Key       : Boolean := False;
      --  compute_image_size history (section 7.2.6).
      Sized          : Boolean := False;
      Last_Width     : Natural := 0;
      Last_Height    : Natural := 0;
      Last_Shown     : Boolean := False;
      --  Per-block state at 8x8 resolution, allocated to whole superblocks.
      Grid           : Mode_Grid_Access;
      Previous       : Previous_Grid_Access;
      Prev_Segments  : Segment_Grid_Access;
      Grid_Bytes     : Byte_Count := 0;
      Above_Nonzero  : Plane_Context_Lines;
      Above_Part     : Context_Line_Access;
      Above_Seg_Pred : Context_Line_Access;
      --  Tile contexts in use (1 plus the pool's helpers) and the pool (null: the serial reference path).
      Contexts       : Positive := 1;
      Tiles          : Tile_Context_Array;
      Workers        : Worker_Pools.Pool_Access := null;
      --  The graphics card. Asked is the last size and format that it was offered, so that it is asked once.
      Card           : Card_Access := null;
      Card_Broken    : Boolean := False;
      Card_Given_Up  : Boolean := False;
      Asked_Width    : Natural := 0;
      Asked_Height   : Natural := 0;
      Asked_Format   : Sample_Format;
      --  Frames before the next key frame are left out after the card failed.
      Recovering     : Boolean := False;
   end record;

end Videolib.Internal.Codecs.VP9;
