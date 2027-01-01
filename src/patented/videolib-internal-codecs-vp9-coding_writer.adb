with Ada.Unchecked_Deallocation;
with Interfaces;
with Videolib.Internal.Codecs.VP9.Adaptation;
with Videolib.Internal.Codecs.VP9.Coding_Blocks;
with Videolib.Internal.Codecs.VP9.Shared;
with Videolib.Internal.Codecs.VP9_Transforms;

package body Videolib.Internal.Codecs.VP9.Coding_Writer is

   use Interfaces;
   use Coding_Blocks;
   use Coding_Blocks.Bool_Writing;
   use Coding_Work;
   use VP9.Adaptation;
   use VP9.Shared;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Worker_Pools.Pool_Access;

   ---------------------------------------------------------------------------------------------------------------
   --  Trees: the nodes and bits to a leaf.

   type Step is record
      Node  : Natural range 0 .. 15 := 0;       --  its probability
      Value : Bin := 0;
   end record;
   type Step_List is array (Positive range 1 .. 9) of Step;
   type Path is record
      Length : Natural range 0 .. 9 := 0;
      Steps  : Step_List;
   end record;
   type Path_List is array (Natural range 0 .. 13) of Path;

   function Paths_Of (T : Tree) return Path_List is
      Result : Path_List;

      procedure Go (Node : Natural; So_Far : Path) is
         This : Path;
      begin
         for B in Bin loop
            This := So_Far;
            This.Length := This.Length + 1;
            This.Steps (This.Length) := (Node / 2, B);
            if T (Node + B) <= 0 then
               Result (-T (Node + B)) := This;
            else
               Go (T (Node + B), This);
            end if;
         end loop;
      end Go;
   begin
      Go (0, (others => <>));
      return Result;
   end Paths_Of;

   Partition_Paths  : constant Path_List := Paths_Of (Partition_Tree);
   Intra_Paths      : constant Path_List := Paths_Of (Intra_Mode_Tree);
   Inter_Paths      : constant Path_List := Paths_Of (Inter_Mode_Tree);
   Filter_Paths     : constant Path_List := Paths_Of (Interp_Filter_Tree);
   Tx_32_Paths      : constant Path_List := Paths_Of (Tx_Size_32_Tree);
   Tx_16_Paths      : constant Path_List := Paths_Of (Tx_Size_16_Tree);
   Tx_8_Paths       : constant Path_List := Paths_Of (Tx_Size_8_Tree);
   Joint_Paths      : constant Path_List := Paths_Of (MV_Joint_Tree);
   Class_Paths      : constant Path_List := Paths_Of (MV_Class_Tree);
   Fraction_Paths   : constant Path_List := Paths_Of (MV_Fr_Tree);
   Token_Paths      : constant Path_List := Paths_Of (Token_Tree);

   ---------------------------------------------------------------------------------------------------------------

   --  How often the nodes of the token tree from the third on took either way.
   type Tail_Counts is
     array (Tx_Range, Natural range 0 .. 1, Natural range 0 .. 1, Natural range 0 .. 5, Natural range 0 .. 5,
            Natural range 2 .. 9) of Branch;

   type Tile_State is limited record
      Coder  : Bool_Encoder;
      Counts : Symbol_Counts;
      Tails  : Tail_Counts := [others => [others => [others => [others => [others => [others => [0, 0]]]]]]];
   end record;
   type Tile_States is array (Natural range <>) of Tile_State;
   type Tile_States_Access is access Tile_States;
   procedure Free is new Ada.Unchecked_Deallocation (Tile_States, Tile_States_Access);

   --  Go through the blocks of a tile: count the symbols, or write them.
   generic
      Writing : Boolean;
   procedure Code_Tile (W : in out Work_Frame; T : in out Tile_State; Col_Start, Col_End : Natural);
   procedure Code_Tile (W : in out Work_Frame; T : in out Tile_State; Col_Start, Col_End : Natural) is
      H    : Frame_Header renames W.Model.Header;
      P    : Prob_Context renames W.Model.Probs;
      C    : Symbol_Counts renames T.Counts;
      Grid : Mode_Grid renames W.Model.Grid.all;
      Here : Block_Place;
      Left      : array (Plane_Index, 0 .. 15) of Natural := [others => [others => 0]];
      Left_Part : array (0 .. 7) of Natural := [others => 0];

      function Bit (B : Boolean) return Bin is (if B then 1 else 0);

      procedure Put_Bit (Value : Bin; Zero : Prob) is
      begin
         if Writing then
            Put (T.Coder, Value, Zero);
         end if;
      end Put_Bit;

      procedure Put_Leaf (Table : Path_List; Leaf : Natural; Probs : Prob_List) is
         Way : Path renames Table (Leaf);
      begin
         if Writing then
            for K in 1 .. Way.Length loop
               Put (T.Coder, Way.Steps (K).Value, Probs (Probs'First + Way.Steps (K).Node));
            end loop;
         end if;
      end Put_Leaf;

      procedure Count (N : in out Natural_64) with Inline;
      procedure Count (N : in out Natural_64) is
      begin
         if not Writing then
            N := N + 1;
         end if;
      end Count;

      ------------------------------------------------------------------------------------------------------------

      procedure Put_Component (Comp : Natural; Difference : Integer; Eighths : Boolean) is
         Parts : constant Component := Parts_Of (Difference);
         Sign  : constant Bin := Bit (Difference < 0);
         Fine  : constant Bin := (if Eighths then Parts.Fine else 1);
      begin
         Put_Bit (Sign, P.MV_Sign (Comp));
         Count (C.MV_Sign (Comp, Sign));
         Put_Leaf (Class_Paths, Parts.Class, [for K in 0 .. 9 => P.MV_Class (Comp, K)]);
         Count (C.MV_Class (Comp, Parts.Class));
         if Parts.Class = 0 then
            Put_Bit (Parts.Whole, P.MV_Class0_Bit (Comp));
            Count (C.MV_Class0_Bit (Comp, Parts.Whole));
            Put_Leaf (Fraction_Paths, Parts.Fraction, [for K in 0 .. 2 => P.MV_Class0_Fr (Comp, Parts.Whole, K)]);
            Count (C.MV_Class0_Fr (Comp, Parts.Whole, Parts.Fraction));
            if Eighths then
               Put_Bit (Fine, P.MV_Class0_Hp (Comp));
            end if;
            Count (C.MV_Class0_Hp (Comp, Fine));
         else
            for K in 0 .. Parts.Class - 1 loop
               declare
                  B : constant Bin := (Parts.Whole / 2 ** K) mod 2;
               begin
                  Put_Bit (B, P.MV_Bits (Comp, K));
                  Count (C.MV_Bits (Comp, K, B));
               end;
            end loop;
            Put_Leaf (Fraction_Paths, Parts.Fraction, [for K in 0 .. 2 => P.MV_Fr (Comp, K)]);
            Count (C.MV_Fr (Comp, Parts.Fraction));
            if Eighths then
               Put_Bit (Fine, P.MV_Hp (Comp));
            end if;
            Count (C.MV_Hp (Comp, Fine));
         end if;
      end Put_Component;

      procedure Put_Vector (V, Guess : Motion_Vector) is
         Eighths : constant Boolean := H.Allow_HP and then Use_MV_HP (Guess);
         D       : constant Motion_Vector := (V.Row - Guess.Row, V.Col - Guess.Col);
         Joint   : constant Natural := 2 * Bit (D.Row /= 0) + Bit (D.Col /= 0);
      begin
         Put_Leaf (Joint_Paths, Joint, Prob_List (P.MV_Joint));
         Count (C.MV_Joint (Joint));
         if D.Row /= 0 then
            Put_Component (0, D.Row, Eighths);
         end if;
         if D.Col /= 0 then
            Put_Component (1, D.Col, Eighths);
         end if;
      end Put_Vector;

      ------------------------------------------------------------------------------------------------------------

      procedure Put_References (M : Mode_Info) is
         Both : constant Boolean := M.Refs (1) > Intra_Frame;
         Ctx  : Natural;
         B    : Bin;
      begin
         if H.Reference_Mode = Reference_Mode_Select then
            Ctx := Comp_Mode_Context (Here, H);
            Put_Bit (Bit (Both), P.Comp_Mode (Ctx));
            Count (C.Comp_Mode (Ctx, Bit (Both)));
         end if;
         if Both then
            Ctx := Comp_Ref_Context (Here, H);
            B := Bit (M.Refs (0) = H.Comp_Var_Ref (1));
            Put_Bit (B, P.Comp_Ref (Ctx));
            Count (C.Comp_Ref (Ctx, B));
         else
            Ctx := Single_Ref_P1_Context (Here);
            B := Bit (M.Refs (0) /= Last_Frame);
            Put_Bit (B, P.Single_Ref (Ctx, 0));
            Count (C.Single_Ref (Ctx, 0, B));
            if M.Refs (0) /= Last_Frame then
               Ctx := Single_Ref_P2_Context (Here);
               B := Bit (M.Refs (0) = Altref_Frame);
               Put_Bit (B, P.Single_Ref (Ctx, 1));
               Count (C.Single_Ref (Ctx, 1, B));
            end if;
         end if;
      end Put_References;

      procedure Put_Inter (M : Mode_Info; Row, Col, Size : Natural) is
         Best     : MV_List;
         Nearby   : MV_List;
         Contexts : array (0 .. 1) of Natural := [others => 0];
         Both     : constant Boolean := M.Refs (1) > Intra_Frame;

         procedure Put_Mode (Mode : Natural) is
         begin
            Put_Leaf (Inter_Paths, Mode - Nearest_MV, [for J in 0 .. 2 => P.Inter_Mode (Contexts (0), J)]);
            Count (C.Inter_Mode (Contexts (0), Mode - Nearest_MV));
         end Put_Mode;

         procedure Put_Vectors (Mode, Block : Natural) is
         begin
            if Mode = New_MV then
               for L in 0 .. (if Both then 1 else 0) loop
                  Put_Vector (M.Sub_MVs (L, Block), Best (L));
               end loop;
            end if;
         end Put_Vectors;
      begin
         Put_References (M);
         for L in 0 .. (if Both then 1 else 0) loop
            Find_MV_Refs (Here, H, Grid, W.Model.Previous, M.Refs (L), -1, Nearby, Contexts (L));
            Refine_MV_Refs (Here, H, Nearby);
            Best (L) := Nearby (0);
         end loop;
         if Size >= Block_8x8 then
            Put_Mode (M.Y_Mode);
         end if;
         if H.Interp_Filter = Switchable then
            declare
               Beside : constant Natural :=
                 (if Here.Avail_L and then Here.Left_Ref (0) > Intra_Frame then Grid (Row, Col - 1).Filter else 3);
               Above  : constant Natural :=
                 (if Here.Avail_U and then Here.Above_Ref (0) > Intra_Frame then Grid (Row - 1, Col).Filter else 3);
               Ctx    : constant Natural :=
                 (if Beside = Above then Beside elsif Beside = 3 then Above elsif Above = 3 then Beside else 3);
            begin
               Put_Leaf (Filter_Paths, M.Filter, [P.Interp_Filter (Ctx, 0), P.Interp_Filter (Ctx, 1)]);
               Count (C.Interp_Filter (Ctx, M.Filter));
            end;
         end if;
         if Size >= Block_8x8 then
            Put_Vectors (M.Y_Mode, 0);
         else
            for B in 0 .. 3 loop
               if (B < 2 or else Num_4x4_Blocks_High_Lookup (Size) = 1)
                 and then (B mod 2 = 0 or else Num_4x4_Blocks_Wide_Lookup (Size) = 1)
               then
                  Put_Mode (M.Sub_Modes (B));
                  Put_Vectors (M.Sub_Modes (B), B);
               end if;
            end loop;
         end if;
      end Put_Inter;

      procedure Put_Intra (M : Mode_Info; UV : Natural; Row, Col, Size : Natural) is
         procedure Put_Mode (Mode, X, Y : Natural) is
            Above, Beside : Natural := DC_Pred;
            Ctx : Natural;
         begin
            if H.Is_Intra then
               if Y > 0 then
                  Above := M.Sub_Modes (X);
               elsif Here.Avail_U then
                  Above := Grid (Row - 1, Col).Sub_Modes (2 + X);
               end if;
               if X > 0 then
                  Beside := M.Sub_Modes (2 * Y);
               elsif Here.Avail_L then
                  Beside := Grid (Row, Col - 1).Sub_Modes (1 + 2 * Y);
               end if;
               Put_Leaf (Intra_Paths, Mode, Key_Mode_Row (Above, Beside));
            else
               Ctx := (if Size < Block_8x8 then 0 else Size_Group_Lookup (Size));
               Put_Leaf (Intra_Paths, Mode, [for J in 0 .. 8 => P.Y_Mode (Ctx, J)]);
               Count (C.Intra_Mode (Ctx, Mode));
            end if;
         end Put_Mode;
      begin
         if Size >= Block_8x8 then
            Put_Mode (M.Y_Mode, 0, 0);
         else
            for B in 0 .. 3 loop
               if (B < 2 or else Num_4x4_Blocks_High_Lookup (Size) = 1)
                 and then (B mod 2 = 0 or else Num_4x4_Blocks_Wide_Lookup (Size) = 1)
               then
                  Put_Mode (M.Sub_Modes (B), B mod 2, B / 2);
               end if;
            end loop;
         end if;
         if H.Is_Intra then
            Put_Leaf (Intra_Paths, UV, Key_UV_Mode_Row (M.Y_Mode));
         else
            Put_Leaf (Intra_Paths, UV, [for J in 0 .. 8 => P.UV_Mode (M.Y_Mode, J)]);
            Count (C.UV_Mode (M.Y_Mode, UV));
         end if;
      end Put_Intra;

      ------------------------------------------------------------------------------------------------------------

      procedure Put_Tokens
        (Plane_Id : Plane_Index; Tx : Tx_Range; Inter : Boolean; Scan : Scan_Order; First, Ending, Start : Natural)
      is
         Kind   : constant Natural := Bit (Plane_Id > 0);
         Ref    : constant Natural := Bit (Inter);
         Most   : constant Positive := 16 * 4 ** Tx;
         Levels : Level_List renames W.Levels (Plane_Id).all;
         Energy : array (Coefficient_Index) of Unsigned_8 := [others => 0];
         Ctx    : Natural := Start;
         Check  : Boolean := True;
         Band, Magnitude : Natural;
         T_K    : Token;
      begin
         for K in 0 .. Ending loop
            exit when K = Most;
            if K > 0 then
               Ctx := (1 + Natural (Energy (Natural (Scan.First (K)))) + Natural (Energy (Natural (Scan.Second (K)))))
                 / 2;
            end if;
            Band := Band_Of (Tx, K);
            if Check then
               Put_Bit (Bit (K < Ending), P.Coef (Tx, Kind, Ref, Band, Ctx, 0));
               Count (C.More_Coefs (Tx, Kind, Ref, Band, Ctx, Bit (K < Ending)));
            end if;
            exit when K = Ending;
            Magnitude := Natural (abs Levels (First + K));
            T_K := Token_Of (Magnitude);
            Energy (Natural (Scan.Position (K))) := Unsigned_8 (Energy_Class (T_K));
            Count (C.Token (Tx, Kind, Ref, Band, Ctx, Natural'Min (2, T_K)));
            declare
               Way : Path renames Token_Paths (T_K);
               Two : constant Prob := P.Coef (Tx, Kind, Ref, Band, Ctx, 2);
            begin
               for S of Way.Steps (1 .. Way.Length) loop
                  if Writing then
                     Put (T.Coder, S.Value,
                          (case S.Node is
                              when 0      => P.Coef (Tx, Kind, Ref, Band, Ctx, 1),
                              when 1      => Two,
                              when others => Pareto (S.Node, Two)));
                  elsif S.Node >= 2 then
                     T.Tails (Tx, Kind, Ref, Band, Ctx, S.Node) (S.Value) :=
                       T.Tails (Tx, Kind, Ref, Band, Ctx, S.Node) (S.Value) + 1;
                  end if;
               end loop;
            end;
            if Writing and then T_K > 0 then
               declare
                  Extra : constant Natural := Extra_Bits (T_K, 1);
                  Rest  : constant Natural := Magnitude - Extra_Bits (T_K, 2);
               begin
                  for E in 0 .. Extra - 1 loop
                     Put (T.Coder, (Rest / 2 ** (Extra - 1 - E)) mod 2, Cat_Probs (Extra_Bits (T_K, 0), E));
                  end loop;
                  Put (T.Coder, Bit (Levels (First + K) < 0), 128);
               end;
            end if;
            Check := T_K > 0;
         end loop;
      end Put_Tokens;

      procedure Put_Residual (M : Mode_Info; Row, Col, Size : Natural) is
         Inter : constant Boolean := M.Refs (0) > Intra_Frame;
         Whole : constant Natural := Natural'Max (Block_8x8, Size);
      begin
         for Plane_Id in Plane_Index loop
            declare
               Sub  : constant Positive := (if Plane_Id > 0 then 2 else 1);
               Tx   : constant Tx_Range :=
                 (if Plane_Id = 0 then M.Tx_Size else Chroma_Tx_Size (Size, M.Tx_Size, H.Format));
               Step : constant Positive := 2 ** Tx;
               W4   : constant Positive := Num_4x4_Blocks_Wide_Lookup (Whole) / Sub;
               H4   : constant Positive := Num_4x4_Blocks_High_Lookup (Whole) / Sub;
               X_0  : constant Natural := 2 * Col / Sub;
               Y_0  : constant Natural := 2 * Row / Sub;
               Max_X : constant Natural := 2 * H.MI_Cols / Sub;
               Max_Y : constant Natural := 2 * H.MI_Rows / Sub;
               Above : Context_Line renames W.Model.Above_Nonzero (Plane_Id).all;
               Block, X, Y : Natural := 0;
               A, L, Place, Ending : Natural;
            begin
               while Y < H4 loop
                  X := 0;
                  while X < W4 loop
                     Ending := 0;
                     if not M.Skip and then X_0 + X < Max_X and then Y_0 + Y < Max_Y then
                        A := 0;
                        L := 0;
                        for K in 0 .. Step - 1 loop
                           if X_0 + X + K < Max_X then
                              A := Natural'Max (A, Above (X_0 + X + K));
                           end if;
                           if Y_0 + Y + K < Max_Y then
                              L := Natural'Max (L, Left (Plane_Id, (Y_0 + Y + K) mod 16));
                           end if;
                        end loop;
                        Place := Place_Of (H.SB_Cols, Plane_Id, X_0 + X, Y_0 + Y);
                        Ending := Natural (W.Ends (Plane_Id) (Place));
                        Put_Tokens
                          (Plane_Id, Tx, Inter,
                           Scan_Of
                             (Tx,
                              (if Plane_Id > 0 or else Inter then VP9_Transforms.DCT_DCT
                               elsif Size < Block_8x8 then Kind_Of (Tx, M.Sub_Modes (Block))
                               else Kind_Of (Tx, M.Y_Mode))).all,
                           16 * Place, Ending, A + L);
                     end if;
                     for K in 0 .. Step - 1 loop
                        Above (X_0 + X + K) := Bit (Ending > 0);
                        Left (Plane_Id, (Y_0 + Y + K) mod 16) := Bit (Ending > 0);
                     end loop;
                     Block := Block + 1;
                     X := X + Step;
                  end loop;
                  Y := Y + Step;
               end loop;
            end;
         end loop;
      end Put_Residual;

      ------------------------------------------------------------------------------------------------------------

      procedure Put_Block (Row, Col, Size : Natural) is
         M     : constant Mode_Info := Grid (Row, Col);
         Inter : constant Boolean := M.Refs (0) > Intra_Frame;
         Ctx   : Natural;
      begin
         Here.MI_Row := Row;
         Here.MI_Col := Col;
         Here.MI_Size := Size;
         Here.Avail_U := Row > 0;
         Here.Avail_L := Col > Col_Start;
         Here.Left_Ref := (if Here.Avail_L then Grid (Row, Col - 1).Refs else [Intra_Frame, None]);
         Here.Above_Ref := (if Here.Avail_U then Grid (Row - 1, Col).Refs else [Intra_Frame, None]);
         Here.Left_Intra := Here.Left_Ref (0) <= Intra_Frame;
         Here.Above_Intra := Here.Above_Ref (0) <= Intra_Frame;
         Here.Left_Single := Here.Left_Ref (1) = None;
         Here.Above_Single := Here.Above_Ref (1) = None;
         Ctx := (if Here.Avail_U then Bit (Grid (Row - 1, Col).Skip) else 0)
           + (if Here.Avail_L then Bit (Grid (Row, Col - 1).Skip) else 0);
         Put_Bit (Bit (M.Skip), P.Skip (Ctx));
         Count (C.Skip (Ctx, Bit (M.Skip)));
         if not H.Is_Intra then
            Ctx :=
              (if Here.Avail_U and then Here.Avail_L
               then (if Here.Left_Intra and then Here.Above_Intra then 3
                     else Bit (Here.Left_Intra or else Here.Above_Intra))
               elsif Here.Avail_U or else Here.Avail_L
               then 2 * Bit (if Here.Avail_U then Here.Above_Intra else Here.Left_Intra)
               else 0);
            Put_Bit (Bit (Inter), P.Is_Inter (Ctx));
            Count (C.Is_Inter (Ctx, Bit (Inter)));
         end if;
         if Size >= Block_8x8 and then not (M.Skip and then Inter) then
            declare
               Most  : constant Natural := Max_Txsize_Lookup (Size);
               Above, Beside : Natural := Most;
            begin
               if Here.Avail_U and then not Grid (Row - 1, Col).Skip then
                  Above := Grid (Row - 1, Col).Tx_Size;
               end if;
               if Here.Avail_L and then not Grid (Row, Col - 1).Skip then
                  Beside := Grid (Row, Col - 1).Tx_Size;
               end if;
               if not Here.Avail_L then
                  Beside := Above;
               end if;
               if not Here.Avail_U then
                  Above := Beside;
               end if;
               Ctx := Bit (Above + Beside > Most);
               Put_Leaf ((case Most is when 3 => Tx_32_Paths, when 2 => Tx_16_Paths, when others => Tx_8_Paths),
                         M.Tx_Size, [for J in 0 .. 2 => P.Tx (Most, Ctx, J)]);
               Count (C.Tx_Size (Most, Ctx, M.Tx_Size));
            end;
         end if;
         if Inter then
            Put_Inter (M, Row, Col, Size);
         else
            Put_Intra (M, Natural (W.UV_Modes (Row, Col)), Row, Col, Size);
         end if;
         Put_Residual (M, Row, Col, Size);
      end Put_Block;

      procedure Put_Partition (Row, Col, Log : Natural) is
         Whole     : constant Natural := Block_8x8 + 3 * Log;
         Half      : constant Natural := 2 ** Log / 2;
         Has_Rows  : constant Boolean := Row + Half < H.MI_Rows;
         Has_Cols  : constant Boolean := Col + Half < H.MI_Cols;
         Kind, Sub : Natural;
         Above, Beside : Bin := 0;
         Ctx       : Natural;
         Probs     : Prob_List (0 .. 2);
      begin
         if Row >= H.MI_Rows or else Col >= H.MI_Cols then
            return;
         end if;
         Sub := Grid (Row, Col).MI_Size;
         Kind := (if Sub = Whole then 0 elsif Sub = Subsize_Lookup (1, Whole) then 1
                  elsif Sub = Subsize_Lookup (2, Whole) then 2 else 3);
         Sub := Subsize_Lookup (Kind, Whole);
         for K in 0 .. 2 ** Log - 1 loop
            Above := Bin'Max (Above, (W.Model.Above_Part (Col + K) / 2 ** (3 - Log)) mod 2);
            Beside := Bin'Max (Beside, (Left_Part ((Row + K) mod 8) / 2 ** (3 - Log)) mod 2);
         end loop;
         Ctx := 4 * Log + 2 * Beside + Above;
         for J in Probs'Range loop
            Probs (J) := (if H.Is_Intra then VP9_Tables.Kf_Partition_Probs (Ctx, J) else P.Partition (Ctx, J));
         end loop;
         if Has_Rows and then Has_Cols then
            Put_Leaf (Partition_Paths, Kind, Probs);
         elsif Has_Cols then
            Put_Bit (Bit (Kind = 3), Probs (1));
         elsif Has_Rows then
            Put_Bit (Bit (Kind = 3), Probs (2));
         end if;
         Count (C.Partition (Ctx, Kind));
         case Kind is
            when 0 =>
               Put_Block (Row, Col, Sub);
            when 1 =>
               Put_Block (Row, Col, Sub);
               if Has_Rows and then Log > 0 then
                  Put_Block (Row + Half, Col, Sub);
               end if;
            when 2 =>
               Put_Block (Row, Col, Sub);
               if Has_Cols and then Log > 0 then
                  Put_Block (Row, Col + Half, Sub);
               end if;
            when others =>
               if Log = 0 then
                  Put_Block (Row, Col, Sub);
               else
                  for Quarter in 0 .. 3 loop
                     Put_Partition (Row + Half * (Quarter / 2), Col + Half * (Quarter mod 2), Log - 1);
                  end loop;
               end if;
         end case;
         if Log = 0 or else Kind /= 3 then
            for K in 0 .. 2 ** Log - 1 loop
               W.Model.Above_Part (Col + K) := 15 / 2 ** B_Width_Log2_Lookup (Sub);
               Left_Part ((Row + K) mod 8) := 15 / 2 ** B_Height_Log2_Lookup (Sub);
            end loop;
         end if;
      end Put_Partition;

      Row, Col : Natural := 0;
   begin
      Here.Col_Start := Col_Start;
      Here.Col_End := Col_End;
      if Writing then
         Start (T.Coder);
         Put (T.Coder, 0, 128);
      end if;
      while Row < H.MI_Rows loop
         Left := [others => [others => 0]];
         Left_Part := [others => 0];
         Col := Col_Start;
         while Col < Col_End loop
            Put_Partition (Row, Col, 3);
            Col := Col + 8;
         end loop;
         Row := Row + 8;
      end loop;
      if Writing then
         Finish (T.Coder);
      end if;
   end Code_Tile;

   procedure Count_Tile is new Code_Tile (False);
   procedure Write_Tile is new Code_Tile (True);

   type Tile_Job (W : not null access Work_Frame; Tiles : not null access Tile_States) is
     limited new Worker_Pools.Job with
   record
      Writing : Boolean := False;
   end record;
   overriding procedure Run (Item : in out Tile_Job; Part : Natural);

   overriding procedure Run (Item : in out Tile_Job; Part : Natural) is
      H     : Frame_Header renames Item.W.Model.Header;
      First : constant Natural := Tile_Offset (Part, H.MI_Cols, H.Tile_Cols_Log2);
      Last  : constant Natural := Tile_Offset (Part + 1, H.MI_Cols, H.Tile_Cols_Log2);
   begin
      if Item.Writing then
         Write_Tile (Item.W.all, Item.Tiles (Part), First, Last);
      else
         Count_Tile (Item.W.all, Item.Tiles (Part), First, Last);
      end if;
   end Run;

   ---------------------------------------------------------------------------------------------------------------
   --  Changing probabilities (section 6.3).

   Update_Probability : constant := 252;

   --  The number that changes one probability to another; 255 if there is none.
   type Change_Table is array (Prob range 1 .. 255, Prob range 1 .. 255) of Unsigned_8;

   function Changes return Change_Table is
      Result : Change_Table := [others => [others => 255]];

      function Recentred (V, M : Integer) return Integer is
        (if V > 2 * M then V elsif V mod 2 = 1 then M - (V + 1) / 2 else M + V / 2);
      M, V, To : Integer;
   begin
      for Old in Result'Range (1) loop
         M := Old - 1;
         for D in reverse Inv_Map_Table'Range loop
            V := Inv_Map_Table (D);
            To := (if 2 * M <= 255 then 1 + Recentred (V, M) else 255 - Recentred (V, 254 - M));
            if To in Result'Range (2) then
               Result (Old, To) := Unsigned_8 (D);
            end if;
         end loop;
      end loop;
      return Result;
   end Changes;

   Change_Numbers : constant Change_Table := Changes;

   --  What it costs to change it.
   function Change_Cost (Old, New_One : Prob) return Natural is
      D : constant Natural := Natural (Change_Numbers (Old, New_One));
   begin
      return Cost (1, Update_Probability)
        + One_Bit * (if D < 16 then 5 elsif D < 32 then 6 elsif D < 64 then 8 elsif D < 129 then 10 else 11);
   end Change_Cost;

   procedure Put_Change (E : in out Bool_Encoder; Old, New_One : Prob) is
      D : constant Natural := Natural (Change_Numbers (Old, New_One));
   begin
      if Old = New_One then
         Put (E, 0, Update_Probability);
         return;
      end if;
      Put (E, 1, Update_Probability);
      if D < 16 then
         Put_Literal (E, 0, 1);
         Put_Literal (E, D, 4);
      elsif D < 32 then
         Put_Literal (E, 2, 2);
         Put_Literal (E, D - 16, 4);
      elsif D < 64 then
         Put_Literal (E, 6, 3);
         Put_Literal (E, D - 32, 5);
      elsif D < 129 then
         Put_Literal (E, 7, 3);
         Put_Literal (E, D - 64, 7);
      else
         Put_Literal (E, 7, 3);
         Put_Literal (E, (D + 1) / 2, 7);
         Put_Literal (E, (D + 1) mod 2, 1);
      end if;
   end Put_Change;

   type Tail is array (Natural range 2 .. 9) of Branch;
   No_Tail : constant Tail := [others => [0, 0]];

   --  The probability to use for the counts, and how much that saves.
   --  @param Rest The counts whose probabilities follow from this one, for the third of coefficients.
   procedure Improve (Old : Prob; B : Branch; Rest : Tail; Has_Rest : Boolean; To : out Prob; Saved : out Integer_64)
   is
      function Total (Q : Prob) return Integer_64 is
         Sum : Integer_64 := Cost_Of (B, Q);
      begin
         if Has_Rest then
            for N in Rest'Range loop
               Sum := Sum + Cost_Of (Rest (N), Pareto (N, Q));
            end loop;
         end if;
         return Sum;
      end Total;

      Ideal : constant Prob := Best_Probability (B);
      Before : Integer_64;
      This  : Integer_64;
      Step  : constant Integer := (if Ideal > Old then -1 else 1);
      Q     : Integer := Ideal;
   begin
      To := Old;
      Saved := 0;
      if B = [0, 0] or else Ideal = Old then
         return;
      end if;
      Before := Total (Old);
      while Q /= Old loop
         if Change_Numbers (Old, Q) /= 255 then
            This := Before - Total (Q) - Integer_64 (Change_Cost (Old, Q) - Cost (0, Update_Probability));
            if This > Saved then
               Saved := This;
               To := Q;
            end if;
         end if;
         Q := Q + Step;
      end loop;
   end Improve;

   procedure Change (E : in out Bool_Encoder; P : in out Prob; Zeros, Ones : Natural_64) is
      To    : Prob;
      Saved : Integer_64;
   begin
      Improve (P, [Natural (Zeros), Natural (Ones)], No_Tail, False, To, Saved);
      Put_Change (E, P, To);
      P := To;
   end Change;

   type Leaf_Counts is array (Natural range <>) of Natural_64;
   type Branch_List is array (Natural range 0 .. 9) of Branch;

   --  The counts of the nodes of a tree from those of its leaves.
   function Branches_Of (T : Tree; Counts : Leaf_Counts) return Branch_List is
      Result : Branch_List := [others => [0, 0]];

      function Go (Node : Integer) return Natural is
         Sum : Natural := 0;
      begin
         if Node <= 0 then
            return Natural (Counts (-Node));
         end if;
         for B in Bin loop
            Result (Node / 2) (B) := Go (T (Node + B));
            Sum := Sum + Result (Node / 2) (B);
         end loop;
         return Sum;
      end Go;
   begin
      for B in Bin loop
         Result (0) (B) := Go (T (B));
      end loop;
      return Result;
   end Branches_Of;

   --  Probabilities of vectors have seven bits.
   procedure Change_Vector (E : in out Bool_Encoder; P : in out Prob; B : Branch) is
      Ideal : constant Prob := Best_Probability (B);
      To    : constant Prob := 2 * (Ideal / 2) + 1;
   begin
      if Cost_Of (B, P) - Cost_Of (B, To) > Integer_64 (Cost (1, Update_Probability) + 7 * One_Bit) then
         Put (E, 1, Update_Probability);
         Put_Literal (E, To / 2, 7);
         P := To;
      else
         Put (E, 0, Update_Probability);
      end if;
   end Change_Vector;

   procedure Write_Compressed_Header (W : in out Work_Frame; Tails : Tail_Counts; E : in out Bool_Encoder) is
      H : Frame_Header renames W.Model.Header;
      P : Prob_Context renames W.Model.Probs;
      C : Symbol_Counts renames W.Model.Counts;

      procedure Write_Coefficients (Tx : Tx_Range) is
         New_Ones : Prob_Context := P;
         Sum, Saved : Integer_64 := 0;
         B        : Branch;
         T        : Tail;
      begin
         for I in 0 .. 1 loop
            for J in 0 .. 1 loop
               for K in 0 .. 5 loop
                  for L in 0 .. (if K = 0 then 2 else 5) loop
                     for M in 0 .. 2 loop
                        B :=
                          (case M is
                              when 0      => [Natural (C.More_Coefs (Tx, I, J, K, L, 0)),
                                              Natural (C.More_Coefs (Tx, I, J, K, L, 1))],
                              when 1      => [Natural (C.Token (Tx, I, J, K, L, 0)),
                                              Natural (C.Token (Tx, I, J, K, L, 1) + C.Token (Tx, I, J, K, L, 2))],
                              when others => [Natural (C.Token (Tx, I, J, K, L, 1)),
                                              Natural (C.Token (Tx, I, J, K, L, 2))]);
                        T := [for N in Tail'Range => Tails (Tx, I, J, K, L, N)];
                        Improve (P.Coef (Tx, I, J, K, L, M), B, T, M = 2, New_Ones.Coef (Tx, I, J, K, L, M), Saved);
                        Sum := Sum + Saved - Integer_64 (Cost (0, Update_Probability));
                     end loop;
                  end loop;
               end loop;
            end loop;
         end loop;
         if Sum <= 0 then
            Put_Literal (E, 0, 1);
            return;
         end if;
         Put_Literal (E, 1, 1);
         for I in 0 .. 1 loop
            for J in 0 .. 1 loop
               for K in 0 .. 5 loop
                  for L in 0 .. (if K = 0 then 2 else 5) loop
                     for M in 0 .. 2 loop
                        Put_Change (E, P.Coef (Tx, I, J, K, L, M), New_Ones.Coef (Tx, I, J, K, L, M));
                     end loop;
                  end loop;
               end loop;
            end loop;
         end loop;
         P := New_Ones;
      end Write_Coefficients;

      B : Branch_List;
   begin
      Put_Literal (E, 3, 2);                 --  Tx_Mode_Select
      Put_Literal (E, 1, 1);
      for Most in 1 .. 3 loop
         for I in 0 .. 1 loop
            B := Branches_Of
              ((case Most is when 1 => Tx_Size_8_Tree, when 2 => Tx_Size_16_Tree, when others => Tx_Size_32_Tree),
               [for K in 0 .. 3 => C.Tx_Size (Most, I, K)]);
            for J in 0 .. Most - 1 loop
               Change (E, P.Tx (Most, I, J), Natural_64 (B (J) (0)), Natural_64 (B (J) (1)));
            end loop;
         end loop;
      end loop;
      for Tx in Tx_Range loop
         Write_Coefficients (Tx);
      end loop;
      for I in P.Skip'Range loop
         Change (E, P.Skip (I), C.Skip (I, 0), C.Skip (I, 1));
      end loop;
      if H.Is_Intra then
         return;
      end if;
      for I in P.Inter_Mode'Range (1) loop
         B := Branches_Of (Inter_Mode_Tree, [for K in 0 .. 3 => C.Inter_Mode (I, K)]);
         for J in P.Inter_Mode'Range (2) loop
            Change (E, P.Inter_Mode (I, J), Natural_64 (B (J) (0)), Natural_64 (B (J) (1)));
         end loop;
      end loop;
      if H.Interp_Filter = Switchable then
         for I in P.Interp_Filter'Range (1) loop
            B := Branches_Of (Interp_Filter_Tree, [for K in 0 .. 2 => C.Interp_Filter (I, K)]);
            for J in P.Interp_Filter'Range (2) loop
               Change (E, P.Interp_Filter (I, J), Natural_64 (B (J) (0)), Natural_64 (B (J) (1)));
            end loop;
         end loop;
      end if;
      for I in P.Is_Inter'Range loop
         Change (E, P.Is_Inter (I), C.Is_Inter (I, 0), C.Is_Inter (I, 1));
      end loop;
      if H.Sign_Bias (2) /= H.Sign_Bias (1) or else H.Sign_Bias (3) /= H.Sign_Bias (1) then
         if H.Reference_Mode = Single_Reference then
            Put_Literal (E, 0, 1);
         else
            Put_Literal (E, (if H.Reference_Mode = Compound_Reference then 2 else 3), 2);
         end if;
      end if;
      if H.Reference_Mode = Reference_Mode_Select then
         for I in P.Comp_Mode'Range loop
            Change (E, P.Comp_Mode (I), C.Comp_Mode (I, 0), C.Comp_Mode (I, 1));
         end loop;
      end if;
      if H.Reference_Mode /= Compound_Reference then
         for I in P.Single_Ref'Range (1) loop
            for K in 0 .. 1 loop
               Change (E, P.Single_Ref (I, K), C.Single_Ref (I, K, 0), C.Single_Ref (I, K, 1));
            end loop;
         end loop;
      end if;
      if H.Reference_Mode /= Single_Reference then
         for I in P.Comp_Ref'Range loop
            Change (E, P.Comp_Ref (I), C.Comp_Ref (I, 0), C.Comp_Ref (I, 1));
         end loop;
      end if;
      for I in P.Y_Mode'Range (1) loop
         B := Branches_Of (Intra_Mode_Tree, [for K in 0 .. 9 => C.Intra_Mode (I, K)]);
         for J in P.Y_Mode'Range (2) loop
            Change (E, P.Y_Mode (I, J), Natural_64 (B (J) (0)), Natural_64 (B (J) (1)));
         end loop;
      end loop;
      for I in P.Partition'Range (1) loop
         B := Branches_Of (Partition_Tree, [for K in 0 .. 3 => C.Partition (I, K)]);
         for J in P.Partition'Range (2) loop
            Change (E, P.Partition (I, J), Natural_64 (B (J) (0)), Natural_64 (B (J) (1)));
         end loop;
      end loop;
      B := Branches_Of (MV_Joint_Tree, [for K in 0 .. 3 => C.MV_Joint (K)]);
      for J in P.MV_Joint'Range loop
         Change_Vector (E, P.MV_Joint (J), B (J));
      end loop;
      for I in 0 .. 1 loop
         Change_Vector (E, P.MV_Sign (I), [Natural (C.MV_Sign (I, 0)), Natural (C.MV_Sign (I, 1))]);
         B := Branches_Of (MV_Class_Tree, [for K in 0 .. 10 => C.MV_Class (I, K)]);
         for J in P.MV_Class'Range (2) loop
            Change_Vector (E, P.MV_Class (I, J), B (J));
         end loop;
         Change_Vector (E, P.MV_Class0_Bit (I), [Natural (C.MV_Class0_Bit (I, 0)), Natural (C.MV_Class0_Bit (I, 1))]);
         for J in P.MV_Bits'Range (2) loop
            Change_Vector (E, P.MV_Bits (I, J), [Natural (C.MV_Bits (I, J, 0)), Natural (C.MV_Bits (I, J, 1))]);
         end loop;
      end loop;
      for I in 0 .. 1 loop
         for J in 0 .. 1 loop
            B := Branches_Of (MV_Fr_Tree, [for K in 0 .. 3 => C.MV_Class0_Fr (I, J, K)]);
            for K in 0 .. 2 loop
               Change_Vector (E, P.MV_Class0_Fr (I, J, K), B (K));
            end loop;
         end loop;
         B := Branches_Of (MV_Fr_Tree, [for K in 0 .. 3 => C.MV_Fr (I, K)]);
         for K in 0 .. 2 loop
            Change_Vector (E, P.MV_Fr (I, K), B (K));
         end loop;
      end loop;
      if H.Allow_HP then
         --  Their counts have eighths that are not coded, so they are left to the adaptation.
         for K in 1 .. 4 loop
            Put (E, 0, Update_Probability);
         end loop;
      end if;
   end Write_Compressed_Header;

   ---------------------------------------------------------------------------------------------------------------

   type Bit_List is limited record
      Bytes : Byte_Lists.Byte_List;
      Held  : Natural range 0 .. 255 := 0;
      Count : Natural range 0 .. 7 := 0;
   end record;

   procedure Put (B : in out Bit_List; Value, Bits : Natural) is
   begin
      for K in reverse 0 .. Bits - 1 loop
         B.Held := (2 * B.Held + (Value / 2 ** K) mod 2) mod 256;
         if B.Count = 7 then
            B.Bytes.Add ([1 => Ada.Streams.Stream_Element (B.Held)]);
            B.Count := 0;
            B.Held := 0;
         else
            B.Count := B.Count + 1;
         end if;
      end loop;
   end Put;

   procedure Align (B : in out Bit_List) is
   begin
      while B.Count > 0 loop
         Put (B, 0, 1);
      end loop;
   end Align;

   procedure Write_Header (H : Frame_Header; B : in out Bit_List) is
      Least, Most : Natural;
   begin
      Put (B, 2, 2);
      Put (B, 0, 3);
      Put (B, (if H.Key then 0 else 1), 1);
      Put (B, (if H.Show_Frame then 1 else 0), 1);
      Put (B, 0, 1);
      if H.Key then
         Put (B, 16#498342#, 24);
         Put (B, H.Colour_Space, 3);
         Put (B, H.Colour_Range, 1);
         Put (B, H.Width - 1, 16);
         Put (B, H.Height - 1, 16);
         Put (B, 0, 1);
      else
         if not H.Show_Frame then
            Put (B, 0, 1);
         end if;
         Put (B, 0, 2);
         Put (B, H.Refresh_Flags, 8);
         for I in H.Ref_Index'Range loop
            Put (B, Natural (H.Ref_Index (I)), 3);
            Put (B, H.Sign_Bias (I), 1);
         end loop;
         Put (B, 1, 1);                      --  the size of the first reference
         Put (B, 0, 1);
         Put (B, (if H.Allow_HP then 1 else 0), 1);
         if H.Interp_Filter = Switchable then
            Put (B, 1, 1);
         else
            Put (B, 0, 1);
            Put (B, (case H.Interp_Filter is when 0 => 1, when 1 => 0, when others => H.Interp_Filter), 2);
         end if;
      end if;
      Put (B, 1, 1);                         --  probabilities are kept
      Put (B, 0, 1);                         --  and adapted
      Put (B, H.Coded_Context, 2);
      Put (B, H.Filter_Level, 6);
      Put (B, H.Sharpness, 3);
      Put (B, 1, 1);
      Put (B, 0, 1);
      Put (B, H.Base_Q, 8);
      Put (B, 0, 3);
      Put (B, 0, 1);                         --  no segments
      Least := 0;
      Most := 1;
      while 64 * 2 ** Least < H.SB_Cols loop
         Least := Least + 1;
      end loop;
      while H.SB_Cols / 2 ** Most >= 4 loop
         Most := Most + 1;
      end loop;
      for K in Least + 1 .. Most - 1 loop
         Put (B, (if H.Tile_Cols_Log2 >= K then 1 else 0), 1);
         exit when H.Tile_Cols_Log2 < K;
      end loop;
      Put (B, 0, 1);
      Put (B, H.Header_Size, 16);
      Align (B);
   end Write_Header;

   ---------------------------------------------------------------------------------------------------------------

   procedure Start (W : in out Work_Frame) is
      H : Frame_Header renames W.Model.Header;
   begin
      if H.Is_Intra then
         Setup_Past_Independence (W.Model);
         W.Model.Saved := [others => W.Model.Probs];
         H.Context_Index := 0;
      end if;
      Load_Probs (W.Model, H.Context_Index);
      Load_Probs2 (W.Model, H.Context_Index);
      H.Tx_Mode := Tx_Mode_Select;
      Set_Costs (W.Model.Probs, H.Is_Intra, W.Costs);
   end Start;

   procedure Write
     (W    : aliased in out Work_Frame;
      Pool : Worker_Pools.Pool_Access;
      To   : in out Byte_Lists.Byte_List)
   is
      H      : Frame_Header renames W.Model.Header;
      Count  : constant Positive := 2 ** H.Tile_Cols_Log2;
      Tiles  : Tile_States_Access := new Tile_States (0 .. Count - 1);
      Header : Bool_Encoder;
      Bits   : Bit_List;

      procedure Go (Writing : Boolean) is
         Work : aliased Tile_Job (W'Access, Tiles);
      begin
         Work.Writing := Writing;
         for P in Plane_Index loop
            W.Model.Above_Nonzero (P).all := [others => 0];
         end loop;
         W.Model.Above_Part.all := [others => 0];
         if Pool = null then
            for Part in 0 .. Count - 1 loop
               Work.Run (Part);
            end loop;
         else
            Worker_Pools.Execute (Pool.all, Work, Count);
         end if;
      end Go;
   begin
      Go (False);
      W.Model.Counts := (others => <>);
      for T of Tiles.all loop
         Add_Counts (W.Model.Counts, T.Counts);
      end loop;
      for T of Tiles (1 .. Count - 1) loop
         for A in Tail_Counts'Range (1) loop
            for B in Tail_Counts'Range (2) loop
               for C in Tail_Counts'Range (3) loop
                  for D in Tail_Counts'Range (4) loop
                     for E in Tail_Counts'Range (5) loop
                        for F in Tail_Counts'Range (6) loop
                           for V in Bin loop
                              Tiles (0).Tails (A, B, C, D, E, F) (V) :=
                                Tiles (0).Tails (A, B, C, D, E, F) (V) + T.Tails (A, B, C, D, E, F) (V);
                           end loop;
                        end loop;
                     end loop;
                  end loop;
               end loop;
            end loop;
         end loop;
      end loop;
      Start (Header);
      Put (Header, 0, 128);
      Write_Compressed_Header (W, Tiles (0).Tails, Header);
      Finish (Header);
      H.Header_Size := Length (Header);
      Go (True);
      Write_Header (H, Bits);
      To.Add (Bits.Bytes.Data);
      Append (Header, To);
      for K in Tiles'Range loop
         if K < Count - 1 then
            To.Add_BE (Unsigned_64 (Length (Tiles (K).Coder)), 4);
         end if;
         Append (Tiles (K).Coder, To);
      end loop;
      if (To.Data (To.Length) and 16#E0#) = 16#C0# then
         To.Add ([1 => 0]);                  --  or it would look like the end of an index of frames
      end if;
      Free (Tiles);
   exception
      when others =>
         Free (Tiles);
         raise;
   end Write;

   procedure Finish (W : in out Work_Frame) is
      H : Frame_Header renames W.Model.Header;
   begin
      Load_Probs (W.Model, H.Context_Index);
      Adapt_Coef_Probs (W.Model);
      if not H.Is_Intra then
         Load_Probs2 (W.Model, H.Context_Index);
         Adapt_Noncoef_Probs (W.Model);
      end if;
      W.Model.Saved (H.Context_Index) := W.Model.Probs;
      for Row in 0 .. H.MI_Rows - 1 loop
         for Col in 0 .. H.MI_Cols - 1 loop
            declare
               M : Mode_Info renames W.Model.Grid (Row, Col);
            begin
               W.Model.Previous (Row, Col) := (Refs => M.Refs, MVs => [M.Sub_MVs (0, 3), M.Sub_MVs (1, 3)]);
            end;
         end loop;
      end loop;
   end Finish;

   procedure Write_Existing (Slot : Slot_Index; To : in out Byte_Lists.Byte_List) is
   begin
      To.Add ([1 => Ada.Streams.Stream_Element (16#88# + Natural (Slot))]);
   end Write_Existing;

end Videolib.Internal.Codecs.VP9.Coding_Writer;
