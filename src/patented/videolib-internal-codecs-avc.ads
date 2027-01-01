with Interfaces;
private with Ada.Containers.Doubly_Linked_Lists;
private with Ada.Containers.Vectors;
with Videolib.Colour;
with Videolib.Frames;
with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs.AVC_Layers;
with Videolib.Internal.Codecs.AVC_Planes;
with Videolib.Internal.Codecs.AVC_Syntax;
with Videolib.Timestamps;

--  @summary
--  The AVC (Rec. ITU-T H.264) decoder: progressive and interlaced video of 8 to 14 bits, gray, 4:2:0,
--  4:2:2 or 4:4:4, with or without loss, of the Baseline, Main, Extended and High profiles up to High 4:4:4.
--  @description
--  Written from Rec. ITU-T H.264 (08/2024); clause numbers in the body refer to it. A packet holds one access
--  unit, with start codes or length prefixes as its framing says; parameter sets come from the avcC record of
--  the track or in the stream. Pictures leave in output order (clause C.4), so that a frame may follow only
--  after later packets or Flush.
--
--  A frame has one bit depth: when luma and chroma are coded with different ones, the samples of the shallower are
--  scaled to the deeper by a shift. Redundant slices are skipped. The base view of multiview
--  video (Annex G) is decoded unless Environment.Layers asks for all views: then each other view has a decoder of its
--  own, a child of this one, whose reference lists may hold pictures of the views before it. NAL units of the scalable
--  extension are ignored, as the Recommendation asks of decoders of the other profiles: the base layer is decoded.
package Videolib.Internal.Codecs.AVC is

   type AVC_Decoder is new Codec_Decoder with private;

   overriding procedure Configure
     (Codec  : in out AVC_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code);

   overriding procedure Decode
     (Codec  : in out AVC_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Reset (Codec : in out AVC_Decoder; Env : in out Environment);

   overriding procedure Close (Codec : in out AVC_Decoder);

   overriding function Uses_Workers (Codec : AVC_Decoder) return Boolean is (True);

   overriding function Uses_Card (Codec : AVC_Decoder) return Boolean is (True);

   --  Every frame of the picture buffer may leave at once, before an IDR picture, in each of 16 views.
   overriding function Max_Outputs_Per_Packet (Codec : AVC_Decoder) return Positive is (18 * 16);

private

   use Interfaces;
   use AVC_Syntax;

   subtype Pixel_Array is AVC_Planes.Pixel_Array;
   type Pixel_Access is access all Pixel_Array;
   subtype Deep_Array is AVC_Planes.Deep_Array;
   type Deep_Access is access all Deep_Array;

   --  Samples are in Data when they have 8 bits, else in Deep.
   type Plane is record
      Data   : Pixel_Access;
      Deep   : Deep_Access;
      Stride : Positive := 1;
   end record;
   type Plane_Set is array (Plane_Index) of Plane;

   ---------------------------------------------------------------------------------------------------------------
   --  Motion of a macroblock: kept with each picture for direct prediction and deblocking. 4x4 blocks are
   --  numbered in raster order everywhere, 8x8 blocks likewise.

   type Motion_Vector is record
      X, Y : Integer_16 := 0;
   end record;

   subtype Block_Index is Natural range 0 .. 15;
   subtype Quarter_Index is Natural range 0 .. 3;
   type Vector_Set is array (List_Id, Block_Index) of Motion_Vector;
   type Reference_Set is array (List_Id, Quarter_Index) of Integer_8;
   type Identity_Set is array (List_Id, Quarter_Index) of Integer_32;

   No_Reference : constant := -1;

   type Motion is record
      Intra      : Boolean := True;
      --  Of a field macroblock.
      Field      : Boolean := False;
      Vectors    : Vector_Set := [others => [others => (0, 0)]];
      References : Reference_Set := [others => [others => No_Reference]];
      --  Four times the Identity of the frame referred to, plus 1 or 2 for its top or bottom field.
      Identities : Identity_Set := [others => [others => No_Reference]];
   end record;
   type Motion_Array is array (Natural range <>) of Motion;
   type Motion_Access is access Motion_Array;
   --  One for each plane of a sequence with separate planes, else only the first.
   type Motion_Set is array (Plane_Index) of Motion_Access;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures.

   type Reference_Marking is (Unused, Short_Term, Long_Term);

   --  The top and the bottom field of a frame. Frames keep both states apart although they are decoded as one.
   subtype Parity is Natural range 0 .. 1;
   type Field_Markings is array (Parity) of Reference_Marking;
   type Field_Orders is array (Parity) of Integer;
   type Field_Flags is array (Parity) of Boolean;

   --  What supplemental messages say about a sequence: its light levels and its preferred transfer (H.273
   --  code; 2 is unspecified).
   type Sequence_Messages is record
      Light    : Videolib.Colour.Light_Metadata;
      Transfer : Natural := 2;
   end record;

   type Picture is record
      Messages     : Sequence_Messages;
      Planes       : Plane_Set;
      Motions      : Motion_Set;
      Bytes        : Byte_Count := 0;
      Identity     : Integer_32 := No_Reference;
      Markings     : Field_Markings := [others => Unused];
      --  The fields that are decoded, or being decoded.
      Present      : Field_Flags := [others => False];
      Non_Existing : Boolean := False;
      --  A reference base picture (F.8.2.4): the second representation of a picture of scalable video, from its lowest
      --  quality only. It has the Identity of that picture, and is never output.
      Basic        : Boolean := False;
      --  Decoded and still to be output.
      Waiting      : Boolean := False;
      --  TopFieldOrderCnt and BottomFieldOrderCnt.
      Orders       : Field_Orders := [others => 0];
      --  Decoded as two fields.
      Fields       : Boolean := False;
      --  Whether any part of it was coded as fields.
      Interlaced   : Boolean := False;
      Frame_Num    : Natural := 0;
      Frame_Num_Wrap : Integer := 0;
      Long_Index   : Natural := 0;
      Key          : Boolean := False;
      Info         : Videolib.Packets.Packet_Info;
      --  Of scalable video: where the layer below lies in it.
      Placement    : Layer_Placement;
      --  The packet that began it, which its counterparts in other views share.
      Unit         : Natural_64 := 0;
   end record;

   --  Sixteen frames of the decoded picture buffer, the one being decoded, and in scalable video its reference base
   --  picture.
   Max_Pictures : constant := 18;
   subtype Picture_Count is Natural range 0 .. Max_Pictures;
   subtype Picture_Index is Positive range 1 .. Max_Pictures;
   No_Picture : constant Picture_Count := 0;

   --  Behind them, for the views before the own one, a place that shares the storage of their pictures of the same
   --  packet: these can be referred to, but are neither stored nor output here.
   Max_Slots : constant := Max_Pictures + Max_Views - 1;
   subtype Slot_Count is Natural range 0 .. Max_Slots;
   subtype Slot_Index is Positive range 1 .. Max_Slots;
   type Picture_Pool is array (Slot_Index) of Picture;
   --  The place of a view.
   subtype Earlier_View is View_Order range 0 .. Max_Views - 2;
   function Slot_Of (View : Earlier_View) return Slot_Index is (Max_Pictures + 1 + View);
   --  An Identity no other picture has.
   function Identity_Of_View (View : Earlier_View) return Integer_32 is (2 ** 28 + 1 + Integer_32 (View));

   function Is_Reference (Pic : Picture) return Boolean is (for some M of Pic.Markings => M /= Unused);
   function Has_Field (Pic : Picture; Kind : Reference_Marking) return Boolean is
     (for some M of Pic.Markings => M = Kind);
   function Is_Frame (Pic : Picture; Kind : Reference_Marking) return Boolean is
     (for all M of Pic.Markings => M = Kind);

   --  PicOrderCnt of a frame, a pair of fields or a field without its counterpart (8-1).
   function Frame_Order (Pic : Picture) return Integer is
     (if Pic.Present (0) and then Pic.Present (1) then Integer'Min (Pic.Orders (0), Pic.Orders (1))
      elsif Pic.Present (1) then Pic.Orders (1)
      else Pic.Orders (0));

   --  What a reference index stands for: a frame or one field of it.
   type Picture_Part is (Whole, Top_Field, Bottom_Field);
   function Part_Of (Field : Parity) return Picture_Part is (if Field = 0 then Top_Field else Bottom_Field);
   function Structure_Of (Header : Slice_Header) return Picture_Part is
     (if not Header.Field then Whole elsif Header.Bottom then Bottom_Field else Top_Field);
   type Reference_Picture is record
      Index : Slot_Count := No_Picture;
      Part  : Picture_Part := Whole;
   end record;

   ---------------------------------------------------------------------------------------------------------------
   --  What later macroblocks and the deblocking filter need to know of a macroblock.

   type Macroblock_Kind is (Intra_NxN, Intra_16x16, Intra_PCM, Inter);

   subtype Total_Count is Unsigned_8 range 0 .. 16;
   type Total_Set is array (Plane_Index, Block_Index) of Total_Count;
   type Mode_Set is array (Block_Index) of Integer_8;

   type Macroblock is record
      --  The number of its slice in the picture, from 1; 0 before it is decoded.
      Slice          : Natural := 0;
      Kind           : Macroblock_Kind := Inter;
      Skipped        : Boolean := False;
      --  Of an SP or SI slice, whose edges are filtered as those of intra macroblocks are.
      SP             : Boolean := False;
      --  An SI macroblock, which is an Intra_NxN one but for its residual.
      SI             : Boolean := False;
      --  An I_BL macroblock, whose prediction comes from the layer below. Its Kind is Inter, as intra prediction that
      --  is constrained takes it for one.
      Based          : Boolean := False;
      --  base_mode_flag.
      Inherits       : Boolean := False;
      Field          : Boolean := False;
      --  B_Skip or B_Direct_16x16.
      Direct         : Boolean := False;
      Transform_8x8  : Boolean := False;
      QP             : Integer range -36 .. 51 := 0;
      Coded_Pattern  : Natural range 0 .. 47 := 0;
      Chroma_Mode    : Natural range 0 .. 3 := 0;
      Intra_Modes    : Mode_Set := [others => 2];
      --  total_coeff of each 4x4 block of Y, Cb and Cr (CAVLC).
      Totals         : Total_Set := [others => [others => 0]];
      --  coded_block_flag: the blocks of Y in bits 0 .. 15, of Cb from 16 and of Cr from 32, DC of Y, Cb and Cr
      --  in 48 .. 50 (CABAC).
      Coded          : Unsigned_64 := 0;
      --  The 4x4 luma blocks whose transform block has coefficients.
      Nonzero        : Unsigned_16 := 0;
      --  In scalable video, those whose transform block has a residual, with what the layers below give to it.
      Residual       : Unsigned_16 := 0;
      --  Deblocking parameters of its slice.
      Filter         : Natural range 0 .. 6 := 1;
      Alpha_Offset   : Integer range -12 .. 12 := 0;
      Beta_Offset    : Integer range -12 .. 12 := 0;
      Cb_Offset      : Integer range -12 .. 12 := 0;
      Cr_Offset      : Integer range -12 .. 12 := 0;
   end record;
   type Macroblock_Array is array (Natural range <>) of Macroblock;
   type Macroblock_Access is access Macroblock_Array;

   --  Magnitudes of motion vector differences, limited to 255, and whether an 8x8 block has a coded reference
   --  index above 0: context selection (CABAC).
   type Difference is record
      X, Y : Unsigned_8 := 0;
   end record;
   type Difference_Set is array (List_Id, Block_Index) of Difference;
   type Quarter_Flags is array (List_Id, Quarter_Index) of Boolean;
   type Coding_Context is record
      Differences : Difference_Set := [others => [others => (0, 0)]];
      Beyond_Zero : Quarter_Flags := [others => [others => False]];
   end record;
   type Context_Array is array (Natural range <>) of Coding_Context;
   type Context_Access is access Context_Array;

   --  What is kept of the macroblocks of the picture in progress, for each plane of a sequence with separate
   --  planes, else only in the first; Next_MB is the address where the last slice ended.
   type Macroblock_Grid is record
      Macroblocks : Macroblock_Access;
      Contexts    : Context_Access;
      Next_MB     : Natural := 0;
   end record;
   type Grid_Set is array (Plane_Index) of Macroblock_Grid;

   --  Data partitions B, with the residuals of intra macroblocks, and C, with those of the others.
   type Partition is record
      Present : Boolean := False;
      Source  : Bit_Source;
   end record;
   subtype Partition_Id is Positive range 1 .. 2;
   type Partition_Set is array (Partition_Id) of Partition;

   --  Payloads: that of the NAL unit in work or of partition A, and of partitions B and C.
   subtype Payload_Id is Natural range 0 .. 2;
   type Payload_Set is array (Payload_Id) of Buffers.Byte_Array_Access;
   type Payload_Sizes is array (Payload_Id) of Byte_Count;

   type SPS_Table_Access is access SPS_Table;
   type PPS_Table_Access is access PPS_Table;
   type Group_Map_Access is access Group_Map;
   type Map_Table is array (PPS_Id) of Group_Map_Access;

   --  What Videolib.Internal.Codecs.AVC.Card keeps of a video that the graphics card decodes.
   type Card_State is abstract tagged limited null record;
   type Card_Access is access all Card_State'Class;

   ---------------------------------------------------------------------------------------------------------------
   --  Layers (Annex F). The layer representations of a dependency_id refine one store, one after the other.

   type Layer_Mode is (Intra_4x4, Intra_8x8, Intra_16x16, Intra_PCM, Intra_Base, Inter);
   subtype Coded_Intra is Layer_Mode range Intra_4x4 .. Intra_PCM;

   type Layer_Macroblock is record
      --  The slice of the store that it was decoded with last, from 1, and that of the lowest quality; 0 when no layer
      --  has it yet.
      Slice       : Natural := 0;
      First_Slice : Natural := 0;
      Kind        : Layer_Mode := Inter;
      Transform   : AVC_Layers.Transform_Kind := AVC_Layers.Of_4x4;
      Field       : Boolean := False;
      --  base_mode_flag in the layer that has it last, and whether that skipped it.
      Base_Mode   : Boolean := False;
      Skipped     : Boolean := False;
      QP          : AVC_Layers.QP_Set := [others => 0];
      Modes       : Mode_Set := [others => 2];
      Mode_16x16  : Natural range 0 .. 3 := 0;
      Chroma_Mode : Natural range 0 .. 3 := 0;
      --  The 4x4 luma blocks for whose transform block its last slice sent levels.
      Sent        : Unsigned_16 := 0;
      Levels      : AVC_Layers.Value_Set := [others => 0];
      Values      : AVC_Layers.Value_Set := [others => 0];
   end record;
   type Layer_Macroblocks is array (Natural range <>) of Layer_Macroblock;
   type Layer_Macroblocks_Access is access Layer_Macroblocks;

   --  Residuals of a picture, with the lines of its samples.
   type Residual_Array is array (Natural range <>) of Integer_16;
   type Residual_Access is access Residual_Array;
   type Residual_Planes is array (Plane_Index) of Residual_Access;

   type Reference_Lists is array (List_Id, Reference_Index) of Reference_Picture;

   type Layer_Slice is record
      Header : Slice_Header;
      Lists  : Reference_Lists;
   end record;
   type Layer_Slice_Access is access Layer_Slice;
   package Slice_Vectors is new Ada.Containers.Vectors (Positive, Layer_Slice_Access);

   type View_Access is access all AVC_Decoder;

   --  How columns or lines are found in the layer below: Position * Scale + Add, in units of 2 ** -Shift.
   type Axis_Map is record
      Shift  : Natural range 0 .. 31 := 16;
      Scale  : Integer_64 := 0;
      Offset : Integer := 0;
      Add    : Integer_64 := 0;
      Less   : Integer := 0;
   end record;
   --  Of luma and of chroma; for lines also of the upper and the lower field.
   type Column_Maps is array (Boolean) of Axis_Map;
   type Line_Maps is array (Boolean, Boolean) of Axis_Map;

   --  How a picture lies on that of the layer below (F.7.4.3.4).
   type Layer_Map is record
      Below         : View_Access;
      --  False when the layer below would have to be reduced.
      Valid         : Boolean := False;
      --  Whether both have the same size and kind, so that nothing is resampled; and
      --  RestrictedSpatialResolutionChangeFlag.
      Same          : Boolean := True;
      Restricted    : Boolean := True;
      --  Whether macroblocks may mix intra samples from below with inter prediction.
      Mixes         : Boolean := False;
      --  CroppingChangeFlag.
      Cropped       : Boolean := False;
      --  Where the picture below lies, in luma samples of a frame.
      Left, Top     : Integer := 0;
      Scaled_Width  : Positive := 1;
      Scaled_Height : Positive := 1;
      Blocks_X      : Axis_Map;
      Blocks_Y      : Axis_Map;
      Columns       : Column_Maps;
      Lines         : Line_Maps;
   end record;

   type Layer_Store is record
      Macroblocks : Layer_Macroblocks_Access;
      Residuals   : Residual_Planes;
      Slices      : Slice_Vectors.Vector;
      Bytes       : Byte_Count := 0;
      --  The motion of the layer with DQId 0, which direct prediction refers to, when others refine it.
      Lowest      : Motion_Access;
      Has_Lowest  : Boolean := False;
      --  SpatialResolutionChangeFlag of the layer in work, and how it lies on the one below.
      Resized     : Boolean := False;
      Map         : Layer_Map;
      --  What Decode_Slice rebuilds: macroblocks First .. Last in decoding order, all of the same slice, or of these
      --  only the coded intra ones. For parsing, First is the number of slices that other layers have.
      First, Last : Natural := 0;
      Only_Intra  : Boolean := False;
      --  Whether they are rebuilt for a layer of another size: of inter macroblocks, only the residual is summed up.
      Settling    : Boolean := False;
      --  Whether the layer in work has profile_idc 83, where coefficients whose sum of residuals is zero matter.
      Baseline    : Boolean := False;
      --  For the deblocking filter: of a layer that intra macroblocks of another size refer to, only the edges of
      --  intra macroblocks are filtered; and whether the edges between slices are in work, which come last.
      Between     : Boolean := False;
      Slice_Edges : Boolean := False;
      --  Whether the samples of coded intra macroblocks are still to be predicted.
      Any_Intra   : Boolean := True;
   end record;
   type Layer_Access is access Layer_Store;

   --  What Decode_Slice does: decode a slice; parse one of a layer, and keep in the store what it sends; or rebuild
   --  macroblocks of the store.
   type Slice_Task is (Decoding, Parsing, Rebuilding);

   ---------------------------------------------------------------------------------------------------------------
   --  Several views (Annex G). Each view but the base view has a decoder of its own, which shares the parameter sets
   --  and the memory account with that of the base view.

   type Decoder_Set is array (View_Order range 1 .. View_Order'Last) of View_Access;

   --  Frames that wait for those of the other views.
   type Kept_Frame is record
      Unit : Natural_64 := 0;
      Item : Videolib.Frames.Frame;
   end record;
   package Frame_Queues is new Ada.Containers.Doubly_Linked_Lists (Kept_Frame);
   type Queue_Set is array (View_Order) of Frame_Queues.List;

   type View_Group is record
      --  The decoder of the base view.
      Base       : View_Access;
      Sets       : SPS_Table_Access;
      Extensions : View_Table;
      Decoders   : Decoder_Set;
      Queues     : Queue_Set;
      --  The packet in work.
      Unit       : Natural_64 := 0;
      --  Whether the stream has depth maps as well (Annexes H and I). In direct prediction, the ITU-T's streams of
      --  that kind take a picture of another view for a short-term reference picture, as their reference software
      --  does, although G.8.4 says that it is none; those without depth maps follow G.8.4.
      With_Depth : Boolean := False;
      --  The header extension that precedes a NAL unit of the base view.
      Prefixed   : Boolean := False;
      Prefix     : View_Header;
   end record;
   type Group_Access is access View_Group;

   ---------------------------------------------------------------------------------------------------------------
   --  Scalable video: a decoder for each dependency_id, with its own pictures and marking of them.

   --  A slice of the packet in work, where it lies in that.
   type Layer_Unit is record
      First, Last : Byte_Offset := 1;
      --  Of NAL unit type 20, or 1 or 5 with a prefix or without.
      Extended    : Boolean := False;
      IDR         : Boolean := False;
      Idc         : Natural range 0 .. 3 := 0;
      Head        : Layer_Header;
      Marking     : Base_Marking;
   end record;
   package Unit_Vectors is new Ada.Containers.Vectors (Positive, Layer_Unit);

   type Dependency_Set is array (Dependency_Id) of View_Access;

   type Layer_Group is record
      Sets       : SPS_Table_Access;
      Extensions : Layer_Table;
      Decoders   : Dependency_Set;
      --  The dependency_id whose pictures are output; -1 while the base layer is decoded as other video is.
      Target     : Integer range -1 .. 7 := -1;
      Units      : Unit_Vectors.Vector;
      --  The prefix that precedes a NAL unit of the base layer.
      Prefixed   : Boolean := False;
      Prefix     : Layer_Header;
      Marking    : Base_Marking;
      --  Told already that pictures of the target are missing.
      Warned     : Boolean := False;
   end record;
   type Layer_Group_Access is access Layer_Group;

   type AVC_Decoder is new Codec_Decoder with record
      --  Null unless all views are asked for.
      Views         : Group_Access := null;
      --  What the layers of the picture in progress have so far; null for video that is decoded as it comes.
      Layer         : Layer_Access := null;
      --  Null until a parameter set of scalable video arrives.
      Layering      : Layer_Group_Access := null;
      --  Of a decoder of one dependency_id whose pictures are not output.
      Silent        : Boolean := False;
      Order         : View_Order := 0;
      --  The header extension of its picture in progress, and the picture finished last.
      Extension     : View_Header;
      Done          : Picture_Count := No_Picture;
      Done_Unit     : Natural_64 := 0;
      Track         : Videolib.Tracks.Track_Info;
      Account       : Memory_Budget.Account;
      Workers       : Worker_Pools.Pool_Access;

      --  Parameter sets as they arrived, and the sequence being decoded.
      Sequences     : SPS_Table_Access;
      Picture_Sets  : PPS_Table_Access;
      Active        : Sequence_Parameters;
      Table_Bytes   : Byte_Count := 0;
      --  Bytes of a NAL unit length in packets without framing information; 0 for start codes.
      Length_Size   : Natural range 0 .. 4 := 0;

      --  The NAL unit being decoded, without emulation prevention.
      RBSP          : Payload_Set;
      RBSP_Bytes    : Payload_Sizes := [others => 0];
      --  A data partition A that waits for its B and C, which follow it at once.
      Held          : Boolean := False;
      Held_Idc      : Natural range 0 .. 3 := 0;
      Held_Info     : Videolib.Packets.Packet_Info;
      Held_Source   : Bit_Source;
      Partitions    : Partition_Set;

      --  The messages that hold now, and those read since the last picture began.
      Messages      : Sequence_Messages;
      Coming        : Sequence_Messages;

      Pool          : Picture_Pool;
      Grids         : Grid_Set;
      Grid_Bytes    : Byte_Count := 0;
      Next_Identity : Integer_32 := 0;

      --  The picture in progress.
      Current       : Picture_Count := No_Picture;
      --  A frame whose second field may follow; it is not yet among the waiting ones.
      Pending       : Picture_Count := No_Picture;
      --  The reference base picture of the current one, when it is to have one.
      Twin          : Picture_Count := No_Picture;
      Header        : Slice_Header;
      Slices        : Natural := 0;
      --  The macroblocks decoded of the picture in progress, in all planes that are coded apart.
      Decoded_MBs   : Natural := 0;
      --  The slice group of each macroblock address, for the slices of a parameter set that has groups, and the
      --  explicit maps of the picture parameter sets that have one.
      Groups        : Group_Map_Access;
      Explicit_Maps : Map_Table := [others => null];
      Map_Bytes     : Byte_Count := 0;

      --  The video on the graphics card, or null when the processor decodes. The card is Broken once it failed; it is
      --  given up after the packet, and until a picture comes that decoding can start with, all are skipped.
      Card          : Card_Access := null;
      Card_Broken   : Boolean := False;
      Card_Given_Up : Boolean := False;
      Recovering    : Boolean := False;

      --  Nothing is decoded before an IDR picture or, after a seek, an intra picture. Pictures that precede
      --  the latter in output order are dropped: they refer to pictures before it.
      Started       : Boolean := False;
      Open_Start    : Boolean := False;
      Next_Time     : Videolib.Timestamps.Timestamp;   --  of a picture without one
      Start_POC     : Integer := 0;
      Dropping      : Boolean := False;

      --  State of clauses 8.2.1 and 8.2.5.
      Previous_Reference_Num : Natural := 0;
      Previous_Num           : Natural := 0;
      Previous_Offset        : Integer := 0;
      Previous_MSB           : Integer := 0;
      Previous_LSB           : Integer := 0;
      Frame_Num_Offset       : Integer := 0;
      POC_MSB                : Integer := 0;
      Max_Long_Index         : Integer := -1;
   end record;

end Videolib.Internal.Codecs.AVC;
