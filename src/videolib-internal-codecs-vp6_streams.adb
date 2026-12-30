with Ada.Streams;
with Ada.Unchecked_Deallocation;
with Interfaces;
with Videolib.Internal.Codecs.Theora_Tables;
with Videolib.Internal.Codecs.VP3_Transform;

package body Videolib.Internal.Codecs.VP6_Streams is

   use Interfaces;
   use VP6_Bits;
   use type Ada.Streams.Stream_Element_Offset;

   procedure Free is new Ada.Unchecked_Deallocation (Pixel_Array, Pixel_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Macroblock_Array, Macroblock_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Edge_Array, Edge_Access);

   procedure Release (Item : in out Stream; Account : Memory_Budget.Account) is
   begin
      for Planes of Item.Pool loop
         for Plane of Planes loop
            Free (Plane);
         end loop;
      end loop;
      Free (Item.Blocks);
      Free (Item.Above);
      if Item.Reserved > 0 then
         Memory_Budget.Release (Account, Item.Reserved);
      end if;
      Item.Reserved := 0;
      Item.Has_Reference := False;
   end Release;

   procedure Allocate (Item : in out Stream; Account : Memory_Budget.Account; Status : out Status_Code) is
      Count : constant Positive := Item.Columns * Item.Rows;
      Need  : constant Byte_Count :=
        Byte_Count (Count) * Byte_Count (Item.Pool'Length * (if Item.Luma_Only then 256 else 384))
        + Byte_Count (Macroblock_Array'Component_Size / 8) * Byte_Count (Count)
        + Byte_Count (Edge_Array'Component_Size / 8) * Byte_Count (4 * Item.Columns);
   begin
      Release (Item, Account);
      Memory_Budget.Reserve (Account, Need, Status);
      if Status /= Ok then
         return;
      end if;
      Item.Reserved := Need;
      for Planes of Item.Pool loop
         for P in Plane_Number loop
            if P = 0 or else not Item.Luma_Only then
               Planes (P) := new Pixel_Array'(0 .. Count * (if P = 0 then 256 else 64) - 1 => 0);
            end if;
         end loop;
      end loop;
      Item.Blocks := new Macroblock_Array (0 .. Count - 1);
      Item.Above := new Edge_Array (0 .. 4 * Item.Columns - 1);
   exception
      when Storage_Error =>
         Release (Item, Account);
         Status := Out_Of_Memory;
   end Allocate;

   ---------------------------------------------------------------------------------------------------------------
   --  Headers.

   procedure Read_Header
     (Item        : in out Stream;
      Data        : Buffers.Byte_Array_Access;
      First, Last : Byte_Offset;
      Resized     : out Boolean;
      Result      : out Theora_Headers.Fault)
   is
      use Theora_Headers;
      Size   : constant Byte_Offset := (if Last < First then 0 else Last - First + 1);
      Next   : Byte_Offset;
      Split  : Boolean;
      Valid  : Boolean;
      --  Where the levels begin when they are apart.
      Levels : Natural := 0;
      Tells_Filter : Boolean := False;

      function Byte_At (Offset : Byte_Offset) return Natural is (Natural (Data (First + Offset)));
   begin
      Resized := False;
      Result := Damaged;
      if Size < 2 then
         return;
      end if;
      Item.Header := (Key => Byte_At (0) < 128, Quantizer => (Byte_At (0) / 2) mod 64, others => <>);
      Split := Byte_At (0) mod 2 = 1;
      if Item.Header.Key then
         if Byte_At (1) / 8 > 8 then
            Result := Unsupported;
            return;
         end if;
         Item.Version := Byte_At (1) / 8;
         Item.Has_Filters := (Byte_At (1) / 2) mod 4 /= 0;
         Item.Interlaced := Byte_At (1) mod 2 = 1;
         Next := 2;
      else
         Next := 1;
      end if;
      if Split or else not Item.Has_Filters then
         if Size < Next + 2 then
            return;
         end if;
         Levels := 256 * Byte_At (Next) + Byte_At (Next + 1);
         if Levels < 2 or else Byte_Offset (Levels) >= Size then
            return;
         end if;
         Next := Next + 2;
      end if;
      if Item.Header.Key then
         if Size <= Next + 4 or else Byte_At (Next) = 0 or else Byte_At (Next + 1) = 0 then
            return;
         end if;
         Resized :=
           Item.Blocks = null or else Item.Rows /= Byte_At (Next) or else Item.Columns /= Byte_At (Next + 1);
         Item.Rows := Byte_At (Next);
         Item.Columns := Byte_At (Next + 1);
         Next := Next + 4;
      end if;
      Start (Item.Main, Data, First + Next, Last, Valid);
      if not Valid then
         return;
      end if;
      if Item.Header.Key then
         Skip (Item.Main, 2);
         Tells_Filter := Item.Has_Filters;
         Item.Header.Renews := True;
      else
         Item.Header.Renews := Flag (Item.Main);
         if Item.Has_Filters then
            Item.Smooths := Flag (Item.Main);
            if Item.Smooths then
               Skip (Item.Main, 1);
            end if;
            Tells_Filter := Item.Version > 7 and then Flag (Item.Main);
         end if;
      end if;
      if Tells_Filter then
         if Flag (Item.Main) then
            Item.Filter := Adaptive;
            Item.Least_Variance := Number (Item.Main, 5) * (if Item.Version < 8 then 32 else 1);
            Item.Longest_Vector := 2 * 2 ** Number (Item.Main, 3);
         else
            Item.Filter := (if Flag (Item.Main) then Four_Samples else Two_Samples);
         end if;
         Item.Weight_Choice := (if Item.Version > 7 then Number (Item.Main, 4) else 16);
      end if;
      Item.Header.Huffman := Flag (Item.Main);
      Item.Split_Levels := Levels > 2;
      if not Item.Split_Levels then
         Item.Header.Huffman := False;
      elsif Item.Header.Huffman then
         Item.Level_Bits := (Data => Data, First => First + Byte_Offset (Levels), Last => Last, others => <>);
      else
         Start (Item.Levels, Data, First + Byte_Offset (Levels), Last, Valid);
         if not Valid then
            return;
         end if;
      end if;
      declare
         Limit : constant Positive := Edge_Limits (Item.Header.Quantizer);
      begin
         for R in Response_List'Range loop
            Item.Response (R) :=
              (if abs R >= 2 * Limit then 0
               elsif abs R < Limit then R
               elsif R > 0 then 2 * Limit - R
               else -(2 * Limit) - R);
         end loop;
      end;
      Result := None;
   end Read_Header;

   ---------------------------------------------------------------------------------------------------------------
   --  Probabilities.

   --  Put the levels in the order of their groups.
   procedure Set_Order (Item : in out Stream) is
      M        : Model renames Item.Chances;
      Next     : Natural := 1;
      Farthest : Place := 0;
   begin
      M.Order (0) := 0;
      for Group in Order_Group loop
         for P in 1 .. 63 loop
            if M.Groups (P) = Group then
               M.Order (Next) := P;
               Next := Next + 1;
            end if;
         end loop;
      end loop;
      for K in Place loop
         Farthest := Natural'Max (Farthest, M.Order (K));
         M.Reach (K) := Farthest + (if Item.Version > 6 then 1 else 0);
      end loop;
   end Set_Order;

   procedure Set_Defaults (Item : in out Stream) is
      Fresh : Model;
   begin
      for G in Fresh.Runs'Range loop
         for N in Fresh.Runs (G)'Range loop
            Fresh.Runs (G) (N) := First_Runs (G, N);
         end loop;
      end loop;
      if Item.Interlaced then
         Fresh.Groups := First_Field_Groups;
      end if;
      Item.Chances := Fresh;
      Set_Order (Item);
   end Set_Defaults;

   procedure Read_Mode_Chances (Item : in out Stream) is
      D : Range_Decoder renames Item.Main;
      M : Model renames Item.Chances;
   begin
      for N in Neighbourhood loop
         if Read (D, 174) then
            declare
               Choice : constant Natural := Number (D, 4);
            begin
               for Mode in Macroblock_Mode loop
                  for K in 0 .. 1 loop
                     M.Statistics (N, Mode, K) := Listed_Statistics (Choice) (N, Mode, K);
                  end loop;
               end loop;
            end;
         end if;
         if Read (D, 254) then
            for Mode in Macroblock_Mode loop
               for K in 0 .. 1 loop
                  if Read (D, 205) then
                     declare
                        Negative : constant Boolean := Flag (D);
                        Change   : Natural := Read (D, Change_Tree, Change_Chances);
                     begin
                        if Change = 0 then
                           Change := 4 * Number (D, 7);
                        end if;
                        M.Statistics (N, Mode, K) :=
                          (M.Statistics (N, Mode, K) + (if Negative then -Change else Change)) mod 256;
                     end;
                  end if;
               end loop;
            end loop;
         end if;
      end loop;
      for N in Neighbourhood loop
         for Before in Macroblock_Mode loop
            declare
               Same  : constant Natural := M.Statistics (N, Before, 0);
               Other : constant Natural := M.Statistics (N, Before, 1);

               --  A mode does not follow itself here.
               function Weight (Mode : Macroblock_Mode) return Natural is
                 (if Mode = Before then 0 else 100 * M.Statistics (N, Mode, 1));

               function Share (Part, Rest : Natural) return Prob is (1 + 255 * Part / (1 + Part + Rest));

               Plain  : constant Natural := Weight (Still) + Weight (Moved);
               Near   : constant Natural := Weight (Near_First) + Weight (Near_Second);
               Alone  : constant Natural := Weight (Intra) + Weight (Four_Vectors);
               Gold   : constant Natural := Weight (Golden_Still) + Weight (Golden_Moved);
               Near_G : constant Natural := Weight (Golden_First) + Weight (Golden_Second);
            begin
               M.Modes (N, Before) :=
                 [255 - 255 * Same / (1 + Same + Other),
                  Share (Plain + Near, Alone + Gold + Near_G),
                  Share (Plain, Near),
                  Share (Alone, Gold + Near_G),
                  Share (Weight (Still), Weight (Moved)),
                  Share (Weight (Near_First), Weight (Near_Second)),
                  Share (Weight (Intra), Weight (Four_Vectors)),
                  Share (Gold, Near_G),
                  Share (Weight (Golden_Still), Weight (Golden_Moved)),
                  Share (Weight (Golden_First), Weight (Golden_Second))];
            end;
         end loop;
      end loop;
   end Read_Mode_Chances;

   procedure Read_Vector_Chances (Item : in out Stream) is
      D : Range_Decoder renames Item.Main;
      M : Model renames Item.Chances;
   begin
      for A in Axis loop
         for K in 0 .. 1 loop
            if Read (D, Kept_Vector_Forms (A, K)) then
               M.Vector_Forms (A, K) := Chance (D);
            end if;
         end loop;
      end loop;
      for A in Axis loop
         for K in Short_Vector_Chances'Range (2) loop
            if Read (D, Kept_Short_Vectors (A, K)) then
               M.Short_Vectors (A, K) := Chance (D);
            end if;
         end loop;
      end loop;
      for A in Axis loop
         for K in Long_Vector_Chances'Range (2) loop
            if Read (D, Kept_Long_Vectors (A, K)) then
               M.Long_Vectors (A, K) := Chance (D);
            end if;
         end loop;
      end loop;
   end Read_Vector_Chances;

   procedure Read_Level_Chances (Item : in out Stream) is
      D    : Range_Decoder renames Item.Main;
      M    : Model renames Item.Chances;
      --  What a key picture gives the nodes it says nothing of: the value read last for such a node.
      Last : Node_Chances := [others => 128];
   begin
      for P in Plane_Kind loop
         for N in Level_Node loop
            if Read (D, Kept_DC (P, N)) then
               Last (N) := Chance (D);
               M.DC (P) (N) := Last (N);
            elsif Item.Header.Key then
               M.DC (P) (N) := Last (N);
            end if;
         end loop;
      end loop;
      if Flag (D) then
         for P in 1 .. 63 loop
            if Read (D, Kept_Groups (P)) then
               M.Groups (P) := Number (D, 4);
            end if;
         end loop;
         Set_Order (Item);
      end if;
      for G in Run_Table'Range loop
         for N in M.Runs (G)'Range loop
            if Read (D, Kept_Runs (G, N)) then
               M.Runs (G) (N) := Chance (D);
            end if;
         end loop;
      end loop;
      for K in Level_Kind loop
         for P in Plane_Kind loop
            for B in Level_Band loop
               for N in Level_Node loop
                  if Read (D, Kept_AC (K, P, B, N)) then
                     Last (N) := Chance (D);
                     M.AC (P, K, B) (N) := Last (N);
                  elsif Item.Header.Key then
                     M.AC (P, K, B) (N) := Last (N);
                  end if;
               end loop;
            end loop;
         end loop;
      end loop;
      if Item.Header.Huffman then
         for P in Plane_Kind loop
            Make_Code (M.DC (P), Level_Symbols, Item.DC_Code (P));
            Make_Code (M.Runs (P), Run_Symbols, Item.Run_Code (P));
            for K in Level_Kind loop
               for B in 0 .. 3 loop
                  Make_Code (M.AC (P, K, B), Level_Symbols, Item.AC_Code (P, K, B));
               end loop;
            end loop;
         end loop;
      else
         for P in Plane_Kind loop
            for N in Neighbourhood loop
               for K in 0 .. 4 loop
                  M.DC_Start (P, N) (K) :=
                    Integer'Max
                      (1, Integer'Min
                         (255, (M.DC (P) (K) * DC_Rules (N, K, 0) + 128) / 256 + DC_Rules (N, K, 1)));
               end loop;
            end loop;
         end loop;
      end if;
   end Read_Level_Chances;

   ---------------------------------------------------------------------------------------------------------------
   --  Prediction.

   subtype Sample_Block is Pixel_Array (0 .. 63);

   function Clip (Value : Integer) return Unsigned_8 is
     (if Value in 0 .. 255 then Unsigned_8 (Value) elsif Value < 0 then 0 else 255);
   pragma Inline_Always (Clip);

   function Floor (Value : Integer; Part : Positive) return Integer is ((Value - Value mod Part) / Part);

   --  The samples a vector of the block at Left, Top leads to. The block's lines are Step lines of the plane apart;
   --  Unit is the vector's parts of a sample.
   procedure Predict
     (Item          : Stream;
      Source        : Pixel_Array;
      Width, Height : Positive;
      Left, Top     : Natural;
      Step          : Positive;
      Movement      : Vector;
      Unit          : Positive;
      Luma          : Boolean;
      Result        : out Sample_Block)
   is
      --  Two samples before the block and two after it. Its first sample is where the vector leads, rounded towards
      --  zero.
      Side   : constant := 12;
      Window : Pixel_Array (0 .. Side * Side - 1);
      X      : constant Integer := Left + Movement.X / Unit;
      Y      : constant Integer := Top + Movement.Y / Unit;
      Part_X : constant Natural := (Movement.X mod Unit) * (8 / Unit);
      Part_Y : constant Natural := (Movement.Y mod Unit) * (8 / Unit);
      Edge_X : constant Natural := (if Item.Smooths then (Movement.X / Unit) mod 8 else 0);
      Edge_Y : constant Natural := (if Item.Smooths then (Movement.Y / Unit) mod 8 else 0);

      --  Smooth twelve samples, Along apart from At_Edge on, and those Across before them.
      procedure Smooth (At_Edge : Natural; Across, Along : Positive) is
      begin
         for K in 0 .. Side - 1 loop
            declare
               Place : constant Natural := At_Edge + K * Along;
               B     : constant Integer := Integer (Window (Place - Across));
               C     : constant Integer := Integer (Window (Place));
               Sum   : constant Integer :=
                 Integer (Window (Place - 2 * Across)) - Integer (Window (Place + Across)) + 3 * (C - B) + 4;
               R     : constant Integer := Item.Response (Floor (Sum, 8));
            begin
               Window (Place - Across) := Clip (B + R);
               Window (Place) := Clip (C - R);
            end;
         end loop;
      end Smooth;

      function Variance return Natural is
         Sum, Squares : Natural := 0;
      begin
         for J in 0 .. 3 loop
            for I in 0 .. 3 loop
               declare
                  Value : constant Natural := Natural (Window ((2 + 2 * J) * Side + 2 + 2 * I));
               begin
                  Sum := Sum + Value;
                  Squares := Squares + Value * Value;
               end;
            end loop;
         end loop;
         return (16 * Squares - Sum * Sum) / 256;
      end Variance;

      --  Four samples of From, Along apart around Place, weighed.
      function Weigh (From : Pixel_Array; Place : Natural; Along : Positive; Part : Eighth) return Unsigned_8 is
        (Clip
           (Floor
              (Integer (From (Place - Along)) * Weights (Item.Weight_Choice, Part, 0)
               + Integer (From (Place)) * Weights (Item.Weight_Choice, Part, 1)
               + Integer (From (Place + Along)) * Weights (Item.Weight_Choice, Part, 2)
               + Integer (From (Place + 2 * Along)) * Weights (Item.Weight_Choice, Part, 3) + 64, 128)));
      pragma Inline_Always (Weigh);

      function Mix (From : Pixel_Array; Place : Natural; Along : Positive; Part : Eighth) return Unsigned_8 is
        (Unsigned_8 ((Natural (From (Place)) * (8 - Part) + Natural (From (Place + Along)) * Part + 4) / 8));
      pragma Inline_Always (Mix);

      Four  : Boolean;
      First : Natural;
   begin
      if X >= 2 and then X + 9 < Width and then Y >= 2 * Step and then Y + 9 * Step < Height then
         if Part_X = 0 and then Part_Y = 0 and then Edge_X = 0 and then Edge_Y = 0 then
            for J in 0 .. 7 loop
               declare
                  From : constant Natural := (Y + J * Step) * Width + X;
               begin
                  Result (8 * J .. 8 * J + 7) := Source (From .. From + 7);
               end;
            end loop;
            return;
         end if;
         for J in 0 .. Side - 1 loop
            declare
               From : constant Natural := (Y + (J - 2) * Step) * Width + X - 2;
            begin
               Window (J * Side .. J * Side + Side - 1) := Source (From .. From + Side - 1);
            end;
         end loop;
      else
         for J in 0 .. Side - 1 loop
            declare
               Line : constant Natural := Integer'Max (0, Integer'Min (Height - 1, Y + (J - 2) * Step)) * Width;
            begin
               for I in 0 .. Side - 1 loop
                  Window (J * Side + I) := Source (Line + Integer'Max (0, Integer'Min (Width - 1, X + I - 2)));
               end loop;
            end;
         end loop;
      end if;
      if Edge_X > 0 then
         Smooth (10 - Edge_X, 1, Side);
      end if;
      if Edge_Y > 0 then
         Smooth ((10 - Edge_Y) * Side, Side, 1);
      end if;
      Four :=
        Luma
        and then (case Item.Filter is
                     when Two_Samples => False,
                     when Four_Samples => True,
                     when Adaptive =>
                       not (Item.Longest_Vector > 0
                            and then (abs Movement.X > Item.Longest_Vector
                                      or else abs Movement.Y > Item.Longest_Vector))
                       and then not (Item.Least_Variance > 0 and then (Part_X > 0 or else Part_Y > 0)
                                     and then Variance < Item.Least_Variance));
      --  From here on the vector is rounded down.
      First :=
        (if Movement.Y < 0 and then Part_Y > 0 then 1 else 2) * Side
        + (if Movement.X < 0 and then Part_X > 0 then 1 else 2);
      if Part_X = 0 and then Part_Y = 0 then
         for J in 0 .. 7 loop
            Result (8 * J .. 8 * J + 7) := Window (First + J * Side .. First + J * Side + 7);
         end loop;
      elsif Part_X = 0 or else Part_Y = 0 then
         declare
            Along : constant Positive := (if Part_X > 0 then 1 else Side);
            Part  : constant Eighth := Part_X + Part_Y;
         begin
            for J in 0 .. 7 loop
               for I in 0 .. 7 loop
                  Result (8 * J + I) :=
                    (if Four then Weigh (Window, First + J * Side + I, Along, Part)
                     else Mix (Window, First + J * Side + I, Along, Part));
               end loop;
            end loop;
         end;
      else
         declare
            --  One line before the block and two after it.
            Lines : Pixel_Array (0 .. 8 * 11 - 1) := [others => 0];
         begin
            for J in (if Four then 0 else 1) .. (if Four then 10 else 9) loop
               for I in 0 .. 7 loop
                  Lines (8 * J + I) :=
                    (if Four then Weigh (Window, First + (J - 1) * Side + I, 1, Part_X)
                     else Mix (Window, First + (J - 1) * Side + I, 1, Part_X));
               end loop;
            end loop;
            for K in Result'Range loop
               Result (K) := (if Four then Weigh (Lines, 8 + K, 8, Part_Y) else Mix (Lines, 8 + K, 8, Part_Y));
            end loop;
         end;
      end if;
   end Predict;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures.

   subtype Block_Number is Natural range 0 .. 5;
   type Level_Block is array (Place) of Integer_32;
   type Level_Set is array (Block_Number) of Level_Block;
   type Reach_Set is array (Block_Number) of Natural range 0 .. 64;
   type Vector_Set is array (Block_Number) of Vector;

   procedure Read_Picture (Item : in out Stream; Valid : out Boolean) is
      M       : Model renames Item.Chances;
      D       : Range_Decoder renames Item.Main;
      DC_Step : constant Integer_32 := 4 * Integer_32 (DC_Steps (Item.Header.Quantizer));
      AC_Step : constant Integer_32 := 4 * Integer_32 (AC_Steps (Item.Header.Quantizer));

      Left        : Edge_Array (0 .. 3);
      Last_Levels : array (Plane_Number, Reference) of Integer := [others => [others => 0]];
      --  Blocks still to come without a DC level, or without any other.
      Empty       : array (Natural range 0 .. 1, Plane_Kind) of Natural := [others => [others => 0]];
      Mode        : Macroblock_Mode := Still;
      In_Fields   : Boolean := False;
      Field_Prob  : Natural := 0;
      --  Macroblocks begun after the data ended.
      Beyond      : Natural := 0;

      Levels    : Level_Set;
      Reaches   : Reach_Set;
      Movements : Vector_Set;

      function Kind_Of (B : Block_Number) return Plane_Kind is (if B < 4 then 0 else 1);
      function Plane_Of (B : Block_Number) return Plane_Number is (if B < 4 then 0 else B - 3);
      function Left_Of (B : Block_Number) return Natural is (if B < 4 then B / 2 else B - 2);
      function Above_Of (B : Block_Number; Column : Natural) return Natural is
        (if B < 4 then 2 * Column + B mod 2 else (B - 2) * Item.Columns + Column);

      ------------------------------------------------------------------------------------------------------------

      --  The two first vectors of neighbours that go to a reference, and how many there are.
      procedure Find_Neighbours
        (Column, Row : Natural;
         Source      : Reference;
         Found       : out Natural;
         One, Two    : out Vector;
         Is_Close    : out Boolean) is
      begin
         Found := 0;
         One := (0, 0);
         Two := (0, 0);
         Is_Close := False;
         for K in Neighbours'Range loop
            declare
               C : constant Integer := Column + Neighbours (K).Column;
               R : constant Integer := Row + Neighbours (K).Row;
            begin
               if C in 0 .. Item.Columns - 1 and then R >= 0 then
                  declare
                     Other : Macroblock renames Item.Blocks (R * Item.Columns + C);
                  begin
                     if Reference_Of (Other.Mode) = Source and then Other.Movement /= (0, 0)
                       and then Other.Movement /= One
                     then
                        if Found = 0 then
                           One := Other.Movement;
                           Is_Close := K < 2;
                           Found := 1;
                        else
                           Two := Other.Movement;
                           Found := 2;
                           return;
                        end if;
                     end if;
                  end;
               end if;
            end;
         end loop;
      end Find_Neighbours;

      function Difference (A : Axis) return Integer is
         Value : Natural := 0;

         procedure Read_Bit (N : Natural) is
         begin
            if Read (D, M.Long_Vectors (A, N)) then
               Value := Value + 2 ** N;
            end if;
         end Read_Bit;
      begin
         if Read (D, M.Vector_Forms (A, 0)) then
            for N in 0 .. 2 loop
               Read_Bit (N);
            end loop;
            for N in reverse 4 .. 7 loop
               Read_Bit (N);
            end loop;
            --  A number below eight has the short form.
            if Value >= 16 then
               Read_Bit (3);
            else
               Value := Value + 8;
            end if;
         else
            declare
               Chances : Prob_List (0 .. 6);
            begin
               for N in Chances'Range loop
                  Chances (N) := M.Short_Vectors (A, N);
               end loop;
               Value := Read (D, Short_Vector_Tree, Chances);
            end;
         end if;
         return (if Value > 0 and then Read (D, M.Vector_Forms (A, 1)) then -Value else Value);
      end Difference;

      function Wrap (Value : Integer) return Integer is ((Value + 32_768) mod 65_536 - 32_768);

      procedure Read_Vector (From : Vector; Result : out Vector) is
         X : constant Integer := Difference (0);
         Y : constant Integer := Difference (1);
      begin
         Result := (Wrap (From.X + X), Wrap (From.Y + Y));
      end Read_Vector;

      procedure Read_Movements (Column, Row : Natural) is
         Here      : Macroblock renames Item.Blocks (Row * Item.Columns + Column);
         Found     : Natural;
         One, Two  : Vector;
         Is_Close  : Boolean;
         Movement  : Vector;
      begin
         Find_Neighbours (Column, Row, Previous, Found, One, Two, Is_Close);
         declare
            Around  : constant Neighbourhood := (case Found is when 0 => 1, when 1 => 2, when others => 0);
            Chances : Prob_List renames M.Modes (Around, Mode);
         begin
            if not Read (D, Chances (0)) then
               Mode := Macroblock_Mode'Val (Read (D, Mode_Tree, Chances));
            end if;
         end;
         Here.Mode := Mode;
         if Mode in Golden_Moved | Golden_First | Golden_Second then
            Find_Neighbours (Column, Row, Golden, Found, One, Two, Is_Close);
         end if;
         case Mode is
            when Still | Intra | Golden_Still =>
               null;
            when Near_First | Golden_First =>
               Movement := One;
            when Near_Second | Golden_Second =>
               Movement := Two;
            when Moved | Golden_Moved =>
               Read_Vector ((if Is_Close then One else (0, 0)), Movement);
            when Four_Vectors =>
               declare
                  Forms        : array (0 .. 3) of Natural;
                  Sum_X, Sum_Y : Integer := 0;

                  function Quarter (Sum : Integer) return Integer is
                    (Floor ((if Sum > 0 then Sum + 2 else Sum + 1), 4));
               begin
                  for Form of Forms loop
                     Form := Number (D, 2);
                  end loop;
                  for B in Forms'Range loop
                     case Forms (B) is
                        when 0 =>
                           Movements (B) := (0, 0);
                        when 1 =>
                           Read_Vector ((if Is_Close then One else (0, 0)), Movements (B));
                        when 2 =>
                           Movements (B) := One;
                        when others =>
                           Movements (B) := Two;
                     end case;
                     Sum_X := Sum_X + Movements (B).X;
                     Sum_Y := Sum_Y + Movements (B).Y;
                  end loop;
                  Here.Movement := Movements (3);
                  Movements (4 .. 5) := [others => (Quarter (Sum_X), Quarter (Sum_Y))];
               end;
               return;
         end case;
         Here.Movement := Movement;
         Movements := [others => Movement];
      end Read_Movements;

      ------------------------------------------------------------------------------------------------------------

      function Signed (Size : Natural; Negative : Boolean; Index : Place) return Integer_32 is
        (VP3_Transform.Short
           ((if Negative then -Integer_32 (Size) else Integer_32 (Size)) * (if Index = 0 then 1 else AC_Step)));

      procedure Read_Levels (L : in out Range_Decoder; Column : Natural) is
      begin
         for B in Block_Number loop
            declare
               P       : constant Plane_Kind := Kind_Of (B);
               Beside  : Edge renames Left (Left_Of (B));
               Over    : Edge renames Item.Above (Above_Of (B, Column));
               Around  : constant Neighbourhood :=
                 (if Beside.Not_Zero then 1 else 0) + (if Over.Not_Zero then 1 else 0);
               --  The first nodes of a DC level have chances of their own.
               First   : Node_Chances := M.DC_Start (P, Around);
               Nodes   : Node_Chances := M.DC (P);
               Kind    : Level_Kind := 1;
               Index   : Natural := 0;
               Run     : Positive;
               Size    : Natural;
            begin
               loop
                  if (Index > 1 and then Kind = 0) or else Read (L, First (0)) then
                     if not Read (L, First (2)) then
                        Size := 1;
                        Kind := 1;
                     else
                        Kind := 2;
                        if Read (L, First (3)) then
                           declare
                              Class : constant Level_Band := Read (L, Size_Tree, Nodes);
                           begin
                              Size := Level_Bases (Class + 5);
                              for K in reverse 0 .. Level_Bits (Class) loop
                                 if Read (L, Extra_Chances (Class, K)) then
                                    Size := Size + 2 ** K;
                                 end if;
                              end loop;
                           end;
                        elsif Read (L, First (4)) then
                           Size := (if Read (L, Nodes (5)) then 4 else 3);
                        else
                           Size := 2;
                        end if;
                     end if;
                     Levels (B) (Theora_Tables.Natural_Order (M.Order (Index))) := Signed (Size, Flag (L), Index);
                     Run := 1;
                  else
                     Kind := 0;
                     Run := 1;
                     if Index > 0 then
                        exit when not Read (L, First (1));
                        declare
                           Chances : Prob_List renames M.Runs (if Index >= 6 then 1 else 0);
                           Length  : Natural := Read (L, Run_Tree, Chances);
                        begin
                           if Length = 0 then
                              Length := 9;
                              for K in 0 .. 5 loop
                                 if Read (L, Chances (8 + K)) then
                                    Length := Length + 2 ** K;
                                 end if;
                              end loop;
                           end if;
                           Run := Length;
                        end;
                     end if;
                  end if;
                  Index := Index + Run;
                  exit when Index > 63;
                  Nodes := M.AC (P, Kind, Bands (Index));
                  First := Nodes;
               end loop;
               Beside.Not_Zero := Levels (B) (0) /= 0;
               Over.Not_Zero := Beside.Not_Zero;
               Reaches (B) := M.Reach (Natural'Min (Index, 63));
            end;
         end loop;
      end Read_Levels;

      procedure Read_Huffman_Levels (Is_Valid : out Boolean) is
         S : MPEG4_Bits.Bit_Source renames Item.Level_Bits;

         function Read (Code : Node_List) return Natural is
            Node : Integer := 1;
         begin
            loop
               Node := Code (Node, (if MPEG4_Bits.Flag (S) then 1 else 0));
               exit when Node <= 0;
            end loop;
            return -Node;
         end Read;

         --  How many blocks more have nothing.
         function Empty_Blocks return Natural is
            Value : constant Natural := MPEG4_Bits.Read (S, 2);
         begin
            case Value is
               when 0 | 1 =>
                  return Value;
               when 2 =>
                  return 2 + MPEG4_Bits.Read (S, 2);
               when others =>
                  if MPEG4_Bits.Flag (S) then
                     return 10 + MPEG4_Bits.Read (S, 6);
                  else
                     return 6 + MPEG4_Bits.Read (S, 2);
                  end if;
            end case;
         end Empty_Blocks;

         End_Of_Block : constant := 11;
      begin
         Is_Valid := False;
         for B in Block_Number loop
            declare
               P      : constant Plane_Kind := Kind_Of (B);
               Code   : Level_Code := Item.DC_Code (P);
               Kind   : Level_Kind := 0;
               Index  : Natural := 0;
               Run    : Positive;
               Symbol : Natural;
               Size   : Natural;
            begin
               loop
                  Run := 1;
                  if Index < 2 and then Empty (Index, P) > 0 then
                     Empty (Index, P) := Empty (Index, P) - 1;
                     exit when Index > 0;
                  else
                     if MPEG4_Bits.Left (S) = 0 then
                        return;
                     end if;
                     Symbol := Read (Code);
                     if Symbol = 0 then
                        if Index > 0 then
                           Run := 1 + Read (Item.Run_Code (if Index >= 6 then 1 else 0));
                           if Run >= 9 then
                              Run := Run + MPEG4_Bits.Read (S, 6);
                           end if;
                        else
                           Empty (0, P) := Empty_Blocks;
                        end if;
                        Kind := 0;
                     elsif Symbol = End_Of_Block then
                        if Index = 1 then
                           Empty (1, P) := Empty_Blocks;
                        end if;
                        exit;
                     else
                        Size := Level_Bases (Symbol);
                        if Symbol > 4 then
                           Size := Size + MPEG4_Bits.Read (S, (if Symbol <= 9 then Symbol - 4 else 11));
                        end if;
                        Kind := (if Size > 1 then 2 else 1);
                        Levels (B) (Theora_Tables.Natural_Order (M.Order (Index))) :=
                          Signed (Size, MPEG4_Bits.Flag (S), Index);
                     end if;
                  end if;
                  Index := Index + Run;
                  exit when Index > 63;
                  Code := Item.AC_Code (P, Kind, Natural'Min (3, Bands (Index)));
               end loop;
               Reaches (B) := M.Reach (Natural'Min (Index, 63));
            end;
         end loop;
         Is_Valid := True;
      end Read_Huffman_Levels;

      ------------------------------------------------------------------------------------------------------------

      --  Add what the neighbours tell of the DC levels.
      procedure Predict_Levels (Column : Natural; Source : Reference) is
      begin
         for B in Block_Number loop
            declare
               Beside : Edge renames Left (Left_Of (B));
               Over   : Edge renames Item.Above (Above_Of (B, Column));
               From_Beside : constant Boolean := Beside.Present and then Beside.Source = Source;
               From_Over   : constant Boolean := Over.Present and then Over.Source = Source;
               Before : constant Integer :=
                 (if From_Beside and then From_Over then (Beside.Level + Over.Level) / 2
                  elsif From_Beside then Beside.Level
                  elsif From_Over then Over.Level
                  else Last_Levels (Plane_Of (B), Source));
               Level  : constant Integer_32 := VP3_Transform.Short (Levels (B) (0) + Integer_32 (Before));
            begin
               Last_Levels (Plane_Of (B), Source) := Integer (Level);
               Beside := (Present => True, Source => Source, Level => Integer (Level), Not_Zero => Beside.Not_Zero);
               Over := (Present => True, Source => Source, Level => Integer (Level), Not_Zero => Over.Not_Zero);
               Levels (B) (0) := VP3_Transform.Short (Level * DC_Step);
            end;
         end loop;
      end Predict_Levels;

      procedure Draw (Column, Row : Natural; Source : Reference) is
         Samples : Sample_Block := [others => 128];
         Values  : VP3_Transform.Value_Block;
         DC      : Integer;
      begin
         for B in Block_Number range 0 .. (if Item.Luma_Only then 3 else 5) loop
            declare
               P      : constant Plane_Number := Plane_Of (B);
               Width  : constant Positive := (if P = 0 then 16 else 8) * Item.Columns;
               Height : constant Positive := (if P = 0 then 16 else 8) * Item.Rows;
               Step   : constant Positive := (if P = 0 and then In_Fields then 2 else 1);
               X      : constant Natural := (if P = 0 then 16 * Column + 8 * (B mod 2) else 8 * Column);
               Y      : constant Natural :=
                 (if P = 0 then 16 * Row + (B / 2) * (if In_Fields then 1 else 8) else 8 * Row);
               To     : Pixel_Array renames Item.Pool (Item.Target) (P).all;
               First  : constant Natural := Y * Width + X;
            begin
               if Source /= Itself then
                  Predict
                    (Item,
                     Item.Pool (if Source = Golden then Item.Golden_Slot else Item.Previous_Slot) (P).all,
                     Width, Height, X, Y, Step, Movements (B), (if P = 0 then 4 else 8), P = 0, Samples);
               end if;
               if Reaches (B) < 2 and then Source /= Itself then
                  DC := Floor (Integer (Levels (B) (0)) + 15, 32);
                  for J in 0 .. 7 loop
                     for I in 0 .. 7 loop
                        To (First + J * Step * Width + I) := Clip (Integer (Samples (8 * J + I)) + DC);
                     end loop;
                  end loop;
               else
                  for K in Place loop
                     Values (K) := Levels (B) (K);
                  end loop;
                  if Reaches (B) = 10 then
                     --  Older streams count one level too few, and leave this one out.
                     Values (Theora_Tables.Natural_Order (10)) := 0;
                  end if;
                  VP3_Transform.Transform (Values);
                  for J in 0 .. 7 loop
                     for I in 0 .. 7 loop
                        To (First + J * Step * Width + I) :=
                          Clip (Integer (Samples (8 * J + I)) + Integer (Values (8 * J + I)));
                     end loop;
                  end loop;
               end if;
            end;
         end loop;
      end Draw;

      Readable : Boolean;
   begin
      Valid := False;
      Item.Has_Reference := False;
      for Free_Slot in Slot loop
         if Free_Slot not in Item.Golden_Slot | Item.Previous_Slot then
            Item.Target := Free_Slot;
         end if;
      end loop;
      if Item.Header.Key then
         Set_Defaults (Item);
         Item.Blocks.all := [others => (Intra, (0, 0))];
      else
         Read_Mode_Chances (Item);
         Read_Vector_Chances (Item);
      end if;
      Read_Level_Chances (Item);
      if Item.Interlaced then
         Field_Prob := Number (D, 8);
      end if;
      Last_Levels (1, Itself) := 128;
      Last_Levels (2, Itself) := 128;
      Item.Above.all := [others => <>];
      for Row in 0 .. Item.Rows - 1 loop
         Left := [others => <>];
         for Column in 0 .. Item.Columns - 1 loop
            if Item.Interlaced then
               In_Fields :=
                 Read (D, (if Column = 0 then Field_Prob
                           elsif In_Fields then Field_Prob - Field_Prob / 2
                           else Field_Prob + (256 - Field_Prob) / 2));
            end if;
            if not Item.Header.Key then
               Read_Movements (Column, Row);
            end if;
            Levels := [others => [others => 0]];
            if Item.Header.Huffman then
               Read_Huffman_Levels (Readable);
               if not Readable then
                  return;
               end if;
            else
               if (if Item.Split_Levels then Item.Levels.Missing else D.Missing) > 0 then
                  Beyond := Beyond + 1;
                  if Beyond > 10 then
                     return;
                  end if;
               end if;
               if Item.Split_Levels then
                  Read_Levels (Item.Levels, Column);
               else
                  Read_Levels (D, Column);
               end if;
            end if;
            declare
               Source : constant Reference := Reference_Of (Item.Blocks (Row * Item.Columns + Column).Mode);
            begin
               Predict_Levels (Column, Source);
               Draw (Column, Row, Source);
            end;
         end loop;
      end loop;
      if Item.Header.Renews then
         Item.Golden_Slot := Item.Target;
      end if;
      Item.Previous_Slot := Item.Target;
      Item.Has_Reference := True;
      Valid := True;
   end Read_Picture;

end Videolib.Internal.Codecs.VP6_Streams;
