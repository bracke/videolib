with Interfaces;
with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs.AVC_Tables;

--  @summary
--  The NAL unit, parameter set and slice header syntax of Rec. ITU-T H.264 (clause 7.3).
--  @description
--  Everything here is parsed from an RBSP: NAL unit bytes with the emulation prevention bytes removed. The
--  parsers accept the whole syntax of the frame-coded profiles; what the decoder does not support is
--  reported as such, separately from what is malformed.
package Videolib.Internal.Codecs.AVC_Syntax is

   use Interfaces;

   ---------------------------------------------------------------------------------------------------------------
   --  Bits.

   --  Zero bytes that must follow the RBSP in its buffer, so that a look-ahead never leaves it.
   Padding : constant := 16;

   --  A position in an RBSP. Stop is the position of rbsp_stop_one_bit: reading past it yields zeros and
   --  sets Failed, which is sticky.
   type Bit_Source is record
      Data     : Buffers.Byte_Array_Access;
      First    : Byte_Offset := 1;
      Position : Natural_64 := 0;
      Stop     : Natural_64 := 0;
      Failed   : Boolean := False;
   end record;

   --  Read the RBSP of Size bytes at First of Data, which has Padding zero bytes after it.
   function Open (Data : Buffers.Byte_Array_Access; First : Byte_Offset; Size : Byte_Count) return Bit_Source;

   --  The next 32 bits, zeros past the end; the position stays.
   function Peek (Source : Bit_Source) return Unsigned_32;

   procedure Skip (Source : in out Bit_Source; Count : Natural);

   --  u(Count).
   function Read (Source : in out Bit_Source; Count : Natural) return Natural
     with Pre => Count <= 31;

   function Read_Flag (Source : in out Bit_Source) return Boolean;

   --  ue(v): values above 2 ** 31 - 2 fail.
   function Read_UE (Source : in out Bit_Source) return Natural;

   --  ue(v) that must not exceed Max; a larger value fails and reads as 0.
   function Read_UE (Source : in out Bit_Source; Max : Natural) return Natural;

   --  se(v).
   function Read_SE (Source : in out Bit_Source) return Integer;

   --  se(v) that must lie in Low .. High; any other value fails and reads as 0.
   function Read_SE (Source : in out Bit_Source; Low, High : Integer) return Integer
     with Pre => 0 in Low .. High;

   function More_Data (Source : Bit_Source) return Boolean is (Source.Position < Source.Stop);

   ---------------------------------------------------------------------------------------------------------------
   --  Outcomes.

   type Verdict is (Fine, Malformed, Unsupported, Missing_Parameters, Missing_Reference);

   subtype Detail_Text is String (1 .. 80);

   type Outcome is record
      Kind   : Verdict := Fine;
      Detail : Detail_Text := [others => ' '];
      Length : Natural range 0 .. Detail_Text'Last := 0;
   end record;

   function Failure (Kind : Verdict; Detail : String) return Outcome
     with Pre => Kind /= Fine;

   function Text (Item : Outcome) return String is (Item.Detail (1 .. Item.Length));

   ---------------------------------------------------------------------------------------------------------------
   --  Scaling lists (7.3.2.1.1.1), in zig-zag order. Lists 0 .. 5 are 4x4, the others 8x8: those of
   --  Y, Cb and Cr, each for intra and then for inter macroblocks. Only 4:4:4 video has the last four.

   subtype List_Index is Natural range 0 .. 11;
   type List_Origin is (Fall_Back, Default, Explicit);
   type Scaling_List is array (Natural range 0 .. 63) of Natural range 0 .. 255 with Component_Size => 8;
   type Scaling_Lists is array (List_Index) of Scaling_List;
   type List_Origins is array (List_Index) of List_Origin;

   type Scaling_Matrix is record
      Present : Boolean := False;
      Origins : List_Origins := [others => Fall_Back];
      Lists   : Scaling_Lists := [others => [others => 16]];
   end record;

   ---------------------------------------------------------------------------------------------------------------
   --  Sequence parameter sets (7.3.2.1) with their VUI (E.1).

   subtype SPS_Id is Natural range 0 .. 31;
   subtype PPS_Id is Natural range 0 .. 255;

   type Offset_List is array (Natural range 0 .. 254) of Integer;

   type Sequence_Parameters is record
      Valid                 : Boolean := False;
      --  Why the decoder cannot use it; Fine when it can.
      Verdict               : Outcome;
      Profile               : Natural := 0;
      Constraints           : Natural := 0;
      Level                 : Natural := 0;
      Id                    : SPS_Id := 0;
      Matrix                : Scaling_Matrix;
      --  ChromaArrayType: 0 for gray pictures and separate planes, 1 for 4:2:0, 2 for 4:2:2, 3 for 4:4:4.
      Chroma_Format         : Natural range 0 .. 3 := 1;
      --  4:4:4 video whose three planes are coded each as a gray picture is.
      Separate_Planes       : Boolean := False;
      --  Of luma and of chroma; both are the same without subsampled or 4:4:4 chroma.
      Bit_Depth             : Positive range 8 .. 14 := 8;
      Chroma_Depth          : Positive range 8 .. 14 := 8;
      --  qpprime_y_zero_transform_bypass_flag.
      Lossless              : Boolean := False;
      Frame_Num_Bits        : Natural range 0 .. 16 := 4;
      POC_Type              : Natural range 0 .. 2 := 0;
      POC_LSB_Bits          : Natural range 0 .. 16 := 4;
      Delta_Always_Zero     : Boolean := False;
      Offset_Non_Ref        : Integer := 0;
      Offset_Top_To_Bottom  : Integer := 0;
      Cycle_Length          : Natural range 0 .. 255 := 0;
      Offset_For_Ref        : Offset_List := [others => 0];
      Max_References        : Natural range 0 .. 16 := 0;
      Gaps_Allowed          : Boolean := False;
      Width_MBs             : Positive := 1;
      Height_MBs            : Positive := 1;
      --  frame_mbs_only_flag and mb_adaptive_frame_field_flag. Height_MBs counts the rows of a frame.
      Frames_Only           : Boolean := True;
      Adaptive_Coding       : Boolean := False;
      Direct_8x8            : Boolean := True;
      Crop_Left             : Natural := 0;
      Crop_Right            : Natural := 0;
      Crop_Top              : Natural := 0;
      Crop_Bottom           : Natural := 0;
      --  Frames the decoded picture buffer holds (A.3.1 and max_dec_frame_buffering).
      Buffer_Frames         : Natural range 0 .. 16 := 1;
      --  Frames that may precede any frame in decoding order and follow it in output order.
      Reorder_Known         : Boolean := False;
      Reorder_Frames        : Natural range 0 .. 16 := 0;
      Aspect_Known          : Boolean := False;
      Aspect_Width          : Positive := 1;
      Aspect_Height         : Positive := 1;
      Signal_Known          : Boolean := False;
      Full_Range            : Boolean := False;
      Colour_Known          : Boolean := False;
      Primaries             : Natural range 0 .. 255 := 2;
      Transfer              : Natural range 0 .. 255 := 2;
      Matrix_Coefficients   : Natural range 0 .. 255 := 2;
   end record;

   --  Whether samples need more than a byte.
   function Is_Deep (Item : Sequence_Parameters) return Boolean is (Item.Bit_Depth > 8 or else Item.Chroma_Depth > 8);

   --  Whether chroma has the resolution of luma.
   function Is_Full (Item : Sequence_Parameters) return Boolean is
     (Item.Chroma_Format = 3 or else Item.Separate_Planes);

   --  Parse a sequence parameter set. Result.Kind is Malformed when it cannot be used at all; a set that
   --  asks for an unsupported tool parses, and says so in Item.Verdict.
   procedure Parse_SPS (Source : in out Bit_Source; Item : out Sequence_Parameters; Result : out Outcome);

   ---------------------------------------------------------------------------------------------------------------
   --  Picture parameter sets (7.3.2.2).

   --  Slice groups (flexible macroblock ordering). The map counts slice group map units: macroblocks, or pairs of
   --  them where a sequence may have fields.
   Max_Slice_Groups : constant := 8;
   subtype Slice_Group is Natural range 0 .. Max_Slice_Groups - 1;
   type Unit_List is array (Slice_Group) of Natural;

   --  Kind is slice_group_map_type. An explicit map stays in the parameter set's RBSP: its entries of Id_Bits bits
   --  start at the bit position Ids.
   type Slice_Group_Layout is record
      Count         : Positive range 1 .. Max_Slice_Groups := 1;
      Kind          : Natural range 0 .. 6 := 0;
      Run_Lengths   : Unit_List := [others => 1];
      Top_Left      : Unit_List := [others => 0];
      Bottom_Right  : Unit_List := [others => 0];
      Reversed      : Boolean := False;
      Change_Rate   : Positive := 1;
      Explicit_Size : Natural := 0;
      Ids           : Natural_64 := 0;
      Id_Bits       : Natural range 0 .. 3 := 0;
   end record;

   type Picture_Parameters is record
      Valid                 : Boolean := False;
      Verdict               : Outcome;
      Id                    : PPS_Id := 0;
      Sequence              : SPS_Id := 0;
      Arithmetic            : Boolean := False;
      Bottom_POC_Present    : Boolean := False;
      Active_L0             : Positive range 1 .. 32 := 1;
      Active_L1             : Positive range 1 .. 32 := 1;
      Weighted_P            : Boolean := False;
      Weighted_B            : Natural range 0 .. 2 := 0;
      Initial_QP            : Integer range -36 .. 51 := 26;
      Initial_QS            : Natural range 0 .. 51 := 26;
      Cb_Offset             : Integer range -12 .. 12 := 0;
      Cr_Offset             : Integer range -12 .. 12 := 0;
      Deblocking_Control    : Boolean := False;
      Constrained_Intra     : Boolean := False;
      Redundant_Present     : Boolean := False;
      Groups                : Slice_Group_Layout;
      Transform_8x8         : Boolean := False;
      Matrix                : Scaling_Matrix;
   end record;

   type SPS_Table is array (SPS_Id) of Sequence_Parameters;
   type PPS_Table is array (PPS_Id) of Picture_Parameters;

   --  Sequences are those that arrived before: the number of scaling lists depends on the chroma format.
   procedure Parse_PPS
     (Source : in out Bit_Source; Sequences : SPS_Table; Item : out Picture_Parameters; Result : out Outcome);

   --  The scaling lists in force (7.4.2.1.1.1 and 7.4.2.2, fall-back rule sets A and B).
   function Active_Lists (Sequence : Sequence_Parameters; Picture : Picture_Parameters) return Scaling_Lists;

   --  The slice groups of the map units of a picture Width units wide.
   type Group_Map is array (Natural range <>) of Slice_Group;

   --  Derive Map (8.2.2.1 to 8.2.2.7). Ids are the entries of an explicit map, Change_Cycle that of the slice header.
   procedure Build_Group_Map
     (Layout       : Slice_Group_Layout;
      Change_Cycle : Natural;
      Ids          : Group_Map;
      Width        : Positive;
      Map          : out Group_Map;
      Result       : out Outcome)
     with Pre => Map'First = 0 and then Map'Length > 0 and then Map'Length mod Width = 0 and then Ids'First = 0;

   ---------------------------------------------------------------------------------------------------------------
   --  Slice headers (7.3.3).

   type Slice_Kind is (P_Slice, B_Slice, I_Slice);

   subtype List_Id is Natural range 0 .. 1;
   subtype Reference_Index is Natural range 0 .. 31;

   type List_Command is record
      Operation : Natural range 0 .. 3 := 3;
      Value     : Natural := 0;
   end record;
   type Command_List is array (Positive range 1 .. 33) of List_Command;
   type List_Changes is record
      Count    : Natural range 0 .. 33 := 0;
      Commands : Command_List;
   end record;
   type Both_Changes is array (List_Id) of List_Changes;

   subtype Weight_Value is Integer range -128 .. 128;
   subtype Plane_Index is Natural range 0 .. 2;
   type Weight_Entry is record
      Weight : Weight_Value := 1;
      Offset : Integer range -128 .. 127 := 0;
   end record;
   type Weight_Set is array (List_Id, Reference_Index, Plane_Index) of Weight_Entry;

   type Marking_Command is record
      Operation : Natural range 0 .. 6 := 0;
      --  difference_of_pic_nums_minus1, long_term_pic_num or max_long_term_frame_idx_plus1.
      Value     : Natural := 0;
      Long_Idx  : Natural := 0;
   end record;
   Max_Marking_Commands : constant := 66;
   type Marking_List is array (Positive range 1 .. Max_Marking_Commands) of Marking_Command;

   type Active_Counts is array (List_Id) of Natural range 0 .. 32;
   type Delta_Pair is array (Natural range 0 .. 1) of Integer;

   type Slice_Header is record
      First_MB          : Natural := 0;
      Kind              : Slice_Kind := I_Slice;
      Picture_Set       : PPS_Id := 0;
      --  colour_plane_id of a sequence with separate planes.
      Colour_Plane      : Plane_Index := 0;
      --  In data partitions: NAL units of type 2 to 4.
      Partitioned       : Boolean := False;
      Reference_Idc     : Natural range 0 .. 3 := 0;
      IDR               : Boolean := False;
      Frame_Num         : Natural := 0;
      --  field_pic_flag and bottom_field_flag, and MbaffFrameFlag.
      Field             : Boolean := False;
      Bottom            : Boolean := False;
      Adaptive          : Boolean := False;
      IDR_Id            : Natural := 0;
      POC_LSB           : Natural := 0;
      Delta_Bottom      : Integer := 0;
      Delta_POC         : Delta_Pair := [0, 0];
      Spatial_Direct    : Boolean := False;
      Active            : Active_Counts := [0, 0];
      Changes           : Both_Changes;
      Luma_Denominator  : Natural range 0 .. 7 := 0;
      Chroma_Denominator : Natural range 0 .. 7 := 0;
      Weights           : Weight_Set := [others => [others => [others => <>]]];
      No_Output_Of_Prior : Boolean := False;
      Long_Term         : Boolean := False;
      Adaptive_Marking  : Boolean := False;
      Marking_Count     : Natural range 0 .. Max_Marking_Commands := 0;
      Marking           : Marking_List;
      Init_Column       : AVC_Tables.Init_Column := 0;
      QP                : Integer range -36 .. 51 := 26;
      --  An SP slice, which is a P slice but for its residuals, or an SI slice, which is an I slice that may have
      --  SI macroblocks; sp_for_switch_flag, and QSY.
      SP                : Boolean := False;
      SI                : Boolean := False;
      Switching         : Boolean := False;
      QS                : Natural range 0 .. 51 := 26;
      Deblocking        : Natural range 0 .. 2 := 0;
      Alpha_Offset      : Integer range -12 .. 12 := 0;
      Beta_Offset       : Integer range -12 .. 12 := 0;
      --  slice_group_change_cycle.
      Change_Cycle      : Natural := 0;
      --  A slice of a redundant coded picture, which is read no further than its redundant_pic_cnt.
      Redundant         : Boolean := False;
   end record;

   --  Parse the header of a slice in a NAL unit of type 1 or 2 or, with IDR, 5; Source is left at the slice data.
   procedure Parse_Slice_Header
     (Source        : in out Bit_Source;
      IDR           : Boolean;
      Reference_Idc : Natural;
      Sequences     : SPS_Table;
      Pictures      : PPS_Table;
      Item          : out Slice_Header;
      Result        : out Outcome)
     with Pre => Reference_Idc <= 3;

   --  Whether Next starts another primary coded picture than Previous (7.4.1.2.4), for the POC type given.
   function Starts_Picture (Previous, Next : Slice_Header; POC_Type : Natural) return Boolean;

end Videolib.Internal.Codecs.AVC_Syntax;
