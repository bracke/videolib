with Interfaces;
with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs.AVC_Samples;
with Videolib.Internal.Codecs.AVC_Syntax;

--  @summary
--  The AVC (Rec. ITU-T H.264) decoder: progressive 8-bit 4:2:0 video of the Constrained Baseline, Main and
--  High profiles.
--  @description
--  Written from Rec. ITU-T H.264 (08/2024); clause numbers in the body refer to it. A packet holds one access
--  unit, with start codes or length prefixes as its framing says; parameter sets come from the avcC record of
--  the track or in the stream. Pictures leave in output order (clause C.4), so that a frame may follow only
--  after later packets or Flush.
--
--  Interlaced coding, flexible macroblock ordering, redundant pictures, data partitioning, switching slices,
--  other chroma formats and higher bit depths are refused as unsupported. NAL units of the scalable and
--  multiview extensions are ignored, as the Recommendation asks of decoders of these profiles: the base view
--  or layer is decoded.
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

   --  Every frame of the picture buffer may leave at once, before an IDR picture.
   overriding function Max_Outputs_Per_Packet (Codec : AVC_Decoder) return Positive is (18);

private

   use Interfaces;
   use AVC_Syntax;

   subtype Pixel_Array is AVC_Samples.Pixel_Array;
   type Pixel_Access is access all Pixel_Array;

   type Plane is record
      Data   : Pixel_Access;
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
      Vectors    : Vector_Set := [others => [others => (0, 0)]];
      References : Reference_Set := [others => [others => No_Reference]];
      --  The Identity of the picture referred to.
      Identities : Identity_Set := [others => [others => No_Reference]];
   end record;
   type Motion_Array is array (Natural range <>) of Motion;
   type Motion_Access is access Motion_Array;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures.

   type Reference_Marking is (Unused, Short_Term, Long_Term);

   type Picture is record
      Planes       : Plane_Set;
      Motions      : Motion_Access;
      Bytes        : Byte_Count := 0;
      Identity     : Integer_32 := No_Reference;
      Marking      : Reference_Marking := Unused;
      Non_Existing : Boolean := False;
      --  Decoded and still to be output.
      Waiting      : Boolean := False;
      POC          : Integer := 0;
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

   ---------------------------------------------------------------------------------------------------------------
   --  What later macroblocks and the deblocking filter need to know of a macroblock.

   type Macroblock_Kind is (Intra_NxN, Intra_16x16, Intra_PCM, Inter);

   subtype Total_Count is Unsigned_8 range 0 .. 16;
   type Luma_Totals is array (Block_Index) of Total_Count;
   type Chroma_Totals is array (Positive range 1 .. 2, Quarter_Index) of Total_Count;
   type Mode_Set is array (Block_Index) of Integer_8;

   type Macroblock is record
      --  The number of its slice in the picture, from 1; 0 before it is decoded.
      Slice          : Natural := 0;
      Kind           : Macroblock_Kind := Inter;
      Skipped        : Boolean := False;
      --  B_Skip or B_Direct_16x16.
      Direct         : Boolean := False;
      Transform_8x8  : Boolean := False;
      QP             : Integer range 0 .. 51 := 0;
      Coded_Pattern  : Natural range 0 .. 47 := 0;
      Chroma_Mode    : Natural range 0 .. 3 := 0;
      Intra_Modes    : Mode_Set := [others => 2];
      --  total_coeff of each 4x4 block (CAVLC).
      Luma           : Luma_Totals := [others => 0];
      Chroma         : Chroma_Totals := [others => [others => 0]];
      --  coded_block_flag: luma 4x4 blocks in bits 0 .. 15, Cb and Cr AC in 16 .. 23, DC of Y, Cb, Cr in
      --  24 .. 26 (CABAC).
      Coded          : Unsigned_32 := 0;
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

   type SPS_Table_Access is access SPS_Table;
   type PPS_Table_Access is access PPS_Table;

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
      RBSP          : Buffers.Byte_Array_Access;
      RBSP_Bytes    : Byte_Count := 0;

      Pool          : Picture_Pool;
      Macroblocks   : Macroblock_Access;
      Contexts      : Context_Access;
      Grid_Bytes    : Byte_Count := 0;
      Next_Identity : Integer_32 := 0;

      --  The picture in progress.
      Current       : Picture_Count := No_Picture;
      Header        : Slice_Header;
      Slices        : Natural := 0;
      Next_MB       : Natural := 0;

      --  Nothing is decoded before an IDR picture or, after a seek, an intra picture. Pictures that precede
      --  the latter in output order are dropped: they refer to pictures before it.
      Started       : Boolean := False;
      Open_Start    : Boolean := False;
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
      Bottom_Delta           : Integer := 0;
      Max_Long_Index         : Integer := -1;
   end record;

end Videolib.Internal.Codecs.AVC;
