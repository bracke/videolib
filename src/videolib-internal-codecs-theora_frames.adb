with Interfaces;

package body Videolib.Internal.Codecs.Theora_Frames is

   use Interfaces;
   use MPEG4_Bits;
   use Theora_Pictures;
   use type Theora_Headers.Subsampling;

   function Is_Key (Head : Byte_Array) return Boolean is
     (Head'Length > 0 and then Natural (Head (Head'First)) < 64);

   procedure Read_Header
     (S      : in out MPEG4_Bits.Bit_Source;
      Form   : Dialect;
      Header : out Picture_Header;
      Result : out Theora_Headers.Fault) is
   begin
      Header := (others => <>);
      Result := Theora_Headers.Damaged;
      if Form = Standard and then Flag (S) then
         return;
      end if;
      Header.Key := not Flag (S);
      if Form /= Standard then
         Skip (S, 1);
      end if;
      Header.Qualities (0) := Read (S, 6);
      if Form = Standard then
         while Header.Count < 3 and then Flag (S) loop
            Header.Qualities (Header.Count) := Read (S, 6);
            Header.Count := Header.Count + 1;
         end loop;
         --  A bit announces one more quality only until there are three.
         if Header.Key and then Natural'(Read (S, 3)) /= 0 then
            Result := Theora_Headers.Unsupported;
            return;
         end if;
      elsif Header.Key then
         --  The size in some code, then the version, from 2 on another format, and three bits not used.
         Skip (S, 8);
         if Natural'(Read (S, 5)) > 1 then
            Result := Theora_Headers.Unsupported;
            return;
         end if;
         Skip (S, 3);
      end if;
      if not S.Overrun then
         Result := Theora_Headers.None;
      end if;
   end Read_Header;

   ---------------------------------------------------------------------------------------------------------------
   --  Strings of flags in runs (7.2).

   type Run_Reader (Long, Renewed : Boolean) is record
      Started : Boolean := False;
      Value   : Boolean := False;
      Left    : Natural := 0;
      Full    : Boolean := False;
   end record;

   Longest : constant := 4_129;

   procedure Start_Run (S : in out Bit_Source; R : in out Run_Reader) is
      Ones : Natural := 0;
   begin
      if not R.Started or else (R.Full and then R.Renewed) then
         R.Value := Flag (S);
         R.Started := True;
      else
         R.Value := not R.Value;
      end if;
      while Ones < (if R.Long then 6 else 5) and then Flag (S) loop
         Ones := Ones + 1;
      end loop;
      if R.Long then
         R.Left :=
           (case Ones is
               when 0      => 1,
               when 1      => 2 + Read (S, 1),
               when 2      => 4 + Read (S, 1),
               when 3      => 6 + Read (S, 2),
               when 4      => 10 + Read (S, 3),
               when 5      => 18 + Read (S, 4),
               when others => 34 + Read (S, 12));
      else
         R.Left :=
           (case Ones is
               when 0      => 1 + Read (S, 1),
               when 1      => 3 + Read (S, 1),
               when 2      => 5 + Read (S, 1),
               when 3      => 7 + Read (S, 2),
               when 4      => 11 + Read (S, 2),
               when others => 15 + Read (S, 4));
      end if;
      R.Full := R.Left = Longest;
   end Start_Run;

   procedure Next_Flag (S : in out Bit_Source; R : in out Run_Reader; Value : out Boolean) is
   begin
      if R.Left = 0 then
         Start_Run (S, R);
      end if;
      R.Left := R.Left - 1;
      Value := R.Value;
   end Next_Flag;

   ---------------------------------------------------------------------------------------------------------------

   --  Which blocks are coded (7.3).
   procedure Read_Coded (S : in out Bit_Source; Form : Dialect; Item : in out Store) is
      Partly : Run_Reader (Long => True, Renewed => Form = Standard);
      Fully  : Run_Reader (Long => True, Renewed => Form = Standard);
      Single : Run_Reader (Long => False, Renewed => False);
      --  0 for a super block without coded blocks, 1 for a full one, 2 for a mixed one.
      Kinds  : Number_List renames Item.Active.all;
      Supers : constant Positive := Item.Supers'Last;
      Value  : Boolean;
   begin
      for K in 0 .. Supers - 1 loop
         Next_Flag (S, Partly, Value);
         Kinds (K) := (if Value then 2 else 0);
      end loop;
      for K in 0 .. Supers - 1 loop
         if Kinds (K) = 0 then
            Next_Flag (S, Fully, Value);
            Kinds (K) := (if Value then 1 else 0);
         end if;
      end loop;
      for K in 0 .. Supers - 1 loop
         for B in Item.Supers (K) .. Item.Supers (K + 1) - 1 loop
            if Kinds (K) = 2 then
               Next_Flag (S, Single, Value);
            else
               Value := Kinds (K) = 1;
            end if;
            Item.States (Item.Order (B)).Coded := Value;
         end loop;
      end loop;
   end Read_Coded;

   --  The number of luma block Part of a macroblock: 0 is the lower left one, 1 the one to its right.
   function Luma_Block (Item : Store; Macroblock, Part : Natural) return Natural is
     ((2 * (Macroblock / Item.Columns) + Part / 2) * 2 * Item.Columns
      + 2 * (Macroblock mod Item.Columns) + Part mod 2);

   --  The modes of the macroblocks (7.4).
   procedure Read_Modes (S : in out Bit_Source; Item : in out Store) is
      Scheme   : constant Natural := Read (S, 3);
      Alphabet : Mode_Alphabet := [others => Inter_Still];
      Ones     : Natural;
   begin
      if Scheme = 0 then
         for Mode in Coding_Mode loop
            Alphabet (Read (S, 3)) := Mode;
         end loop;
      elsif Scheme < 7 then
         Alphabet := Mode_Schemes (Scheme);
      end if;
      for M of Item.Macro_Order.all loop
         if (for some K in 0 .. 3 => Item.States (Luma_Block (Item, M, K)).Coded) then
            if Scheme = 7 then
               Item.Modes (M) := Coding_Mode'Val (Natural'(Read (S, 3)));
            else
               Ones := 0;
               while Ones < 7 and then Flag (S) loop
                  Ones := Ones + 1;
               end loop;
               Item.Modes (M) := Alphabet (Ones);
            end if;
         else
            Item.Modes (M) := Inter_Still;
         end if;
      end loop;
   end Read_Modes;

   ---------------------------------------------------------------------------------------------------------------
   --  Motion vectors (7.5).

   procedure Read_Component (S : in out Bit_Source; Plain : Boolean; Value : out Integer) is
      Size : Natural;
   begin
      if Plain then
         Size := Read (S, 5);
      else
         case Natural'(Read (S, 3)) is
            when 0 => Value := 0; return;
            when 1 => Value := 1; return;
            when 2 => Value := -1; return;
            when 3 => Size := 2;
            when 4 => Size := 3;
            when 5 => Size := 4 + Read (S, 2);
            when 6 => Size := 8 + Read (S, 3);
            when others => Size := 16 + Read (S, 4);
         end case;
      end if;
      Value := (if Flag (S) then -Size else Size);
   end Read_Component;

   procedure Read_Vector (S : in out Bit_Source; Plain : Boolean; Value : out Vector) is
   begin
      Read_Component (S, Plain, Value.X);
      Read_Component (S, Plain, Value.Y);
   end Read_Vector;

   --  A mean, to the nearest, halves away from zero.
   function Mean (Sum : Integer; Count : Positive) return Integer is
     (if Sum >= 0 then (Sum + Count / 2) / Count else -((Count / 2 - Sum) / Count));

   type Four_Vectors is array (Natural range 0 .. 3) of Vector;

   --  Give every block of a macroblock its vector, from those of its luma blocks.
   procedure Set_Vectors (Item : in out Store; Macroblock : Natural; Luma : Four_Vectors) is
      Column : constant Natural := Macroblock mod Item.Columns;
      Row    : constant Natural := Macroblock / Item.Columns;

      function Joined (A, B : Vector) return Vector is ((Mean (A.X + B.X, 2), Mean (A.Y + B.Y, 2)));
   begin
      for K in Luma'Range loop
         Item.States (Luma_Block (Item, Macroblock, K)).Movement := Luma (K);
      end loop;
      for P in 2 .. 3 loop
         declare
            Shape : Plane_Shape renames Item.Shapes (P);
         begin
            case Item.Sampling is
               when Theora_Headers.Sampling_420 =>
                  Item.States (Shape.First + Row * Shape.Columns + Column).Movement :=
                    (X => Mean (Luma (0).X + Luma (1).X + Luma (2).X + Luma (3).X, 4),
                     Y => Mean (Luma (0).Y + Luma (1).Y + Luma (2).Y + Luma (3).Y, 4));
               when Theora_Headers.Sampling_422 =>
                  for Half in 0 .. 1 loop
                     Item.States (Shape.First + (2 * Row + Half) * Shape.Columns + Column).Movement :=
                       Joined (Luma (2 * Half), Luma (2 * Half + 1));
                  end loop;
               when Theora_Headers.Sampling_444 =>
                  for K in Luma'Range loop
                     Item.States (Shape.First + Luma_Block (Item, Macroblock, K)).Movement := Luma (K);
                  end loop;
            end case;
         end;
      end loop;
   end Set_Vectors;

   procedure Read_Vectors (S : in out Bit_Source; Item : in out Store) is
      Plain          : constant Boolean := Flag (S);
      Last, Last_Two : Vector;
      Current        : Vector;
      Four           : Four_Vectors;
   begin
      for M of Item.Macro_Order.all loop
         case Item.Modes (M) is
            when Inter_Four =>
               for K in Four'Range loop
                  if Item.States (Luma_Block (Item, M, K)).Coded then
                     Read_Vector (S, Plain, Four (K));
                     Current := Four (K);
                  else
                     Four (K) := (0, 0);
                  end if;
               end loop;
               Last_Two := Last;
               Last := Current;
               Set_Vectors (Item, M, Four);
            when others =>
               case Item.Modes (M) is
                  when Golden_Moved =>
                     Read_Vector (S, Plain, Current);
                  when Inter_Last_Two =>
                     Current := Last_Two;
                     Last_Two := Last;
                     Last := Current;
                  when Inter_Last =>
                     Current := Last;
                  when Inter_Moved =>
                     Read_Vector (S, Plain, Current);
                     Last_Two := Last;
                     Last := Current;
                  when others =>
                     Current := (0, 0);
               end case;
               --  Its blocks have one vector: the means of four equal ones are the same.
               Set_Vectors (Item, M, [others => Current]);
         end case;
      end loop;
   end Read_Vectors;

   ---------------------------------------------------------------------------------------------------------------

   --  Which of the picture's qualities each block has (7.6).
   procedure Read_Qualities (S : in out Bit_Source; Count : Positive; Item : in out Store) is
   begin
      for Q in 0 .. Count - 2 loop
         declare
            Runs  : Run_Reader (Long => True, Renewed => True);
            Value : Boolean;
         begin
            for B of Item.Order.all loop
               if Item.States (B).Coded and then Item.States (B).Quantizer = Q then
                  Next_Flag (S, Runs, Value);
                  if Value then
                     Item.States (B).Quantizer := Q + 1;
                  end if;
               end if;
            end loop;
         end;
      end loop;
   end Read_Qualities;

   ---------------------------------------------------------------------------------------------------------------
   --  Levels (7.7).

   --  What a token from 9 on stands for: Zeros and up to 2 ** Zero_Bits - 1 more zeros, then a level of Least and up
   --  to 2 ** Size_Bits - 1 more. The sign comes first of the bits, then the size, then the zeros.
   type Token_Kind is record
      Zeros     : Natural range 0 .. 10 := 0;
      Zero_Bits : Natural range 0 .. 3 := 0;
      Least     : Integer range -2 .. 69 := 1;
      Size_Bits : Natural range 0 .. 9 := 0;
      Signed    : Boolean := True;
   end record;
   Tokens : constant array (Natural range 9 .. 31) of Token_Kind :=
     [9  => (Least => 1, Signed => False, others => <>),
      10 => (Least => -1, Signed => False, others => <>),
      11 => (Least => 2, Signed => False, others => <>),
      12 => (Least => -2, Signed => False, others => <>),
      13 => (Least => 3, others => <>),
      14 => (Least => 4, others => <>),
      15 => (Least => 5, others => <>),
      16 => (Least => 6, others => <>),
      17 => (Least => 7, Size_Bits => 1, others => <>),
      18 => (Least => 9, Size_Bits => 2, others => <>),
      19 => (Least => 13, Size_Bits => 3, others => <>),
      20 => (Least => 21, Size_Bits => 4, others => <>),
      21 => (Least => 37, Size_Bits => 5, others => <>),
      22 => (Least => 69, Size_Bits => 9, others => <>),
      23 => (Zeros => 1, others => <>),
      24 => (Zeros => 2, others => <>),
      25 => (Zeros => 3, others => <>),
      26 => (Zeros => 4, others => <>),
      27 => (Zeros => 5, others => <>),
      28 => (Zeros => 6, Zero_Bits => 2, others => <>),
      29 => (Zeros => 10, Zero_Bits => 3, others => <>),
      30 => (Zeros => 1, Least => 2, Size_Bits => 1, others => <>),
      31 => (Zeros => 2, Zero_Bits => 1, Least => 2, Size_Bits => 1, others => <>)];

   procedure Read_Levels
     (S : in out Bit_Source; Tables : Theora_Headers.Setup; Item : in out Store; Valid : in out Boolean)
   is
      Active      : Number_List renames Item.Active.all;
      Count       : Natural := 0;
      Kept        : Natural;
      --  Blocks still to end without another token.
      Ends        : Natural := 0;
      Luma_Blocks : constant Natural := 4 * Item.Columns * Item.Rows;
      Luma_Table  : Natural := 0;
      Other_Table : Natural := 0;
      Position    : Natural;
      Token       : Natural;
   begin
      for B of Item.Order.all loop
         if Item.States (B).Coded then
            Active (Count) := B;
            Count := Count + 1;
            Item.Levels (64 * B .. 64 * B + 63) := [others => 0];
         end if;
      end loop;
      for Index in Place loop
         if Index < 2 then
            Luma_Table := Read (S, 4);
            Other_Table := Read (S, 4);
         end if;
         exit when Count = 0 and then Index > 0;
         Kept := 0;
         declare
            Group    : constant Natural :=
              16 * (case Index is when 0 => 0, when 1 .. 5 => 1, when 6 .. 14 => 2, when 15 .. 27 => 3,
                                  when others => 4);
            Luma     : Theora_Headers.Code_Table renames Tables.Codes (Group + Luma_Table);
            Other    : Theora_Headers.Code_Table renames Tables.Codes (Group + Other_Table);
            Finished : Natural := 0;
         begin
            for K in 0 .. Count - 1 loop
               declare
                  B     : constant Natural := Active (K);
                  State : Block_State renames Item.States (B);
               begin
                  if State.Next > Index then
                     --  This level was read before.
                     Active (Kept) := B;
                     Kept := Kept + 1;
                  else
                     State.Count := Index;
                     if Ends = 0 then
                        Token := Theora_Headers.Read_Token (S, (if B < Luma_Blocks then Luma else Other));
                        if Token < 7 then
                           case Token is
                              when 0 .. 2 => Ends := Token + 1;
                              when 3      => Ends := 4 + Read (S, 2);
                              when 4      => Ends := 8 + Read (S, 3);
                              when 5      => Ends := 16 + Read (S, 4);
                              when others =>
                                 Ends := Read (S, 12);
                                 if Ends = 0 then
                                    Ends := Count - Finished;
                                 end if;
                           end case;
                        elsif Token < 9 then
                           Position := Index + 1 + Read (S, (if Token = 7 then 3 else 6));
                        else
                           declare
                              Kind  : Token_Kind renames Tokens (Token);
                              Minus : constant Boolean := Kind.Signed and then Flag (S);
                              Size  : constant Integer := Kind.Least + Read (S, Kind.Size_Bits);
                              Zeros : constant Natural := Kind.Zeros + Read (S, Kind.Zero_Bits);
                           begin
                              Position := Index + Zeros;
                              if Position > 63 then
                                 Valid := False;
                                 return;
                              end if;
                              Item.Levels (64 * B + Natural_Order (Position)) :=
                                Integer_16 (if Minus then -Size else Size);
                              Position := Position + 1;
                              State.Count := Position;
                           end;
                        end if;
                     else
                        Token := 0;
                     end if;
                     if Token < 7 then
                        Ends := Ends - 1;
                        Finished := Finished + 1;
                     elsif Position > 64 then
                        Valid := False;
                        return;
                     elsif Position = 64 then
                        Finished := Finished + 1;
                     else
                        State.Next := Position;
                        Active (Kept) := B;
                        Kept := Kept + 1;
                     end if;
                  end if;
               end;
            end loop;
         end;
         Count := Kept;
         if S.Overrun then
            Valid := False;
            return;
         end if;
      end loop;
   end Read_Levels;

   ---------------------------------------------------------------------------------------------------------------

   --  Add to each DC level what is predicted from its neighbours (7.8).
   procedure Add_DC_Predictions (Item : in out Store) is
      function DC (Block : Natural) return Integer is (Integer (Item.Levels (64 * Block)));
   begin
      for Shape of Item.Shapes loop
         declare
            Latest : array (Reference_Kind) of Integer := [others => 0];
            Block  : Natural := Shape.First;
         begin
            for Row in 0 .. Shape.Rows - 1 loop
               for Column in 0 .. Shape.Columns - 1 loop
                  if Item.States (Block).Coded then
                     declare
                        Kind    : constant Reference_Kind := Item.States (Block).Reference;
                        Near    : constant array (Neighbour) of Integer :=
                          [Block - 1, Block - Shape.Columns - 1, Block - Shape.Columns, Block - Shape.Columns + 1];
                        Exists  : constant array (Neighbour) of Boolean :=
                          [Column > 0, Column > 0 and then Row > 0, Row > 0,
                           Row > 0 and then Column < Shape.Columns - 1];
                        Set     : Natural range 0 .. 15 := 0;
                        Value   : Integer := 0;
                     begin
                        for N in Neighbour loop
                           if Exists (N) and then Item.States (Near (N)).Coded
                             and then Item.States (Near (N)).Reference = Kind
                           then
                              Set := Set + 2 ** Natural (N);
                           end if;
                        end loop;
                        if Set = 0 then
                           Value := Latest (Kind);
                        else
                           for N in Neighbour loop
                              if Predictors (Set).Weights (N) /= 0 then
                                 Value := Value + Predictors (Set).Weights (N) * DC (Near (N));
                              end if;
                           end loop;
                           Value := Value / Predictors (Set).Divisor;
                           if Set in 7 | 15 then
                              if abs (Value - DC (Near (2))) > 128 then
                                 Value := DC (Near (2));
                              elsif abs (Value - DC (Near (0))) > 128 then
                                 Value := DC (Near (0));
                              elsif abs (Value - DC (Near (1))) > 128 then
                                 Value := DC (Near (1));
                              end if;
                           end if;
                        end if;
                        Value := (Value + DC (Block) + 2 ** 15) mod 2 ** 16 - 2 ** 15;
                        Item.Levels (64 * Block) := Integer_16 (Value);
                        Latest (Kind) := Value;
                     end;
                  end if;
                  Block := Block + 1;
               end loop;
            end loop;
         end;
      end loop;
   end Add_DC_Predictions;

   procedure Read_Blocks
     (S      : in out MPEG4_Bits.Bit_Source;
      Form   : Dialect;
      Header : Picture_Header;
      Tables : Theora_Headers.Setup;
      Item   : in out Theora_Pictures.Store;
      Valid  : out Boolean) is
   begin
      Valid := True;
      Item.States.all := [others => (Coded => True, others => <>)];
      if Header.Key then
         Item.Modes.all := [others => Intra];
      else
         Read_Coded (S, Form, Item);
         Read_Modes (S, Item);
         Read_Vectors (S, Item);
      end if;
      for P in Theora_Headers.Plane_Number loop
         for Row in 0 .. Item.Shapes (P).Rows - 1 loop
            for Column in 0 .. Item.Shapes (P).Columns - 1 loop
               Item.States (Item.Shapes (P).First + Row * Item.Shapes (P).Columns + Column).Reference :=
                 Reference_Of (Item.Modes (Macroblock_Of (Item, P, Column, Row)));
            end loop;
         end loop;
      end loop;
      Read_Qualities (S, Header.Count, Item);
      if S.Overrun then
         Valid := False;
         return;
      end if;
      Read_Levels (S, Tables, Item, Valid);
      if Valid then
         Add_DC_Predictions (Item);
      end if;
   end Read_Blocks;

end Videolib.Internal.Codecs.Theora_Frames;
