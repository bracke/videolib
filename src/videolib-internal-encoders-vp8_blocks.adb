package body Videolib.Internal.Encoders.VP8_Blocks is

   ---------------------------------------------------------------------------------------------------------------
   --  Transforms.

   --  X / 2 ** N to the nearest, for X above -2 ** (N + 12).
   function Scaled (X : Integer; N : Natural) return Integer is
     ((X + 2 ** (N - 1) + 2 ** (N + 12)) / 2 ** N - 4_096)
     with Inline_Always;

   function Halved (X : Integer) return Integer is ((X + 1 + 2 ** 20) / 2 - 2 ** 19)
     with Inline_Always;

   procedure Forward_DCT (Residue : Block_Coeffs; Output : out Block_Coeffs) is
      --  The cosine and sine of an eighth of pi times the root of 2, times 2 ** 12.
      C : constant := 5_352;
      S : constant := 2_217;
      T : Block_Coeffs;
      A, B, D, E : Integer;
   begin
      for Row in 0 .. 3 loop
         A := Residue (4 * Row) + Residue (4 * Row + 3);
         B := Residue (4 * Row + 1) + Residue (4 * Row + 2);
         D := Residue (4 * Row) - Residue (4 * Row + 3);
         E := Residue (4 * Row + 1) - Residue (4 * Row + 2);
         T (4 * Row) := 8 * (A + B);
         T (4 * Row + 2) := 8 * (A - B);
         T (4 * Row + 1) := Scaled (D * C + E * S, 9);
         T (4 * Row + 3) := Scaled (D * S - E * C, 9);
      end loop;
      for Column in 0 .. 3 loop
         A := T (Column) + T (12 + Column);
         B := T (4 + Column) + T (8 + Column);
         D := T (Column) - T (12 + Column);
         E := T (4 + Column) - T (8 + Column);
         Output (Column) := Scaled (A + B, 4);
         Output (8 + Column) := Scaled (A - B, 4);
         Output (4 + Column) := Scaled (D * C + E * S, 16);
         Output (12 + Column) := Scaled (D * S - E * C, 16);
      end loop;
   end Forward_DCT;

   procedure Forward_WHT (Input : Block_Coeffs; Output : out Block_Coeffs) is
      T : Block_Coeffs;
      A, B, D, E : Integer;
   begin
      for Row in 0 .. 3 loop
         A := Input (4 * Row) + Input (4 * Row + 1);
         B := Input (4 * Row + 2) + Input (4 * Row + 3);
         D := Input (4 * Row) - Input (4 * Row + 1);
         E := Input (4 * Row + 2) - Input (4 * Row + 3);
         T (4 * Row) := A + B;
         T (4 * Row + 1) := A - B;
         T (4 * Row + 2) := D - E;
         T (4 * Row + 3) := D + E;
      end loop;
      for Column in 0 .. 3 loop
         A := T (Column) + T (4 + Column);
         B := T (8 + Column) + T (12 + Column);
         D := T (Column) - T (4 + Column);
         E := T (8 + Column) - T (12 + Column);
         Output (Column) := Halved (A + B);
         Output (4 + Column) := Halved (A - B);
         Output (8 + Column) := Halved (D - E);
         Output (12 + Column) := Halved (D + E);
      end loop;
   end Forward_WHT;

   ---------------------------------------------------------------------------------------------------------------
   --  Quantisers.

   function Quantiser_For (Index : Quant_Index) return Quantiser is
     (Y1 => [DC_Quant (Index), AC_Quant (Index)],
      Y2 => [2 * DC_Quant (Index), Integer'Max (8, AC_Quant (Index) * 155 / 100)],
      UV => [Integer'Min (132, DC_Quant (Index)), AC_Quant (Index)]);

   --  The transform makes everything twice as large.
   function Step_Of (Index : Quant_Index) return Long_Float is (Long_Float (AC_Quant (Index)) / 2.0);

   function Index_For (Step : Long_Float) return Quant_Index is
   begin
      for Index in Quant_Index loop
         if Step_Of (Index) >= Step then
            return (if Index > 0 and then Step - Step_Of (Index - 1) < Step_Of (Index) - Step then Index - 1
                    else Index);
         end if;
      end loop;
      return Quant_Index'Last;
   end Index_For;

   ---------------------------------------------------------------------------------------------------------------
   --  Tokens.

   --  Categories 1 to 6 are tokens 5 to 10: the lowest level of each.
   type Base_List is array (Token range 5 .. 10) of Positive;
   Bases : constant Base_List := [5, 7, 11, 19, 35, 67];

   function Token_Of (Level : Natural) return Token is
     (case Level is
         when 0 .. 4 => Level, when 5 .. 6 => 5, when 7 .. 10 => 6, when 11 .. 18 => 7, when 19 .. 34 => 8,
         when 35 .. 66 => 9, when others => 10);

   function Bits_Of (T : Token) return Prob_List is
     (case T is
         when 5 => Cat_1, when 6 => Cat_2, when 7 => Cat_3, when 8 => Cat_4, when 9 => Cat_5, when 10 => Cat_6,
         when others => Prob_List'(1 .. 0 => 0));

   --  What the sign and the bits after a token cost.
   type Extra_Table is array (Natural range 0 .. Highest_Level) of Natural;

   function Build_Extras return Extra_Table is
      Result : Extra_Table := [0 => 0, others => One_Bit];
   begin
      for Level in 5 .. Highest_Level loop
         declare
            T : constant Token := Token_Of (Level);
            P : constant Prob_List := Bits_Of (T);
            V : constant Natural := Level - Bases (T);
         begin
            for K in P'Range loop
               Result (Level) := Result (Level) + Cost (V / 2 ** (P'Last - K) mod 2, P (K));
            end loop;
         end;
      end loop;
      return Result;
   end Build_Extras;

   Extras : constant Extra_Table := Build_Extras;

   ---------------------------------------------------------------------------------------------------------------
   --  Trees.

   procedure Follow (T : Tree; Leaf : Natural) is

      --  Whether Leaf is below Node; if so its branches have been told, from the leaf up, which is no matter for
      --  sums and is turned round for writing.
      type Step is record
         Node  : Natural := 0;
         Value : Bin := 0;
      end record;
      Path  : array (1 .. 16) of Step;
      Depth : Natural := 0;

      function Find (Node : Natural) return Boolean is
         Next : Integer;
      begin
         for Value in Bin loop
            Next := T (Node + Value);
            if (if Next <= 0 then -Next = Leaf else Find (Next)) then
               Depth := Depth + 1;
               Path (Depth) := (Node, Value);
               return True;
            end if;
         end loop;
         return False;
      end Find;

      Found : constant Boolean := Find (0);
   begin
      pragma Assert (Found, "every leaf is in its tree");
      for K in reverse 1 .. Depth loop
         Branched (Path (K).Node / 2, Path (K).Value);
      end loop;
   end Follow;

   function Leaf_Cost (T : Tree; P : Prob_List; Leaf : Natural) return Natural is
      Sum : Natural := 0;
      procedure Add (Node : Natural; Value : Bin) is
      begin
         Sum := Sum + Cost (Value, P (P'First + Node));
      end Add;
      procedure Walk is new Follow (Add);
   begin
      Walk (T, Leaf);
      return Sum;
   end Leaf_Cost;

   procedure Write_Leaf (E : in out Bool_Encoder; T : Tree; P : Prob_List; Leaf : Natural) is
      procedure Write (Node : Natural; Value : Bin) is
      begin
         Put (E, Value, P (P'First + Node));
      end Write;
      procedure Walk is new Follow (Write);
   begin
      Walk (T, Leaf);
   end Write_Leaf;

   ---------------------------------------------------------------------------------------------------------------

   --  The branches of a token: Count of them from the root, two bits less if a block cannot end there.
   type Node_List is array (Positive range 1 .. 7) of Token_Node;
   type Value_List is array (Positive range 1 .. 7) of Bin;
   type Token_Path is record
      Count  : Natural := 0;
      Nodes  : Node_List := [others => 0];
      Values : Value_List := [others => 0];
   end record;
   type Path_Table is array (Token) of Token_Path;

   function Build_Paths return Path_Table is
      Result : Path_Table;
   begin
      for T in Token loop
         declare
            procedure Add (Node : Natural; Value : Bin) is
            begin
               Result (T).Count := Result (T).Count + 1;
               Result (T).Nodes (Result (T).Count) := Token_Node (Node);
               Result (T).Values (Result (T).Count) := Value;
            end Add;
            procedure Walk is new Follow (Add);
         begin
            Walk (Coeff_Tree, T);
         end;
      end loop;
      return Result;
   end Build_Paths;

   Paths : constant Path_Table := Build_Paths;

   function Costs_For (Probs : Prob_Table) return Cost_Set is
      Result : Cost_Set;
      Sum    : Natural;
   begin
      for Kind in Block_Type loop
         for B in Band loop
            for C in Context loop
               for T in Token loop
                  Sum := 0;
                  for K in 2 .. Paths (T).Count loop
                     Sum := Sum + Cost (Paths (T).Values (K), Probs (Kind, B, C, Paths (T).Nodes (K)));
                  end loop;
                  Result (False, Kind, B, C) (T) := Sum;
                  Result (True, Kind, B, C) (T) := Sum + Cost (Paths (T).Values (1), Probs (Kind, B, C, 0));
               end loop;
            end loop;
         end loop;
      end loop;
      return Result;
   end Costs_For;

   function After (Level : Natural) return Context is (Context (Natural'Min (Level, 2)));

   ---------------------------------------------------------------------------------------------------------------

   procedure Quantise
     (Input   : Block_Coeffs;
      Kind    : Block_Type;
      Start   : Context;
      Factors : Factor_Pair;
      Costs   : Cost_Set;
      Square  : Integer_64;
      Careful : Boolean;
      Bias    : Natural;
      Levels  : out Level_List;
      Ending  : out End_Position;
      Back    : out Block_Coeffs;
      Bits    : out Natural)
   is
      First : constant Natural := (if Kind = 0 then 1 else 0);
      --  4096 times a squared difference of samples for one of coefficients: they are twice as large, and those of
      --  the second transform four times.
      Scale : constant Integer_64 := (if Kind = 1 then 256 else 1_024);
      Sizes, Rounded : array (0 .. 15) of Natural;
      Last  : Integer := -1;
      Round : constant Natural := (if Careful then 128 else 256 - Bias);

      function Step (Position : Natural) return Positive is (Factors (if Position = 0 then 0 else 1));

      procedure Set (Position, Level : Natural) is
         R : constant Natural := Zigzag (Position);
         S : constant Integer := (if Input (R) < 0 then -Level else Level);
      begin
         Levels (Position) := Integer_16 (S);
         Back (R) := S * Step (Position);
      end Set;

      --  Choose the levels that cost least, all told, from the last back to the first.
      procedure Weigh is
         Never  : constant Integer_64 := Integer_64'Last / 4;
         type Sums is array (Context) of Integer_64;
         Ahead  : Sums := [others => 0];
         Here   : Sums;
         Tail   : Integer_64 := 0;           --  the difference if everything from here on is zero
         Choice : array (0 .. 15, Context) of Integer := [others => [others => -1]];

         procedure Try (Position : Natural; C : Context; Level : Natural) is
            D    : constant Integer_64 := Integer_64 (Sizes (Position) - Level * Step (Position));
            This : constant Integer_64 :=
              D * D * Scale
              + Square * Integer_64 (Costs (C /= 0 or else Position = First, Kind, Bands (Position), C)
                                       (Token_Of (Level)) + Extras (Level))
              + Ahead (After (Level));
         begin
            if This < Here (C) then
               Here (C) := This;
               Choice (Position, C) := Level;
            end if;
         end Try;

         C        : Context := Start;
         Position : Natural := First;
      begin
         if Last < 15 then
            Ahead := [0      => Never,
                      others => 0];
            for K in Context range 1 .. 2 loop
               Ahead (K) := Square * Integer_64 (Costs (True, Kind, Bands (Last + 1), K) (End_Of_Block));
            end loop;
         end if;
         for P in reverse First .. Last loop
            Tail := Tail + Integer_64 (Sizes (P)) ** 2 * Scale;
            for K in Context loop
               if P > First or else K = Start then
                  Here (K) :=
                    (if K = 0 and then P > First then Never
                     else Tail + Square * Integer_64 (Costs (True, Kind, Bands (P), K) (End_Of_Block)));
                  Choice (P, K) := -1;
                  Try (P, K, Rounded (P));
                  if Rounded (P) > 0 then
                     Try (P, K, Rounded (P) - 1);
                     if Rounded (P) = 2 then
                        Try (P, K, 0);
                     end if;
                  end if;
               end if;
            end loop;
            Ahead := Here;
         end loop;
         while Position <= Last and then Choice (Position, C) >= 0 loop
            Set (Position, Choice (Position, C));
            if Choice (Position, C) > 0 then
               Ending := Position + 1;
            end if;
            C := After (Choice (Position, C));
            Position := Position + 1;
         end loop;
      end Weigh;

      C     : Context := Start;
      Level : Natural;
   begin
      Levels := [others => 0];
      Back := [others => 0];
      Ending := 0;
      for P in First .. 15 loop
         Sizes (P) := abs Input (Zigzag (P));
         if 256 * Sizes (P) >= (256 - Round) * Step (P) then
            Rounded (P) := Natural'Min (Highest_Level, (Sizes (P) + Step (P) * Round / 256) / Step (P));
            if Rounded (P) > 0 then
               Last := P;
            end if;
         else
            Rounded (P) := 0;
         end if;
      end loop;
      if Last >= First then
         if Careful then
            Weigh;
         else
            for P in First .. Last loop
               if Rounded (P) > 0 then
                  Set (P, Rounded (P));
               end if;
            end loop;
            Ending := Last + 1;
         end if;
      end if;
      Bits := 0;
      for P in First .. Ending - 1 loop
         Level := abs Integer (Levels (P));
         Bits := Bits
           + Costs (C /= 0 or else P = First, Kind, Bands (P), C) (Token_Of (Level)) + Extras (Level);
         C := After (Level);
      end loop;
      if Ending < 16 then
         Bits := Bits + Costs (True, Kind, Bands (Natural'Max (First, Ending)), C) (End_Of_Block);
      end if;
   end Quantise;

   ---------------------------------------------------------------------------------------------------------------

   --  Tell every token with its place, and whether the block could end before it.
   generic
      with procedure Told (T : Token; Level : Integer; Fresh : Boolean; B : Band; C : Context);
   procedure Tell (Levels : Level_List; Ending : End_Position; Kind : Block_Type; Start : Context);

   procedure Tell (Levels : Level_List; Ending : End_Position; Kind : Block_Type; Start : Context) is
      First : constant Natural := (if Kind = 0 then 1 else 0);
      C     : Context := Start;
      Fresh : Boolean := True;
      Level : Integer;
   begin
      for P in First .. Ending - 1 loop
         Level := Integer (Levels (P));
         Told (Token_Of (abs Level), Level, Fresh, Bands (P), C);
         C := After (abs Level);
         Fresh := Level /= 0;
      end loop;
      if Ending < 16 then
         Told (End_Of_Block, 0, True, Bands (Natural'Max (First, Ending)), C);
      end if;
   end Tell;

   procedure Count_Block
     (Levels : Level_List; Ending : End_Position; Kind : Block_Type; Start : Context; Counts : in out Token_Counts)
   is
      procedure Add (T : Token; Level : Integer; Fresh : Boolean; B : Band; C : Context) is
         pragma Unreferenced (Level);
      begin
         for K in (if Fresh then 1 else 2) .. Paths (T).Count loop
            declare
               N : Natural renames Counts (Kind, B, C, Paths (T).Nodes (K)) (Paths (T).Values (K));
            begin
               N := N + 1;
            end;
         end loop;
      end Add;
      procedure Tell_All is new Tell (Add);
   begin
      Tell_All (Levels, Ending, Kind, Start);
   end Count_Block;

   procedure Write_Block
     (E : in out Bool_Encoder; Levels : Level_List; Ending : End_Position; Kind : Block_Type; Start : Context;
      Probs : Prob_Table)
   is
      procedure Write (T : Token; Level : Integer; Fresh : Boolean; B : Band; C : Context) is
      begin
         for K in (if Fresh then 1 else 2) .. Paths (T).Count loop
            Put (E, Paths (T).Values (K), Probs (Kind, B, C, Paths (T).Nodes (K)));
         end loop;
         if T in Bases'Range then
            declare
               P : constant Prob_List := Bits_Of (T);
            begin
               for K in P'Range loop
                  Put (E, (abs Level - Bases (T)) / 2 ** (P'Last - K) mod 2, P (K));
               end loop;
            end;
         end if;
         if Level /= 0 then
            Put_Flag (E, Level < 0);
         end if;
      end Write;
      procedure Tell_All is new Tell (Write);
   begin
      Tell_All (Levels, Ending, Kind, Start);
   end Write_Block;

   ---------------------------------------------------------------------------------------------------------------
   --  Vectors (section 17). The probabilities of a component: 0 whether it is long, 1 the sign, 2 .. 8 the tree of
   --  short ones, 9 .. 18 the bits of long ones.

   generic
      with procedure Branched (Index : Natural; Value : Bin);
   procedure Tell_Component (Value : Integer);

   procedure Tell_Component (Value : Integer) is
      X : constant Natural := abs Value;
      procedure Short (Node : Natural; Value : Bin) is
      begin
         Branched (2 + Node, Value);
      end Short;
      procedure Walk is new Follow (Short);
      function Bit (N : Natural) return Bin is (X / 2 ** N mod 2);
   begin
      if X < 8 then
         Branched (0, 0);
         Walk (Small_MV_Tree, X);
      else
         Branched (0, 1);
         for N in 0 .. 2 loop
            Branched (9 + N, Bit (N));
         end loop;
         for N in reverse 4 .. 9 loop
            Branched (9 + N, Bit (N));
         end loop;
         if X >= 16 then
            Branched (9 + 3, Bit (3));
         end if;
      end if;
      if X /= 0 then
         Branched (1, Boolean'Pos (Value < 0));
      end if;
   end Tell_Component;

   function Costs_For (Probs : MV_Prob_Pair) return Vector_Costs is
      Result : Vector_Costs := [others => [others => 0]];
   begin
      for Part in 0 .. 1 loop
         for Value in -Longest .. Longest loop
            declare
               procedure Add (Index : Natural; Value_Of : Bin) is
               begin
                  Result (Part, Value) := Result (Part, Value) + Cost (Value_Of, Probs (Part) (Index));
               end Add;
               procedure Tell is new Tell_Component (Add);
            begin
               Tell (Value);
            end;
         end loop;
      end loop;
      return Result;
   end Costs_For;

   procedure Count_Difference (Row, Col : Integer; Counts : in out Vector_Counts) is
      Part : Natural := 0;
      procedure Add (Index : Natural; Value : Bin) is
      begin
         Counts (Part, Index) (Value) := Counts (Part, Index) (Value) + 1;
      end Add;
      procedure Tell is new Tell_Component (Add);
   begin
      Tell (Row);
      Part := 1;
      Tell (Col);
   end Count_Difference;

   procedure Write_Difference (E : in out Bool_Encoder; Row, Col : Integer; Probs : MV_Prob_Pair) is
      Part : Natural := 0;
      procedure Write (Index : Natural; Value : Bin) is
      begin
         Put (E, Value, Probs (Part) (Index));
      end Write;
      procedure Tell is new Tell_Component (Write);
   begin
      Tell (Row);
      Part := 1;
      Tell (Col);
   end Write_Difference;

   ---------------------------------------------------------------------------------------------------------------

   function Look_Around (Grid : MB_Grid; Row, Col : Natural) return Surroundings is
      Above      : MB_Info renames Grid (Row - 1, Col);
      Left       : MB_Info renames Grid (Row, Col - 1);
      Above_Left : MB_Info renames Grid (Row - 1, Col - 1);
      Found      : array (0 .. 3) of Motion_Vector := [others => (0, 0)];
      Counts     : array (0 .. 3) of Natural := [others => 0];
      Last       : Natural := 0;
      Result     : Surroundings;

      function Within (V : Motion_Vector) return Motion_Vector is
        ((Row => Clamp (V.Row, -((Row + 1) * 128), (Grid'Last (1) + 1 - Row) * 128),
          Col => Clamp (V.Col, -((Col + 1) * 128), (Grid'Last (2) + 1 - Col) * 128)));

      procedure Census (N : MB_Info; Weight : Positive) is
      begin
         if N.Ref > 0 then
            if N.MV = (0, 0) then
               Counts (0) := Counts (0) + Weight;
            else
               if Last = 0 or else N.MV /= Found (Last) then
                  Last := Last + 1;
                  Found (Last) := N.MV;
               end if;
               Counts (Last) := Counts (Last) + Weight;
            end if;
         end if;
      end Census;
   begin
      Census (Above, 2);
      Census (Left, 2);
      Census (Above_Left, 1);
      if Counts (3) > 0 and then Found (3) = Found (1) then
         Counts (1) := Counts (1) + 1;
      end if;
      Counts (3) := (Boolean'Pos (Above.Y_Mode = Split_MV) + Boolean'Pos (Left.Y_Mode = Split_MV)) * 2
        + Boolean'Pos (Above_Left.Y_Mode = Split_MV);
      if Counts (2) > Counts (1) then
         declare
            N : constant Natural := Counts (1);
            V : constant Motion_Vector := Found (1);
         begin
            Counts (1) := Counts (2);
            Counts (2) := N;
            Found (1) := Found (2);
            Found (2) := V;
         end;
      end if;
      if Counts (1) >= Counts (0) then
         Found (0) := Found (1);
      end if;
      Result.Best := Within (Found (0));
      Result.Nearest := Within (Found (1));
      Result.Near := Within (Found (2));
      for K in Result.Probs'Range loop
         Result.Probs (K) := Mode_Contexts (Counts (K), K);
      end loop;
      return Result;
   end Look_Around;

   procedure Look_Around
     (Grid        : MB_Grid;
      Row, Col    : Natural;
      B           : Natural;
      M           : MB_Info;
      Left, Above : out Motion_Vector;
      Probs       : out Prob_List)
   is
      function Vector_Of (N : MB_Info; K : Natural) return Motion_Vector is
        (if N.Y_Mode = Split_MV then N.MVs (K) else N.MV);
      Which : Natural;
   begin
      Left := (if B mod 4 /= 0 then M.MVs (B - 1) else Vector_Of (Grid (Row, Col - 1), B + 3));
      Above := (if B >= 4 then M.MVs (B - 4) else Vector_Of (Grid (Row - 1, Col), B + 12));
      Which := (if Left = Above then (if Left = (0, 0) then 4 else 3)
                elsif Above = (0, 0) then 2 elsif Left = (0, 0) then 1 else 0);
      for K in Probs'Range loop
         Probs (K) := Sub_MV_Probs (Which, K);
      end loop;
   end Look_Around;

   function First_Of (Partition, Part : Natural) return Natural is
   begin
      for B in 0 .. 15 loop
         if Partitions_Of (Partition, B) = Part then
            return B;
         end if;
      end loop;
      raise Program_Error with "a part without blocks";
   end First_Of;

   function Partition_Of (M : MB_Info) return Natural is
   begin
      for Partition in 0 .. 2 loop
         if (for all B in 0 .. 15 => M.MVs (B) = M.MVs (First_Of (Partition, Partitions_Of (Partition, B)))) then
            return Partition;
         end if;
      end loop;
      return 3;
   end Partition_Of;

end Videolib.Internal.Encoders.VP8_Blocks;
