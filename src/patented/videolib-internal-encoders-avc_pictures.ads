with Interfaces;
with Videolib.Internal.Codecs.AVC_Tables;
with Videolib.Internal.Encoders.AVC_Writing;
with Videolib.Internal.Encoders.Stills;
with Videolib.Internal.Worker_Pools;

--  @summary
--  Pictures as an H.264 decoder rebuilds them, with what the encoder needs to predict from them.
package Videolib.Internal.Encoders.AVC_Pictures is

   use Interfaces;

   subtype Pixel_Array is Stills.Pixel_Array;
   subtype QP_Range is Videolib.Internal.Codecs.AVC_Tables.QP_Range;

   ---------------------------------------------------------------------------------------------------------------
   --  Macroblocks.

   subtype List_Id is Natural range 0 .. 1;
   subtype Block_Index is Natural range 0 .. 15;    --  a 4x4 block of luma, in raster order
   subtype Quarter_Index is Natural range 0 .. 3;

   --  The raster index of the 4x4 block that is coded as number I.
   type Block_Order is array (Block_Index) of Block_Index;
   Raster : constant Block_Order := [0, 1, 4, 5, 2, 3, 6, 7, 8, 9, 12, 13, 10, 11, 14, 15];

   function Quarter_Of (B : Block_Index) return Quarter_Index is ((B / 8) * 2 + (B mod 4) / 2);

   --  In quarter samples.
   type Vector is record
      X, Y : Integer_16 := 0;
   end record
     with Size => 32, Alignment => 4;

   type Block_Vectors is array (Block_Index) of Vector;
   type Vector_Lists is array (List_Id) of Block_Vectors;

   No_Reference : constant := -1;
   type Quarter_References is array (Quarter_Index) of Integer_8;
   type Reference_Lists is array (List_Id) of Quarter_References;

   type Block_Kind is (Intra_4x4, Intra_8x8, Intra_16x16, Inter);
   type Partition_Shape is (Whole, Rows, Columns, Quarters);
   type Sub_Shape is (Whole, Rows, Columns, Blocks, Direct);
   type Sub_Shapes is array (Quarter_Index) of Sub_Shape;
   type Mode_Set is array (Block_Index) of Integer_8;
   type Total_Set is array (Natural range 0 .. 23) of Unsigned_8;

   --  A coded macroblock without its levels.
   --  @field Skipped Nothing but a flag is sent for it.
   --  @field Direct All its motion follows from its neighbours, in a B slice.
   --  @field Pattern coded_block_pattern; for Intra_16x16 as well.
   --  @field Block_Mode The mode of Intra_16x16 prediction.
   --  @field Modes Those of Intra_4x4 and Intra_8x8 prediction, 2 for every other macroblock.
   --  @field Filled Which 4x4 blocks have levels, for the edge filter.
   --  @field Coded What the contexts of coded_block_flag ask for: bits 0 .. 15 for luma, 16 + 4 * P for the blocks of
   --  chroma plane P, 1 or 2, and from 32 for the DC blocks of the planes.
   --  @field Totals How many levels the luma blocks, in raster order, and those of the two chroma planes have, for
   --  CAVLC.
   --  @field Differences How far vectors are from their prediction.
   type Macroblock is record
      Kind          : Block_Kind := Inter;
      Shape         : Partition_Shape := Whole;
      Subs          : Sub_Shapes := [others => Whole];
      Skipped       : Boolean := False;
      Direct        : Boolean := False;
      Transform_8x8 : Boolean := False;
      Pattern       : Natural range 0 .. 47 := 0;
      Block_Mode    : Natural range 0 .. 3 := 0;
      Chroma_Mode   : Natural range 0 .. 3 := 0;
      Modes         : Mode_Set := [others => 2];
      Filled        : Unsigned_16 := 0;
      Coded         : Unsigned_64 := 0;
      Totals        : Total_Set := [others => 0];
      References    : Reference_Lists := [others => [others => No_Reference]];
      Vectors       : Vector_Lists := [others => [others => (0, 0)]];
      Differences   : Vector_Lists := [others => [others => (0, 0)]];
   end record;

   type Macroblock_Array is array (Natural range <>) of Macroblock;
   type Macroblocks_Access is access Macroblock_Array;

   --  The levels of a macroblock in scanning order: 16 for the DC levels of Intra_16x16, 16 for each luma block in the
   --  order they are coded (or 64 for each 8x8 block), 4 for each chroma DC block, 16 for each chroma block, of which
   --  the first is not used.
   Luma_DC_Levels   : constant := 0;
   Luma_Levels      : constant := 16;
   Chroma_DC_Levels : constant := 272;
   Chroma_Levels    : constant := 280;
   subtype Macroblock_Levels is AVC_Writing.Level_Array (0 .. 407);
   type Level_Store is array (Natural range <>) of Macroblock_Levels;
   type Levels_Access is access Level_Store;

   ---------------------------------------------------------------------------------------------------------------
   --  Rebuilt pictures.

   --  Luma has a border on every side, chroma none.
   Border : constant := 48;
   --  Blocks may be fetched up to so many samples outside.
   Reach  : constant := 40;

   --  Samples, and those half a sample to the right, below, and both.
   type Shift_Index is range 0 .. 3;
   type Luma_Set is array (Shift_Index) of Stills.Pixel_Access;
   type Chroma_Set is array (1 .. 2) of Stills.Pixel_Access;

   --  @field Serial Tells pictures apart.
   --  @field Order Its picture order count.
   --  @field Number frame_num of a reference.
   type Picture is limited record
      Width_MBs, Height_MBs : Positive := 1;
      Stride        : Positive := 1;                --  of luma
      Origin        : Natural := 0;
      Luma          : Luma_Set;
      Chroma        : Chroma_Set;                   --  rows are 8 * Width_MBs apart
      Macroblocks   : Macroblocks_Access;
      Serial        : Integer_64 := -1;
      Order         : Integer := 0;
      Number        : Natural := 0;
   end record;

   type Picture_Access is access Picture;

   function Size_Of (Width_MBs, Height_MBs : Positive) return Byte_Count;
   procedure Allocate (P : in out Picture; Width_MBs, Height_MBs : Positive);
   procedure Free (P : in out Picture);

   --  Up to four references in a list.
   subtype Reference_Index is Natural range 0 .. 3;
   type Reference_List is array (Reference_Index) of Picture_Access;

   --  The filter for block edges (clause 8.7) for a picture whose macroblocks all have the quantiser QP, and then the
   --  border and the planes at half samples if it Is_Reference.
   procedure Complete
     (P            : aliased in out Picture;
      Lists        : Reference_List;
      Later        : Reference_List;
      QP           : QP_Range;
      Is_Reference : Boolean;
      Pool         : Worker_Pools.Pool_Access);

   --  Where the samples at quarter positions come from: one plane, or the mean of two.
   type Source is record
      Two            : Boolean;
      Plane_A        : Shift_Index;
      Plane_B        : Shift_Index;
      First_A        : Natural;
      First_B        : Natural;
   end record;

   --  For the block whose first sample is at (X, Y), moved by (V_X, V_Y).
   function Locate (P : Picture; X, Y : Natural; V_X, V_Y : Integer) return Source
     with Inline;

   --  Whether a block of that size may be fetched there.
   function Within (P : Picture; X, Y : Natural; V_X, V_Y : Integer; Width, Height : Positive) return Boolean is
     (4 * X + V_X >= -4 * Reach and then 4 * Y + V_Y >= -4 * Reach
      and then 4 * (X + Width - 16 * P.Width_MBs) + V_X <= 4 * Reach
      and then 4 * (Y + Height - 16 * P.Height_MBs) + V_Y <= 4 * Reach)
     with Inline;

end Videolib.Internal.Encoders.AVC_Pictures;
