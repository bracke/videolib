with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Codecs.MPEG4_Samples;

--  @summary
--  The pictures of MPEG-4 Part 2 and H.263 video, what is remembered of their macroblocks, and the reconstruction
--  of a macroblock from its motion and its coefficients.
package Videolib.Internal.Codecs.MPEG4_Pictures is

   use MPEG4_Samples;

   ---------------------------------------------------------------------------------------------------------------
   --  Motion.

   subtype Component is Integer range -2 ** 16 .. 2 ** 16;
   type Vector is record
      X, Y : Component := 0;
   end record;
   Zero : constant Vector := (0, 0);

   subtype Block_Number is Natural range 0 .. 5;
   subtype Quarter is Natural range 0 .. 3;
   subtype Field_Number is Natural range 0 .. 1;

   type Vector_List is array (Quarter) of Vector;
   type Quarter_Flags is array (Quarter) of Boolean;
   type Field_Choice is array (Field_Number) of Boolean;

   --  Whole: Vectors (0) for the macroblock. Quartered: one for each 8x8 block. Fields: Vectors (0) and (1) for the
   --  lines of the top and the bottom field, from the reference's bottom field where Bottom is set. Warped: global
   --  motion.
   type Motion_Shape is (Whole, Quartered, Fields, Warped);
   type Motion is record
      Shape   : Motion_Shape := Whole;
      Vectors : Vector_List := [others => Zero];
      Bottom  : Field_Choice := [others => False];
   end record;

   --  How the vector for the chroma blocks is made of the luma vector in quarter-sample video. The first is the
   --  standard's; the others repeat what the encoders of some DivX and Xvid versions did.
   type Chroma_Rounding is (Standard, Sticky, Tabled);

   --  Global motion of a picture, for luma and for chroma: positions of the picture's first sample.
   type Global_Motion is record
      Luma, Chroma : Warp_Position;
   end record;

   type Motion_Style is record
      Quarter_Sample : Boolean := False;
      Rounding       : Natural range 0 .. 1 := 0;
      Chroma         : Chroma_Rounding := Standard;
      --  Chroma vectors of field motion as DivX makes them.
      Field_Chroma   : Boolean := False;
      Global         : Global_Motion;
   end record;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures.

   type Pixel_Access is access Pixel_Array;

   subtype Plane_Number is Positive range 1 .. 3;
   type Plane_Set is array (Plane_Number) of Pixel_Access;

   --  What later macroblocks and B pictures need to know of a macroblock. Segment numbers the parts of the picture
   --  that are predicted independently, 0 for a macroblock that was not decoded.
   type Macroblock_State is record
      Segment   : Natural := 0;
      Intra     : Boolean := False;
      Skipped   : Boolean := False;
      Quantizer : Natural range 0 .. 31 := 0;
      Movement  : Motion;
      --  A vector for each 8x8 block, of field motion the mean.
      Vectors   : Vector_List := [others => Zero];
      --  Which luma blocks have levels, where that is predicted.
      Coded     : Quarter_Flags := [others => False];
   end record;
   type State_Grid is array (Natural range <>) of Macroblock_State;
   type State_Access is access State_Grid;

   type Picture is record
      Planes : Plane_Set;
      States : State_Access;
   end record;

   --  Intra prediction works on the DC value and the first row and column of each block's quantized levels.
   subtype Edge_Place is Positive range 1 .. 7;
   type Edge_Levels is array (Edge_Place) of Integer range -4_096 .. 4_095;
   type Block_Edge is record
      DC   : Integer range 0 .. 4_095 := 1_024;
      Left : Edge_Levels := [others => 0];
      Top  : Edge_Levels := [others => 0];
   end record;
   type Block_Edges is array (Block_Number) of Block_Edge;
   type Edge_Grid is array (Natural range <>) of Block_Edges;
   type Edge_Access is access Edge_Grid;

   subtype Slot is Natural range 0 .. 3;
   type Picture_Pool is array (Slot) of Picture;

   --  Columns x Rows macroblocks; Width x Height samples are shown. References are extended from Edge_Width x
   --  Edge_Height samples on.
   type Store is record
      Width, Height           : Natural := 0;
      Columns, Rows           : Natural := 0;
      Edge_Width, Edge_Height : Positive := 1;
      Pool                    : Picture_Pool;
      Edges                   : Edge_Access;
      Reserved                : Byte_Count := 0;
   end record;

   function Ready (Item : Store) return Boolean is (Item.Columns > 0);
   function Total (Item : Store) return Natural is (Item.Columns * Item.Rows);

   procedure Allocate
     (Item : in out Store; Account : Memory_Budget.Account; Width, Height : Positive; Status : out Status_Code);

   procedure Release (Item : in out Store; Account : Memory_Budget.Account);

   ---------------------------------------------------------------------------------------------------------------
   --  Macroblocks.

   type Block_Flags is array (Block_Number) of Boolean;
   type Block_List is array (Block_Number) of Coefficient_Block;

   type Direction is (Forward, Backward);
   type Direction_Flags is array (Direction) of Boolean;
   type Motion_Pair is array (Direction) of Motion;

   --  Coefficients of blocks that are not coded are undefined.
   type Macroblock is record
      Intra     : Boolean := False;
      Used      : Direction_Flags := [others => False];
      Movement  : Motion_Pair;
      Field_DCT : Boolean := False;
      Coded     : Block_Flags := [others => False];
      Blocks    : Block_List;
   end record;

   type Reference_Slots is array (Direction) of Slot;

   --  Write macroblock (Column, Row) of picture Target.
   procedure Reconstruct
     (Item        : in out Store;
      Target      : Slot;
      References  : Reference_Slots;
      Column, Row : Natural;
      MB          : Macroblock;
      Style       : Motion_Style)
     with Pre => Column < Item.Columns and then Row < Item.Rows;

   --  A prediction of the whole macroblock.
   type Prediction_Set is array (Plane_Number) of Prediction;

   procedure Predict
     (Item        : Store;
      Reference   : Slot;
      Column, Row : Natural;
      Movement    : Motion;
      Style       : Motion_Style;
      Result      : in out Prediction_Set)
     with Pre => Column < Item.Columns and then Row < Item.Rows;

   --  Copy a prediction to the picture.
   procedure Write (Item : in out Store; Target : Slot; Column, Row : Natural; Source : Prediction_Set)
     with Pre => Column < Item.Columns and then Row < Item.Rows;

   --  Add, or for an intra macroblock write, the coded blocks.
   procedure Write_Blocks (Item : in out Store; Target : Slot; Column, Row : Natural; MB : Macroblock)
     with Pre => Column < Item.Columns and then Row < Item.Rows;

   --  A chroma component, in half samples, of the sum of four luma components in half samples (Table 7-6 of MPEG-4,
   --  Table F.1 of H.263).
   function Mean_Of_Four (Sum : Integer) return Integer;

   --  The vectors that stand for a macroblock's motion in the prediction of others.
   function Representative (Item : Motion) return Vector_List;

end Videolib.Internal.Codecs.MPEG4_Pictures;
