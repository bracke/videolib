with Interfaces;
with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs.AVC_Syntax;
with Videolib.Internal.Codecs.AVC_Tables;

--  @summary
--  Entropy decoding of Rec. ITU-T H.264: CABAC (clause 9.3) and CAVLC coefficient blocks (clause 9.2).
package Videolib.Internal.Codecs.AVC_Entropy is

   use Interfaces;

   ---------------------------------------------------------------------------------------------------------------
   --  A block of transform coefficient levels: Count of them, each with its place in scanning order.

   subtype Scan_Position is Natural range 0 .. 63;
   subtype Level_Value is Integer range -2 ** 24 .. 2 ** 24;
   type Position_List is array (Positive range 1 .. 64) of Scan_Position;
   type Level_List is array (Positive range 1 .. 64) of Level_Value;

   type Coefficient_Block is record
      Count     : Natural range 0 .. 64 := 0;
      Positions : Position_List;
      Levels    : Level_List;
   end record;

   ---------------------------------------------------------------------------------------------------------------
   --  The part of the coefficients of 4x4 blocks that a slice of scalable video has (scan_idx_start and _end); blocks
   --  without their DC coefficient have those from 1 on, and 8x8 blocks four for each.

   type Scan_Range is record
      First : Natural range 0 .. 15 := 0;
      Last  : Natural range 0 .. 15 := 15;
   end record;

   Whole_Scan : constant Scan_Range := (0, 15);

   ---------------------------------------------------------------------------------------------------------------
   --  The arithmetic decoder (9.3.1.2 and 9.3.3.2).

   subtype Context_Index is AVC_Tables.Context_Number;

   --  pStateIdx * 2 + valMPS.
   subtype Context_State is Unsigned_8 range 0 .. 127;
   type Context_States is array (Context_Index) of Context_State;

   --  Value holds codIOffset followed by Fill bits of look-ahead. Bytes past Last read as zero and are
   --  counted in Beyond.
   type Arithmetic_Decoder is record
      Data   : Buffers.Byte_Array_Access;
      Next   : Byte_Offset := 1;
      Last   : Byte_Offset := 0;
      Value  : Unsigned_64 := 0;
      Fill   : Natural range 0 .. 55 := 0;
      Span   : Natural range 2 .. 510 := 510;
      Beyond : Natural := 0;
      States : Context_States := [others => 0];
   end record;

   --  Initialise the contexts for a slice (9.3.1.1), with Full also those that only 4:4:4 video has.
   procedure Set_Contexts
     (D : in out Arithmetic_Decoder; Column : AVC_Tables.Init_Column; QP : Natural; Full : Boolean)
     with Pre => QP <= 51;

   --  The flags that only scalable video has (Table F-15), with the increments of their contexts: neighbours without
   --  base_mode_flag, the list, and whether base_mode_flag is 0.
   Base_Mode_Context  : constant Context_Index := 1_024;
   Motion_Context     : constant Context_Index := 1_027;
   Residual_Context   : constant Context_Index := 1_029;

   --  Initialise their contexts (F.9.3.1); Intra tells of a slice of intra macroblocks.
   procedure Set_Layer_Contexts (D : in out Arithmetic_Decoder; Intra : Boolean; QP : Natural)
     with Pre => QP <= 51;

   --  Initialise the engine at the byte that Source stands on, which must be aligned.
   procedure Start (D : in out Arithmetic_Decoder; Source : AVC_Syntax.Bit_Source);

   function Decision (D : in out Arithmetic_Decoder; Context : Context_Index) return Natural;

   function Bypass (D : in out Arithmetic_Decoder) return Natural;

   function Terminate_Bin (D : in out Arithmetic_Decoder) return Boolean;

   --  After a terminating bin of 1: the position in bits, from Source.First, of what follows.
   function Consumed (D : Arithmetic_Decoder; Source : AVC_Syntax.Bit_Source) return Natural_64;

   --  Whether more was decoded than the slice holds.
   function Exhausted (D : Arithmetic_Decoder) return Boolean is (8 * D.Beyond > D.Fill + 16);

   --  Table 9-42.
   subtype Block_Category is Natural range 0 .. 13;
   Luma_DC : constant Block_Category := 0;
   Luma_AC : constant Block_Category := 1;
   Luma_4x4 : constant Block_Category := 2;
   Chroma_DC : constant Block_Category := 3;
   Chroma_AC : constant Block_Category := 4;
   Luma_8x8 : constant Block_Category := 5;

   --  The category of a block of Cb or Cr (Plane 1 or 2) in 4:4:4 video that is coded as a luma block is.
   function Category_In (Plane : Natural; Luma : Block_Category) return Block_Category is
     (if Plane = 0 then Luma elsif Luma = Luma_8x8 then 5 + 4 * Plane else 2 + 4 * Plane + Luma)
     with Pre => Plane <= 2 and then Luma in Luma_DC | Luma_AC | Luma_4x4 | Luma_8x8;

   --  The first context of coded_block_flag (Tables 9-34 and 9-40).
   function Coded_Context (Category : Block_Category) return Context_Index is
     (case Category is
         when 0 .. 4   => 85 + 4 * Category,
         when 6 .. 8   => 460 + 4 * (Category - 6),
         when 10 .. 12 => 472 + 4 * (Category - 10),
         when 5        => 1_012,
         when 9        => 1_016,
         when 13       => 1_020);

   --  Everything of residual_block_cabac (7.3.5.3.3) after coded_block_flag. AC blocks have positions 0 .. 14.
   --  Field says that the macroblock is field coded, which has contexts of its own, Tall that a chroma DC block
   --  has the 2x4 coefficients of 4:2:2 video.
   procedure Read_Block
     (D : in out Arithmetic_Decoder; Category : Block_Category; Field : Boolean; Block : out Coefficient_Block;
      Tall : Boolean := False; Part : Scan_Range := Whole_Scan)
     with Pre => Part.First <= Part.Last
                 and then (Part = Whole_Scan
                           or else (not Tall and then Category not in Luma_DC | Chroma_DC | 6 | 10
                                    and then (Category not in Luma_AC | Chroma_AC | 7 | 11 or else Part.Last > 0)));

   ---------------------------------------------------------------------------------------------------------------
   --  CAVLC.

   subtype Coefficient_Total is Natural range 0 .. 16;

   --  residual_block_cavlc (7.3.5.3.2) of Size coefficients, 4 or 8 for a chroma DC block, with nC in Context.
   procedure Read_Block
     (Source  : in out AVC_Syntax.Bit_Source;
      Size    : Positive;
      Context : Natural;
      Block   : out Coefficient_Block;
      Part    : Scan_Range := Whole_Scan)
     with Pre => Size in 4 | 8 | 15 | 16 and then Context <= 16 and then Part.First <= Part.Last
                 and then (Part = Whole_Scan or else Size = 16 or else (Size = 15 and then Part.Last > 0));

end Videolib.Internal.Codecs.AVC_Entropy;
