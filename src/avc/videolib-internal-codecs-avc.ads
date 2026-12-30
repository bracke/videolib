with Interfaces;
with Videolib.Colour;
with Videolib.Internal.Buffers;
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
--  scaled to the deeper by a shift. Redundant slices are skipped. NAL units of the scalable and multiview extensions
--  are ignored, as the Recommendation asks of decoders of these profiles: the base view or layer is decoded.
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

   --  Every frame of the picture buffer may leave at once, before an IDR picture.
   overriding function Max_Outputs_Per_Packet (Codec : AVC_Decoder) return Positive is (18);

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
   end record;

   --  Sixteen frames of the decoded picture buffer and the one being decoded.
   Max_Pictures : constant := 17;
   subtype Picture_Count is Natural range 0 .. Max_Pictures;
   subtype Picture_Index is Positive range 1 .. Max_Pictures;
   No_Picture : constant Picture_Count := 0;
   type Picture_Pool is array (Picture_Index) of Picture;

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
      Index : Picture_Count := No_Picture;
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
      --  Deblocking parameters of its slice.
      Filter         : Natural range 0 .. 2 := 1;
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

   type AVC_Decoder is new Codec_Decoder with record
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
