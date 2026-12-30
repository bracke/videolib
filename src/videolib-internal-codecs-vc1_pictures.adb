with Ada.Unchecked_Deallocation;
with Videolib.Internal.Codecs.WMV_Samples;

package body Videolib.Internal.Codecs.VC1_Pictures is

   use VC1_Samples;
   use type VC1_Headers.Coding_Mode;

   procedure Free is new Ada.Unchecked_Deallocation (Pixel_Array, Pixel_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Residue, Residue_Access);
   procedure Free is new Ada.Unchecked_Deallocation (State_Grid, State_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Motion_Grid, Motion_Access);

   procedure Release (Item : in out Store; Account : Memory_Budget.Account) is
   begin
      for P of Item.Pool loop
         for Plane of P.Planes loop
            Free (Plane);
         end loop;
         Free (P.Motions);
      end loop;
      for Plane of Item.Smoothing loop
         Free (Plane);
      end loop;
      Free (Item.States);
      if Item.Reserved > 0 then
         Memory_Budget.Release (Account, Item.Reserved);
      end if;
      Item := (others => <>);
   end Release;

   procedure Allocate
     (Item          : in out Store;
      Account       : Memory_Budget.Account;
      Width, Height : Positive;
      Aligned       : Boolean;
      Status        : out Status_Code)
   is
      Columns : constant Positive := (Width + 15) / 16;
      --  A field has whole macroblocks too.
      Rows    : constant Positive := (if Aligned then (Height + 15) / 16 else 2 * ((Height + 31) / 32));
      Count   : constant Positive := Columns * Rows;
      Need    : constant Byte_Count :=
        Byte_Count (Count)
        * (Byte_Count (Item.Pool'Length) * (384 + Byte_Count (Kept_Motion'Max_Size_In_Storage_Elements))
           + 768 + Byte_Count (Macroblock_State'Max_Size_In_Storage_Elements));
   begin
      Release (Item, Account);
      Memory_Budget.Reserve (Account, Need, Status);
      if Status /= Ok then
         return;
      end if;
      Item.Reserved := Need;
      begin
         for P of Item.Pool loop
            P.Planes (1) := new Pixel_Array'(0 .. 256 * Count - 1 => 0);
            P.Planes (2) := new Pixel_Array'(0 .. 64 * Count - 1 => 128);
            P.Planes (3) := new Pixel_Array'(0 .. 64 * Count - 1 => 128);
            P.Motions := new Motion_Grid (0 .. Count - 1);
         end loop;
         for P in Plane_Number loop
            Item.Smoothing (P) := new Residue'(0 .. (if P = 1 then 256 else 64) * Count - 1 => 0);
         end loop;
         Item.States := new State_Grid (0 .. Count - 1);
      exception
         when Storage_Error =>
            Release (Item, Account);
            Status := Out_Of_Memory;
            return;
      end;
      Item.Width := Width;
      Item.Height := Height;
      Item.Columns := Columns;
      Item.Rows := Rows;
      Item.Edge_Width := (if Aligned then 16 * Columns else Width);
      Item.Edge_Height := (if Aligned then 16 * Rows else Height);
   end Allocate;

   ---------------------------------------------------------------------------------------------------------------
   --  Prediction.

   function Halved (Value : Component; Fast : Boolean) return Component is
      Result : constant Component := (Value + (if Value mod 4 = 3 then 1 else 0)
                                      - (Value + (if Value mod 4 = 3 then 1 else 0)) mod 2) / 2;
   begin
      return (if not Fast or else Result mod 2 = 0 then Result
              elsif Result > 0 then Result - 1 else Result + 1);
   end Halved;

   function Chroma_Vector (Movement : Vector; Fast : Boolean) return Vector is
     (Halved (Movement.X, Fast), Halved (Movement.Y, Fast));

   --  A plane as Fetch sees it, Size being 1 for luma and 2 for chroma.
   function View_Of (Item : Store; From : Reference; Size : Positive) return Source_View is
      Stride : constant Positive := 16 / Size * Item.Columns;
      Height : constant Positive := (Item.Edge_Height + Size - 1) / Size;
      P      : Picture renames Item.Pool (From.Source);
   begin
      if From.Field and then P.Mode = VC1_Headers.Progressive then
         return (Stride      => Stride,
                 Width       => (Item.Edge_Width + Size - 1) / Size,
                 Height      => Height,
                 Every_Other => True,
                 Parity      => From.Parity,
                 Mapped      => P.Mapped,
                 others      => <>);
      elsif From.Field then
         return (First  => From.Parity * Stride,
                 Stride => 2 * Stride,
                 Width  => (Item.Edge_Width + Size - 1) / Size,
                 Height => Integer'Max (1, (Height + 1 - From.Parity) / 2),
                 Mapped => P.Mapped,
                 others => <>);
      end if;
      return (Stride      => Stride,
              Width       => (Item.Edge_Width + Size - 1) / Size,
              Height      => Height,
              Interleaved => P.Mode /= VC1_Headers.Progressive,
              Mapped      => P.Mapped,
              others      => <>);
   end View_Of;

   --  The maps of the lines as Fetch counts them.
   function Maps_Of (Item : Store; From : Reference; Kind : Map_Kind) return Map_Pair is
      M : Map_Pair renames Item.Pool (From.Source).Maps (Kind);
   begin
      return (if From.Field then [others => M (From.Parity)] else M);
   end Maps_Of;

   procedure Predict_Luma
     (Item     : Store;
      From     : Reference;
      X, Y     : Natural;
      Width    : Block_Side;
      Rows     : Block_Side;
      Movement : Vector;
      Style    : Motion_Style;
      Result   : in out Prediction_Set;
      To       : Natural := 0) is
   begin
      Fetch (Item.Pool (From.Source).Planes (1).all, View_Of (Item, From, 1), Maps_Of (Item, From, Luma),
             4 * X + Movement.X, 4 * Y + Movement.Y, Width, Rows, Style.Bilinear, Style.Rounding, Result (1), To);
   end Predict_Luma;

   procedure Predict_Chroma
     (Item     : Store;
      From     : Reference;
      X, Y     : Natural;
      Width    : Block_Side;
      Rows     : Block_Side;
      Movement : Vector;
      Style    : Motion_Style;
      Result   : in out Prediction_Set;
      To       : Natural := 0) is
   begin
      for P in Plane_Number range 2 .. 3 loop
         Fetch (Item.Pool (From.Source).Planes (P).all, View_Of (Item, From, 2), Maps_Of (Item, From, Chroma),
                4 * X + Movement.X, 4 * Y + Movement.Y, Width, Rows, True, Style.Rounding, Result (P), To);
      end loop;
   end Predict_Chroma;

   ---------------------------------------------------------------------------------------------------------------
   --  Reconstruction.

   --  Where a plane's lines lie: the first sample of line Y is First + Y * Stride.
   type Line_Layout is record
      First  : Natural;
      Stride : Positive;
   end record;

   function Lines_Of (Item : Store; Into : Canvas; P : Plane_Number) return Line_Layout is
      Stride : constant Positive := (if P = 1 then 16 else 8) * Item.Columns;
   begin
      return (if Into.Field then (Into.Parity * Stride, 2 * Stride) else (0, Stride));
   end Lines_Of;

   --  The same for one block: First is its first sample.
   function Place_Of
     (Item : Store; Into : Canvas; Column, Row : Natural; Block : Block_Number; Interleaved : Boolean)
      return Line_Layout
   is
      P : constant Plane_Number := (if Block < 4 then 1 else Block - 2);
      L : constant Line_Layout := Lines_Of (Item, Into, P);
   begin
      if P > 1 then
         return (L.First + 8 * (Row * L.Stride + Column), L.Stride);
      elsif Interleaved then
         return (L.First + (16 * Row + Block / 2) * L.Stride + 16 * Column + 8 * (Block mod 2), 2 * L.Stride);
      else
         return (L.First + (16 * Row + 8 * (Block / 2)) * L.Stride + 16 * Column + 8 * (Block mod 2), L.Stride);
      end if;
   end Place_Of;

   procedure Write (Item : in out Store; Into : Canvas; Column, Row : Natural; Source : Prediction_Set) is
   begin
      for P in Plane_Number loop
         declare
            Side  : constant Positive := (if P = 1 then 16 else 8);
            L     : constant Line_Layout := Lines_Of (Item, Into, P);
            First : constant Natural := L.First + Side * (Row * L.Stride + Column);
         begin
            for J in 0 .. Side - 1 loop
               Item.Pool (Into.Target).Planes (P) (First + J * L.Stride .. First + J * L.Stride + Side - 1) :=
                 Source (P) (J * Prediction_Stride .. J * Prediction_Stride + Side - 1);
            end loop;
         end;
      end loop;
   end Write;

   --  The transform of the standard or, in files from before it, the one of version 7.
   procedure Invert
     (Item          : Store;
      Values        : Coefficient_Block;
      First         : Natural;
      Columns, Rows : Positive;
      Result        : in out Difference_Block)
   is
      use WMV_Samples;
      Part   : Coefficient_Block := [others => 0];
      Output : Difference_Block := [others => 0];
   begin
      if not Item.Old_Transform then
         Transform (Values, First, Columns, Rows, Result);
         return;
      end if;
      for K in 0 .. Rows - 1 loop
         Part (8 * K .. 8 * K + Columns - 1) := Values (First + 8 * K .. First + 8 * K + Columns - 1);
      end loop;
      Transform_Seven
        (Part, (if Columns = 8 then (if Rows = 8 then Whole else Wide) elsif Rows = 8 then Tall else Small), Output);
      for K in 0 .. Rows - 1 loop
         Result (First + 8 * K .. First + 8 * K + Columns - 1) := Output (8 * K .. 8 * K + Columns - 1);
      end loop;
   end Invert;

   procedure Add_Block
     (Item        : in out Store;
      Into        : Canvas;
      Column, Row : Natural;
      Block       : Block_Number;
      Split       : Division;
      Coded       : Quarter_Flags;
      Values      : Coefficient_Block;
      Interleaved : Boolean := False)
   is
      L      : constant Line_Layout := Place_Of (Item, Into, Column, Row, Block, Interleaved);
      Result : Difference_Block := [others => 0];
   begin
      case Split is
         when Undivided =>
            Invert (Item, Values, 0, 8, 8, Result);
         when Two_Rows =>
            for K in 0 .. 1 loop
               if Coded (2 * K) then
                  Invert (Item, Values, 32 * K, 8, 4, Result);
               end if;
            end loop;
         when Two_Columns =>
            for K in 0 .. 1 loop
               if Coded (K) then
                  Invert (Item, Values, 4 * K, 4, 8, Result);
               end if;
            end loop;
         when Four_Parts =>
            for K in Quarter loop
               if Coded (K) then
                  Invert (Item, Values, 32 * (K / 2) + 4 * (K mod 2), 4, 4, Result);
               end if;
            end loop;
      end case;
      Add (Result, Item.Pool (Into.Target).Planes (if Block < 4 then 1 else Block - 2).all, L.First, L.Stride);
   end Add_Block;

   function Clip (Value : Term) return Unsigned_8 is (Unsigned_8 (Term'Max (0, Term'Min (255, Value))));

   procedure Put_Block
     (Item        : in out Store;
      Into        : Canvas;
      Column, Row : Natural;
      Block       : Block_Number;
      Values      : Coefficient_Block;
      Late        : Boolean;
      Bias        : Term;
      Interleaved : Boolean := False)
   is
      P      : constant Plane_Number := (if Block < 4 then 1 else Block - 2);
      L      : constant Line_Layout := Place_Of (Item, Into, Column, Row, Block, Interleaved);
      Result : Difference_Block := [others => 0];
   begin
      Invert (Item, Values, 0, 8, 8, Result);
      if Late then
         for J in 0 .. 7 loop
            for I in 0 .. 7 loop
               Item.Smoothing (P) (L.First + J * L.Stride + I) := Integer_16 (Result (8 * J + I));
            end loop;
         end loop;
      else
         for J in 0 .. 7 loop
            for I in 0 .. 7 loop
               Item.Pool (Into.Target).Planes (P) (L.First + J * L.Stride + I) := Clip (Result (8 * J + I) + Bias);
            end loop;
         end loop;
      end if;
   end Put_Block;

   ---------------------------------------------------------------------------------------------------------------
   --  Smoothing.

   --  The state of the block of plane P in block column X and block row Y.
   function Block_At (P : Plane_Number; X, Y : Natural) return Block_Number is
     (if P = 1 then 2 * (Y mod 2) + X mod 2 else P + 2);

   procedure Smooth_Overlaps (Item : in out Store; Into : Canvas; Upright_Only : Boolean) is
      S : State_Grid renames Item.States.all;
   begin
      for P in Plane_Number loop
         declare
            Side : constant Positive := (if P = 1 then 2 else 1);
            L    : constant Line_Layout := Lines_Of (Item, Into, P);
            Data : Residue renames Item.Smoothing (P).all;

            function Kept (X, Y : Natural) return Boolean is
               M : Macroblock_State renames S (Y / Side * Item.Columns + X / Side);
            begin
               return M.Smooth and then M.Blocks (Block_At (P, X, Y)).Intra;
            end Kept;

            procedure Smooth_Four (Here : Natural; Across : Positive; Odd : Boolean) is
               A0 : Difference := Difference (Data (Here - 2 * Across));
               A1 : Difference := Difference (Data (Here - Across));
               B1 : Difference := Difference (Data (Here));
               B0 : Difference := Difference (Data (Here + Across));
            begin
               Smooth (A0, A1, B1, B0, Odd);
               Data (Here - 2 * Across) := Integer_16 (A0);
               Data (Here - Across) := Integer_16 (A1);
               Data (Here) := Integer_16 (B1);
               Data (Here + Across) := Integer_16 (B0);
            end Smooth_Four;
         begin
            for Y in 0 .. Side * Into.Rows - 1 loop
               for X in 1 .. Side * Item.Columns - 1 loop
                  if Kept (X, Y) and then Kept (X - 1, Y) then
                     for J in 0 .. 7 loop
                        Smooth_Four (L.First + (8 * Y + J) * L.Stride + 8 * X, 1, J mod 2 = 0);
                     end loop;
                  end if;
               end loop;
            end loop;
            for Y in 1 .. (if Upright_Only then 0 else Side * Into.Rows - 1) loop
               for X in 0 .. Side * Item.Columns - 1 loop
                  if Kept (X, Y) and then Kept (X, Y - 1)
                    and then S (Y / Side * Item.Columns + X / Side).Slice
                             = S ((Y - 1) / Side * Item.Columns + X / Side).Slice
                  then
                     for I in 0 .. 7 loop
                        Smooth_Four (L.First + 8 * Y * L.Stride + 8 * X + I, L.Stride, I mod 2 = 0);
                     end loop;
                  end if;
               end loop;
            end loop;
            for Y in 0 .. Side * Into.Rows - 1 loop
               for X in 0 .. Side * Item.Columns - 1 loop
                  if Kept (X, Y) then
                     for J in 0 .. 7 loop
                        for K in L.First + (8 * Y + J) * L.Stride + 8 * X
                              .. L.First + (8 * Y + J) * L.Stride + 8 * X + 7
                        loop
                           Item.Pool (Into.Target).Planes (P) (K) := Clip (Term (Data (K)) + 128);
                        end loop;
                     end loop;
                  end if;
               end loop;
            end loop;
         end;
      end loop;
   end Smooth_Overlaps;

   --  Whether the macroblock rows above and below the top of macroblock row Row belong together.
   function Joined (Item : Store; Row : Natural) return Boolean is
     (Row > 0
      and then Item.States (Row * Item.Columns).Slice = Item.States ((Row - 1) * Item.Columns).Slice);

   procedure Filter_All_Edges (Item : in out Store; Into : Canvas; Quantizer : Positive) is
   begin
      for P in Plane_Number loop
         declare
            Side : constant Positive := (if P = 1 then 2 else 1);
            L    : constant Line_Layout := Lines_Of (Item, Into, P);
            Data : Pixel_Array renames Item.Pool (Into.Target).Planes (P).all;
         begin
            for Y in 1 .. Side * Into.Rows - 1 loop
               if Y mod Side /= 0 or else Joined (Item, Y / Side) then
                  for X in 0 .. 2 * Side * Item.Columns - 1 loop
                     Filter_Segment (Data, L.First + 8 * Y * L.Stride + 4 * X, L.Stride, 1, Quantizer);
                  end loop;
               end if;
            end loop;
            for Y in 0 .. 2 * Side * Into.Rows - 1 loop
               for X in 1 .. Side * Item.Columns - 1 loop
                  Filter_Segment (Data, L.First + 4 * Y * L.Stride + 8 * X, 1, L.Stride, Quantizer);
               end loop;
            end loop;
         end;
      end loop;
   end Filter_All_Edges;

   procedure Filter_Changes
     (Item : in out Store; Into : Canvas; Quantizer : Positive; By_Main : Boolean; All_Edges : Boolean := False)
   is
      S           : State_Grid renames Item.States.all;
      First_Intra : constant Boolean := By_Main and then S (0).Blocks (0).Intra;

      function Divided_Down (B : Block_State) return Boolean is (B.Split in Two_Rows | Four_Parts);
      function Divided_Across (B : Block_State) return Boolean is (B.Split in Two_Columns | Four_Parts);
      function Coded (B : Block_State) return Boolean is (for some Q of B.Coded => Q);

      --  Whether an edge is filtered between blocks A and B, whose quarters QA and QB meet there. Levels has the
      --  coefficients that count for A.
      function Differs (A, B, Levels : Block_State; QA, QB : Quarter) return Boolean is
        (All_Edges or else A.Intra or else B.Intra or else A.Movement /= B.Movement
         or else A.Opposite /= B.Opposite
         or else Levels.Coded (QA) or else B.Coded (QB)
         or else (By_Main
                  and then ((Levels.Split = Four_Parts and then Coded (Levels))
                            or else (B.Split = Four_Parts and then Coded (B)))));
   begin
      for P in Plane_Number loop
         declare
            Side : constant Positive := (if P = 1 then 2 else 1);
            L    : constant Line_Layout := Lines_Of (Item, Into, P);
            Data : Pixel_Array renames Item.Pool (Into.Target).Planes (P).all;

            function MB_At (X, Y : Natural) return Natural is (Y / Side * Item.Columns + X / Side);
            function State (X, Y : Natural) return Block_State is (S (MB_At (X, Y)).Blocks (Block_At (P, X, Y)));

            --  Exception 1: the outer edges of macroblocks with one vector.
            function Always (X, Y : Natural) return Boolean is
              (First_Intra and then S (MB_At (X, Y)).Whole and then not State (X, Y).Intra);
         begin
            for Y in 1 .. Side * Into.Rows - 1 loop
               if Y mod Side /= 0 or else Joined (Item, Y / Side) then
                  for X in 0 .. Side * Item.Columns - 1 loop
                     declare
                        A      : constant Block_State := State (X, Y - 1);
                        B      : constant Block_State := State (X, Y);
                        All_Of : constant Boolean := Y mod Side = 0 and then Always (X, Y);
                     begin
                        for Q in 0 .. 1 loop
                           if All_Of or else Differs (A, B, A, 2 + Q, Q) then
                              Filter_Segment
                                (Data, L.First + 8 * Y * L.Stride + 8 * X + 4 * Q, L.Stride, 1, Quantizer);
                           end if;
                        end loop;
                     end;
                  end loop;
               end if;
            end loop;
            for Y in 0 .. Side * Into.Rows - 1 loop
               for X in 0 .. Side * Item.Columns - 1 loop
                  declare
                     B : constant Block_State := State (X, Y);
                  begin
                     if Divided_Down (B) and then not B.Intra then
                        for Q in 0 .. 1 loop
                           if B.Coded (Q) or else B.Coded (2 + Q) then
                              Filter_Segment
                                (Data, L.First + (8 * Y + 4) * L.Stride + 8 * X + 4 * Q, L.Stride, 1, Quantizer);
                           end if;
                        end loop;
                     end if;
                  end;
               end loop;
            end loop;
            for Y in 0 .. Side * Into.Rows - 1 loop
               for X in 1 .. Side * Item.Columns - 1 loop
                  declare
                     A : constant Block_State := State (X - 1, Y);
                     B : constant Block_State := State (X, Y);
                     --  Exception 2: block 3 looks at the coefficients of block 1 for those of block 2.
                     C : constant Block_State :=
                       (if By_Main and then P = 1 and then X mod 2 = 1 and then Y mod 2 = 1 then State (X, Y - 1)
                        else A);
                     All_Of : constant Boolean := X mod Side = 0 and then Always (X, Y);
                  begin
                     for Q in 0 .. 1 loop
                        if All_Of or else Differs (A, B, C, 2 * Q + 1, 2 * Q) then
                           Filter_Segment
                             (Data, L.First + (8 * Y + 4 * Q) * L.Stride + 8 * X, 1, L.Stride, Quantizer);
                        end if;
                     end loop;
                  end;
               end loop;
            end loop;
            for Y in 0 .. Side * Into.Rows - 1 loop
               for X in 0 .. Side * Item.Columns - 1 loop
                  declare
                     B : constant Block_State := State (X, Y);
                  begin
                     if Divided_Across (B) and then not B.Intra then
                        for Q in 0 .. 1 loop
                           if B.Coded (2 * Q) or else B.Coded (2 * Q + 1) then
                              Filter_Segment
                                (Data, L.First + (8 * Y + 4 * Q) * L.Stride + 8 * X + 4, 1, L.Stride, Quantizer);
                           end if;
                        end loop;
                     end if;
                  end;
               end loop;
            end loop;
         end;
      end loop;
   end Filter_Changes;

   procedure Filter_Interlaced (Item : in out Store; Into : Canvas; Quantizer : Positive) is
      S : State_Grid renames Item.States.all;

      function Divided_Down (B : Block_State) return Boolean is (B.Split in Two_Rows | Four_Parts);
      function Divided_Across (B : Block_State) return Boolean is (B.Split in Two_Columns | Four_Parts);

      --  Filter the edge above line Row and the 8 samples from X on, of the lines with the same parity.
      procedure Filter_Row (P : Plane_Number; X, Row : Natural) is
         Stride : constant Positive := Lines_Of (Item, Into, P).Stride;
      begin
         for Q in 0 .. 1 loop
            Filter_Segment (Item.Pool (Into.Target).Planes (P).all, Row * Stride + X + 4 * Q, 2 * Stride, 1, Quantizer);
         end loop;
      end Filter_Row;

      --  Filter the edge left of column X along four lines from Row on, one every other line.
      procedure Filter_Column (P : Plane_Number; X, Row : Natural) is
         Stride : constant Positive := Lines_Of (Item, Into, P).Stride;
      begin
         Filter_Segment (Item.Pool (Into.Target).Planes (P).all, Row * Stride + X, 1, 2 * Stride, Quantizer);
      end Filter_Column;
   begin
      for Row in 0 .. Into.Rows - 1 loop
         for Column in 0 .. Item.Columns - 1 loop
            declare
               M     : Macroblock_State renames S (Row * Item.Columns + Column);
               First : constant Boolean := not Joined (Item, Row);
               Last  : constant Boolean := Row = Into.Rows - 1 or else not Joined (Item, Row + 1);
               X     : constant Natural := 16 * Column;
               Y     : constant Natural := 16 * Row;
            begin
               for B in Quarter loop
                  declare
                     BX   : constant Natural := X + 8 * (B mod 2);
                     Down : constant Boolean := Divided_Down (M.Blocks (B));
                     Low  : constant Natural := B / 2;
                  begin
                     if M.Interleaved then
                        if Down then
                           Filter_Row (1, BX, Y + 8 + Low);
                        end if;
                        if not Last then
                           Filter_Row (1, BX, Y + 16 + Low);
                        end if;
                     elsif Low = 0 or else not Last then
                        if Down and then (Low = 1 or else not First) then
                           Filter_Row (1, BX, Y + 8 * Low + 4);
                           Filter_Row (1, BX, Y + 8 * Low + 5);
                        end if;
                        Filter_Row (1, BX, Y + 8 * Low + 8);
                        Filter_Row (1, BX, Y + 8 * Low + 9);
                     end if;
                  end;
               end loop;
               if not Last then
                  for P in Plane_Number range 2 .. 3 loop
                     if not First and then Divided_Down (M.Blocks (P + 2)) then
                        Filter_Row (P, X / 2, Y / 2 + 4);
                        Filter_Row (P, X / 2, Y / 2 + 5);
                     end if;
                     Filter_Row (P, X / 2, Y / 2 + 8);
                     Filter_Row (P, X / 2, Y / 2 + 9);
                  end loop;
               end if;
            end;
         end loop;
      end loop;
      for Row in 0 .. Into.Rows - 1 loop
         for Column in 0 .. Item.Columns - 1 loop
            declare
               M    : Macroblock_State renames S (Row * Item.Columns + Column);
               Last : constant Boolean := Column = Item.Columns - 1;
            begin
               for B in Quarter loop
                  declare
                     X      : constant Natural := 16 * Column + 8 * (B mod 2);
                     --  The four lines of either field, or the eight of one.
                     Line   : constant Natural := 16 * Row + (if M.Interleaved then B / 2 else 8 * (B / 2));
                     Second : constant Positive := (if M.Interleaved then 8 else 1);
                  begin
                     if Divided_Across (M.Blocks (B)) then
                        Filter_Column (1, X + 4, Line);
                        Filter_Column (1, X + 4, Line + Second);
                     end if;
                     if B mod 2 = 0 or else not Last then
                        Filter_Column (1, X + 8, Line);
                        Filter_Column (1, X + 8, Line + Second);
                     end if;
                  end;
               end loop;
               for P in Plane_Number range 2 .. 3 loop
                  if Divided_Across (M.Blocks (P + 2)) then
                     Filter_Column (P, 8 * Column + 4, 8 * Row);
                     Filter_Column (P, 8 * Column + 4, 8 * Row + 1);
                  end if;
                  if not Last then
                     Filter_Column (P, 8 * Column + 8, 8 * Row);
                     Filter_Column (P, 8 * Column + 8, 8 * Row + 1);
                  end if;
               end loop;
            end;
         end loop;
      end loop;
   end Filter_Interlaced;

end Videolib.Internal.Codecs.VC1_Pictures;
