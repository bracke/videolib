with Interfaces;
with Videolib.Diagnostics;
with Videolib.Internal.Codecs.MPEG4_Samples;
with Videolib.Internal.Codecs.MPEG4_Tables;
with Videolib.Internal.Codecs.MPEG4_Texture;

package body Videolib.Internal.Codecs.H263_Pictures is

   use Interfaces;
   use H263_Headers;
   use MPEG4_Bits;
   use MPEG4_Frames;
   use MPEG4_Pictures;
   use MPEG4_Samples;
   use MPEG4_Tables;
   use MPEG4_Texture;

   Quantizer_Steps : constant array (0 .. 3) of Integer := [-1, -2, 1, 2];

   --  The quantizer for chroma of Annex T (Table T.2).
   Chroma_Quantizers : constant array (Quantizer) of Quantizer :=
     [1, 2, 3, 4, 5, 6, 6, 7, 8, 9, 9, 10, 10, 11, 11, 12, 12, 12, 13, 13, 13, 14, 14, 14, 14, 14, 15, 15, 15, 15, 15];

   --  The strength of the deblocking filter (Table J.2).
   Strengths : constant array (Quantizer) of Positive :=
     [1, 1, 2, 2, 3, 3, 4, 4, 4, 5, 5, 6, 6, 7, 7, 7, 8, 8, 8, 9, 9, 9, 10, 10, 10, 11, 11, 11, 12, 12, 12];

   --  Weights of overlapped prediction (Figures F.2 to F.4) for the block's own vector, for the one above or below
   --  and for the one to the left or right.
   type Weight_Table is array (Natural range 0 .. 63) of Unsigned_32;
   Own_Weights : constant Weight_Table :=
     [4, 5, 5, 5, 5, 5, 5, 4, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 6, 6, 6, 6, 5, 5, 5, 5, 6, 6, 6, 6, 5, 5,
      5, 5, 6, 6, 6, 6, 5, 5, 5, 5, 6, 6, 6, 6, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 4, 5, 5, 5, 5, 5, 5, 4];
   Row_Weights : constant Weight_Table :=
     [2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
      1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2];
   Column_Weights : constant Weight_Table :=
     [2, 1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 2, 2, 2, 2, 1, 1, 1, 1, 2, 2, 2, 2, 1, 1, 1, 1, 2, 2,
      2, 2, 1, 1, 1, 1, 2, 2, 2, 2, 1, 1, 1, 1, 2, 2, 2, 2, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 2];

   function Is_Set (Pattern : Natural; Block : Block_Number) return Boolean is
     ((Pattern / 2 ** (5 - Block)) mod 2 = 1);

   function Clipped (Value : Integer) return Coefficient is
     (Coefficient (Integer'Max (-2_048, Integer'Min (2_047, Value))));

   ---------------------------------------------------------------------------------------------------------------
   --  Vectors.

   --  Bring a vector component made of a prediction and a difference into its range. A code stands for two
   --  differences, 32 samples apart.
   function In_Range (Prediction, Difference : Integer; Long : Boolean) return Component is
      Value : constant Integer := Prediction + Difference;
   begin
      if not Long then
         return (Value + 32) mod 64 - 32;
      elsif Prediction < -31 and then Value < -63 then
         return Value + 64;
      elsif Prediction > 32 and then Value > 63 then
         return Value - 64;
      else
         return Value;
      end if;
   end In_Range;

   --  A difference by Table 14, not reduced to its range.
   procedure Read_Difference (S : in out Bit_Source; Value : out Vector; Valid : in out Boolean) is
   begin
      Read_Vector (S, Zero, 1, Value, Valid);
   end Read_Difference;

   --  A component by the reversible codes of Table D.3.
   procedure Read_Free_Component (S : in out Bit_Source; Value : out Integer; Valid : in out Boolean) is
      Code : Natural := 1;
   begin
      if Flag (S) then
         Value := 0;
         return;
      end if;
      loop
         Code := 2 * Code + Read (S, 1);
         exit when not Flag (S);
         if Code >= 2 ** 12 then
            Valid := False;
            exit;
         end if;
      end loop;
      Value := (if Code mod 2 = 1 then -(Code / 2) else Code / 2);
   end Read_Free_Component;

   procedure Read_Motion_Vector
     (S : in out Bit_Source; Modes : Mode_Set; Guess : Vector; Value : out Vector; Valid : in out Boolean)
   is
      Difference : Vector;
      X, Y       : Integer;
   begin
      if Modes.Free_Vectors then
         Read_Free_Component (S, X, Valid);
         Read_Free_Component (S, Y, Valid);
         if X = 1 and then Y = 1 then
            --  A one against six zeros.
            Skip (S, 1);
         end if;
         if abs (Guess.X + X) > 2 ** 13 or else abs (Guess.Y + Y) > 2 ** 13 then
            Valid := False;
            Value := Zero;
         else
            Value := (Guess.X + X, Guess.Y + Y);
         end if;
      else
         Read_Difference (S, Difference, Valid);
         Value := (X => In_Range (Guess.X, Difference.X, Modes.Long_Vectors),
                   Y => In_Range (Guess.Y, Difference.Y, Modes.Long_Vectors));
      end if;
   end Read_Motion_Vector;

   ---------------------------------------------------------------------------------------------------------------
   --  Overlapped prediction (F.3).

   --  Replace the luma prediction of macroblock Index, whose right neighbour is known.
   procedure Overlap
     (F        : Frame_State;
      Index    : Natural;
      Modes    : Mode_Set;
      Has_Twin : Boolean;
      Result   : in out Prediction)
   is
      Columns : constant Positive := F.Pool.Columns;
      Column  : constant Natural := Index mod Columns;
      Row     : constant Natural := Index / Columns;
      States  : State_Grid renames F.Pool.Pool (F.Target).States.all;
      Own     : Macroblock_State renames States (Index);
      View    : constant Plane_View :=
        (Stride => 16 * Columns, Width => F.Pool.Edge_Width, Height => F.Pool.Edge_Height, others => <>);

      --  The vector of a block of the macroblock at an offset, for block Block here.
      function Remote (Right, Down : Integer; Theirs, Block : Quarter) return Vector is
      begin
         if Column + Right not in 0 .. Columns - 1 or else Row + Down < 0 then
            return Own.Vectors (Block);
         end if;
         declare
            Other : Macroblock_State renames States (Index + Right + Down * Columns);
         begin
            if Other.Segment = 0 or else (Modes.Slices and then Other.Segment /= Own.Segment)
              or else (Other.Intra and then not Has_Twin)
            then
               return Own.Vectors (Block);
            else
               return Other.Vectors (Theirs);
            end if;
         end;
      end Remote;

      type Side is (Above, Below, Left, Right);
      type Side_Vectors is array (Side) of Vector;
      type Side_Predictions is array (Side) of Prediction;
      Moves   : Side_Vectors;
      Around  : Side_Predictions;
      Centre  : Prediction;
   begin
      for Block in Quarter loop
         declare
            X : constant Natural := 16 * Column + 8 * (Block mod 2);
            Y : constant Natural := 16 * Row + 8 * (Block / 2);

            procedure Fetch (V : Vector; Into : in out Prediction) is
            begin
               Fetch_Half (F.Pool.Pool (F.References (Forward)).Planes (1).all, View, 2 * X + V.X, 2 * Y + V.Y, 8, 8,
                           F.Style.Rounding, Into);
            end Fetch;
         begin
            Moves (Above) := (if Block < 2 then Remote (0, -1, Block + 2, Block) else Own.Vectors (Block - 2));
            --  The macroblock below is not known: the own vector stands for it.
            Moves (Below) := Own.Vectors (if Block < 2 then Block + 2 else Block);
            Moves (Left) := (if Block mod 2 = 0 then Remote (-1, 0, Block + 1, Block) else Own.Vectors (Block - 1));
            Moves (Right) := (if Block mod 2 = 1 then Remote (1, 0, Block - 1, Block) else Own.Vectors (Block + 1));
            Fetch (Own.Vectors (Block), Centre);
            for D in Side loop
               Fetch (Moves (D), Around (D));
            end loop;
            for J in 0 .. 7 loop
               for I in 0 .. 7 loop
                  declare
                     From  : constant Natural := J * Prediction_Stride + I;
                     Place : constant Natural := 8 * J + I;
                     Vert  : constant Unsigned_8 := (if J < 4 then Around (Above) (From) else Around (Below) (From));
                     Horiz : constant Unsigned_8 := (if I < 4 then Around (Left) (From) else Around (Right) (From));
                  begin
                     Result (From + 8 * (Block mod 2) + 8 * Prediction_Stride * (Block / 2)) :=
                       Unsigned_8
                         ((Own_Weights (Place) * Unsigned_32 (Centre (From)) + Row_Weights (Place) * Unsigned_32 (Vert)
                           + Column_Weights (Place) * Unsigned_32 (Horiz) + 4) / 8);
                  end;
               end loop;
            end loop;
         end;
      end loop;
   end Overlap;

   ---------------------------------------------------------------------------------------------------------------
   --  Deblocking (Annex J).

   procedure Filter_Edge
     (Plane : in out Pixel_Array; First : Natural; Along, Across : Positive; Strength : Positive) is
   begin
      for K in 0 .. 7 loop
         declare
            P  : constant Natural := First + K * Along;
            A  : constant Integer := Integer (Plane (P - 2 * Across));
            B  : constant Integer := Integer (Plane (P - Across));
            C  : constant Integer := Integer (Plane (P));
            D  : constant Integer := Integer (Plane (P + Across));
            Step   : constant Integer := (A - 4 * B + 4 * C - D) / 8;
            Size   : constant Natural :=
              Integer'Max (0, abs Step - Integer'Max (0, 2 * (abs Step - Strength)));
            Inner  : constant Integer := (if Step < 0 then -Size else Size);
            Limit  : constant Natural := Size / 2;
            Outer  : constant Integer := Integer'Max (-Limit, Integer'Min (Limit, (A - D) / 4));

            function To_Sample (Value : Integer) return Unsigned_8 is
              (Unsigned_8 (Integer'Max (0, Integer'Min (255, Value))));
         begin
            Plane (P - Across) := To_Sample (B + Inner);
            Plane (P) := To_Sample (C - Inner);
            Plane (P - 2 * Across) := To_Sample (A - Outer);
            Plane (P + Across) := To_Sample (D + Outer);
         end;
      end loop;
   end Filter_Edge;

   procedure Filter_Picture (F : in out MPEG4_Frames.Frame_State; Fine_Chroma : Boolean) is
      States : State_Grid renames F.Pool.Pool (F.Target).States.all;

      --  The strength at the edge between the block of macroblock Second and the one before it in First, 0 for none.
      function Strength (First, Second : Natural; Chroma : Boolean) return Natural is
         Q : constant Natural :=
           (if not States (Second).Skipped then States (Second).Quantizer
            elsif not States (First).Skipped then States (First).Quantizer else 0);
      begin
         return (if Q = 0 then 0 elsif Chroma and then Fine_Chroma then Strengths (Chroma_Quantizers (Q))
                 else Strengths (Q));
      end Strength;
   begin
      for P in Plane_Number loop
         declare
            Side   : constant Positive := (if P = 1 then 2 else 1);
            Stride : constant Positive := 8 * Side * F.Pool.Columns;
            Plane  : Pixel_Array renames F.Pool.Pool (F.Target).Planes (P).all;

            --  The macroblock of a block by its place in blocks.
            function Owner (Column, Row : Natural) return Natural is
              (Row / Side * F.Pool.Columns + Column / Side);

            Size : Natural;
         begin
            --  Horizontal edges of the whole picture come before the vertical ones.
            for Row in 1 .. Side * F.Pool.Rows - 1 loop
               for Column in 0 .. Side * F.Pool.Columns - 1 loop
                  Size := Strength (Owner (Column, Row - 1), Owner (Column, Row), P > 1);
                  if Size > 0 then
                     Filter_Edge (Plane, 8 * (Row * Stride + Column), 1, Stride, Size);
                  end if;
               end loop;
            end loop;
            for Row in 0 .. Side * F.Pool.Rows - 1 loop
               for Column in 1 .. Side * F.Pool.Columns - 1 loop
                  Size := Strength (Owner (Column - 1, Row), Owner (Column, Row), P > 1);
                  if Size > 0 then
                     Filter_Edge (Plane, 8 * (Row * Stride + Column), Stride, 1, Size);
                  end if;
               end loop;
            end loop;
         end;
      end loop;
   end Filter_Picture;

   ---------------------------------------------------------------------------------------------------------------

   procedure Decode
     (S      : in out MPEG4_Bits.Bit_Source;
      F      : in out MPEG4_Frames.Frame_State;
      Header : H263_Headers.Picture_Header;
      Gap    : Positive;
      Twin   : MPEG4_Pictures.Slot;
      Env    : in out Environment;
      Status : out Status_Code)
   is
      Columns  : constant Positive := F.Pool.Columns;
      Total    : constant Positive := MPEG4_Pictures.Total (F.Pool);
      Modes    : Mode_Set renames Header.Modes;
      Has_Twin : constant Boolean := Header.Twin /= No_Twin;
      --  Rows of macroblocks in a group.
      Lines    : constant Natural := F.Pool.Height;
      Group    : constant Positive := (if Lines <= 400 then 1 elsif Lines <= 800 then 2 else 4);
      Valid    : Boolean := True;

      --  How the twin of a macroblock is predicted.
      type Twin_Prediction is (Both_Ways, From_Reference, From_Picture);
      type Twin_Block is record
         Way   : Twin_Prediction := Both_Ways;
         Ahead : Motion;
         Back  : Vector_List := [others => Zero];
         MB    : Macroblock;
      end record;

      --  A macroblock is reconstructed when the vectors of the one to its right are known.
      type Held_Macroblock is record
         Waiting : Boolean := False;
         Index   : Natural := 0;
         MB      : Macroblock;
         Second  : Twin_Block;
      end record;
      Held   : Held_Macroblock;
      Second : Twin_Block;

      MB : Macroblock renames F.MB;

      --  The forward vector of the twin to the left, for Annex M.
      Last_Ahead : Vector := Zero;

      ------------------------------------------------------------------------------------------------------------
      --  Reconstruction.

      procedure Finish_Twin (Index : Natural; Item : Twin_Block) is
         Column : constant Natural := Index mod Columns;
         Row    : constant Natural := Index / Columns;
         Result : Prediction_Set;
         Back   : Prediction := [others => 0];

         --  The mean with the prediction from this macroblock, where the vector points into it. The block of Size
         --  samples starts at (Left, Top) in a macroblock of Whole_Side.
         procedure Mix (P : Plane_Number; Left, Top, Whole_Side : Natural; V : Vector) is
            Stride : constant Positive := Whole_Side * Columns;
            View   : constant Plane_View :=
              (Stride => Stride, Width => Stride, Height => Whole_Side * F.Pool.Rows, others => <>);
            First_X : constant Natural := Integer'Max (0, (1 - V.X) / 2 - Left);
            Last_X  : constant Integer := Integer'Min (7, Whole_Side - 1 - (V.X + 1) / 2 - Left);
            First_Y : constant Natural := Integer'Max (0, (1 - V.Y) / 2 - Top);
            Last_Y  : constant Integer := Integer'Min (7, Whole_Side - 1 - (V.Y + 1) / 2 - Top);
         begin
            Fetch_Half (F.Pool.Pool (F.Target).Planes (P).all, View, 2 * (Whole_Side * Column + Left) + V.X,
                        2 * (Whole_Side * Row + Top) + V.Y, 8, 8, F.Style.Rounding, Back);
            for Y in First_Y .. Last_Y loop
               for X in First_X .. Last_X loop
                  declare
                     Into : constant Natural := (Top + Y) * Prediction_Stride + Left + X;
                  begin
                     Result (P) (Into) :=
                       Unsigned_8 ((Unsigned_32 (Result (P) (Into))
                                    + Unsigned_32 (Back (Y * Prediction_Stride + X))) / 2);
                  end;
               end loop;
            end loop;
         end Mix;

         Sum : Vector := Zero;
      begin
         if Item.Way = From_Picture then
            Predict (F.Pool, F.Target, Column, Row, (others => <>), F.Style, Result);
         else
            Predict (F.Pool, F.References (Forward), Column, Row, Item.Ahead, F.Style, Result);
         end if;
         if Item.Way = Both_Ways then
            for B in Quarter loop
               Mix (1, 8 * (B mod 2), 8 * (B / 2), 16, Item.Back (B));
               Sum := (Sum.X + Item.Back (B).X, Sum.Y + Item.Back (B).Y);
            end loop;
            Sum := (Mean_Of_Four (Sum.X), Mean_Of_Four (Sum.Y));
            Mix (2, 0, 0, 8, Sum);
            Mix (3, 0, 0, 8, Sum);
         end if;
         Write (F.Pool, Twin, Column, Row, Result);
         Write_Blocks (F.Pool, Twin, Column, Row, Item.MB);
      end Finish_Twin;

      procedure Finish (Index : Natural; Item : Macroblock; Its_Twin : Twin_Block) is
         Result : Prediction_Set;
         Column : constant Natural := Index mod Columns;
         Row    : constant Natural := Index / Columns;
      begin
         if not Item.Intra then
            Predict (F.Pool, F.References (Forward), Column, Row, Item.Movement (Forward), F.Style, Result);
            if Modes.Overlapped then
               Overlap (F, Index, Modes, Has_Twin, Result (1));
            end if;
            Write (F.Pool, F.Target, Column, Row, Result);
         end if;
         Write_Blocks (F.Pool, F.Target, Column, Row, Item);
         if Has_Twin then
            Finish_Twin (Index, Its_Twin);
         end if;
      end Finish;

      procedure Finish_Held is
      begin
         if Held.Waiting then
            Held.Waiting := False;
            Finish (Held.Index, Held.MB, Held.Second);
         end if;
      end Finish_Held;

      ------------------------------------------------------------------------------------------------------------
      --  Blocks.

      function Block_Quantizer (Block : Block_Number) return Quantizer is
        (if Block > 3 and then Modes.Fine_Quantizer then Chroma_Quantizers (F.Quantizer) else F.Quantizer);

      Style : constant Escape_Style := (if Header.Sized_Levels then Sized else Plain);

      --  The coefficients of a block that is not intra.
      procedure Read_Inter_Block (Levels : in out Level_Block) is
         Start : constant Bit_Source := S;
      begin
         Read_Events (S, Inter_Table, Style, Zigzag_Scan, 0, Levels, Valid);
         if not Valid and then Modes.Two_Tables then
            --  Codes that lead out of the block were meant for the other table.
            S := Start;
            Valid := True;
            Levels := [others => 0];
            Read_Events (S, Advanced_Table, Style, Zigzag_Scan, 0, Levels, Valid);
         end if;
      end Read_Inter_Block;

      procedure Read_Intra_Block (Block : Block_Number; Coded : Boolean) is
         Levels : Level_Block := [others => 0];
         DC     : constant Natural := Read (S, 8);
      begin
         if DC = 0 or else DC = 128 then
            Valid := False;
            return;
         end if;
         Levels (0) := (if DC = 255 then 128 else DC);
         if Coded then
            Read_Events (S, Inter_Table, Style, Zigzag_Scan, 1, Levels, Valid);
         end if;
         Scale_H263 (Levels, F.Quantizer, 8, MB.Blocks (Block));
      end Read_Intra_Block;

      --  How intra blocks are predicted (Annex I).
      type Intra_Prediction is (Only_DC, From_Above, From_Left);

      procedure Read_Advanced_Block (Index : Natural; Block : Block_Number; Coded : Boolean; Mode : Intra_Prediction) is
         Levels : Level_Block := [others => 0];
         Twice  : constant Positive := 2 * Block_Quantizer (Block);
         Result : Coefficient_Block renames MB.Blocks (Block);
         Edges  : Edge_Grid renames F.Pool.Edges.all;
         States : State_Grid renames F.Pool.Pool (F.Target).States.all;

         type Neighbour is record
            There : Boolean;
            Edge  : Block_Edge;
         end record;

         function Look (Right, Down : Integer; B : Block_Number) return Neighbour is
            Place : constant Integer := Index + Right + Down * Columns;
         begin
            if (Right = 0 and then Down = 0) or else (Near (F, Index, Right, Down) and then States (Place).Intra) then
               return (True, Edges (Place) (B));
            else
               return (False, (others => <>));
            end if;
         end Look;

         Above : constant Neighbour :=
           (case Block is
               when 0 | 1  => Look (0, -1, Block + 2),
               when 2 | 3  => Look (0, 0, Block - 2),
               when others => Look (0, -1, Block));
         Left  : constant Neighbour :=
           (case Block is
               when 0 | 2  => Look (-1, 0, Block + 1),
               when 1 | 3  => Look (0, 0, Block - 1),
               when others => Look (-1, 0, Block));
         DC    : Integer;
      begin
         if Coded then
            Read_Events
              (S, Advanced_Table, Style,
               (case Mode is
                   when Only_DC    => Zigzag_Scan,
                   when From_Above => Horizontal_Scan,
                   when From_Left  => Vertical_Scan),
               0, Levels, Valid);
         end if;
         for I in Levels'Range loop
            Result (I) := Clipped (Twice * Levels (I));
         end loop;
         case Mode is
            when Only_DC =>
               DC := (if Above.There and then Left.There then (Above.Edge.DC + Left.Edge.DC) / 2
                      elsif Above.There then Above.Edge.DC
                      elsif Left.There then Left.Edge.DC
                      else 1_024);
            when From_Above =>
               DC := (if Above.There then Above.Edge.DC else 1_024);
               if Above.There then
                  for K in Edge_Place loop
                     Result (K) := Clipped (Twice * Levels (K) + Above.Edge.Top (K));
                  end loop;
               end if;
            when From_Left =>
               DC := (if Left.There then Left.Edge.DC else 1_024);
               if Left.There then
                  for K in Edge_Place loop
                     Result (8 * K) := Clipped (Twice * Levels (8 * K) + Left.Edge.Left (K));
                  end loop;
               end if;
         end case;
         DC := DC + Twice * Levels (0);
         --  Odd values are safe against differences between transforms.
         DC := Integer'Max (0, Integer'Min (2_047, (if DC mod 2 = 0 then DC + 1 else DC)));
         Result (0) := Coefficient (DC);
         Edges (Index) (Block).DC := DC;
         for K in Edge_Place loop
            Edges (Index) (Block).Top (K) := Integer (Result (K));
            Edges (Index) (Block).Left (K) := Integer (Result (8 * K));
         end loop;
      end Read_Advanced_Block;

      ------------------------------------------------------------------------------------------------------------
      --  Macroblocks.

      procedure Read_Quantizer is
         Q     : constant Quantizer := F.Quantizer;
         Value : Natural;
      begin
         if not Modes.Fine_Quantizer then
            Change_Quantizer (F, Quantizer_Steps (Read (S, 2)));
         elsif Flag (S) then
            --  Table T.1.
            if Flag (S) then
               Change_Quantizer (F, (case Q is when 1 .. 10 => 1, when 11 .. 20 => 2, when 21 .. 28 => 3, when 29 => 2,
                                               when 30 => 1, when others => -5));
            else
               Change_Quantizer (F, (case Q is when 1 => 2, when 2 .. 10 => -1, when 11 .. 20 => -2,
                                               when others => -3));
            end if;
         else
            Value := Read (S, 5);
            if Value = 0 then
               Valid := False;
            else
               F.Quantizer := Value;
            end if;
         end if;
      end Read_Quantizer;

      --  MODB: how the twin is predicted and which of its elements follow (Tables 11 and M.1).
      procedure Read_Twin_Mode (Way : out Twin_Prediction; Has_Pattern, Has_Vector : out Boolean) is
         Ones : Natural := 0;
      begin
         Way := Both_Ways;
         Has_Pattern := False;
         Has_Vector := False;
         if not Flag (S) then
            return;
         end if;
         case Header.Twin is
            when No_Twin =>
               null;
            when Plain =>
               Has_Vector := True;
               Has_Pattern := Flag (S);
            when Plain_Intel =>
               Has_Pattern := Flag (S);
               Has_Vector := not Has_Pattern or else not Flag (S);
               --  Nobody described these codes. That a vector stands alone, from the reference, is what leaves the
               --  fewest edges in Intel's own files.
               Way := (if Has_Vector then From_Reference else Both_Ways);
            when Improved =>
               while Ones < 4 and then Flag (S) loop
                  Ones := Ones + 1;
               end loop;
               Way := (case Ones is when 0 => Both_Ways, when 1 | 2 => From_Reference, when others => From_Picture);
               Has_Pattern := Ones in 0 | 2 | 4;
               Has_Vector := Ones in 1 | 2;
         end case;
      end Read_Twin_Mode;

      --  The vectors of the twin from those of the macroblock (G.4), and Extra, the coded difference.
      procedure Derive_Twin (Vectors : Vector_List; Extra : Vector) is
         TRB : constant Integer := Header.Twin_Time;

         procedure Derive (MV, Difference : Integer; Ahead, Back : out Component) is
         begin
            Ahead := TRB * MV / Gap;
            if Difference = 0 then
               Back := (TRB - Gap) * MV / Gap;
            else
               Ahead := In_Range (Ahead, Difference, Modes.Long_Vectors);
               Back := Ahead - MV;
            end if;
         end Derive;
      begin
         Second.Ahead := (Shape => Quartered, others => <>);
         for B in Quarter loop
            Derive (Vectors (B).X, Extra.X, Second.Ahead.Vectors (B).X, Second.Back (B).X);
            Derive (Vectors (B).Y, Extra.Y, Second.Ahead.Vectors (B).Y, Second.Back (B).Y);
         end loop;
      end Derive_Twin;

      procedure Read_Macroblock (Index : Natural) is
         Symbol      : Natural;
         Kind        : Natural;
         Chroma      : Natural;
         Pattern     : Natural;
         Mode        : Intra_Prediction := Only_DC;
         Has_Pattern : Boolean := False;
         Has_Vector  : Boolean := False;
         Twin_Set    : Natural := 0;
         Item        : Motion;
         Extra       : Vector := Zero;
      begin
         MB.Used := [Forward => True, Backward => False];
         MB.Coded := [others => False];
         MB.Movement (Forward) := (others => <>);
         Second.Way := Both_Ways;
         Second.MB.Coded := [others => False];
         loop
            if Header.Intra then
               Read_Symbol (S, Intra_Type_Lookup, 9, Symbol, Valid);
               Kind := (if Symbol >= 4 then 3 else 1);
               exit when Symbol /= 8 or else not Valid;
            else
               if Flag (S) then
                  MB.Intra := False;
                  Note_Motion (F, Index, (others => <>), Skipped => True);
                  if Has_Twin then
                     Derive_Twin ([others => Zero], Zero);
                  end if;
                  Last_Ahead := Zero;
                  Valid := Valid and then not S.Overrun;
                  return;
               end if;
               Read_Symbol (S, Inter_Type_Lookup, 13, Symbol, Valid);
               --  Inter, intra, both with a quantizer, four vectors, stuffing, and four vectors with a quantizer.
               Kind := Symbol / 4;
               exit when Symbol /= 20 or else not Valid;
            end if;
            if S.Overrun then
               Valid := False;
            end if;
            exit when not Valid;
         end loop;
         if not Valid then
            return;
         end if;
         Chroma := Symbol mod 4;
         MB.Intra := Kind in 1 | 3;
         if MB.Intra and then Modes.Advanced_Intra and then Flag (S) then
            Mode := (if Flag (S) then From_Left else From_Above);
         end if;
         if Has_Twin then
            Read_Twin_Mode (Second.Way, Has_Pattern, Has_Vector);
            if Has_Pattern then
               Twin_Set := Read (S, 6);
            end if;
         end if;
         Read_Symbol (S, Pattern_Lookup, 6, Pattern, Valid);
         if not MB.Intra and then not (Modes.Two_Tables and then Chroma = 3) then
            Pattern := 15 - Pattern mod 16;
         end if;
         Pattern := 4 * Pattern + Chroma;
         if Kind in 2 | 3 | 6 then
            Read_Quantizer;
         end if;

         if not MB.Intra or else (Has_Twin and then (Header.Twin /= Improved or else Second.Way = Both_Ways)) then
            if Kind in 4 | 6 then
               Item.Shape := Quartered;
               for K in Quarter loop
                  Read_Motion_Vector
                    (S, Modes, Predicted_Vector (F, Index, K, Item.Vectors, Rules_H263), Item.Vectors (K), Valid);
               end loop;
            else
               Read_Motion_Vector
                 (S, Modes, Predicted_Vector (F, Index, 0, Item.Vectors, Rules_H263), Item.Vectors (0), Valid);
            end if;
         end if;
         if Has_Vector then
            if Header.Twin = Improved then
               Read_Motion_Vector (S, Modes, Last_Ahead, Extra, Valid);
            else
               Read_Difference (S, Extra, Valid);
            end if;
         end if;
         if Has_Twin then
            if Second.Way = Both_Ways then
               Derive_Twin (Representative (Item), (if Header.Twin = Improved then Zero else Extra));
            else
               Second.Ahead := (Shape => Whole, Vectors => [0 => Extra, others => Zero], others => <>);
            end if;
            Last_Ahead := (if Second.Way = From_Reference then Extra else Zero);
         end if;
         if not Valid then
            return;
         end if;

         if MB.Intra then
            Note_Intra (F, Index);
            --  In a frame with a twin the vector counts for the neighbours.
            F.Pool.Pool (F.Target).States (Index).Vectors := Representative (Item);
         else
            MB.Movement (Forward) := Item;
            Note_Motion (F, Index, Item);
         end if;
         for Block in Block_Number loop
            MB.Coded (Block) := MB.Intra or else Is_Set (Pattern, Block);
            if MB.Intra and then Modes.Advanced_Intra then
               Read_Advanced_Block (Index, Block, Is_Set (Pattern, Block), Mode);
            elsif MB.Intra then
               Read_Intra_Block (Block, Is_Set (Pattern, Block));
            elsif MB.Coded (Block) then
               declare
                  Levels : Level_Block := [others => 0];
               begin
                  Read_Inter_Block (Levels);
                  Scale_H263 (Levels, Block_Quantizer (Block), 0, MB.Blocks (Block));
               end;
            end if;
            exit when not Valid;
         end loop;
         for Block in Block_Number loop
            Second.MB.Coded (Block) := Is_Set (Twin_Set, Block);
            if Second.MB.Coded (Block) and then Valid then
               declare
                  Levels : Level_Block := [others => 0];
               begin
                  Read_Inter_Block (Levels);
                  Scale_H263
                    (Levels, Integer'Max (1, Integer'Min (31, Header.Twin_Scale * Block_Quantizer (Block) / 4)), 0,
                     Second.MB.Blocks (Block));
               end;
            end if;
         end loop;
         Valid := Valid and then not S.Overrun;
      end Read_Macroblock;

      ------------------------------------------------------------------------------------------------------------
      --  Groups of blocks and slices.

      Next       : Natural := 0;
      Count      : Natural := 0;
      --  The columns of a rectangular slice.
      Left_Side  : Natural := 0;
      Slice_Span : Positive := Columns;

      --  The bits of a macroblock address (Table K.2) and of a slice's width (Table K.3).
      Address_Bits : constant Positive :=
        (case Total - 1 is when 0 .. 47 => 6, when 48 .. 98 => 7, when 99 .. 395 => 9, when 396 .. 1_583 => 11,
                           when 1_584 .. 6_335 => 13, when others => 14);
      Width_Bits   : constant Positive :=
        (case Columns - 1 is when 0 .. 10 => 4, when 11 .. 21 => 5, when 22 .. 43 => 6, when others => 7);

      --  First is True for the slice after the picture header, which lacks some elements.
      procedure Read_Slice_Header (First : Boolean) is
         Q : Natural;
      begin
         Skip (S, 1);
         if not First and then Header.Multipoint then
            Skip (S, 4);
         end if;
         Next := Read (S, Address_Bits);
         if First then
            if Modes.Rectangular then
               Skip (S, 1);
            end if;
         else
            if Address_Bits > (if Header.Multipoint then 9 else 11) then
               Skip (S, 1);
            end if;
            Q := Read (S, 5);
            if Q = 0 then
               Valid := False;
               return;
            end if;
            F.Quantizer := Q;
         end if;
         Left_Side := 0;
         Slice_Span := Columns;
         if Next < Total and then Modes.Rectangular then
            Left_Side := Next mod Columns;
            Slice_Span := Read (S, Width_Bits) + 1;
            Valid := Valid and then Left_Side + Slice_Span <= Columns;
         end if;
         Skip (S, (if First then 1 else 3));
         F.Segment := F.Segment + 1;
      end Read_Slice_Header;

      --  A start code within the picture. S is at its zeros.
      procedure Read_Start is
         Number, Q : Natural;
      begin
         while not S.Overrun and then not Flag (S) loop
            null;
         end loop;
         if S.Overrun then
            Valid := False;
         elsif Modes.Slices then
            Read_Slice_Header (First => False);
         else
            Number := Read (S, 5);
            if Header.Multipoint then
               Skip (S, 2);
            end if;
            Skip (S, 2);
            Q := Read (S, 5);
            if Q = 0 or else Number * Group * Columns /= Next then
               Valid := False;
            else
               F.Quantizer := Q;
               F.Segment := F.Segment + 1;
            end if;
         end if;
      end Read_Start;
   begin
      Status := Ok;
      F.Quantizer := Header.Quantizer;
      Second.MB.Intra := False;
      Second.MB.Used := [Forward => True, Backward => False];
      Start_Picture (F);
      if Modes.Slices then
         Read_Slice_Header (First => True);
      end if;
      while Count < Total and then Valid loop
         if Count mod Columns = 0 then
            Work_Budget.Charge (Env.Work, Natural_64 (Columns) * (if Has_Twin then 768 else 384), Status);
            if Status /= Ok then
               return;
            end if;
         end if;
         if Count > 0 and then Peek (S, 16) = 0 then
            Finish_Held;
            Last_Ahead := Zero;
            Read_Start;
         end if;
         if not Valid or else Next >= Total or else F.Pool.Pool (F.Target).States (Next).Segment /= 0 then
            Valid := False;
            exit;
         end if;
         if Next mod Columns = Left_Side then
            Last_Ahead := Zero;
         end if;
         Read_Macroblock (Next);
         exit when not Valid;
         if Modes.Overlapped then
            Finish_Held;
            Held.Waiting := True;
            Held.Index := Next;
            Held.MB := MB;
            if Has_Twin then
               Held.Second := Second;
            end if;
         else
            Finish (Next, MB, Second);
         end if;
         Count := Count + 1;
         Next := Next + 1;
         if (Next - Left_Side) mod Columns = Slice_Span mod Columns then
            --  A row ends, of the picture or of the slice.
            Finish_Held;
            Next := Next + Columns - Slice_Span;
         end if;
      end loop;
      if not Valid then
         Videolib.Diagnostics.Add
           (Env.Diagnostics, Videolib.Diagnostics.Codec_Bad_Bitstream,
            Detail => "H.263: damaged at macroblock" & Natural'Image (Next));
         Status := Malformed;
         return;
      end if;
      if Modes.Filtered then
         Filter_Picture (F, Modes.Fine_Quantizer);
      end if;
   end Decode;

end Videolib.Internal.Codecs.H263_Pictures;
