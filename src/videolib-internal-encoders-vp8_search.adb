with Ada.Numerics.Elementary_Functions;
with Ada.Unchecked_Deallocation;
with Interfaces;
with Videolib.Internal.Codecs.VP8_Tables;
with Videolib.Internal.Encoders.Measures;
with Videolib.Internal.Sample_Filters;

package body Videolib.Internal.Encoders.VP8_Search is

   use Interfaces;
   use Videolib.Internal.Codecs.VP8_Tables;
   use type Worker_Pools.Pool_Access;

   subtype Pixels is Sample_Filters.Pixel_Array;

   procedure Free is new Ada.Unchecked_Deallocation (Pixels, Pixel_Access);

   function Build_Kernels return Motion.Kernel_Set is
      Result : Motion.Kernel_Set := [others => [others => 0]];
   begin
      for Phase in Result'Range loop
         for K in Filter_Taps'Range loop
            Result (Phase) (K + 1) := Sample_Filters.Tap (Six_Tap (Phase) (K));
         end loop;
      end loop;
      return Result;
   end Build_Kernels;

   The_Kernels : constant Motion.Kernel_Set := Build_Kernels;
   function Kernels return Motion.Kernel_Set is (The_Kernels);

   --  What subblock modes cost: in key pictures after those above and to the left.
   type Sub_Costs is array (Intra_Bmode) of Natural;
   type Key_Costs is array (Intra_Bmode, Intra_Bmode) of Sub_Costs;

   function Build_Key_Costs return Key_Costs is
      Result : Key_Costs;
      P      : Prob_List (0 .. 8);
   begin
      for A in Intra_Bmode loop
         for L in Intra_Bmode loop
            for N in Bmode_Node loop
               P (Natural (N)) := KF_Bmode_Probs (A, L, N);
            end loop;
            for Mode in Intra_Bmode loop
               Result (A, L) (Mode) := Leaf_Cost (Bmode_Tree, P, Intra_Bmode'Pos (Mode));
            end loop;
         end loop;
      end loop;
      return Result;
   end Build_Key_Costs;

   In_Key   : constant Key_Costs := Build_Key_Costs;
   In_Other : constant Sub_Costs :=
     [for Mode in Intra_Bmode => Leaf_Cost (Bmode_Tree, Default_Bmode_Probs, Intra_Bmode'Pos (Mode))];

   ---------------------------------------------------------------------------------------------------------------

   subtype Luma_Block is Pixels (0 .. 255);
   subtype Chroma_Block is Pixels (0 .. 63);
   type Chroma_Pair is array (Natural range 0 .. 1) of Chroma_Block;

   --  A way to code a macroblock.
   type Candidate is record
      M      : MB_Info;
      Levels : Macroblock_Levels;
      Flows  : Flow;
      Luma   : Luma_Block;
      Chroma : Chroma_Pair;
      J      : Integer_64 := Integer_64'Last;
   end record;

   procedure Take_Residue
     (S : Pixels; At_S : Natural; Stride_S : Positive; P : Pixels; At_P : Natural; Stride_P : Positive;
      R : out Block_Coeffs) is
   begin
      for Row in 0 .. 3 loop
         for Column in 0 .. 3 loop
            R (4 * Row + Column) :=
              Integer (S (At_S + Row * Stride_S + Column)) - Integer (P (At_P + Row * Stride_P + Column));
         end loop;
      end loop;
   end Take_Residue;

   --  Result := P and what the coefficients are.
   procedure Rebuild
     (P : Pixels; At_P : Natural; Stride_P : Positive; Coeffs : Block_Coeffs; Any : Boolean;
      Result : in out Pixels; At_R : Natural; Stride_R : Positive)
   is
      Residue : Block_Coeffs;
   begin
      if Any or else Coeffs (0) /= 0 then
         Inverse_DCT (Coeffs, Residue);
         for Row in 0 .. 3 loop
            for Column in 0 .. 3 loop
               Result (At_R + Row * Stride_R + Column) :=
                 Clamp_255 (Integer (P (At_P + Row * Stride_P + Column)) + Residue (4 * Row + Column));
            end loop;
         end loop;
      else
         Measures.Copy (P, At_P, Stride_P, 4, 4, Result, At_R, Stride_R);
      end if;
   end Rebuild;

   function To_Vector (V : Motion_Vector) return Motion.Vector is ((Integer_16 (V.Row), Integer_16 (V.Col)));
   function To_Vector (V : Motion.Vector) return Motion_Vector is ((Integer (V.Row), Integer (V.Col)));

   ---------------------------------------------------------------------------------------------------------------

   type Row_Job
     (P    : not null access Work_Picture;
      From : not null access constant Stills.Still;
      Last_Row : Natural) is limited new Worker_Pools.Job with
   record
      How      : Effort := Normal;
      Lambda   : Natural := 1;          --  16 times what a bit is worth in transformed differences
      Square   : Integer_64 := 1;       --  16 times what it is worth in squared differences
      Position : Worker_Pools.Progress (Last_Row);
   end record;

   overriding procedure Run (Item : in out Row_Job; Part : Natural);

   overriding procedure Run (Item : in out Row_Job; Part : Natural) is
      P      : Work_Picture renames Item.P.all;
      Grid   : MB_Grid renames P.Grid.all;
      Source : Stills.Plane_Set renames Item.From.Planes;
      Wide   : constant Positive := Item.From.Wide;
      C_Wide : constant Positive := Wide / 2;
      Y_0    : constant Natural := 16 * Part;
      Lambda : Natural renames Item.Lambda;
      Square : Integer_64 renames Item.Square;
      Tokens : constant Integer_64 := Integer_64'Max (1, Item.Square * 5 / 8);    --  bits of levels, valued less

      Col, X_0            : Natural := 0;
      At_Luma, At_Chroma  : Natural := 0;     --  in Source
      Best, This          : Candidate;
      Around              : Surroundings;

      --  Predictions.
      Luma                : Luma_Block;
      Chroma              : Chroma_Pair;
      Scratch             : Plane :=
        (Data => new Pixels'(0 .. 255 => 0), Width => 16, Height => 16);

      --  Intra chroma is chosen once.
      Chroma_Known  : Boolean := False;
      Chroma_Intra  : Chroma_Pair;
      Chroma_Mode   : Intra_Mode := DC_Pred;

      function Weight (Bits : Natural) return Natural is (Natural (Integer_64 (Lambda) * Integer_64 (Bits) / 256));

      ------------------------------------------------------------------------------------------------------------
      --  Coding what is left after prediction.

      procedure Code
        (Input : Block_Coeffs; Block : Block_Index; Kind : Block_Type; Factors : Factor_Pair; Intra : Boolean;
         C : in out Candidate; Bits : in out Natural; Back : out Block_Coeffs)
      is
         Place : constant Block_Place := Place_Of (Block);
         Cost  : Natural;
         Ending : End_Position;
      begin
         Quantise
           (Input, Kind, Context (C.Flows.Below (Place.Above) + C.Flows.Right (Place.Left)), Factors, P.Tokens,
            Tokens, True, (if Intra then 150 else 176), C.Levels.Levels (Block), Ending, Back, Cost);
         C.Levels.Ends (Block) := Ending;
         C.Flows.Below (Place.Above) := Boolean'Pos (Ending > 0);
         C.Flows.Right (Place.Left) := Boolean'Pos (Ending > 0);
         Bits := Bits + Cost;
      end Code;

      procedure Code_Chroma (Prediction : Chroma_Pair; Intra : Boolean; C : in out Candidate; Bits : in out Natural)
      is
         R, F, Back : Block_Coeffs;
         Offset     : Natural;
         Block      : Block_Index;
      begin
         for K in 0 .. 1 loop
            for B in 0 .. 3 loop
               Block := 16 + 4 * K + B;
               Offset := 32 * (B / 2) + 4 * (B mod 2);
               Take_Residue (Source (K + 1).all, At_Chroma + 4 * (B / 2) * C_Wide + 4 * (B mod 2), C_Wide,
                             Prediction (K), Offset, 8, R);
               Forward_DCT (R, F);
               Code (F, Block, 2, P.Factors.UV, Intra, C, Bits, Back);
               Rebuild (Prediction (K), Offset, 8, Back, C.Levels.Ends (Block) > 0, C.Chroma (K), Offset, 8);
            end loop;
         end loop;
      end Code_Chroma;

      function Chroma_Squares (C : Chroma_Pair) return Natural is
        (Measures.Squares (Source (1).all, At_Chroma, C_Wide, C (0), 0, 8, 8, 8)
         + Measures.Squares (Source (2).all, At_Chroma, C_Wide, C (1), 0, 8, 8, 8));

      procedure Begin_Flows (C : in out Candidate) is
      begin
         C.Flows := (Below => P.Flows (Part - 1, Col).Below, Right => P.Flows (Part, Col - 1).Right);
      end Begin_Flows;

      --  Nothing is coded but the prediction.
      procedure Leave_Out (C : in out Candidate; Has_Second : Boolean) is
         Before : constant Flow := (P.Flows (Part - 1, Col).Below, P.Flows (Part, Col - 1).Right);
      begin
         C.Levels.Ends := [others => 0];
         C.Flows := (others => [others => 0]);
         if not Has_Second then
            C.Flows.Below (8) := Before.Below (8);
            C.Flows.Right (8) := Before.Right (8);
         end if;
         C.M.Skip := True;
         C.M.Coded := False;
      end Leave_Out;

      procedure Compare_With_Best is
      begin
         if This.J < Best.J then
            Best := This;
         end if;
      end Compare_With_Best;

      --  Code This, whose M is set, from a prediction of the whole macroblock. Bits are those of the modes.
      procedure Finish (Y : Luma_Block; UV : Chroma_Pair; Mode_Bits : Natural) is
         Has_Second : constant Boolean := This.M.Y_Mode /= Split_MV;
         Intra      : constant Boolean := This.M.Ref = 0;
         R, F       : Block_Coeffs;
         Firsts     : Block_Coeffs := [others => 0];
         Seconds    : Block_Coeffs;
         Blocks     : array (0 .. 15) of Block_Coeffs;
         Bits       : Natural := Mode_Bits + P.Skips (False);
         Error      : Natural;
         Bare       : Integer_64;
      begin
         Begin_Flows (This);
         for B in 0 .. 15 loop
            Take_Residue (Source (0).all, At_Luma + 4 * (B / 4) * Wide + 4 * (B mod 4), Wide,
                          Y, 64 * (B / 4) + 4 * (B mod 4), 16, R);
            Forward_DCT (R, Blocks (B));
            Firsts (B) := Blocks (B) (0);
         end loop;
         if Has_Second then
            Forward_WHT (Firsts, Seconds);
            Code (Seconds, Second_Order, 1, P.Factors.Y2, Intra, This, Bits, F);
            Inverse_WHT (F, Firsts);
         else
            This.Levels.Ends (Second_Order) := 0;
         end if;
         for B in 0 .. 15 loop
            Code (Blocks (B), B, Kind_Of (B, Has_Second), P.Factors.Y1, Intra, This, Bits, F);
            if Has_Second then
               F (0) := Firsts (B);
            end if;
            Rebuild (Y, 64 * (B / 4) + 4 * (B mod 4), 16, F, This.Levels.Ends (B) > 0,
                     This.Luma, 64 * (B / 4) + 4 * (B mod 4), 16);
         end loop;
         Code_Chroma (UV, Intra, This, Bits);
         This.M.Coded := (for some E of This.Levels.Ends => E > 0);
         This.M.Skip := not This.M.Coded;
         if This.M.Coded then
            Error := Measures.Squares (Source (0).all, At_Luma, Wide, This.Luma, 0, 16, 16, 16)
              + Chroma_Squares (This.Chroma);
            This.J := Integer_64 (Error) * 4_096 + Square * Integer_64 (Bits);
         else
            This.J := Integer_64'Last;
         end if;
         Error := Measures.Squares (Source (0).all, At_Luma, Wide, Y, 0, 16, 16, 16) + Chroma_Squares (UV);
         Bare := Integer_64 (Error) * 4_096 + Square * Integer_64 (Mode_Bits + P.Skips (True));
         if Bare <= This.J then
            Leave_Out (This, Has_Second);
            This.Luma := Y;
            This.Chroma := UV;
            This.J := Bare;
         end if;
         Compare_With_Best;
      end Finish;

      ------------------------------------------------------------------------------------------------------------
      --  Intra prediction.

      function Whole_To_Sub (M : Intra_Mode) return Intra_Bmode is
        (case M is when V_Pred => B_VE, when H_Pred => B_HE, when TM_Pred => B_TM, when others => B_DC);

      procedure Choose_Chroma is
         Above  : array (0 .. 1) of Edge_Row;
         Beside : array (0 .. 1) of Edge_Column;
         Sum    : Natural;
         Least  : Natural := Natural'Last;
         Trial  : Chroma_Pair;
      begin
         if Chroma_Known then
            return;
         end if;
         Chroma_Known := True;
         for K in 0 .. 1 loop
            Edges (P.Planes (Plane_Index (K + 2)), 8 * Col, 8 * Part, 8, Part = 0, Col = 0, Col = P.Cols - 1,
                   Above (K), Beside (K));
         end loop;
         for Mode in Intra_Mode range DC_Pred .. TM_Pred loop
            Sum := Weight (P.UV_Modes (Mode));
            for K in 0 .. 1 loop
               Predict_Block (Scratch, 0, 0, 8, Mode, Part = 0, Col = 0, Above (K), Beside (K));
               Measures.Copy (Scratch.Data.all, 0, 16, 8, 8, Trial (K), 0, 8);
               Sum := Sum + 16 * Measures.Transformed
                 (Source (K + 1).all, At_Chroma, C_Wide, Trial (K), 0, 8, 8, 8);
            end loop;
            if Sum < Least then
               Least := Sum;
               Chroma_Mode := Mode;
               Chroma_Intra := Trial;
            end if;
         end loop;
      end Choose_Chroma;

      --  @param Above, Beside The edges of the luma block.
      --  @param Limit What it may cost before anything is coded.
      procedure Try_Whole (Above : Edge_Row; Beside : Edge_Column; Limit : Natural; Cost : out Natural) is
         Second, Least : Natural := Natural'Last;
         First_Mode, Second_Mode : Intra_Mode := DC_Pred;
         Sum : Natural;

         procedure Try (Mode : Intra_Mode) is
         begin
            Choose_Chroma;                       --  uses Scratch too
            Predict_Block (Scratch, 0, 0, 16, Mode, Part = 0, Col = 0, Above, Beside);
            This.M := (Y_Mode => Mode, UV_Mode => Chroma_Mode, Ref => 0, MV => (0, 0),
                       Bmodes => [others => Whole_To_Sub (Mode)], others => <>);
            Finish (Scratch.Data.all, Chroma_Intra,
                    P.Choices (0) + P.Y_Modes (Mode) + P.UV_Modes (Chroma_Mode));
         end Try;
      begin
         for Mode in Intra_Mode range DC_Pred .. TM_Pred loop
            Predict_Block (Scratch, 0, 0, 16, Mode, Part = 0, Col = 0, Above, Beside);
            Sum := 16 * Measures.Transformed (Source (0).all, At_Luma, Wide, Scratch.Data.all, 0, 16, 16, 16)
              + Weight (P.Y_Modes (Mode) + P.Choices (0));
            if Sum < Least then
               Second := Least;
               Second_Mode := First_Mode;
               Least := Sum;
               First_Mode := Mode;
            elsif Sum < Second then
               Second := Sum;
               Second_Mode := Mode;
            end if;
         end loop;
         Cost := Least;
         if Least < Limit then
            Try (First_Mode);
            if Item.How = Encoders.Best or else (Item.How = Normal and then Second < Least + Least / 16) then
               Try (Second_Mode);
            end if;
         end if;
      end Try_Whole;

      --  Every subblock with its own mode.
      procedure Try_Subblocks (Above : Edge_Row; Beside : Edge_Column) is
         Most : constant Positive := (case Item.How is when Fast => 1, when Normal => 2, when Encoders.Best => 4);
         type Ranked is record
            Cost : Natural := Natural'Last;
            Mode : Intra_Bmode := B_DC;
         end record;
         Ranks    : array (1 .. 4) of Ranked;
         Guess    : array (Intra_Bmode) of Pixels (0 .. 15);
         A        : Sub_Above;
         L        : Sub_Left;
         S        : Sub_Block;
         R, F     : Block_Coeffs;
         Back     : Block_Coeffs;
         Bits     : Natural := P.Choices (0) + P.Y_Modes (B_Pred) + P.Skips (False);
         Sum      : Integer_64;
         Total    : Integer_64 := 0;          --  of the squares and tokens of the subblocks

         function Mode_Above (B : Natural) return Intra_Bmode is
           (if B >= 4 then This.M.Bmodes (B - 4) else Grid (Part - 1, Col).Bmodes (B + 12));
         function Mode_Left (B : Natural) return Intra_Bmode is
           (if B mod 4 /= 0 then This.M.Bmodes (B - 1) else Grid (Part, Col - 1).Bmodes (B + 3));
      begin
         This.M := (Y_Mode => B_Pred, Ref => 0, MV => (0, 0), others => <>);
         This.Levels.Ends (Second_Order) := 0;
         Begin_Flows (This);
         for B in 0 .. 15 loop
            declare
               I      : constant Natural := B / 4;
               J      : constant Natural := B mod 4;
               At_S   : constant Natural := At_Luma + 4 * I * Wide + 4 * J;
               At_R   : constant Natural := 64 * I + 4 * J;
               Costs  : constant Sub_Costs := (if P.Key then In_Key (Mode_Above (B), Mode_Left (B)) else In_Other);
               Place  : constant Block_Place := Place_Of (B);
               Start  : constant Context := Context (This.Flows.Below (Place.Above) + This.Flows.Right (Place.Left));
               Least  : Integer_64 := Integer_64'Last;
               Cost   : Natural;
               Levels : Level_List;
               Ending : End_Position;
               Block  : Pixels (0 .. 15);
            begin
               for K in A'Range loop
                  declare
                     C : constant Integer := 4 * J + K;
                  begin
                     A (K) :=
                       (if I = 0 or else C > 15 then Above (C)
                        elsif C = -1 then Beside (4 * I - 1)
                        else Integer (This.Luma (At_R - 16 + K)));
                  end;
               end loop;
               for K in L'Range loop
                  L (K) := (if J = 0 then Beside (4 * I + K) else Integer (This.Luma (At_R + 16 * K - 1)));
               end loop;
               Ranks := [others => <>];
               for Mode in Intra_Bmode loop
                  Predict_Subblock (Mode, A, L, S);
                  for K in 0 .. 15 loop
                     Guess (Mode) (K) := Unsigned_8 (S (K / 4, K mod 4));
                  end loop;
                  Cost := 16 * Measures.Transformed (Source (0).all, At_S, Wide, Guess (Mode), 0, 4, 4, 4)
                    + Weight (Costs (Mode));
                  for K in 1 .. Most loop
                     if Cost < Ranks (K).Cost then
                        for N in reverse K + 1 .. Most loop
                           Ranks (N) := Ranks (N - 1);
                        end loop;
                        Ranks (K) := (Cost, Mode);
                        exit;
                     end if;
                  end loop;
               end loop;
               for K in 1 .. Most loop
                  exit when Ranks (K).Cost > Ranks (1).Cost + Ranks (1).Cost / 4 + Lambda;
                  Take_Residue (Source (0).all, At_S, Wide, Guess (Ranks (K).Mode), 0, 4, R);
                  Forward_DCT (R, F);
                  Quantise (F, 3, Start, P.Factors.Y1, P.Tokens, Tokens, True, 150, Levels, Ending, Back, Cost);
                  Rebuild (Guess (Ranks (K).Mode), 0, 4, Back, Ending > 0, Block, 0, 4);
                  Sum := Integer_64 (Measures.Squares (Source (0).all, At_S, Wide, Block, 0, 4, 4, 4)) * 4_096
                    + Square * Integer_64 (Cost + Costs (Ranks (K).Mode));
                  if Sum < Least then
                     Least := Sum;
                     This.M.Bmodes (B) := Ranks (K).Mode;
                     This.Levels.Levels (B) := Levels;
                     This.Levels.Ends (B) := Ending;
                     Measures.Copy (Block, 0, 4, 4, 4, This.Luma, At_R, 16);
                  end if;
               end loop;
               This.Flows.Below (Place.Above) := Boolean'Pos (This.Levels.Ends (B) > 0);
               This.Flows.Right (Place.Left) := Boolean'Pos (This.Levels.Ends (B) > 0);
               Total := Total + Least;
               if Total + Square * Integer_64 (Bits) >= Best.J then
                  return;
               end if;
            end;
         end loop;
         Choose_Chroma;
         This.M.UV_Mode := Chroma_Mode;
         Bits := Bits + P.UV_Modes (Chroma_Mode);
         Code_Chroma (Chroma_Intra, True, This, Bits);
         This.M.Coded := (for some E of This.Levels.Ends => E > 0);
         This.M.Skip := False;
         if not This.M.Coded then
            Leave_Out (This, False);
         end if;
         This.J := Total + Integer_64 (Chroma_Squares (This.Chroma)) * 4_096 + Square * Integer_64 (Bits);
         Compare_With_Best;
      end Try_Subblocks;

      procedure Try_Intra (Limit : Natural) is
         Above  : Edge_Row;
         Beside : Edge_Column;
         Cost   : Natural;
      begin
         Edges (P.Planes (1), X_0, Y_0, 16, Part = 0, Col = 0, Col = P.Cols - 1, Above, Beside);
         Try_Whole (Above, Beside, Limit, Cost);
         if not P.Plain and then Cost > 8 * Lambda
           and then (P.Key or else (Item.How /= Fast and then Cost / 2 < Limit) or else Cost < Limit)
         then
            Try_Subblocks (Above, Beside);
         end if;
      end Try_Intra;

      ------------------------------------------------------------------------------------------------------------
      --  Inter prediction.

      Fetched : Pixels (0 .. 255);

      function Fits (R : Reference_Access; X, Y : Natural; V : Motion_Vector; W, H : Positive) return Boolean is
        (Motion.Usable (R (1), X, Y, V.Row, V.Col, W, H));

      --  What a vector costs for a part of the macroblock that begins at (X, Y) of it.
      function Cost_Of
        (R : Reference_Access; X, Y : Natural; V : Motion_Vector; W, H : Positive; Bits : Natural) return Natural is
      begin
         Motion.Fetch (R (1), X_0 + X, Y_0 + Y, To_Vector (V), W, H, The_Kernels, Fetched, 0, 16);
         return Weight (Bits)
           + 16 * Measures.Transformed
                    (Source (0).all, At_Luma + Y * Wide + X, Wide, Fetched, 0, 16, W, H);
      end Cost_Of;

      --  An own vector relative to Around.Best.
      procedure Seek
        (R : Reference_Access; X, Y : Natural; W, H : Positive; Near : Motion.Vector_List; Bits : Natural;
         Wide_Range : Boolean; V : out Motion_Vector; Cost : out Natural)
      is
         Found : Motion.Vector;
      begin
         Motion.Search
           (Source (0).all, At_Luma + Y * Wide + X, Wide, R (1), X_0 + X, Y_0 + Y, W, H, The_Kernels, P.Vectors,
            (How => Item.How, Step => 2, Lambda => Lambda, Wide => Wide_Range, others => <>),
            To_Vector (Around.Best), Near,
            Found, Cost);
         V := To_Vector (Found);
         if Cost < Natural'Last then
            Cost := Cost + Weight (Bits);
         end if;
      end Seek;

      procedure Predict_Chroma (R : Reference_Access; M : MB_Info) is
         function Half (V : Integer) return Integer is (if V >= 0 then (V + 1) / 2 else (V - 1) / 2);
      begin
         if M.Y_Mode = Split_MV then
            for B in 0 .. 3 loop
               declare
                  K  : constant Natural := 2 * (B mod 2) + 8 * (B / 2);
                  SR : constant Integer := M.MVs (K).Row + M.MVs (K + 1).Row + M.MVs (K + 4).Row + M.MVs (K + 5).Row;
                  SC : constant Integer := M.MVs (K).Col + M.MVs (K + 1).Col + M.MVs (K + 4).Col + M.MVs (K + 5).Col;
                  V  : constant Motion_Vector :=
                    ((if SR < 0 then SR - 4 else SR + 4) / 8, (if SC < 0 then SC - 4 else SC + 4) / 8);
               begin
                  for Q in 0 .. 1 loop
                     Motion.Fetch
                       (R (Plane_Index (Q + 2)), X_0 / 2 + 4 * (B mod 2), Y_0 / 2 + 4 * (B / 2), To_Vector (V), 4, 4,
                        The_Kernels, Chroma (Q), 32 * (B / 2) + 4 * (B mod 2), 8);
                  end loop;
               end;
            end loop;
         else
            for Q in 0 .. 1 loop
               Motion.Fetch
                 (R (Plane_Index (Q + 2)), X_0 / 2, Y_0 / 2,
                  To_Vector (Motion_Vector'(Half (M.MV.Row), Half (M.MV.Col))), 8, 8, The_Kernels, Chroma (Q), 0, 8);
            end loop;
         end if;
      end Predict_Chroma;

      type Whole_Choice is record
         Cost : Natural := Natural'Last;
         Ref  : Reference := 1;
         Mode : MB_Mode := Zero_MV;
         V    : Motion_Vector;
         Bits : Natural := 0;
      end record;

      procedure Try_Whole (C : Whole_Choice) is
         R : constant Reference_Access := P.References (C.Ref);
      begin
         This.M := (Y_Mode => C.Mode, UV_Mode => C.Mode, Ref => C.Ref, MV => C.V, others => <>);
         Motion.Fetch (R (1), X_0, Y_0, To_Vector (C.V), 16, 16, The_Kernels, Luma, 0, 16);
         Predict_Chroma (R, This.M);
         Finish (Luma, Chroma, C.Bits);
      end Try_Whole;

      function Partition_Width (Partition : Natural) return Positive is
        (case Partition is when 0 => 16, when 1 | 2 => 8, when others => 4);
      function Partition_Height (Partition : Natural) return Positive is
        (case Partition is when 0 | 2 => 8, when 1 => 16, when others => 4);

      type Split_Choice is record
         Cost      : Natural := Natural'Last;
         M         : MB_Info;
         Partition : Natural := 0;
         Bits      : Natural := 0;
      end record;

      --  Vectors for the parts of the macroblock, while they cost less than Bound.
      procedure Seek_Parts
        (Partition : Natural; Ref : Reference; Guess : Motion_Vector; Bound : Natural; C : in out Split_Choice)
      is
         R     : constant Reference_Access := P.References (Ref);
         W     : constant Positive := Partition_Width (Partition);
         H     : constant Positive := Partition_Height (Partition);
         M     : MB_Info := (Y_Mode => Split_MV, UV_Mode => Split_MV, Ref => Ref, others => <>);
         Bits  : Natural :=
           P.Choices (Ref) + Leaf_Cost (MV_Ref_Tree, Around.Probs, Leaf_Of (Split_MV))
           + Leaf_Cost (Split_Tree, Split_Probs, Partition);
         Total : Natural := Weight (Bits);
         Left, Above, V, Chosen : Motion_Vector;
         Probs : Prob_List (0 .. 2);
         K, X, Y : Natural;
         Cost, Least, These, Its_Bits : Natural;
      begin
         for J in 0 .. Partition_Parts (Partition) - 1 loop
            K := First_Of (Partition, J);
            X := 4 * (K mod 4);
            Y := 4 * (K / 4);
            Look_Around (Grid, Part, Col, K, M, Left, Above, Probs);
            Seek (R, X, Y, W, H, [To_Vector (Guess), To_Vector (Left), To_Vector (Above)],
                  Leaf_Cost (Sub_MV_Tree, Probs, 3), False, Chosen, Least);
            Its_Bits := 0;
            if Least < Natural'Last then
               Its_Bits := Leaf_Cost (Sub_MV_Tree, Probs, 3)
                 + P.Vectors (0, (Chosen.Row - Around.Best.Row) / 2)
                 + P.Vectors (1, (Chosen.Col - Around.Best.Col) / 2);
            end if;
            for Leaf in 0 .. 2 loop
               V := (case Leaf is when 0 => Left, when 1 => Above, when others => (0, 0));
               if Leaf = Sub_Leaf (V, Left, Above) and then Fits (R, X_0 + X, Y_0 + Y, V, W, H) then
                  These := Leaf_Cost (Sub_MV_Tree, Probs, Leaf);
                  Cost := Cost_Of (R, X, Y, V, W, H, These);
                  if Cost <= Least then
                     Least := Cost;
                     Chosen := V;
                     Its_Bits := These;
                  end if;
               end if;
            end loop;
            if Least = Natural'Last or else Total + Least >= Bound then
               return;
            end if;
            Total := Total + Least;
            Bits := Bits + Its_Bits;
            for B in K .. 15 loop
               if Partitions_Of (Partition, B) = J then
                  M.MVs (B) := Chosen;
               end if;
            end loop;
         end loop;
         if Total < C.Cost then
            M.MV := M.MVs (15);
            C := (Total, M, Partition, Bits);
         end if;
      end Seek_Parts;

      procedure Try_Split (C : Split_Choice) is
         R : constant Reference_Access := P.References (C.M.Ref);
         W : constant Positive := Partition_Width (C.Partition);
         H : constant Positive := Partition_Height (C.Partition);
         K : Natural;
      begin
         This.M := C.M;
         for J in 0 .. Partition_Parts (C.Partition) - 1 loop
            K := First_Of (C.Partition, J);
            Motion.Fetch (R (1), X_0 + 4 * (K mod 4), Y_0 + 4 * (K / 4), To_Vector (C.M.MVs (K)), W, H, The_Kernels,
                          Luma, 64 * (K / 4) + 4 * (K mod 4), 16);
         end loop;
         Predict_Chroma (R, C.M);
         Finish (Luma, Chroma, C.Bits);
      end Try_Split;

      procedure Choose_Inter is
         First, Second : Whole_Choice;

         procedure Offer (C : Whole_Choice) is
         begin
            if C.Cost < First.Cost then
               if C.Ref /= First.Ref or else C.V /= First.V then
                  Second := First;
               end if;
               First := C;
            elsif C.Cost < Second.Cost and then (C.Ref /= First.Ref or else C.V /= First.V) then
               Second := C;
            end if;
         end Offer;

         procedure Offer_Known (Ref : Reference; Mode : MB_Mode; V : Motion_Vector) is
            Bits : constant Natural :=
              P.Choices (Ref) + Leaf_Cost (MV_Ref_Tree, Around.Probs, Leaf_Of (Mode));
         begin
            if Mode = Zero_MV or else V /= (0, 0) then
               Offer ((Cost_Of (P.References (Ref), 0, 0, V, 16, 16, Bits), Ref, Mode, V, Bits));
            end if;
         end Offer_Known;

         --  Vectors of neighbours, some of the last picture.
         Near : Motion.Vector_List (1 .. 6);

         Least : Natural;
         Split : Split_Choice;
      begin
         Around := Look_Around (Grid, Part, Col);
         for Ref in P.References'Range loop
            if P.References (Ref) /= null then
               Offer_Known (Ref, Zero_MV, (0, 0));
               if Around.Nearest /= (0, 0) then
                  Offer_Known (Ref, Nearest_MV, Around.Nearest);
               end if;
               if Around.Near /= Around.Nearest then
                  Offer_Known (Ref, Near_MV, Around.Near);
               end if;
            end if;
         end loop;
         --  Where nothing needs to be coded there is no use in going on.
         if First.Cost < 48 * Lambda then
            Try_Whole (First);
            if Best.M.Skip and then Item.How /= Encoders.Best then
               return;
            end if;
         end if;
         Near := [To_Vector (Grid (Part, Col).MV), To_Vector (Grid (Part - 1, Col).MV),
                  To_Vector (Grid (Part, Col - 1).MV), To_Vector (First.V),
                  (if Col < P.Cols - 1 then To_Vector (Grid (Part, Col + 1).MV) else (0, 0)),
                  (if Part < P.Rows - 1 then To_Vector (Grid (Part + 1, Col).MV) else (0, 0))];
         for Ref in P.References'Range loop
            --  The others keep the vectors known already.
            if P.References (Ref) /= null
              and then Ref <= (case Item.How is when Fast => 1, when Normal => 2, when Encoders.Best => 3)
            then
               declare
                  C    : Whole_Choice := (Ref => Ref, Mode => New_MV, others => <>);
                  Mode : constant Natural :=
                    P.Choices (Ref) + Leaf_Cost (MV_Ref_Tree, Around.Probs, Leaf_Of (New_MV));
               begin
                  Seek (P.References (Ref), 0, 0, 16, 16, Near, Mode, True, C.V, C.Cost);
                  if C.Cost < Natural'Last then
                     C.Bits := Mode + P.Vectors (0, (C.V.Row - Around.Best.Row) / 2)
                       + P.Vectors (1, (C.V.Col - Around.Best.Col) / 2);
                     Offer (C);
                     Near (4) := To_Vector (First.V);
                  end if;
               end;
            end if;
         end loop;
         Least := First.Cost;
         if not P.Plain and then First.Cost > (if Item.How = Fast then 80 else 20) * Lambda then
            Seek_Parts (2, First.Ref, First.V, Least + Least / 16, Split);
            if Item.How = Encoders.Best or else Split.Cost < Natural'Last then
               Seek_Parts (0, First.Ref, First.V, Natural'Min (Split.Cost, Least + Least / 16), Split);
               Seek_Parts (1, First.Ref, First.V, Natural'Min (Split.Cost, Least + Least / 16), Split);
            end if;
            if (Item.How = Encoders.Best and then Split.Cost < Natural'Last)
              or else (Item.How = Normal and then Split.Partition = 2 and then Split.Cost < Least)
            then
               Seek_Parts (3, First.Ref, First.V, Split.Cost, Split);
            end if;
         end if;
         if Best.J = Integer_64'Last or else Best.M.MV /= First.V or else Best.M.Ref /= First.Ref then
            if Item.How /= Fast or else First.Cost <= Split.Cost then
               Try_Whole (First);
            end if;
         end if;
         if Split.Cost < Natural'Last and then (Item.How /= Fast or else Split.Cost < First.Cost) then
            Try_Split (Split);
         end if;
         if Second.Cost < Natural'Last
           and then (Item.How = Encoders.Best
                     or else (Item.How = Normal and then Second.Cost < First.Cost + First.Cost / 32))
         then
            Try_Whole (Second);
         end if;
         Least := Natural'Min (Least, Split.Cost);
         if Least > 40 * Lambda then
            Try_Intra (if Item.How = Fast then Least else Least + Least / 4);
         end if;
      end Choose_Inter;

      ------------------------------------------------------------------------------------------------------------

      Above : Natural := 0;
   begin
      for Column in 0 .. P.Cols - 1 loop
         if Part > 0 and then Above < Natural'Min (Column + 2, P.Cols) then
            Worker_Pools.Wait (Item.Position, Part - 1, Natural'Min (Column + 2, P.Cols), Above);
         end if;
         Col := Column;
         X_0 := 16 * Column;
         At_Luma := Y_0 * Wide + X_0;
         At_Chroma := (Y_0 / 2) * C_Wide + X_0 / 2;
         Chroma_Known := False;
         Best.J := Integer_64'Last;
         if P.Key then
            Try_Intra (Natural'Last);
         else
            Choose_Inter;
         end if;
         Grid (Part, Col) := Best.M;
         P.Flows (Part, Col) := Best.Flows;
         P.Levels (Part, Col) := Best.Levels;
         Measures.Copy (Best.Luma, 0, 16, 16, 16, P.Planes (1).Data.all, Y_0 * P.Planes (1).Width + X_0,
                        P.Planes (1).Width);
         for K in 0 .. 1 loop
            declare
               Q : Plane renames P.Planes (Plane_Index (K + 2));
            begin
               Measures.Copy (Best.Chroma (K), 0, 8, 8, 8, Q.Data.all, Y_0 / 2 * Q.Width + X_0 / 2, Q.Width);
            end;
         end loop;
         Worker_Pools.Publish (Item.Position, Part, Column + 1);
      end loop;
      Free (Scratch.Data);
   exception
      when others =>
         Free (Scratch.Data);
         Worker_Pools.Publish (Item.Position, Part, P.Cols);
         raise;
   end Run;

   procedure Analyse
     (P    : aliased in out Work_Picture;
      From : aliased Stills.Still;
      How  : Effort;
      Pool : Worker_Pools.Pool_Access)
   is
      Work   : aliased Row_Job (P'Unchecked_Access, From'Unchecked_Access, P.Rows - 1);
      Square : constant Float := 0.09 * Float (P.Step) ** 2;
   begin
      Work.How := How;
      Work.Square := Integer_64'Max (1, Integer_64 (16.0 * Square));
      Work.Lambda := Natural'Max (1, Natural (16.0 * Ada.Numerics.Elementary_Functions.Sqrt (Square)));
      if Pool = null then
         for Part in 0 .. P.Rows - 1 loop
            Work.Run (Part);
         end loop;
      else
         Worker_Pools.Execute (Pool.all, Work, P.Rows);
      end if;
   end Analyse;

end Videolib.Internal.Encoders.VP8_Search;
