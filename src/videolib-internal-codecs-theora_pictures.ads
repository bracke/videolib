with Interfaces;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Codecs.Theora_Headers;
with Videolib.Internal.Codecs.Theora_Tables;

--  @summary
--  The pictures of Theora and VP3: their storage, prediction, transform and loop filter.
--  @description
--  Theora specification, chapters 2, 7.9 and 7.10. Rows are counted from the bottom, blocks in raster order from the
--  lower left of a plane, one plane after the other.
package Videolib.Internal.Codecs.Theora_Pictures is

   use Interfaces;
   use Theora_Headers;
   use Theora_Tables;

   type Pixel_Array is array (Natural range <>) of Unsigned_8;
   type Pixel_Access is access Pixel_Array;
   type Number_List is array (Natural range <>) of Natural;
   type Number_Access is access Number_List;

   --  Columns x Rows blocks. Halved says which of its axes have half the samples of luma.
   type Plane_Shape is record
      Columns, Rows      : Natural := 0;
      First              : Natural := 0;
      Halved_X, Halved_Y : Boolean := False;
   end record;
   type Shape_List is array (Plane_Number) of Plane_Shape;

   --  A motion vector in the units of the stream, half samples of luma.
   type Vector is record
      X, Y : Integer range -32 .. 32 := 0;
   end record;

   type Reference_Kind is (No_Reference, Previous, Golden);
   function Reference_Of (Mode : Coding_Mode) return Reference_Kind is
     (case Mode is
         when Intra => No_Reference,
         when Golden_Still | Golden_Moved => Golden,
         when others => Previous);

   --  What a picture says of a block: Count is the number of its first levels that may differ from zero, as VP3
   --  counted them; Next the level it goes on with while they are read; Quantizer the entry of the picture's list of
   --  qualities.
   type Block_State is record
      Coded     : Boolean := False;
      Reference : Reference_Kind := Previous;
      Quantizer : Natural range 0 .. 2 := 0;
      Count     : Natural range 0 .. 64 := 0;
      Next      : Natural range 0 .. 64 := 0;
      Movement  : Vector;
   end record;
   type State_Array is array (Natural range <>) of Block_State;
   type State_Access is access State_Array;

   --  64 levels a block, in natural order.
   type Level_Array is array (Natural range <>) of Integer_16;
   type Level_Access is access Level_Array;

   type Mode_Array is array (Natural range <>) of Coding_Mode;
   type Mode_Access is access Mode_Array;

   subtype Slot is Natural range 0 .. 2;
   type Plane_Set is array (Plane_Number) of Pixel_Access;
   type Picture_Pool is array (Slot) of Plane_Set;

   type Store is record
      Columns, Rows : Natural := 0;
      Sampling      : Subsampling := Sampling_420;
      Shapes        : Shape_List;
      Blocks        : Natural := 0;
      Pool          : Picture_Pool;
      States        : State_Access;
      Levels        : Level_Access;
      --  The macroblocks' modes, in raster order.
      Modes         : Mode_Access;
      --  Blocks and macroblocks in coded order; where the blocks of each super block begin, and the end.
      Order         : Number_Access;
      Macro_Order   : Number_Access;
      Supers        : Number_Access;
      --  The blocks whose levels are being read.
      Active        : Number_Access;
      Golden_Slot   : Slot := 0;
      Previous_Slot : Slot := 0;
      Target        : Slot := 0;
      Reserved      : Byte_Count := 0;
   end record;

   --  Macroblocks for which every number of a sample or level fits an integer.
   Most_Macroblocks : constant := 2 ** 31 / 768 - 1;

   function Ready (Item : Store) return Boolean is (Item.Blocks > 0);

   procedure Allocate
     (Item          : in out Store;
      Account       : Memory_Budget.Account;
      Columns, Rows : Positive;
      Sampling      : Subsampling;
      Status        : out Status_Code)
     with Pre => Columns <= Most_Macroblocks / Rows;

   procedure Release (Item : in out Store; Account : Memory_Budget.Account);

   --  The macroblock that block Column, Row of a plane belongs to.
   function Macroblock_Of (Item : Store; Plane : Plane_Number; Column, Row : Natural) return Natural is
     ((if Item.Shapes (Plane).Halved_Y then Row else Row / 2) * Item.Columns
      + (if Item.Shapes (Plane).Halved_X then Column else Column / 2));

   type Step_Table is array (Block_Kind, Plane_Number, Natural range 0 .. 2) of Step_Matrix;

   --  Write all blocks of the target picture from their states and levels.
   procedure Reconstruct (Item : in out Store; Steps : Step_Table);

   --  Smooth the edges of its coded blocks.
   procedure Filter (Item : in out Store; Limit : Natural)
     with Pre => Limit <= 127;

end Videolib.Internal.Codecs.Theora_Pictures;
