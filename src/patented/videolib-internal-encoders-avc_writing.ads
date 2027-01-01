private with Ada.Finalization;
with Interfaces;
with Videolib.Internal.Byte_Lists;
with Videolib.Internal.Codecs.AVC_Entropy;
with Videolib.Internal.Codecs.AVC_Tables;

--  @summary
--  Writing the syntax of Rec. ITU-T H.264: numbers, blocks of levels with CAVLC (clause 9.2) and CABAC (9.3), and
--  NAL units.
package Videolib.Internal.Encoders.AVC_Writing is

   use Interfaces;
   use Videolib.Internal.Codecs;

   --  The bits of a NAL unit, before emulation prevention.
   type Bit_Writer is limited private;

   procedure Clear (W : in out Bit_Writer);

   --  Room for Bytes more, which the other operations need: 4 KiB are enough for a macroblock.
   procedure Reserve (W : in out Bit_Writer; Bytes : Positive);

   procedure Put (W : in out Bit_Writer; Value : Natural; Bits : Natural)
     with Pre => Bits <= 31;
   procedure Put_Flag (W : in out Bit_Writer; Value : Boolean);
   procedure Put_UE (W : in out Bit_Writer; Value : Natural)
     with Pre => Value < 2 ** 24;
   procedure Put_SE (W : in out Bit_Writer; Value : Integer)
     with Pre => abs Value < 2 ** 23;

   --  rbsp_trailing_bits.
   procedure Finish (W : in out Bit_Writer);

   --  Ones up to the next byte, before the data of CABAC.
   procedure Align_With_Ones (W : in out Bit_Writer);

   function Length_In_Bits (W : Bit_Writer) return Natural;

   --  Add the unit with its header byte and emulation prevention, after its length in four bytes if Prefixed.
   procedure Add_Unit (W : Bit_Writer; Header : Unsigned_8; Prefixed : Boolean; To : in out Byte_Lists.Byte_List);

   ---------------------------------------------------------------------------------------------------------------
   --  Levels stand in scanning order.

   type Level is new Integer_16 range -2_047 .. 2_047;
   type Level_Array is array (Natural range <>) of Level;

   --  The bits that a number of the kinds above takes.
   function UE_Bits (Value : Natural) return Positive;
   function SE_Bits (Value : Integer) return Positive is
     (UE_Bits (if Value > 0 then 2 * Value - 1 else (-2) * Value));

   --  residual_block_cavlc; Total is TotalCoeff.
   procedure Put_Levels (W : in out Bit_Writer; Levels : Level_Array; Context : Natural; Total : out Natural)
     with Pre => Levels'Length in 4 | 15 | 16 and then Context <= 16;

   ---------------------------------------------------------------------------------------------------------------
   --  CABAC.

   subtype Context_Index is AVC_Entropy.Context_Index;
   subtype Bin is Natural range 0 .. 1;

   type Arithmetic_Encoder is limited private;

   procedure Set_Contexts (E : in out Arithmetic_Encoder; Column : AVC_Tables.Init_Column; QP : Natural)
     with Pre => QP <= 51;
   function States (E : Arithmetic_Encoder) return AVC_Entropy.Context_States;

   --  Begin at a byte of W.
   procedure Start (E : in out Arithmetic_Encoder);
   procedure Encode (E : in out Arithmetic_Encoder; W : in out Bit_Writer; Context : Context_Index; Value : Bin);
   procedure Bypass (E : in out Arithmetic_Encoder; W : in out Bit_Writer; Value : Bin);

   --  end_of_slice_flag. After 1 the unit is complete, rbsp_stop_one_bit included.
   procedure Encode_End (E : in out Arithmetic_Encoder; W : in out Bit_Writer; Value : Bin);

   --  Everything of residual_block_cabac after coded_block_flag; a level must not be 0.
   procedure Put_Levels
     (E : in out Arithmetic_Encoder; W : in out Bit_Writer; Category : AVC_Entropy.Block_Category;
      Levels : Level_Array)
     with Pre => Levels'Length in 4 | 15 | 16 | 64;

   ---------------------------------------------------------------------------------------------------------------
   --  What a choice will cost, told from the contexts as they were at some time: 256ths of a bit.

   subtype Cost is Natural;
   One_Bit : constant := 256;
   type Bin_Costs is array (Context_Index, Bin) of Natural range 0 .. 4_095;

   function Costs_Of (States : AVC_Entropy.Context_States) return Bin_Costs;

   --  The cost of Put_Levels; 0 for a block without levels.
   function Level_Costs
     (Costs : Bin_Costs; Category : AVC_Entropy.Block_Category; Levels : Level_Array) return Cost
     with Pre => Levels'Length in 4 | 15 | 16 | 64;

   --  Contexts of the significance map, the last level and the levels of a category, for frame macroblocks.
   function Significant_Context (Category : AVC_Entropy.Block_Category; Position : Natural) return Context_Index;
   function Last_Context (Category : AVC_Entropy.Block_Category; Position : Natural) return Context_Index;
   function Level_Context (Category : AVC_Entropy.Block_Category) return Context_Index;

private

   type Bytes_Access is access Byte_Array;

   type Bit_Writer is new Ada.Finalization.Limited_Controlled with record
      Held  : Bytes_Access;
      Fill  : Byte_Offset := 0;
      Bits  : Unsigned_64 := 0;             --  the last Count bits are not in Held yet
      Count : Natural range 0 .. 63 := 0;
   end record;

   overriding procedure Finalize (Item : in out Bit_Writer);

   --  Low holds the register codILow and above it Extra more bits, which are not in the writer yet. Extra is -1 at
   --  the start since the first bit is not sent.
   type Arithmetic_Encoder is record
      Low    : Unsigned_64 := 0;
      Extra  : Integer range -1 .. 48 := -1;
      Span   : Natural range 2 .. 510 := 510;
      States : AVC_Entropy.Context_States := [others => 0];
   end record;

   function States (E : Arithmetic_Encoder) return AVC_Entropy.Context_States is (E.States);

end Videolib.Internal.Encoders.AVC_Writing;
