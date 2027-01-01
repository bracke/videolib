with Interfaces;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Codecs.MPEG4_Samples;
with Videolib.Internal.Codecs.VC1_Headers;
with Videolib.Internal.Codecs.VC1_Samples;
with Videolib.Internal.Codecs.VC1_Texture;

--  @summary
--  The pictures of VC-1 video, what is remembered of their macroblocks, and what is done with samples: prediction,
--  reconstruction, overlap smoothing and the loop filter.
package Videolib.Internal.Codecs.VC1_Pictures is

   use Interfaces;
   use MPEG4_Samples;

   ---------------------------------------------------------------------------------------------------------------
   --  Macroblocks.

   --  In quarters of a sample.
   subtype Component is Integer range -2 ** 16 .. 2 ** 16;
   type Vector is record
      X, Y : Component := 0;
   end record;
   Zero : constant Vector := (0, 0);

   subtype Block_Number is Natural range 0 .. 5;
   subtype Quarter is Natural range 0 .. 3;
   type Vector_List is array (Quarter) of Vector;
   type Quarter_Flags is array (Quarter) of Boolean;

   --  How a block is transformed.
   type Division is (Undivided, Two_Rows, Two_Columns, Four_Parts);

   subtype Edge_Place is Positive range 1 .. 7;
   type Edge_Levels is array (Edge_Place) of VC1_Texture.Level;

   --  What is remembered of a block. Coded says which quarters have coefficients. Opposite: the vector refers to the
   --  field of the other parity.
   type Block_State is record
      Intra     : Boolean := False;
      Coded     : Quarter_Flags := [others => False];
      Split     : Division := Undivided;
      Movement  : Vector := Zero;
      Opposite  : Boolean := False;
      DC        : VC1_Texture.Level := 0;
      Left, Top : Edge_Levels := [others => 0];
   end record;
   type Block_States is array (Block_Number) of Block_State;

   --  What is remembered of a macroblock. Slice numbers the parts of the picture that are predicted independently, 0
   --  for a macroblock that was not decoded. Whole: it has one vector. Backward are the vectors into the picture after
   --  a bidirectional one, and Back_Opposite says which refer to the field of the other parity. Fields: the vectors
   --  of blocks 0 and 1 belong to the top field, the others to the bottom field. Interleaved: so do the luma blocks.
   --  Smooth: its intra blocks take part in overlap smoothing. Has_Levels are the luma
   --  blocks with AC levels, from which those of intra pictures are predicted.
   type Macroblock_State is record
      Slice         : Natural := 0;
      Blocks        : Block_States;
      Whole         : Boolean := True;
      Backward      : Vector_List := [others => Zero];
      Back_Opposite : Quarter_Flags := [others => False];
      Fields        : Boolean := False;
      Interleaved   : Boolean := False;
      Quantizer     : Positive range 1 .. 31 := 1;
      Half          : Boolean := False;
      Smooth        : Boolean := False;
      Has_Levels    : Quarter_Flags := [others => False];
   end record;
   type State_Grid is array (Natural range <>) of Macroblock_State;
   type State_Access is access State_Grid;

   --  The motion of a reference, for the direct mode. Lower is the vector of the lower half or the bottom field. The
   --  macroblocks of the bottom field follow those of the top field.
   type Kept_Motion is record
      Movement : Vector := Zero;
      Lower    : Vector := Zero;
      Opposite : Boolean := False;
      Intra    : Boolean := True;
   end record;
   type Motion_Grid is array (Natural range <>) of Kept_Motion;
   type Motion_Access is access Motion_Grid;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures.

   type Pixel_Access is access Pixel_Array;
   subtype Plane_Number is Positive range 1 .. 3;
   type Plane_Set is array (Plane_Number) of Pixel_Access;

   --  Samples that are not clipped yet.
   type Residue is array (Natural range <>) of Integer_16;
   type Residue_Access is access Residue;
   type Residue_Set is array (Plane_Number) of Residue_Access;

   --  The maps of a reference: for luma and for both chroma planes.
   type Map_Kind is (Luma, Chroma);
   type Map_Set is array (Map_Kind) of VC1_Samples.Map_Pair;
   Same_Maps : constant Map_Set := [others => [others => VC1_Samples.Same]];

   --  Reduced: the samples are stored with half their range. Distance is REFDIST of a picture coded as two fields.
   type Picture is record
      Planes  : Plane_Set;
      Motions : Motion_Access;
      Mode    : VC1_Headers.Coding_Mode := VC1_Headers.Progressive;
      Reduced : Boolean := False;
      Mapped  : Boolean := False;
      Maps    : Map_Set := Same_Maps;
      Distance : Natural range 0 .. 16 := 0;
   end record;

   subtype Slot is Natural range 0 .. 3;
   type Picture_Pool is array (Slot) of Picture;

   --  Columns x Rows macroblocks; Width x Height samples are shown. References are extended from Edge_Width x
   --  Edge_Height samples on. Old_Transform: blocks are transformed as before the standard.
   type Store is record
      Old_Transform           : Boolean := False;
      Width, Height           : Natural := 0;
      Columns, Rows           : Natural := 0;
      Edge_Width, Edge_Height : Positive := 1;
      Pool                    : Picture_Pool;
      States                  : State_Access;
      Smoothing               : Residue_Set;
      Reserved                : Byte_Count := 0;
   end record;

   function Ready (Item : Store) return Boolean is (Item.Columns > 0);
   function Total (Item : Store) return Natural is (Item.Columns * Item.Rows);

   --  Aligned chooses the extension from the edge of the macroblocks (simple and main profile).
   procedure Allocate
     (Item          : in out Store;
      Account       : Memory_Budget.Account;
      Width, Height : Positive;
      Aligned       : Boolean;
      Status        : out Status_Code);

   procedure Release (Item : in out Store; Account : Memory_Budget.Account);

   ---------------------------------------------------------------------------------------------------------------
   --  Prediction.

   type Prediction_Set is array (Plane_Number) of Prediction;

   --  What a picture or a field is predicted from: picture Source, or its field Parity.
   type Reference is record
      Source : Slot := 0;
      Field  : Boolean := False;
      Parity : Natural range 0 .. 1 := 0;
   end record;

   --  How samples are interpolated. Fast_Chroma leaves out the quarter positions of chroma vectors.
   type Motion_Style is record
      Bilinear    : Boolean := False;
      Rounding    : Natural range 0 .. 1 := 0;
      Fast_Chroma : Boolean := False;
   end record;

   --  The vector of the chroma blocks for a luma vector.
   function Chroma_Vector (Movement : Vector; Fast : Boolean) return Vector;

   --  Predict Width x Rows luma samples at (X, Y), into Result from To on.
   procedure Predict_Luma
     (Item     : Store;
      From     : Reference;
      X, Y     : Natural;
      Width    : Block_Side;
      Rows     : Block_Side;
      Movement : Vector;
      Style    : Motion_Style;
      Result   : in out Prediction_Set;
      To       : Natural := 0);

   --  Predict 8 x 8 or smaller blocks of both chroma planes at (X, Y).
   procedure Predict_Chroma
     (Item     : Store;
      From     : Reference;
      X, Y     : Natural;
      Width    : Block_Side;
      Rows     : Block_Side;
      Movement : Vector;
      Style    : Motion_Style;
      Result   : in out Prediction_Set;
      To       : Natural := 0);

   ---------------------------------------------------------------------------------------------------------------
   --  Reconstruction.

   --  The picture or the field being decoded: its lines in the target picture. Rows counts its macroblocks.
   type Canvas is record
      Target : Slot := 0;
      Field  : Boolean := False;
      Parity : Natural range 0 .. 1 := 0;
      Rows   : Natural := 0;
   end record;

   --  Write a prediction to the planes.
   procedure Write (Item : in out Store; Into : Canvas; Column, Row : Natural; Source : Prediction_Set);

   --  Add the coefficients of a block, of which only the parts in Coded are transformed. Interleaved: the luma
   --  blocks of the macroblock take every second line.
   procedure Add_Block
     (Item        : in out Store;
      Into        : Canvas;
      Column, Row : Natural;
      Block       : Block_Number;
      Split       : Division;
      Coded       : Quarter_Flags;
      Values      : Coefficient_Block;
      Interleaved : Boolean := False);

   --  Write an intra block. Late keeps it for overlap smoothing; Bias is added to it.
   procedure Put_Block
     (Item        : in out Store;
      Into        : Canvas;
      Column, Row : Natural;
      Block       : Block_Number;
      Values      : Coefficient_Block;
      Late        : Boolean;
      Bias        : Term;
      Interleaved : Boolean := False);

   ---------------------------------------------------------------------------------------------------------------
   --  Smoothing.

   --  Smooth the edges between the intra blocks kept for it, and write them, once all are decoded. Upright_Only
   --  leaves out the edges between blocks above one another, as in interlaced frames.
   procedure Smooth_Overlaps (Item : in out Store; Into : Canvas; Upright_Only : Boolean);

   --  The loop filter for pictures where all edges of 8 x 8 blocks are filtered.
   procedure Filter_All_Edges (Item : in out Store; Into : Canvas; Quantizer : Positive);

   --  The loop filter for predicted pictures, which looks at motion and coefficients. By_Main applies the exceptions
   --  of the main profile (8.6.4.1). All_Edges filters every edge of 8 x 8 blocks, as in bidirectional fields.
   procedure Filter_Changes
     (Item : in out Store; Into : Canvas; Quantizer : Positive; By_Main : Boolean; All_Edges : Boolean := False);

   --  The loop filter for interlaced frames, which never mixes the lines of the two fields (10.10.4).
   procedure Filter_Interlaced (Item : in out Store; Into : Canvas; Quantizer : Positive);

end Videolib.Internal.Codecs.VC1_Pictures;
