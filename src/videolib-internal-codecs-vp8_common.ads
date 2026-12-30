with Interfaces;
with Videolib.Internal.Codecs.VP8_Tables;
with Videolib.Internal.Edge_Filters;
with Videolib.Internal.Sample_Filters;

--  @summary
--  What the VP8 decoder and encoder have in common (RFC 6386): the records of macroblocks, trees and constant
--  probabilities, transforms, prediction and the filter for an edge.
package Videolib.Internal.Codecs.VP8_Common is

   use VP8_Tables;

   subtype Pixel_Array is Videolib.Internal.Sample_Filters.Pixel_Array;
   type Pixel_Access is access Pixel_Array;

   --  One plane of a picture, macroblock aligned.
   type Plane is record
      Data   : Pixel_Access;
      Width  : Natural := 0;
      Height : Natural := 0;
   end record;

   type Plane_Index is range 1 .. 3;
   type Picture is array (Plane_Index) of Plane;

   --  A motion vector in eighths of a pixel of its plane (luma vectors are always even).
   type Motion_Vector is record
      Row : Integer := 0;
      Col : Integer := 0;
   end record;

   type MB_Mode is (DC_Pred, V_Pred, H_Pred, TM_Pred, B_Pred, Nearest_MV, Near_MV, Zero_MV, New_MV, Split_MV);
   subtype Intra_Mode is MB_Mode range DC_Pred .. B_Pred;

   --  0 is the current frame (intra), 1 last, 2 golden, 3 altref.
   subtype Reference is Natural range 0 .. 3;

   type Bmode_Array is array (0 .. 15) of Intra_Bmode;
   type MV_Array is array (0 .. 15) of Motion_Vector;

   --  The decoded prediction record of one macroblock.
   type MB_Info is record
      Y_Mode  : MB_Mode := DC_Pred;
      UV_Mode : MB_Mode := DC_Pred;
      Ref     : Reference := 0;
      MV      : Motion_Vector;
      Bmodes  : Bmode_Array := [others => B_DC];
      MVs     : MV_Array;
      Segment : Natural range 0 .. 3 := 0;
      Skip    : Boolean := False;
      Coded   : Boolean := False;
   end record;

   --  Rows -1 .. MB_Rows - 1 and columns -1 .. MB_Cols - 1; row and column -1 are the zero border.
   type MB_Grid is array (Integer range <>, Integer range <>) of MB_Info;
   type MB_Grid_Access is access MB_Grid;

   type MV_Probs is array (0 .. 18) of Prob;
   type MV_Prob_Pair is array (0 .. 1) of MV_Probs;
   type Y_Mode_Probs is array (0 .. 3) of Prob;
   type UV_Mode_Probs is array (0 .. 2) of Prob;

   --  The probabilities that persist between frames (and are saved when refresh_entropy_probs is 0).
   type Entropy is record
      Coeff   : Prob_Table := Default_Coeff_Probs;
      MV      : MV_Prob_Pair := [others => [others => 128]];
      Y_Mode  : Y_Mode_Probs := [others => 128];
      UV_Mode : UV_Mode_Probs := [others => 128];
   end record;

   --  The dequantised coefficients of a block, of a macroblock (16 luma, 8 chroma and the luma DC block) and of the
   --  macroblocks of a row.
   type Block_Coeffs is array (0 .. 15) of Integer;
   ---------------------------------------------------------------------------------------------------------------
   --  Arithmetic of the reference algorithms.

   --  Arithmetic shift right (floor division by 2 ** N), as the RFC code assumes for ">>".
   function Shift (X : Integer; N : Natural) return Integer is
     (if X >= 0 then X / 2 ** N else -((-X - 1) / 2 ** N) - 1);

   function Clamp_255 (X : Integer) return Interfaces.Unsigned_8 is
     (if X < 0 then 0 elsif X > 255 then 255 else Interfaces.Unsigned_8 (X));

   function Clamp (X, Low, High : Integer) return Integer is (Integer'Max (Low, Integer'Min (High, X)));

   --  The value a 16-bit signed integer holds when X is stored in it (RFC 6386 section 14.1: dequantized
   --  coefficients and transform results are 16-bit).
   function Wrap_16 (X : Integer) return Integer is ((X + 32_768) mod 65_536 - 32_768);

   ---------------------------------------------------------------------------------------------------------------
   --  Trees and constant probabilities (RFC 6386 sections 8 to 17).

   type Tree is array (Natural range <>) of Integer;
   type Prob_List is array (Natural range <>) of Prob;

   --  Leaves are MB_Mode'Pos values (DC 0, V 1, H 2, TM 3, B 4).
   KF_Y_Mode_Tree : constant Tree := [-4, 2, 4, 6, 0, -1, -2, -3];
   Y_Mode_Tree    : constant Tree := [0, 2, 4, 6, -1, -2, -3, -4];
   UV_Mode_Tree   : constant Tree := [0, 2, -1, 4, -2, -3];

   --  Leaves are Intra_Bmode'Pos values.
   Bmode_Tree : constant Tree := [0, 2, -1, 4, -2, 6, 8, 12, -3, 10, -5, -6, -4, 14, -7, 16, -8, -9];

   Segment_Tree  : constant Tree := [2, 4, 0, -1, -2, -3];
   Small_MV_Tree : constant Tree := [2, 8, 4, 6, 0, -1, -2, -3, 10, 12, -4, -5, -6, -7];

   --  Leaves: 0 zero, 1 nearest, 2 near, 3 new, 4 split.
   MV_Ref_Tree : constant Tree := [0, 2, -1, 4, -2, 6, -3, -4];

   --  Leaves are partition identifiers: 0 top/bottom, 1 left/right, 2 quarters, 3 sixteen.
   Split_Tree : constant Tree := [-3, 2, -2, 4, 0, -1];

   --  Leaves: 0 left, 1 above, 2 zero, 3 new.
   Sub_MV_Tree : constant Tree := [0, 2, -1, 4, -2, -3];

   --  Leaves: 0 to 4 the literal values, 5 to 10 categories 1 to 6, 11 end of block.
   Coeff_Tree : constant Tree :=
     [-11, 2, 0, 4, -1, 6, 8, 12, -2, 10, -3, -4, 14, 16, -5, -6, 18, 20, -7, -8, -9, -10];
   End_Of_Block : constant := 11;

   KF_Y_Mode_Probs     : constant Prob_List := [145, 156, 163, 128];
   KF_UV_Mode_Probs    : constant Prob_List := [142, 114, 183];
   Default_Bmode_Probs : constant Prob_List := [120, 90, 79, 133, 87, 85, 80, 111, 151];
   Split_Probs         : constant Prob_List := [110, 111, 150];

   Default_Y_Mode  : constant Y_Mode_Probs := [112, 86, 140, 37];
   Default_UV_Mode : constant UV_Mode_Probs := [162, 101, 204];

   Default_MV : constant MV_Prob_Pair :=
     [[162, 128, 225, 146, 172, 147, 214, 39, 156, 128, 129, 132, 75, 145, 178, 206, 239, 254, 254],
      [164, 128, 204, 170, 119, 235, 140, 230, 228, 128, 130, 130, 74, 148, 180, 203, 236, 254, 254]];

   MV_Update_Probs : constant MV_Prob_Pair :=
     [[237, 246, 253, 253, 254, 254, 254, 254, 254, 254, 254, 254, 254, 254, 250, 250, 252, 254, 254],
      [231, 243, 245, 253, 254, 254, 254, 254, 254, 254, 254, 254, 254, 254, 251, 251, 254, 254, 254]];

   type Mode_Context_Table is array (0 .. 5, 0 .. 3) of Prob;
   Mode_Contexts : constant Mode_Context_Table :=
     [[7, 1, 1, 143], [14, 18, 14, 107], [135, 64, 57, 68], [60, 56, 128, 65], [159, 134, 128, 34],
      [234, 188, 128, 28]];

   type Sub_MV_Table is array (0 .. 4, 0 .. 2) of Prob;
   Sub_MV_Probs : constant Sub_MV_Table :=
     [[147, 136, 18], [106, 145, 1], [179, 121, 1], [223, 1, 34], [208, 1, 1]];

   type Partition_Table is array (0 .. 3, 0 .. 15) of Natural;
   Partitions_Of : constant Partition_Table :=
     [[0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1],
      [0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1],
      [0, 0, 1, 1, 0, 0, 1, 1, 2, 2, 3, 3, 2, 2, 3, 3],
      [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]];
   Partition_Parts : constant array (0 .. 3) of Positive := [2, 2, 4, 16];

   type Position_Table is array (0 .. 15) of Natural;
   Zigzag : constant Position_Table := [0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15];

   type Band_Table is array (0 .. 15) of Band;
   Bands : constant Band_Table := [0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6, 7];

   Cat_1 : constant Prob_List := [0 => 159];
   Cat_2 : constant Prob_List := [165, 145];
   Cat_3 : constant Prob_List := [173, 148, 140];
   Cat_4 : constant Prob_List := [176, 155, 140, 135];
   Cat_5 : constant Prob_List := [180, 157, 141, 134, 130];
   Cat_6 : constant Prob_List := [254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129];

   package Filters renames Videolib.Internal.Sample_Filters;

   type Filter_Taps is array (0 .. 5) of Integer;
   type Filter_Table is array (0 .. 7) of Filter_Taps;

   Six_Tap : constant Filter_Table :=
     [[0, 0, 128, 0, 0, 0], [0, -6, 123, 12, -1, 0], [2, -11, 108, 36, -8, 1], [0, -9, 93, 50, -6, 0],
      [3, -16, 77, 77, -16, 3], [0, -6, 50, 93, -9, 0], [1, -8, 36, 108, -11, 2], [0, -1, 12, 123, -6, 0]];

   Bilinear : constant Filter_Table :=
     [[0, 0, 128, 0, 0, 0], [0, 0, 112, 16, 0, 0], [0, 0, 96, 32, 0, 0], [0, 0, 80, 48, 0, 0],
      [0, 0, 64, 64, 0, 0], [0, 0, 48, 80, 0, 0], [0, 0, 32, 96, 0, 0], [0, 0, 16, 112, 0, 0]];

   ---------------------------------------------------------------------------------------------------------------
   --  Transforms (RFC 6386 sections 14.3 and 14.4).

   procedure Inverse_WHT (Input : Block_Coeffs; Output : out Block_Coeffs);
   procedure Inverse_DCT (Input : Block_Coeffs; Output : out Block_Coeffs);

   --  Add the inverse transform of Coeffs to the 4x4 block at (X, Y) of P (RFC 6386 section 14.5).
   procedure Add_Residual (P : Plane; X, Y : Natural; Coeffs : Block_Coeffs);

   ---------------------------------------------------------------------------------------------------------------
   --  Intra prediction (RFC 6386 section 12).

   function Pixel (P : Plane; X, Y : Natural) return Integer is (Integer (P.Data (Y * P.Width + X)));

   procedure Put (P : Plane; X, Y : Natural; Value : Integer);

   type Edge_Row is array (-1 .. 19) of Integer;
   type Edge_Column is array (0 .. 15) of Integer;

   --  The row above and the column left of the Size x Size block at (X, Y), with the out-of-frame values
   --  127 (above, including the corner on the top row) and 129 (left, including the corner below the top
   --  row). Above (Size .. Size + 3) is the above-right extension used by subblock prediction: the row above
   --  the next macroblock, or its last pixel repeated in the rightmost column, or 127 on the top row.
   procedure Edges
     (P       : Plane;
      X, Y    : Natural;
      Size    : Positive;
      Top     : Boolean;
      Left    : Boolean;
      Right   : Boolean;
      Above   : out Edge_Row;
      Beside  : out Edge_Column);

   --  Whole-block prediction for luma (Size 16) and chroma (Size 8).
   procedure Predict_Block
     (P      : Plane;
      X, Y   : Natural;
      Size   : Positive;
      Mode   : Intra_Mode;
      Top    : Boolean;
      Left   : Boolean;
      Above  : Edge_Row;
      Beside : Edge_Column);

   type Sub_Above is array (-1 .. 7) of Integer;
   type Sub_Left is array (0 .. 3) of Integer;
   type Sub_Block is array (0 .. 3, 0 .. 3) of Integer;

   --  The subblock modes of RFC 6386 section 12.3.
   procedure Predict_Subblock (Mode : Intra_Bmode; A : Sub_Above; L : Sub_Left; B : out Sub_Block);

   ---------------------------------------------------------------------------------------------------------------
   --  Inter prediction (RFC 6386 section 18). Reference pixels outside the macroblock-aligned plane repeat the
   --  nearest edge pixel.

   procedure Predict_Inter
     (Ref    : Plane;
      Dst    : Plane;
      X, Y   : Natural;
      W, H   : Positive;
      Vector : Motion_Vector;
      Taps   : Filter_Table);

   ---------------------------------------------------------------------------------------------------------------

   --  Filter Count samples (8 or 16) of an edge of P. Q0 is the index of the first pixel after the edge in the
   --  first segment, Across the index step across the edge and Along the step to the next segment.
   procedure Filter_Edge
     (P         : Plane;
      Q0        : Natural;
      Across    : Positive;
      Along     : Positive;
      Count     : Positive;
      Kind      : Edge_Filters.Filter_Kind;
      Edge      : Natural;
      Interior  : Natural;
      Hev_Limit : Natural);

end Videolib.Internal.Codecs.VP8_Common;
