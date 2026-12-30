separate (Videolib.Internal.Codecs.VP9.Coding_Search)
overriding procedure Run (Item : in out Row_Job; Part : Natural) is

   Short  : Shortcuts renames Shortcuts_For (Item.How);
   Fast   : constant Boolean := Item.How = Encoders.Fast;
   Best   : constant Boolean := Item.How = Encoders.Best;

   W      : Work_Frame renames Item.W.all;
   H      : Frame_Header renames W.Model.Header;
   Grid   : Mode_Grid renames W.Model.Grid.all;
   Costs  : Mode_Costs renames W.Costs;
   Square : Integer_64 renames Item.Square;
   Lambda : Positive renames Item.Lambda;
   Q      : constant Quantiser := (DC => W.DC, AC => W.AC, Lambda => Float (Square) / 64.0 * 0.95);
   Q_32   : constant Quantiser := (DC => W.DC, AC => W.AC, Lambda => Float (Square) / 256.0 * 0.95);

   Here   : Block_Place;
   Left   : Flow_Table := [others => [others => 0]];
   Left_Part : Part_Line := [others => 0];
   Stores : Regions_Access := new Region_List;
   Bank   : Bench_Access := new Bench;
   Guesses : Estimate_List;

   function Shift_Of (P : Plane_Index) return Natural is (if P = 0 then 0 else 1);
   function Bit (B : Boolean) return Flag is (if B then 1 else 0);
   function Weight (Bits : Natural) return Natural is
     (Natural (Integer_64 (Lambda) * Integer_64 (Bits) / 256));

   --  The planes of the picture that is coded, and of the source.
   function Stride_Of (P : Plane_Index) return Positive is (W.Model.Pool (0).Planes (P).Stride);
   function Source_Stride (P : Plane_Index) return Positive is (Stills.Stride_Of (Item.From.all, Natural (P)));

   ---------------------------------------------------------------------------------------------------------------
   --  Regions.

   function Contexts_At (Row, Col : Natural; Log : Natural) return Contexts is
      Result : Contexts;
   begin
      for P in Plane_Index loop
         for K in 0 .. 2 * 2 ** Log / 2 ** Shift_Of (P) - 1 loop
            --  The second half of a square looks past the end of the row.
            if 2 * Col / 2 ** Shift_Of (P) + K < 16 * H.SB_Cols / 2 ** Shift_Of (P) then
               Result.Above (P, K) := W.Model.Above_Nonzero (P) (2 * Col / 2 ** Shift_Of (P) + K);
            end if;
            Result.Left (P, K) := Left (P, (2 * Row / 2 ** Shift_Of (P) + K) mod 16);
         end loop;
      end loop;
      for K in 0 .. 2 ** Log - 1 loop
         if Col + K < 8 * H.SB_Cols then
            Result.Above_Part (K) := W.Model.Above_Part (Col + K);
         end if;
         Result.Left_Part (K) := Left_Part ((Row + K) mod 8);
      end loop;
      return Result;
   end Contexts_At;

   procedure Put_Contexts (From : Contexts; Row, Col : Natural; Log : Natural) is
   begin
      for P in Plane_Index loop
         for K in 0 .. 2 * 2 ** Log / 2 ** Shift_Of (P) - 1 loop
            W.Model.Above_Nonzero (P) (2 * Col / 2 ** Shift_Of (P) + K) := From.Above (P, K);
            Left (P, (2 * Row / 2 ** Shift_Of (P) + K) mod 16) := From.Left (P, K);
         end loop;
      end loop;
      for K in 0 .. 2 ** Log - 1 loop
         W.Model.Above_Part (Col + K) := From.Above_Part (K);
         Left_Part ((Row + K) mod 8) := From.Left_Part (K);
      end loop;
   end Put_Contexts;

   procedure Copy_Square
     (From : Pixel_Array; First : Natural; Stride : Positive; Size : Positive; Into : in out Pixel_Array;
      At_Into : Natural; Stride_Into : Positive)
   is
      Strip : constant Positive := Positive'Min (16, Size);
   begin
      for K in 0 .. Size / Strip - 1 loop
         Measures.Copy (From, First + K * Strip, Stride, Strip, Size, Into, At_Into + K * Strip, Stride_Into);
      end loop;
   end Copy_Square;

   procedure Save (Into : in out Region; Row, Col : Natural; Log : Natural) is
      Side  : constant Positive := 2 ** Log;
      Size  : Positive;
      First : Natural;
      At_P  : Natural;
      Wide  : Positive;
   begin
      for Y in 0 .. Side - 1 loop
         for X in 0 .. Side - 1 loop
            Into.Grid (Y, X) := Grid (Row + Y, Col + X);
            Into.UV (Y, X) := W.UV_Modes (Row + Y, Col + X);
         end loop;
      end loop;
      for P in Plane_Index loop
         declare
            Data : Pixel_Array renames W.Model.Pool (0).Planes (P).Data.all;
            Copy : Plane_Copy renames Into.Planes (P);
         begin
            Size := 8 * Side / 2 ** Shift_Of (P);
            Wide := Stride_Of (P);
            At_P := Row * 8 / 2 ** Shift_Of (P) * Wide + Col * 8 / 2 ** Shift_Of (P);
            Copy_Square (Data, At_P, Wide, Size, Copy.Pixels, 0, 64);
            First := Place_Of (H.SB_Cols, P, 2 * Col / 2 ** Shift_Of (P), 2 * Row / 2 ** Shift_Of (P));
            Copy.Levels (0 .. Size * Size - 1) := W.Levels (P) (16 * First .. 16 * First + Size * Size - 1);
            Copy.Ends (0 .. Size * Size / 16 - 1) := W.Ends (P) (First .. First + Size * Size / 16 - 1);
         end;
      end loop;
      Into.After := Contexts_At (Row, Col, Log);
   end Save;

   procedure Restore (From : Region; Row, Col : Natural; Log : Natural) is
      Side  : constant Positive := 2 ** Log;
      Size  : Positive;
      First : Natural;
      At_P  : Natural;
      Wide  : Positive;
   begin
      for Y in 0 .. Side - 1 loop
         for X in 0 .. Side - 1 loop
            Grid (Row + Y, Col + X) := From.Grid (Y, X);
            W.UV_Modes (Row + Y, Col + X) := From.UV (Y, X);
         end loop;
      end loop;
      for P in Plane_Index loop
         declare
            Data : Pixel_Array renames W.Model.Pool (0).Planes (P).Data.all;
            Copy : Plane_Copy renames From.Planes (P);
         begin
            Size := 8 * Side / 2 ** Shift_Of (P);
            Wide := Stride_Of (P);
            At_P := Row * 8 / 2 ** Shift_Of (P) * Wide + Col * 8 / 2 ** Shift_Of (P);
            Copy_Square (Copy.Pixels, 0, 64, Size, Data, At_P, Wide);
            First := Place_Of (H.SB_Cols, P, 2 * Col / 2 ** Shift_Of (P), 2 * Row / 2 ** Shift_Of (P));
            W.Levels (P) (16 * First .. 16 * First + Size * Size - 1) := Copy.Levels (0 .. Size * Size - 1);
            W.Ends (P) (First .. First + Size * Size / 16 - 1) := Copy.Ends (0 .. Size * Size / 16 - 1);
         end;
      end loop;
      Put_Contexts (From.After, Row, Col, Log);
   end Restore;

   ---------------------------------------------------------------------------------------------------------------
   --  A block.

   --  Its place and size; the sides in 4x4 blocks of a plane.
   Row, Col  : Natural := 0;
   Size      : Natural range 0 .. 12 := 12;
   Rows_8, Cols_8 : Positive := 1;
   Before    : Contexts;                    --  the contexts before it

   function Wide_4 (P : Plane_Index) return Positive is (2 * Cols_8 / 2 ** Shift_Of (P));
   function High_4 (P : Plane_Index) return Positive is (2 * Rows_8 / 2 ** Shift_Of (P));
   function X_4 (P : Plane_Index) return Natural is (2 * Col / 2 ** Shift_Of (P));
   function Y_4 (P : Plane_Index) return Natural is (2 * Row / 2 ** Shift_Of (P));
   function Limit_X4 (P : Plane_Index) return Positive is (2 * H.MI_Cols / 2 ** Shift_Of (P));
   function Limit_Y4 (P : Plane_Index) return Positive is (2 * H.MI_Rows / 2 ** Shift_Of (P));
   function Source_At (P : Plane_Index) return Natural is (4 * Y_4 (P) * Source_Stride (P) + 4 * X_4 (P));
   function Pixel_At (P : Plane_Index) return Natural is (4 * Y_4 (P) * Stride_Of (P) + 4 * X_4 (P));

   --  The context of the first coefficient of a transform block at (X, Y) in the block, in 4x4 blocks.
   function Start_Of (Above, Beside : Part_Flow; P : Plane_Index; Tx : Tx_Range; X, Y : Natural) return Natural is
      A, L : Flag := 0;
   begin
      for K in 0 .. 2 ** Tx - 1 loop
         if X_4 (P) + X + K < Limit_X4 (P) then
            A := Flag'Max (A, Above (X + K));
         end if;
         if Y_4 (P) + Y + K < Limit_Y4 (P) then
            L := Flag'Max (L, Beside (Y + K));
         end if;
      end loop;
      return A + L;
   end Start_Of;

   function Scaled (Error : Float; Tx : Tx_Range) return Integer_64 is
     (Integer_64 (Error * (if Tx = 3 then 256.0 else 64.0)));

   --  Squared differences of the part of the block that is in the picture, times 4096.
   function Squares (P : Plane_Index; B : Pixel_Array) return Integer_64 is
      Unit  : constant Positive := (if P = 0 then 8 else 4);
      Cols  : constant Positive := Positive'Min (Cols_8, H.MI_Cols - Col);
      Rows  : constant Positive := Positive'Min (Rows_8, H.MI_Rows - Row);
      A     : Pixel_Array renames Item.From.Planes (Natural (P)).all;
      Sum   : Natural := 0;
   begin
      if Cols = Cols_8 and then Rows = Rows_8 then
         Sum := Motion.Squares
           (A, Source_At (P), Source_Stride (P), B, 0, 64, 4 * Wide_4 (P), 4 * High_4 (P));
      else
         for Y in 0 .. Rows - 1 loop
            for X in 0 .. Cols - 1 loop
               Sum := Sum + Measures.Squares
                 (A, Source_At (P) + Unit * (Y * Source_Stride (P) + X), Source_Stride (P),
                  B, Unit * (64 * Y + X), 64, Unit, Unit);
            end loop;
         end loop;
      end if;
      return 4_096 * Integer_64 (Sum);
   end Squares;

   Residue : Residual_Block := [others => 0.0];

   ---------------------------------------------------------------------------------------------------------------
   --  Costs of modes.

   function Skip_Context return Natural is
     ((if Here.Avail_U then Bit (Grid (Row - 1, Col).Skip) else 0)
      + (if Here.Avail_L then Bit (Grid (Row, Col - 1).Skip) else 0));

   function Tx_Cost (Tx : Tx_Range) return Natural is
      Most        : constant Natural := Max_Txsize_Lookup (Size);
      Above, Beside : Natural := Most;
   begin
      if Size < Block_8x8 then
         return 0;
      end if;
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
      return Natural (Costs.Tx (Most, Bit (Above + Beside > Most), Tx));
   end Tx_Cost;

   function Inter_Context return Natural is
     (if Here.Avail_U and then Here.Avail_L
      then (if Here.Left_Intra and then Here.Above_Intra then 3 else Bit (Here.Left_Intra or else Here.Above_Intra))
      elsif Here.Avail_U or else Here.Avail_L
      then 2 * Bit (if Here.Avail_U then Here.Above_Intra else Here.Left_Intra)
      else 0);

   function Filter_Context return Natural is
      Beside : constant Natural :=
        (if Here.Avail_L and then Here.Left_Ref (0) > Intra_Frame then Grid (Row, Col - 1).Filter else 3);
      Above  : constant Natural :=
        (if Here.Avail_U and then Here.Above_Ref (0) > Intra_Frame then Grid (Row - 1, Col).Filter else 3);
   begin
      return (if Beside = Above then Beside elsif Beside = 3 then Above elsif Above = 3 then Beside else 3);
   end Filter_Context;

   function Reference_Cost (Refs : Reference_Pair) return Natural is
      Sum  : Natural := Natural (Costs.Is_Inter (Inter_Context, 1));
      Both : constant Boolean := Refs (1) > Intra_Frame;
   begin
      if H.Reference_Mode = Reference_Mode_Select then
         Sum := Sum + Natural (Costs.Comp_Mode (Comp_Mode_Context (Here, H), Bit (Both)));
      end if;
      if Both then
         return Sum + Natural (Costs.Comp_Ref (Comp_Ref_Context (Here, H), Bit (Refs (0) = H.Comp_Var_Ref (1))));
      end if;
      Sum := Sum + Natural (Costs.Single_Ref (Single_Ref_P1_Context (Here), 0, Bit (Refs (0) /= Last_Frame)));
      return (if Refs (0) = Last_Frame then Sum
              else Sum + Natural (Costs.Single_Ref (Single_Ref_P2_Context (Here), 1,
                                                    Bit (Refs (0) = Altref_Frame))));
   end Reference_Cost;

   --  Put what was chosen into the grid.
   procedure Set_Grid (M : Mode_Info; UV : Natural) is
   begin
      for Y in 0 .. Rows_8 - 1 loop
         for X in 0 .. Cols_8 - 1 loop
            Grid (Row + Y, Col + X) := M;
            W.UV_Modes (Row + Y, Col + X) := Unsigned_8 (UV);
         end loop;
      end loop;
   end Set_Grid;

   ---------------------------------------------------------------------------------------------------------------
   --  Prediction from other pictures.

   function To_Vector (V : Motion_Vector) return Motion.Vector is ((Integer_16 (V.Row), Integer_16 (V.Col)));
   function To_Vector (V : Motion.Vector) return Motion_Vector is ((Integer (V.Row), Integer (V.Col)));

   function Usable (Ref : Reference; V : Motion_Vector) return Boolean is
     (V.Row in -16_000 .. 16_000 and then V.Col in -16_000 .. 16_000
      and then Motion.Usable (W.Refs (Ref) (0), 8 * Col, 8 * Row, V.Row, V.Col, 8 * Cols_8, 8 * Rows_8));

   procedure Predict_One (P : Plane_Index; Ref : Reference; V : Motion_Vector; Filter : Natural;
                          Into : in out Pixel_Array) is
   begin
      if P = 0 then
         Motion.Fetch (W.Refs (Ref) (0), 8 * Col, 8 * Row, To_Vector (V), 8 * Cols_8, 8 * Rows_8, Kernels (Filter),
                       Into, 0, 64);
      else
         Motion.Fetch_Fine (W.Refs (Ref) (P), 4 * Col, 4 * Row, V.Row, V.Col, 4 * Cols_8, 4 * Rows_8,
                            Fine_Kernels (Filter), Into, 0, 64);
      end if;
   end Predict_One;

   procedure Predict_From (P : Plane_Index; C : Choice; Into : in out Pixel_Array) is
      Width : constant Positive := 4 * Wide_4 (P);
      Step  : constant Positive := Positive'Min (16, Width);
   begin
      if C.Refs (1) <= Intra_Frame then
         Predict_One (P, C.Refs (0), C.MVs (0), C.Filter, Into);
      else
         Predict_One (P, C.Refs (0), C.MVs (0), C.Filter, Bank.First);
         Predict_One (P, C.Refs (1), C.MVs (1), C.Filter, Bank.Other);
         for X in 0 .. Width / Step - 1 loop
            Measures.Average
              (Bank.First, X * Step, 64, Bank.Other, X * Step, 64, Step, 4 * High_4 (P), Into, X * Step, 64);
         end loop;
      end if;
   end Predict_From;

   --  Transform and quantise a plane of the difference from Bank.Guess.
   procedure Code_Plane (P : Plane_Index; Tx : Tx_Range) is
      C      : Coded_Plane renames Bank.Coded (P);
      Step   : constant Positive := 2 ** Tx;
      Scan   : constant not null Scan_Access := Scan_Of (Tx, VP9_Transforms.DCT_DCT);
      X, Y   : Natural := 0;
      Place  : Natural;
      Ending : Natural;
      Error  : Float;
      Bits   : Natural;
   begin
      for K in Part_Flow'Range loop
         C.Above (K) := Before.Above (P, K);
         C.Left (K) := Before.Left (P, K);
      end loop;
      C.Error := 0;
      C.Bits := 0;
      C.Any := False;
      while Y < High_4 (P) loop
         X := 0;
         while X < Wide_4 (P) loop
            Place := 2 * Spread (Y) + Spread (X);
            Ending := 0;
            if X_4 (P) + X < Limit_X4 (P) and then Y_4 (P) + Y < Limit_Y4 (P) then
               Subtract
                 (Item.From.Planes (Natural (P)).all, Source_At (P) + 4 * (Y * Source_Stride (P) + X),
                  Source_Stride (P), Bank.Guess (P), 4 * (64 * Y + X), 64, Tx, Residue);
               Forward (Residue, Tx, VP9_Transforms.DCT_DCT);
               Quantise
                 (Residue, Tx, Scan.all, Costs.Tokens, P > 0, True, Start_Of (C.Above, C.Left, P, Tx, X, Y),
                  (if Tx = 3 then Q_32 else Q), C.Levels, 16 * Place, Ending, Error, Bits);
               C.Error := C.Error + Scaled (Error, Tx);
               C.Bits := C.Bits + Bits;
            end if;
            C.Ends (Place) := Unsigned_16 (Ending);
            C.Any := C.Any or else Ending > 0;
            for K in 0 .. Step - 1 loop
               C.Above (X + K) := Bit (Ending > 0);
               C.Left (Y + K) := Bit (Ending > 0);
            end loop;
            X := X + Step;
         end loop;
         Y := Y + Step;
      end loop;
   end Code_Plane;

   --  Put a predicted plane, and its coefficients if there are any, into the frame.
   procedure Commit_Plane (P : Plane_Index; Tx : Tx_Range; Coded : Boolean) is
      C     : Coded_Plane renames Bank.Coded (P);
      Data  : Pixel_Array renames W.Model.Pool (0).Planes (P).Data.all;
      Step  : constant Positive := 2 ** Tx;
      First : constant Natural := Place_Of (H.SB_Cols, P, X_4 (P), Y_4 (P));
      Width : constant Positive := 4 * Wide_4 (P);
      Tile  : constant Positive := Positive'Min (16, Width);
      X, Y  : Natural := 0;
      Place, Ending : Natural;
   begin
      for K in 0 .. Width / Tile - 1 loop
         Measures.Copy (Bank.Guess (P), K * Tile, 64, Tile, 4 * High_4 (P), Data, Pixel_At (P) + K * Tile,
                        Stride_Of (P));
      end loop;
      while Y < High_4 (P) loop
         X := 0;
         while X < Wide_4 (P) loop
            Place := 2 * Spread (Y) + Spread (X);
            Ending := (if Coded then Natural (C.Ends (Place)) else 0);
            W.Ends (P) (First + Place) := Unsigned_16 (Ending);
            if Ending > 0 then
               W.Levels (P) (16 * (First + Place) .. 16 * (First + Place) + Ending - 1) :=
                 C.Levels (16 * Place .. 16 * Place + Ending - 1);
               Add (C.Levels, 16 * Place, Ending, Tx, VP9_Transforms.DCT_DCT,
                    Scan_Of (Tx, VP9_Transforms.DCT_DCT).all, W.DC, W.AC, Data,
                    Pixel_At (P) + 4 * (Y * Stride_Of (P) + X), Stride_Of (P));
            end if;
            X := X + Step;
         end loop;
         Y := Y + Step;
      end loop;
      for K in 0 .. Wide_4 (P) - 1 loop
         W.Model.Above_Nonzero (P) (X_4 (P) + K) := (if Coded then C.Above (K) else 0);
      end loop;
      for K in 0 .. High_4 (P) - 1 loop
         Left (P, (Y_4 (P) + K) mod 16) := (if Coded then C.Left (K) else 0);
      end loop;
   end Commit_Plane;

   --  What the bank holds.
   Held       : Choice;
   Held_Tx    : Tx_Range := 0;
   Held_UV    : Integer := -1;             --  the size of the transforms of chroma
   Held_Skip  : Boolean := False;
   Held_Any   : Boolean := False;
   Bare       : Integer_64 := 0;           --  the errors of the prediction alone

   function UV_Size (Tx : Tx_Range) return Tx_Range is (Chroma_Tx_Size (Size, Tx, H.Format));

   --  Code the block with a choice.
   procedure Evaluate (C : Choice; Tx : Tx_Range; J : out Integer_64) is
      Skipped : Integer_64;
      Ctx     : constant Natural := Skip_Context;
   begin
      if not Held_Any or else C /= Held then
         Bare := 0;
         for P in Plane_Index loop
            Predict_From (P, C, Bank.Guess (P));
            Bare := Bare + Squares (P, Bank.Guess (P));
         end loop;
         Held_UV := -1;
         Held := C;
         Held_Any := True;
      end if;
      Code_Plane (0, Tx);
      if Held_UV /= UV_Size (Tx) then
         Held_UV := UV_Size (Tx);
         Code_Plane (1, Held_UV);
         Code_Plane (2, Held_UV);
      end if;
      Held_Tx := Tx;
      Skipped := Bare + Square * Integer_64 (C.Bits + Natural (Costs.Skip (Ctx, 1)));
      J := Never;
      if (for some B of Bank.Coded => B.Any) then
         J := Bank.Coded (0).Error + Bank.Coded (1).Error + Bank.Coded (2).Error
           + Square * Integer_64 (C.Bits + Natural (Costs.Skip (Ctx, 0)) + Tx_Cost (Tx) + Bank.Coded (0).Bits
                                  + Bank.Coded (1).Bits + Bank.Coded (2).Bits);
      end if;
      Held_Skip := Skipped <= J;
      J := Integer_64'Min (J, Skipped);
   end Evaluate;

   ---------------------------------------------------------------------------------------------------------------
   --  A first look at a superblock.

   procedure Look (SB_Row, SB_Col : Natural) is
      Plan : Motion.Search_Plan := (How => Item.How, Lambda => Lambda, Whole => True, Step => 2, others => <>);
      A    : Pixel_Array renames Item.From.Planes (0).all;
      Wide : constant Positive := Source_Stride (0);

      function In_Picture (R, C : Natural) return Boolean is (R < H.MI_Rows and then C < H.MI_Cols);

      function At_Source (R, C : Natural) return Natural is (8 * (R * Wide + C));

      --  The vector of a coded block near by, if it has one for the reference.
      function Coded (R, C : Integer; Ref : Reference) return Motion.Vector is
      begin
         if R in 0 .. H.MI_Rows - 1 and then C in 0 .. H.MI_Cols - 1 then
            for L in 0 .. 1 loop
               if Grid (R, C).Refs (L) = Ref then
                  return To_Vector (Grid (R, C).Sub_MVs (L, 3));
               end if;
            end loop;
         end if;
         return (0, 0);
      end Coded;

      --  A half of a square with the vector of the whole one or of a smaller one in it.
      function Half_Cost (R, C, Log, Kind : Natural) return Natural is
         Half  : constant Natural := 2 ** (Log - 1);
         Sum   : Natural := 0;
         Least : Natural;
      begin
         for Part in 0 .. 1 loop
            declare
               Row_P : constant Natural := R + (if Kind = 1 then Part * Half else 0);
               Col_P : constant Natural := C + (if Kind = 2 then Part * Half else 0);
               W_P   : constant Positive := 8 * (if Kind = 1 then 2 * Half else Half);
               H_P   : constant Positive := 8 * (if Kind = 1 then Half else 2 * Half);
               E     : Square_Guess renames Guesses (Estimate_At (R, C, Log));

               procedure Try (V : Motion.Vector; Ref : Reference) is
               begin
                  if Motion.Usable (W.Refs (Ref) (0), 8 * Col_P, 8 * Row_P, Integer (V.Row), Integer (V.Col), W_P, H_P)
                  then
                     Least := Natural'Min
                       (Least, 16 * Motion.Difference
                          (A, At_Source (Row_P, Col_P), Wide, W.Refs (Ref) (0).Data.all,
                           W.Refs (Ref) (0).Origin
                           + (8 * Row_P + Integer (V.Row) / 8) * W.Refs (Ref) (0).Stride + 8 * Col_P
                           + Integer (V.Col) / 8,
                           W.Refs (Ref) (0).Stride, W_P, H_P));
                  end if;
               end Try;
            begin
               if In_Picture (Row_P, Col_P) then
                  Least := Natural'Last;
                  for Ref in E.Costs'Range loop
                     if E.Costs (Ref) = E.Least then
                        Try (E.Vectors (Ref), Ref);
                     end if;
                  end loop;
                  for K in 0 .. 1 loop
                     declare
                        Row_K : constant Natural := Row_P + (if Kind = 2 then K * Half else 0);
                        Col_K : constant Natural := Col_P + (if Kind = 1 then K * Half else 0);
                        Small : Square_Guess renames Guesses (Estimate_At (Row_K, Col_K, Log - 1));
                     begin
                        if In_Picture (Row_K, Col_K) then
                           for Ref in Small.Costs'Range loop
                              if Small.Costs (Ref) = Small.Least and then Small.Least < Natural'Last then
                                 Try (Small.Vectors (Ref), Ref);
                              end if;
                           end loop;
                        end if;
                     end;
                  end loop;
                  Sum := Sum + Natural'Min (Least, 100_000_000) + Weight (4 * 256);
               end if;
            end;
         end loop;
         return Sum;
      end Half_Cost;

      function Cheapest (E : Square_Guess) return Natural is
        (Natural'Min (Natural'Min (E.Least, E.Tree),
                      (if E.Halves (1) = 0 then E.Least else Natural'Min (E.Halves (1), E.Halves (2)))));
   begin
      Guesses := [others => <>];
      for Log in reverse 0 .. 3 loop
         for Y in 0 .. 2 ** (3 - Log) - 1 loop
            for X in 0 .. 2 ** (3 - Log) - 1 loop
               declare
                  Side : constant Positive := 2 ** Log;
                  R    : constant Natural := 8 * SB_Row + Y * Side;
                  C    : constant Natural := 8 * SB_Col + X * Side;
                  E    : Square_Guess renames Guesses (Estimate_At (R, C, Log));
                  Start, Second, Third : Motion.Vector;
                  Cost : Natural;
               begin
                  if In_Picture (R, C) then
                     E.Least := Natural'Last;
                     Plan.Wide := Log >= 2;
                     for Ref in E.Costs'Range loop
                        if W.Refs (Ref) /= null then
                           if Log = 3 then
                              Start := Coded (R, C - 1, Ref);
                              Second := Coded (R - 1, C, Ref);
                              Third := Coded (R - 1, C + 8, Ref);
                           else
                              Start := Guesses (Estimate_At (R, C, Log + 1)).Vectors (Ref);
                              Second := (if X > 0 then Guesses (Estimate_At (R, C - Side, Log)).Vectors (Ref)
                                         else Start);
                              Third := (if Y > 0 then Guesses (Estimate_At (R - Side, C, Log)).Vectors (Ref)
                                        else Start);
                           end if;
                           Motion.Search
                             (A, At_Source (R, C), Wide, W.Refs (Ref) (0), 8 * C, 8 * R, 8 * Side, 8 * Side,
                              Kernels (0), Costs.Vectors (False), Plan, Start, [Second, Third],
                              E.Vectors (Ref), Cost);
                           if Cost < Natural'Last then
                              E.Costs (Ref) := Cost + Weight (Ref * 256);
                              E.Least := Natural'Min (E.Least, E.Costs (Ref));
                           end if;
                        end if;
                     end loop;
                  end if;
               end;
            end loop;
         end loop;
      end loop;
      for Log in 0 .. 3 loop
         for Y in 0 .. 2 ** (3 - Log) - 1 loop
            for X in 0 .. 2 ** (3 - Log) - 1 loop
               declare
                  Side : constant Positive := 2 ** Log;
                  R    : constant Natural := 8 * SB_Row + Y * Side;
                  C    : constant Natural := 8 * SB_Col + X * Side;
                  E    : Square_Guess renames Guesses (Estimate_At (R, C, Log));
                  Sum  : Natural := 0;
               begin
                  E.Tree := E.Least;
                  if Log > 0 and then In_Picture (R, C) then
                     for Quarter in 0 .. 3 loop
                        Sum := Sum + Natural'Min
                          (100_000_000,
                           Cheapest (Guesses (Estimate_At
                             (R + Side / 2 * (Quarter / 2), C + Side / 2 * (Quarter mod 2), Log - 1))))
                          + Weight (2 * 256);
                     end loop;
                     E.Halves := [Half_Cost (R, C, Log, 1), Half_Cost (R, C, Log, 2)];
                     --  Smaller squares alone, for the choice between them and the whole.
                     E.Tree := Sum;
                  end if;
               end;
            end loop;
         end loop;
      end loop;
      --  From here on Tree of a square is what its quarters cost, each in its best way.
   end Look;

   type Reference_Facts is record
      Nearest, Near : Motion_Vector;
      New_One       : Motion_Vector;
      Context       : Natural := 0;
      Searched      : Boolean := False;
   end record;
   Facts : array (Last_Frame .. Altref_Frame) of Reference_Facts;

   function New_Cost (Ref : Reference; V : Motion_Vector) return Natural is
      Fine : constant Boolean := H.Allow_HP and then Use_MV_HP (Facts (Ref).Nearest);
      Step : constant Positive := (if Fine then 1 else 2);
      D_R  : constant Integer := (V.Row - Facts (Ref).Nearest.Row) / Step;
      D_C  : constant Integer := (V.Col - Facts (Ref).Nearest.Col) / Step;
   begin
      return (if D_R in -Most_Difference .. Most_Difference and then D_C in -Most_Difference .. Most_Difference
              then Costs.Vectors (Fine) (0, D_R) + Costs.Vectors (Fine) (1, D_C) else 1_000_000);
   end New_Cost;

   --  The best way to predict the block from other pictures, as the bank holds it.
   --  @param Log The logarithm of its longer side in units of eight samples.
   procedure Choose_Inter (Log : Natural; Found : out Choice; Found_Tx : out Tx_Range; J : out Integer_64) is
      Most    : constant Positive := (case Item.How is when Encoders.Fast => 1, when Encoders.Normal => 2,
                                         when Encoders.Best => 4);
      Ranks   : Choice_List (1 .. Most);
      Filters : constant Natural := Filter_Context;

      procedure Consider (C : in out Choice) is
         Pixels : constant Positive := 8;
      begin
         for R of Ranks loop
            if R.Cost < Natural'Last and then R.Refs = C.Refs and then R.MVs = C.MVs and then R.Filter = C.Filter then
               if C.Bits < R.Bits then
                  R.Cost := R.Cost - Weight (R.Bits) + Weight (C.Bits);
                  R.Bits := C.Bits;
                  R.Mode := C.Mode;
               end if;
               return;
            end if;
         end loop;
         Predict_From (0, C, Bank.Guess (0));
         Held_Any := False;
         C.Cost := Weight (C.Bits) + 16 * Motion.Transformed
           (Item.From.Planes (0).all, Source_At (0), Source_Stride (0), Bank.Guess (0), 0, 64, Pixels * Cols_8,
            Pixels * Rows_8);
         for K in Ranks'Range loop
            if C.Cost < Ranks (K).Cost then
               for N in reverse K + 1 .. Most loop
                  Ranks (N) := Ranks (N - 1);
               end loop;
               Ranks (K) := C;
               exit;
            end if;
         end loop;
      end Consider;

      function Mode_Cost (Ref : Reference; Mode : Natural) return Natural is
        (Natural (Costs.Inter_Mode (Facts (Ref).Context, Mode)));

      procedure Try_Modes (Refs : Reference_Pair) is
         Both : constant Boolean := Refs (1) > Intra_Frame;
         Base : constant Natural := Reference_Cost (Refs) + Natural (Costs.Interp_Filter (Filters, 0));
         C    : Choice;
         Okay : Boolean;
      begin
         for Mode in Nearest_MV .. New_MV loop
            C := (Refs => Refs, Mode => Mode, Bits => Base + Mode_Cost (Refs (0), Mode), others => <>);
            Okay := True;
            for K in 0 .. (if Both then 1 else 0) loop
               declare
                  F : Reference_Facts renames Facts (Refs (K));
               begin
                  C.MVs (K) :=
                    (case Mode is
                        when Nearest_MV => F.Nearest,
                        when Near_MV    => F.Near,
                        when Zero_MV    => (0, 0),
                        when others     => F.New_One);
                  if Mode = New_MV then
                     Okay := Okay and then F.Searched;
                     C.Bits := C.Bits + (if F.Searched then New_Cost (Refs (K), F.New_One) else 0);
                  end if;
                  Okay := Okay and then Usable (Refs (K), C.MVs (K));
               end;
            end loop;
            if Okay then
               Consider (C);
            end if;
         end loop;
      end Try_Modes;

      Nearby : MV_List;
      Plan   : Motion.Search_Plan := (How => Item.How, Lambda => Lambda, Wide => Log >= 1, others => <>);
      V      : Motion.Vector;
      Cost   : Natural;
      This   : Integer_64;
      Most_Tx : constant Tx_Range := Max_Txsize_Lookup (Size);
      Wanted  : array (Last_Frame .. Altref_Frame) of Boolean := [others => False];
      E       : Square_Guess renames Guesses (Estimate_At (Row, Col, Log));
      One     : Square_Guess renames Guesses (Estimate_At (Row, Col, Natural'Max (0, Log - 1)));
      --  The last square of half the size in the block.
      Two     : Square_Guess renames Guesses
        (Estimate_At (Row + Rows_8 - Natural'Max (1, 2 ** Log / 2), Col + Cols_8 - Natural'Max (1, 2 ** Log / 2),
                      Natural'Max (0, Log - 1)));
   begin
      for Ref in Facts'Range loop
         Facts (Ref).Searched := False;
         Wanted (Ref) := W.Refs (Ref) /= null;
         if Wanted (Ref) then
            Find_MV_Refs
              (Here, H, Grid, W.Model.Previous, Ref, -1, Nearby, Facts (Ref).Context);
            Refine_MV_Refs (Here, H, Nearby);
            Facts (Ref).Nearest := Nearby (0);
            Facts (Ref).Near := Nearby (1);
            if Ranks (1).Cost < Natural'Last then
               Plan.Limit := Natural'Min (Ranks (1).Cost, 10_000_000) / 100 * Short.Fraction;
            end if;
            Plan.Step := (if H.Allow_HP and then Use_MV_HP (Nearby (0)) then 1 else 2);
            Plan.Close := True;
            Motion.Search
              (Item.From.Planes (0).all, Source_At (0), Source_Stride (0), W.Refs (Ref) (0), 8 * Col, 8 * Row,
               8 * Cols_8, 8 * Rows_8, Kernels (0), Costs.Vectors (Plan.Step = 1), Plan, To_Vector (Nearby (0)),
               [To_Vector (Nearby (1)), E.Vectors (Ref), One.Vectors (Ref), Two.Vectors (Ref)], V, Cost);
            Facts (Ref).Searched := Cost < Natural'Last;
            if Cost < Natural'Last then
               Facts (Ref).New_One := To_Vector (V);
            end if;
            Try_Modes ([Ref, None]);
         end if;
      end loop;
      if H.Reference_Mode = Reference_Mode_Select then
         for Ref of H.Comp_Var_Ref loop
            if Wanted (Ref) and then Wanted (H.Comp_Fixed_Ref) then
               Try_Modes ([Ref, H.Comp_Fixed_Ref]);
            end if;
         end loop;
      end if;
      --  Other filters, where the vectors are between samples.
      declare
         C : Choice := Ranks (1);
      begin
         if (for some V of C.MVs => V.Row mod 8 /= 0 or else V.Col mod 8 /= 0) then
            for F in 1 .. 2 loop
               C := Ranks (1);
               C.Bits := C.Bits - Natural (Costs.Interp_Filter (Filters, C.Filter));
               C.Filter := F;
               C.Bits := C.Bits + Natural (Costs.Interp_Filter (Filters, F));
               Consider (C);
            end loop;
         end if;
      end;

      J := Never;
      Found := Ranks (1);
      Found_Tx := Most_Tx;
      for K in Ranks'Range loop
         exit when Ranks (K).Cost = Natural'Last
           or else (K > 1 and then Ranks (K).Cost > Ranks (1).Cost + Ranks (1).Cost / (if Best then 4 else 12));
         for Tx in reverse Natural'Max
           (0, Most_Tx - (if Fast then 0 elsif Best then 2 else 1)) .. Most_Tx loop
            Evaluate (Ranks (K), Tx, This);
            exit when Tx < Most_Tx and then This >= J and then not Best;
            if This < J then
               J := This;
               Found := Ranks (K);
               Found_Tx := Tx;
            end if;
            exit when Held_Skip;
         end loop;
      end loop;
   end Choose_Inter;

   procedure Commit_Inter (C : Choice; Tx : Tx_Range) is
      Again : Integer_64;
      M     : Mode_Info;
   begin
      if not Held_Any or else Held /= C or else Held_Tx /= Tx then
         Evaluate (C, Tx, Again);
      end if;
      for P in Plane_Index loop
         Commit_Plane (P, (if P = 0 then Tx else UV_Size (Tx)), not Held_Skip);
      end loop;
      M := (Skip => Held_Skip, Tx_Size => (if Held_Skip then Max_Txsize_Lookup (Size) else Tx), MI_Size => Size,
            Y_Mode => C.Mode, Segment => 0, Refs => C.Refs, Filter => C.Filter,
            Sub_MVs => [for L in 0 .. 1 => [others => C.MVs (L)]], Sub_Modes => [others => DC_Pred]);
      Set_Grid (M, 0);
   end Commit_Inter;

   ---------------------------------------------------------------------------------------------------------------
   --  Prediction from samples beside.

   Above_Row : Above_Edge := [others => 0];
   Left_Col  : Left_Edge := [others => 0];
   Pred      : Sample_Block := [others => [others => 0]];

   --  The samples beside a transform block at (X, Y) in 4x4 blocks from the first of this one. From_Source takes those
   --  inside this block from the source, before they are coded.
   procedure Take_Edges (P : Plane_Index; Tx : Tx_Range; X, Y : Natural; From_Source : Boolean) is
      Data   : Pixel_Array renames W.Model.Pool (0).Planes (P).Data.all;
      Source : Pixel_Array renames Item.From.Planes (Natural (P)).all;
      Side   : constant Positive := 4 * 2 ** Tx;
      Wide   : constant Positive := Stride_Of (P);
      Wide_S : constant Positive := Source_Stride (P);
      P_X    : constant Natural := 4 * (X_4 (P) + X);
      P_Y    : constant Natural := 4 * (Y_4 (P) + Y);
      Most_X : constant Natural := 4 * Limit_X4 (P) - 1;
      Most_Y : constant Natural := 4 * Limit_Y4 (P) - 1;
      Up     : constant Boolean := Here.Avail_U or else Y > 0;
      Aside  : constant Boolean := Here.Avail_L or else X > 0;
      More   : constant Boolean := Tx = 0 and then X + 1 < Wide_4 (P);
   begin
      if not Up then
         Above_Row (0 .. 2 * Side - 1) := [others => 127];
      else
         for K in 0 .. (if More then 2 * Side else Side) - 1 loop
            Above_Row (K) :=
              Integer (if From_Source and then Y > 0
                       then Source ((P_Y - 1) * Wide_S + Natural'Min (Most_X, P_X + K))
                       else Data ((P_Y - 1) * Wide + Natural'Min (Most_X, P_X + K)));
         end loop;
         if not More then
            Above_Row (Side .. 2 * Side - 1) := [others => Above_Row (Side - 1)];
         end if;
      end if;
      Above_Row (-1) :=
        (if Up and then Aside
         then Integer (if From_Source and then Y > 0 and then X > 0 then Source ((P_Y - 1) * Wide_S + P_X - 1)
                       else Data ((P_Y - 1) * Wide + Natural'Min (Most_X, P_X - 1)))
         elsif Up then 129 else 127);
      if not Aside then
         Left_Col (0 .. Side - 1) := [others => 129];
      else
         for K in 0 .. Side - 1 loop
            Left_Col (K) :=
              Integer (if From_Source and then X > 0
                       then Source (Natural'Min (Most_Y, P_Y + K) * Wide_S + P_X - 1)
                       else Data (Natural'Min (Most_Y, P_Y + K) * Wide + P_X - 1));
         end loop;
      end if;
   end Take_Edges;

   procedure Predict_Beside (Tx : Tx_Range; X, Y : Natural; Mode : Natural) is
   begin
      Predict (Mode, Tx + 2, Above_Row, Left_Col, Here.Avail_L or else X > 0, Here.Avail_U or else Y > 0, 8, Pred);
   end Predict_Beside;

   procedure Put_Pred (Side : Positive; Into : in out Pixel_Array; First : Natural; Stride : Positive) is
   begin
      for Y in 0 .. Side - 1 loop
         for X in 0 .. Side - 1 loop
            Into (First + Y * Stride + X) := Unsigned_8 (Pred (Y, X));
         end loop;
      end loop;
   end Put_Pred;

   --  Code a transform block into the frame, from what Take_Edges took.
   procedure Code_Beside
     (P : Plane_Index; Tx : Tx_Range; X, Y : Natural; Mode : Natural; Error : in out Integer_64;
      Bits : in out Natural; Any : in out Boolean)
   is
      Data   : Pixel_Array renames W.Model.Pool (0).Planes (P).Data.all;
      At_P   : constant Natural := Pixel_At (P) + 4 * (Y * Stride_Of (P) + X);
      Kind   : constant VP9_Transforms.Transform_Type := (if P > 0 then VP9_Transforms.DCT_DCT else Kind_Of (Tx, Mode));
      Scan   : constant not null Scan_Access := Scan_Of (Tx, Kind);
      Place  : constant Natural := Place_Of (H.SB_Cols, P, X_4 (P) + X, Y_4 (P) + Y);
      Above, Beside : Flag := 0;
      Ending : Natural;
      This   : Float;
      Cost   : Natural;
   begin
      Predict_Beside (Tx, X, Y, Mode);
      Put_Pred (4 * 2 ** Tx, Data, At_P, Stride_Of (P));
      Subtract
        (Item.From.Planes (Natural (P)).all, Source_At (P) + 4 * (Y * Source_Stride (P) + X), Source_Stride (P),
         Data, At_P, Stride_Of (P), Tx, Residue);
      Forward (Residue, Tx, Kind);
      for K in 0 .. 2 ** Tx - 1 loop
         if X_4 (P) + X + K < Limit_X4 (P) then
            Above := Flag'Max (Above, W.Model.Above_Nonzero (P) (X_4 (P) + X + K));
         end if;
         if Y_4 (P) + Y + K < Limit_Y4 (P) then
            Beside := Flag'Max (Beside, Left (P, (Y_4 (P) + Y + K) mod 16));
         end if;
      end loop;
      Quantise
        (Residue, Tx, Scan.all, Costs.Tokens, P > 0, False, Above + Beside, (if Tx = 3 then Q_32 else Q),
         W.Levels (P).all, 16 * Place, Ending, This, Cost);
      W.Ends (P) (Place) := Unsigned_16 (Ending);
      if Ending > 0 then
         Add (W.Levels (P).all, 16 * Place, Ending, Tx, Kind, Scan.all, W.DC, W.AC, Data, At_P, Stride_Of (P));
         Any := True;
      end if;
      Error := Error + Scaled (This, Tx);
      Bits := Bits + Cost;
      for K in 0 .. 2 ** Tx - 1 loop
         W.Model.Above_Nonzero (P) (X_4 (P) + X + K) := Bit (Ending > 0);
         Left (P, (Y_4 (P) + Y + K) mod 16) := Bit (Ending > 0);
      end loop;
   end Code_Beside;

   --  Begin a plane anew.
   procedure Reset_Flows (P : Plane_Index) is
   begin
      for K in 0 .. Wide_4 (P) - 1 loop
         W.Model.Above_Nonzero (P) (X_4 (P) + K) := Before.Above (P, K);
      end loop;
      for K in 0 .. High_4 (P) - 1 loop
         Left (P, (Y_4 (P) + K) mod 16) := Before.Left (P, K);
      end loop;
   end Reset_Flows;

   procedure Code_Beside_Plane
     (P : Plane_Index; Tx : Tx_Range; Mode : Natural; Error : out Integer_64; Bits : out Natural; Any : out Boolean)
   is
      X, Y : Natural := 0;
      Step : constant Positive := 2 ** Tx;
   begin
      Reset_Flows (P);
      Error := 0;
      Bits := 0;
      Any := False;
      while Y < High_4 (P) loop
         X := 0;
         while X < Wide_4 (P) loop
            if X_4 (P) + X < Limit_X4 (P) and then Y_4 (P) + Y < Limit_Y4 (P) then
               Take_Edges (P, Tx, X, Y, False);
               Code_Beside (P, Tx, X, Y, Mode, Error, Bits, Any);
            else
               W.Ends (P) (Place_Of (H.SB_Cols, P, X_4 (P) + X, Y_4 (P) + Y)) := 0;
               for K in 0 .. Step - 1 loop
                  W.Model.Above_Nonzero (P) (X_4 (P) + X + K) := 0;
                  Left (P, (Y_4 (P) + Y + K) mod 16) := 0;
               end loop;
            end if;
            X := X + Step;
         end loop;
         Y := Y + Step;
      end loop;
   end Code_Beside_Plane;

   type Mode_Sums is array (Natural range 0 .. 9) of Natural;

   --  The transformed differences of the block from its prediction with each mode, with blocks of a size.
   procedure Estimate (P : Plane_Index; Tx : Tx_Range; Sums : out Mode_Sums) is
      Step   : constant Positive := 2 ** Tx;
      X, Y   : Natural := 0;
      Guess  : Pixel_Array renames Bank.Other;
   begin
      Sums := [others => 0];
      while Y < High_4 (P) loop
         X := 0;
         while X < Wide_4 (P) loop
            if X_4 (P) + X < Limit_X4 (P) and then Y_4 (P) + Y < Limit_Y4 (P) then
               Take_Edges (P, Tx, X, Y, True);
               for Mode in Sums'Range loop
                  Predict_Beside (Tx, X, Y, Mode);
                  Put_Pred (4 * Step, Guess, 0, 64);
                  Sums (Mode) := Sums (Mode) + 16 * Motion.Transformed
                    (Item.From.Planes (Natural (P)).all, Source_At (P) + 4 * (Y * Source_Stride (P) + X),
                     Source_Stride (P), Guess, 0, 64, 4 * Step, 4 * Step);
               end loop;
            end if;
            X := X + Step;
         end loop;
         Y := Y + Step;
      end loop;
   end Estimate;

   --  The modes with the least sums, the best first.
   type Mode_Order is array (Positive range 1 .. 10) of Natural range 0 .. 9;
   function Order_Of (Sums : Mode_Sums) return Mode_Order is
      Result : Mode_Order := [for K in 1 .. 10 => K - 1];
      Swap   : Natural;
   begin
      for K in 2 .. 10 loop
         for N in reverse 2 .. K loop
            exit when Sums (Result (N)) >= Sums (Result (N - 1));
            Swap := Result (N);
            Result (N) := Result (N - 1);
            Result (N - 1) := Swap;
         end loop;
      end loop;
      return Result;
   end Order_Of;

   --  What a mode costs in luma; for blocks below 8x8 for the part at (X, Y), whose modes so far are in Modes.
   function Y_Cost (Mode : Natural; X, Y : Natural; Modes : Sub_Mode_Array) return Natural is
      Above, Beside : Natural := DC_Pred;
   begin
      if not H.Is_Intra then
         return Natural (Costs.Y_Mode ((if Size < Block_8x8 then 0 else Size_Group_Lookup (Size)), Mode));
      end if;
      if Y > 0 then
         Above := Modes (X);
      elsif Here.Avail_U then
         Above := Grid (Row - 1, Col).Sub_Modes (2 + X);
      end if;
      if X > 0 then
         Beside := Modes (2 * Y);
      elsif Here.Avail_L then
         Beside := Grid (Row, Col - 1).Sub_Modes (1 + 2 * Y);
      end if;
      return Natural (Key_Y (Above, Beside, Mode));
   end Y_Cost;

   procedure Code_Luma
     (C : Intra_Choice; Error : out Integer_64; Bits : out Natural; Any : out Boolean) is
   begin
      if Size >= Block_8x8 then
         Code_Beside_Plane (0, C.Tx, C.Modes (0), Error, Bits, Any);
      else
         Reset_Flows (0);
         Error := 0;
         Bits := 0;
         Any := False;
         for B in 0 .. 3 loop
            Take_Edges (0, 0, B mod 2, B / 2, False);
            Code_Beside (0, 0, B mod 2, B / 2, C.Modes (B), Error, Bits, Any);
         end loop;
      end if;
   end Code_Luma;

   --  The best way to predict the block from samples beside it, which is then in the frame.
   --  @param Limit Give up if a guess of the costs is more than this.
   procedure Choose_Intra (Limit : Natural; Found : out Intra_Choice; J : out Integer_64) is
      Most_Tx  : constant Tx_Range := Max_Txsize_Lookup (Size);
      Sums     : Mode_Sums;
      Order    : Mode_Order;
      Count    : constant Positive := (case Item.How is when Encoders.Fast => 1,
                                          when Encoders.Normal => 3,
                                          when Encoders.Best => 5);
      This     : Intra_Choice;
      Base     : constant Natural := (if H.Is_Intra then 0 else Natural (Costs.Is_Inter (Inter_Context, 0)));
      Error    : Integer_64;
      Bits     : Natural;
      Any      : Boolean;
      Luma_J, Trial : Integer_64 := Never;
      Luma_Any : Boolean := False;
      Luma_Error : Integer_64 := 0;
      Luma_Bits  : Natural := 0;
      Live     : Intra_Choice;               --  whose luma is in the frame

      procedure Try (C : Intra_Choice) is
         Mode_Bits : constant Natural := Y_Cost (C.Modes (0), 0, 0, C.Modes) + Tx_Cost (C.Tx);
      begin
         Code_Luma (C, Error, Bits, Any);
         Live := C;
         Trial := Error + Square * Integer_64 (Bits + Mode_Bits);
         if Trial < Luma_J then
            Luma_J := Trial;
            Luma_Error := Error;
            Luma_Bits := Bits + Mode_Bits;
            Luma_Any := Any;
            Found := C;
         end if;
      end Try;

      --  Blocks below 8x8: each part by itself.
      procedure Choose_Parts is
         W_2  : constant Positive := Num_4x4_Blocks_Wide_Lookup (Size);
         H_2  : constant Positive := Num_4x4_Blocks_High_Lookup (Size);
         X, Y : Natural := 0;
         Least : Integer_64;
         Best_Error : Integer_64;
         Best_Bits  : Natural;
         Best_Any   : Boolean;
         Best_Mode  : Natural := 0;
         Last_Mode  : Natural := 0;
         Entry_Above, Entry_Left : Part_Flow;

         procedure Code (Mode : Natural) is
         begin
            for K in 0 .. 1 loop
               W.Model.Above_Nonzero (0) (X_4 (0) + K) := Entry_Above (K);
               Left (0, (Y_4 (0) + K) mod 16) := Entry_Left (K);
            end loop;
            Error := 0;
            Bits := 0;
            Any := False;
            for Y_2 in 0 .. H_2 - 1 loop
               for X_2 in 0 .. W_2 - 1 loop
                  Take_Edges (0, 0, X + X_2, Y + Y_2, False);
                  Code_Beside (0, 0, X + X_2, Y + Y_2, Mode, Error, Bits, Any);
               end loop;
            end loop;
            Last_Mode := Mode;
         end Code;
      begin
         Reset_Flows (0);
         Luma_Error := 0;
         Luma_Bits := 0;
         Luma_Any := False;
         This := (others => <>);
         while Y < 2 loop
            X := 0;
            while X < 2 loop
               Entry_Above := [others => 0];
               Entry_Left := [others => 0];
               for K in 0 .. 1 loop
                  Entry_Above (K) := W.Model.Above_Nonzero (0) (X_4 (0) + K);
                  Entry_Left (K) := Left (0, (Y_4 (0) + K) mod 16);
               end loop;
               Sums := [others => 0];
               for Y_2 in 0 .. H_2 - 1 loop
                  for X_2 in 0 .. W_2 - 1 loop
                     Take_Edges (0, 0, X + X_2, Y + Y_2, X_2 + Y_2 > 0);
                     for Mode in Sums'Range loop
                        Predict_Beside (0, X + X_2, Y + Y_2, Mode);
                        Put_Pred (4, Bank.Other, 0, 64);
                        Sums (Mode) := Sums (Mode) + 16 * Measures.Transformed
                          (Item.From.Planes (0).all,
                           Source_At (0) + 4 * ((Y + Y_2) * Source_Stride (0) + X + X_2), Source_Stride (0),
                           Bank.Other, 0, 64, 4, 4);
                     end loop;
                  end loop;
               end loop;
               for Mode in Sums'Range loop
                  Sums (Mode) := Sums (Mode) + Weight (Y_Cost (Mode, X, Y, This.Modes));
               end loop;
               Order := Order_Of (Sums);
               Least := Never;
               Best_Error := 0;
               Best_Bits := 0;
               Best_Any := False;
               for K in 1 .. Count loop
                  exit when K > 1 and then Sums (Order (K)) > Sums (Order (1)) + Sums (Order (1)) / 4;
                  Code (Order (K));
                  Bits := Bits + Y_Cost (Order (K), X, Y, This.Modes);
                  Trial := Error + Square * Integer_64 (Bits);
                  if Trial < Least then
                     Least := Trial;
                     Best_Mode := Order (K);
                     Best_Error := Error;
                     Best_Bits := Bits;
                     Best_Any := Any;
                  end if;
               end loop;
               if Last_Mode /= Best_Mode then
                  Code (Best_Mode);
               end if;
               Luma_Error := Luma_Error + Best_Error;
               Luma_Bits := Luma_Bits + Best_Bits;
               Luma_Any := Luma_Any or else Best_Any;
               for Y_2 in 0 .. H_2 - 1 loop
                  for X_2 in 0 .. W_2 - 1 loop
                     This.Modes (2 * (Y + Y_2) + X + X_2) := Best_Mode;
                  end loop;
               end loop;
               X := X + W_2;
            end loop;
            Y := Y + H_2;
         end loop;
         Found := This;
         Live := This;
      end Choose_Parts;

      Ctx : constant Natural := Skip_Context;
   begin
      Found := (others => <>);
      J := Never;
      if Size >= Block_8x8 then
         Estimate (0, Most_Tx, Sums);
         for Mode in Sums'Range loop
            Sums (Mode) := Sums (Mode) + Weight (Y_Cost (Mode, 0, 0, [others => 0]) + Base);
         end loop;
         Order := Order_Of (Sums);
         if Sums (Order (1)) > Limit then
            return;
         end if;
         for K in 1 .. Count loop
            exit when K > 1 and then Sums (Order (K)) > Sums (Order (1)) + Sums (Order (1)) / 8;
            Try ((Tx => Most_Tx, UV => 0, Modes => [others => Order (K)]));
         end loop;
         for Tx in reverse Natural'Max
           (0, Most_Tx - (if Best then 3 elsif Fast then 1 else 2)) .. Most_Tx - 1 loop
            This := Found;
            This.Tx := Tx;
            Try (This);
            exit when Found.Tx /= Tx;
         end loop;
         if Live /= Found then
            Code_Luma (Found, Error, Bits, Any);
         end if;
      else
         Choose_Parts;
      end if;

      --  Chroma.
      declare
         Tx       : constant Tx_Range := UV_Size (Found.Tx);
         Last     : constant Natural := (if Size < Block_8x8 then Found.Modes (3) else Found.Modes (0));
         Part_Sums : Mode_Sums;
         Least    : Integer_64 := Never;
         Best_Error : Integer_64 := 0;
         Best_Bits  : Natural := 0;
         Best_Any   : Boolean := False;
         Error_2  : Integer_64;
         Bits_2   : Natural;
         Any_2    : Boolean;
         Last_Mode : Natural := 0;

         function UV_Cost (Mode : Natural) return Natural is
           (Natural (if H.Is_Intra then Key_UV (Last, Mode) else Costs.UV_Mode (Last, Mode)));

         procedure Code (Mode : Natural) is
         begin
            Code_Beside_Plane (1, Tx, Mode, Error, Bits, Any);
            Code_Beside_Plane (2, Tx, Mode, Error_2, Bits_2, Any_2);
            Last_Mode := Mode;
         end Code;
      begin
         Estimate (1, Tx, Sums);
         Estimate (2, Tx, Part_Sums);
         for Mode in Sums'Range loop
            Sums (Mode) := Sums (Mode) + Part_Sums (Mode) + Weight (UV_Cost (Mode));
         end loop;
         Order := Order_Of (Sums);
         for K in 1 .. (if Fast then 1 elsif Best then 3 else 2) loop
            exit when K > 1 and then Sums (Order (K)) > Sums (Order (1)) + Sums (Order (1)) / 8;
            Code (Order (K));
            Bits := Bits + Bits_2 + UV_Cost (Order (K));
            Trial := Error + Error_2 + Square * Integer_64 (Bits);
            if Trial < Least then
               Least := Trial;
               Best_Error := Error + Error_2;
               Best_Bits := Bits;
               Best_Any := Any or else Any_2;
               Found.UV := Order (K);
            end if;
         end loop;
         if Last_Mode /= Found.UV then
            Code (Found.UV);
         end if;
         Luma_Any := Luma_Any or else Best_Any;
         J := Luma_Error + Best_Error
           + Square * Integer_64 (Luma_Bits + Best_Bits + Base + Natural (Costs.Skip (Ctx, Bit (not Luma_Any))));
         Set_Grid
           ((Skip => not Luma_Any, Tx_Size => Found.Tx, MI_Size => Size,
             Y_Mode => Last, Segment => 0, Refs => [Intra_Frame, None], Filter => 0,
             Sub_MVs => [others => [others => (0, 0)]], Sub_Modes => Found.Modes), Found.UV);
      end;
   end Choose_Intra;

   --  Code a block into the frame.
   procedure Choose_Block (At_Row, At_Col, Its_Size : Natural; Log : Natural; J : out Integer_64) is
      C       : Choice;
      Tx      : Tx_Range := 0;
      Found   : Intra_Choice;
      Other   : Integer_64;
   begin
      Row := At_Row;
      Col := At_Col;
      Size := Its_Size;
      Rows_8 := Num_8x8_Blocks_High_Lookup (Size);
      Cols_8 := Num_8x8_Blocks_Wide_Lookup (Size);
      Here.MI_Row := Row;
      Here.MI_Col := Col;
      Here.MI_Size := Size;
      Here.Avail_U := Row > 0;
      Here.Avail_L := Col > Here.Col_Start;
      Before := Contexts_At (Row, Col, Log);
      Held_Any := False;
      if H.Is_Intra then
         Choose_Intra (Natural'Last, Found, J);
         return;
      end if;
      Here.Left_Ref := (if Here.Avail_L then Grid (Row, Col - 1).Refs else [Intra_Frame, None]);
      Here.Above_Ref := (if Here.Avail_U then Grid (Row - 1, Col).Refs else [Intra_Frame, None]);
      Here.Left_Intra := Here.Left_Ref (0) <= Intra_Frame;
      Here.Above_Intra := Here.Above_Ref (0) <= Intra_Frame;
      Here.Left_Single := Here.Left_Ref (1) = None;
      Here.Above_Single := Here.Above_Ref (1) = None;
      if Size < Block_8x8 then
         Choose_Intra (Natural'Last, Found, J);
         return;
      end if;
      Choose_Inter (Log, C, Tx, J);
      if not Held_Skip or else J > Square * 256 * 64 then
         Choose_Intra (C.Cost + C.Cost / (if Fast then 16 else 4), Found, Other);
         if Other < J then
            J := Other;
            return;
         end if;
      end if;
      Commit_Inter (C, Tx);
   end Choose_Block;

   ---------------------------------------------------------------------------------------------------------------
   --  Partitions.

   --  Code the square of 8 * 2 ** Log samples; J includes how it is divided.
   procedure Pick (At_Row, At_Col : Natural; Log : Natural; J : out Integer_64) is
      Square_Size : constant Natural := Block_8x8 + 3 * Log;
      Half        : constant Natural := 2 ** Log / 2;
      Has_Rows    : constant Boolean := At_Row + Half < H.MI_Rows;
      Has_Cols    : constant Boolean := At_Col + Half < H.MI_Cols;
      Offset      : constant Natural := 3 - Log;
      Start       : constant Contexts := Contexts_At (At_Row, At_Col, Log);
      Above, Beside : Flag := 0;
      Ctx         : Natural;
      Saved       : Boolean := False;       --  whether the best is in Stores and not in the frame
      This, Whole : Integer_64 := Never;

      function Division_Cost (Kind : Natural) return Integer_64 is
         Row_Of_Costs : constant Natural := Ctx;
         P : constant Natural :=
           (if H.Is_Intra then Kf_Partition_Probs (Row_Of_Costs, (if Has_Cols then 1 else 2))
            else W.Model.Probs.Partition (Row_Of_Costs, (if Has_Cols then 1 else 2)));
      begin
         return Square * Integer_64
           (if Has_Rows and then Has_Cols then Natural (Costs.Partition (Row_Of_Costs, Kind))
            elsif not Has_Rows and then not Has_Cols then 0
            else Bool_Writing.Cost (Bit (Kind = 3), P));
      end Division_Cost;

      procedure End_Part (Kind : Natural) is
         Sub : constant Natural := Subsize_Lookup (Kind, Square_Size);
      begin
         for K in 0 .. 2 ** Log - 1 loop
            W.Model.Above_Part (At_Col + K) := 15 / 2 ** B_Width_Log2_Lookup (Sub);
            Left_Part ((At_Row + K) mod 8) := 15 / 2 ** B_Height_Log2_Lookup (Sub);
         end loop;
      end End_Part;

      --  A way was tried and is in the frame: keep it if it is the best, before another is tried.
      procedure Settle (Cost : Integer_64) is
      begin
         if Cost < J then
            J := Cost;
            Save (Stores (Log), At_Row, At_Col, Log);
            Saved := False;
         else
            Saved := True;
         end if;
      end Settle;

      procedure Try_Halves (Kind : Natural) is
         Sub    : constant Natural := Subsize_Lookup (Kind, Square_Size);
         Sum    : Integer_64 := Division_Cost (Kind);
         Second : constant Boolean := (if Kind = 1 then Has_Rows else Has_Cols);
      begin
         Put_Contexts (Start, At_Row, At_Col, Log);
         Choose_Block (At_Row, At_Col, Sub, Log, This);
         Sum := Sum + This;
         if Second and then Sum < J then
            Choose_Block (At_Row + (if Kind = 1 then Half else 0), At_Col + (if Kind = 2 then Half else 0), Sub, Log,
                          This);
            Sum := Sum + This;
         elsif Second then
            Sum := Never;
         end if;
         End_Part (Kind);
         Settle (Sum);
      end Try_Halves;

      Stop : Boolean := False;
      Sum  : Integer_64 := Never;
      Given : Integer_64 := Never;
      E     : Square_Guess renames Guesses (Estimate_At (At_Row, At_Col, Log));
      Whole_First : constant Boolean := H.Is_Intra or else Log = 0
        or else E.Tree / 100 >= E.Least / 10_000 * Short.Whole;

      function Halves_Too (Kind : Positive) return Boolean is
        (H.Is_Intra or else Log = 0
         or else E.Halves (Kind) / 100 <= Natural'Min (E.Least, E.Tree) / 10_000 * Short.Halves);
   begin
      J := Never;
      for K in 0 .. 2 ** Log - 1 loop
         Above := Flag'Max (Above, (Start.Above_Part (K) / 2 ** Offset) mod 2);
         Beside := Flag'Max (Beside, (Start.Left_Part (K) / 2 ** Offset) mod 2);
      end loop;
      Ctx := 4 * Log + 2 * Beside + Above;

      if Has_Rows and then Has_Cols and then Whole_First then
         Choose_Block (At_Row, At_Col, Square_Size, Log, This);
         End_Part (0);
         Whole := This + Division_Cost (0);
         Settle (Whole);
         Stop := not H.Is_Intra and then Grid (At_Row, At_Col).Skip and then Grid (At_Row, At_Col).Refs (0) > 0
           and then (Fast or else This < Square * Integer_64 (256 * 4 ** Log));
      end if;
      if not Stop then
         if Log > 0 then
            Put_Contexts (Start, At_Row, At_Col, Log);
            Sum := Division_Cost (3);
            for Quarter in 0 .. 3 loop
               declare
                  R : constant Natural := At_Row + Half * (Quarter / 2);
                  C : constant Natural := At_Col + Half * (Quarter mod 2);
               begin
                  if R < H.MI_Rows and then C < H.MI_Cols then
                     Pick (R, C, Log - 1, This);
                     Sum := Sum + This;
                     if Sum >= J then
                        Given := Sum * 4 / Integer_64 (Quarter + 1);
                        Sum := Never;
                        exit;
                     end if;
                  end if;
               end;
            end loop;
            Settle (Sum);
         elsif H.Is_Intra or else (Grid (At_Row, At_Col).Refs (0) = Intra_Frame and then not Fast) then
            Put_Contexts (Start, At_Row, At_Col, Log);
            Choose_Block (At_Row, At_Col, 0, 0, This);
            End_Part (3);
            Settle (This + Division_Cost (3));
         end if;
         if (if Log > 0 then not Fast or else not (Has_Rows and then Has_Cols) else Best and then H.Is_Intra)
           and then (Whole = Never or else Log = 0
                     or else Integer_64'Min (Whole, Integer_64'Min (Sum, Given))
                             >= Integer_64'Max (Whole, Integer_64'Min (Sum, Given)) / 100 * Integer_64 (Short.Alike))
         then
            if Has_Cols and then (not Has_Rows or else Halves_Too (1)) then
               Try_Halves (1);
            end if;
            if Has_Rows and then (not Has_Cols or else Halves_Too (2)) then
               Try_Halves (2);
            end if;
         end if;
      end if;
      if Saved then
         Restore (Stores (Log), At_Row, At_Col, Log);
      end if;
   end Pick;

   ---------------------------------------------------------------------------------------------------------------

   Done  : Natural := 0;
   Total : Integer_64;
   Tile  : Natural := 0;
begin
   for Column in 0 .. H.SB_Cols - 1 loop
      if Part > 0 and then Done < Natural'Min (Column + 2, H.SB_Cols) then
         Worker_Pools.Wait (Item.Position, Part - 1, Natural'Min (Column + 2, H.SB_Cols), Done);
      end if;
      while 8 * Column >= Tile_Offset (Tile + 1, H.MI_Cols, H.Tile_Cols_Log2) loop
         Tile := Tile + 1;
      end loop;
      Here.Col_Start := Tile_Offset (Tile, H.MI_Cols, H.Tile_Cols_Log2);
      Here.Col_End := Tile_Offset (Tile + 1, H.MI_Cols, H.Tile_Cols_Log2);
      if 8 * Column = Here.Col_Start then
         Left := [others => [others => 0]];
         Left_Part := [others => 0];
      end if;
      if not H.Is_Intra then
         Look (Part, Column);
      end if;
      Pick (8 * Part, 8 * Column, 3, Total);
      Worker_Pools.Publish (Item.Position, Part, Column + 1);
   end loop;
   Free (Stores);
   Free (Bank);
exception
   when others =>
      Free (Stores);
      Free (Bank);
      Worker_Pools.Publish (Item.Position, Part, H.SB_Cols);
      raise;
end Run;
