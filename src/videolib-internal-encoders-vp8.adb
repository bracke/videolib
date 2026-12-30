with Ada.Unchecked_Deallocation;
with Interfaces;
with Videolib.Diagnostics;
with Videolib.Internal.Codecs.VP8_Tables;
with Videolib.Internal.Edge_Filters;
with Videolib.Internal.Encoders.Measures;
with Videolib.Internal.Encoders.Motion;
with Videolib.Internal.Encoders.VP8_Blocks;
with Videolib.Internal.Picture_Samples;
with Videolib.Internal.Work_Budget;
with Videolib.Internal.Worker_Pools;
with Videolib.Pixel_Formats;

package body Videolib.Internal.Encoders.VP8 is

   use Interfaces;
   use Videolib.Internal.Codecs.VP8_Tables;
   use Videolib.Internal.Encoders.Bool_Writing;
   use Videolib.Internal.Encoders.VP8_Blocks;
   use Videolib.Internal.Encoders.VP8_Search;
   use type Worker_Pools.Pool_Access;

   procedure Release is new Ada.Unchecked_Deallocation (Pixel_Array, Pixel_Access);
   procedure Release is new Ada.Unchecked_Deallocation (MB_Grid, MB_Grid_Access);
   procedure Release is new Ada.Unchecked_Deallocation (Flow_Grid, Flow_Access);
   procedure Release is new Ada.Unchecked_Deallocation (Level_Store, Level_Access);
   procedure Release is new Ada.Unchecked_Deallocation (Work_Picture, Work_Access);
   procedure Release is new Ada.Unchecked_Deallocation (Reference_Picture, Reference_Access);

   ---------------------------------------------------------------------------------------------------------------

   function Room_For (Cols, Rows : Positive) return Byte_Count is
     (2 * (Stills.Size_Of (16 * Cols, 16 * Rows, 16) + Lookahead.Size_Of (16 * Cols, 16 * Rows))
      + 4 * (Motion.Size_Of (16 * Cols, 16 * Rows) + 2 * Motion.Size_Of (8 * Cols, 8 * Rows))
      + Byte_Count (Cols * Rows) * 640
      + Byte_Count (Cols + 1) * Byte_Count (Rows + 1)
        * Byte_Count (MB_Info'Max_Size_In_Storage_Elements + Flow'Max_Size_In_Storage_Elements
                      + Macroblock_Levels'Max_Size_In_Storage_Elements)
      + Work_Picture'Max_Size_In_Storage_Elements);

   overriding procedure Configure
     (Coder  : in out VP8_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code)
   is
      Cols : constant Positive := (Like.Visible_Width + 15) / 16;
      Rows : constant Positive := (Like.Visible_Height + 15) / 16;

      procedure Refuse (Detail : String; Answer : Status_Code := Unsupported_Feature) is
      begin
         Videolib.Diagnostics.Add
           (Env.Diagnostics, Videolib.Diagnostics.Encode_Unsupported, Detail => Detail);
         Status := Answer;
      end Refuse;
   begin
      Close (Coder);
      Coder.Want := Want;
      if Like.Visible_Width > 16_383 or else Like.Visible_Height > 16_383 then
         Refuse ("pictures of VP8 are at most 16383 samples wide and high");
         return;
      elsif Picture_Samples.Shape_Of (Like.Layout.Format).Has (4) and then not Want.Drop_Alpha then
         Refuse ("VP8 has no alpha");
         return;
      elsif Want.Bit_Rate > 0 and then not Want.Rate_Known then
         Refuse ("a bit rate needs the frame rate", Invalid_Argument);
         return;
      end if;
      Coder.Width := Like.Visible_Width;
      Coder.Height := Like.Visible_Height;
      Memory_Budget.Reserve (Env.Account, Room_For (Cols, Rows), Status);
      if Status /= Ok then
         return;
      end if;
      Coder.Account := Env.Account;
      Coder.Reserved := Room_For (Cols, Rows);
      begin
         for I of Coder.Inputs loop
            Stills.Allocate (I.Picture, Coder.Width, Coder.Height, 16);
            Lookahead.Allocate (I.Small, 16 * Cols, 16 * Rows);
         end loop;
         Coder.Work := new Work_Picture;
         Coder.Work.Cols := Cols;
         Coder.Work.Rows := Rows;
         Coder.Work.Grid := new MB_Grid (-1 .. Rows - 1, -1 .. Cols - 1);
         Coder.Work.Flows := new Flow_Grid (-1 .. Rows - 1, -1 .. Cols - 1);
         Coder.Work.Levels := new Level_Store (0 .. Rows - 1, 0 .. Cols - 1);
         for P in Plane_Index loop
            declare
               Size : constant Positive := (if P = 1 then 16 else 8);
            begin
               Coder.Work.Planes (P) :=
                 (Data   => new Pixel_Array'(0 .. Size * Size * Cols * Rows - 1 => 0),
                  Width  => Size * Cols,
                  Height => Size * Rows);
            end;
         end loop;
         Coder.Trial := (Data   => new Pixel_Array'(0 .. 256 * Cols * Rows - 1 => 0),
                         Width  => 16 * Cols,
                         Height => 16 * Rows);
         for R of Coder.Pool loop
            R := new Reference_Picture;
            for P in Plane_Index loop
               Motion.Allocate (R (P), (if P = 1 then 16 else 8) * Cols, (if P = 1 then 16 else 8) * Rows);
            end loop;
         end loop;
      exception
         when Storage_Error =>
            Close (Coder);
            Status := Out_Of_Memory;
            return;
      end;
      if Want.Bit_Rate > 0 then
         Coder.Control := Rate_Control.Start (Want.Bit_Rate, Want.Rate);
      end if;
      Track.Codec := Videolib.VP8;
      Track.Codec_Private.Clear;
      Track.Video.Format_Known := True;
      Track.Video.Bit_Depth := 8;
      Track.Video.Alpha := False;
      Track.Video.Native_Format := Videolib.Pixel_Formats.YUV420_8;
      Track.Video.Colour := Stills.Colours_Of (Like);
   end Configure;

   overriding procedure Close (Coder : in out VP8_Encoder) is
   begin
      for I of Coder.Inputs loop
         Stills.Free (I.Picture);
         Lookahead.Free (I.Small);
      end loop;
      if Coder.Work /= null then
         Release (Coder.Work.Grid);
         Release (Coder.Work.Flows);
         Release (Coder.Work.Levels);
         for P of Coder.Work.Planes loop
            Release (P.Data);
         end loop;
         Release (Coder.Work);
      end if;
      Release (Coder.Trial.Data);
      for R of Coder.Pool loop
         if R /= null then
            for P of R.all loop
               Motion.Free (P);
            end loop;
            Release (R);
         end if;
      end loop;
      Coder.References := [others => null];
      if Coder.Reserved > 0 then
         Memory_Budget.Release (Coder.Account, Coder.Reserved);
         Coder.Reserved := 0;
      end if;
      Coder.Taken := 0;
      Coder.Last_Key := 0;
      Coder.Golden_At := 0;
      Coder.Level := 0;
      Coder.Inter := 128;
      Coder.Of_Last := 128;
      Coder.Of_Golden := 128;
      Coder.Skipped := 128;
   end Close;

   ---------------------------------------------------------------------------------------------------------------
   --  The loop filter (section 15): normal, sharpness 0, the same level everywhere.

   procedure Filter_Macroblock
     (To : Picture; Grid : MB_Grid; Key : Boolean; Level : Positive; Row, Col : Natural; Last : Plane_Index)
   is
      M         : MB_Info renames Grid (Row, Col);
      Inner     : constant Boolean := M.Coded or else M.Y_Mode in B_Pred | Split_MV;
      Hev       : constant Natural :=
        (if Level >= 40 then (if Key then 2 else 3) elsif Level >= 20 then (if Key then 1 else 2)
         elsif Level >= 15 then 1 else 0);
      Outer_Limit : constant Natural := (Level + 2) * 2 + Level;
      Inner_Limit : constant Natural := Level * 2 + Level;
   begin
      for P in 1 .. Last loop
         declare
            Size : constant Positive := (if P = 1 then 16 else 8);
            W    : constant Positive := To (P).Width;
            Base : constant Natural := Row * Size * W + Col * Size;
         begin
            if Col > 0 then
               Filter_Edge (To (P), Base, 1, W, Size, Edge_Filters.Macroblock, Outer_Limit, Level, Hev);
            end if;
            if Inner then
               for E in 1 .. Size / 4 - 1 loop
                  Filter_Edge (To (P), Base + 4 * E, 1, W, Size, Edge_Filters.Narrow, Inner_Limit, Level, Hev);
               end loop;
            end if;
            if Row > 0 then
               Filter_Edge (To (P), Base, W, 1, Size, Edge_Filters.Macroblock, Outer_Limit, Level, Hev);
            end if;
            if Inner then
               for E in 1 .. Size / 4 - 1 loop
                  Filter_Edge (To (P), Base + 4 * E * W, W, 1, Size, Edge_Filters.Narrow, Inner_Limit, Level, Hev);
               end loop;
            end if;
         end;
      end loop;
   end Filter_Macroblock;

   --  Filter the rows, each a macroblock behind the one above.
   type Filter_Job (P : not null access Work_Picture; Last_Row : Natural) is limited new Worker_Pools.Job with record
      Level    : Positive := 1;
      Position : Worker_Pools.Progress (Last_Row);
   end record;
   overriding procedure Run (Item : in out Filter_Job; Part : Natural);

   overriding procedure Run (Item : in out Filter_Job; Part : Natural) is
      Cols  : constant Positive := Item.P.Cols;
      Above : Natural := 0;
   begin
      for Col in 0 .. Cols - 1 loop
         if Part > 0 and then Above < Natural'Min (Col + 2, Cols) then
            Worker_Pools.Wait (Item.Position, Part - 1, Natural'Min (Col + 2, Cols), Above);
         end if;
         Filter_Macroblock (Item.P.Planes, Item.P.Grid.all, Item.P.Key, Item.Level, Part, Col, 3);
         if Col mod 4 = 3 or else Col = Cols - 1 then
            Worker_Pools.Publish (Item.Position, Part, Col + 1);
         end if;
      end loop;
   exception
      when others =>
         Worker_Pools.Publish (Item.Position, Part, Cols);
         raise;
   end Run;

   --  Which level brings the picture nearest to its source, tried on some rows of luma.
   function Best_Level (Coder : VP8_Encoder; From : Stills.Still; Index : Quant_Index) return Natural is
      P      : Work_Picture renames Coder.Work.all;
      Count  : constant Positive := Positive'Min (P.Rows, Positive'Max (8, P.Rows / 4));
      First  : constant Natural := (P.Rows - Count) / 2;
      Wide   : constant Positive := 16 * P.Cols;
      From_Row : constant Natural := Natural'Max (0, First - 1);
      Guess  : constant Natural := Natural'Min (63, Index * 3 / 8);
      Tried  : array (0 .. 63) of Unsigned_64 := [others => Unsigned_64'Last];
      Best   : Natural;
      Step   : Positive := 8;

      procedure Try (Level : Natural) is
         Sum : Unsigned_64 := 0;
      begin
         if Tried (Level) < Unsigned_64'Last then
            return;
         end if;
         Coder.Trial.Data (From_Row * 16 * Wide .. (First + Count) * 16 * Wide - 1) :=
           P.Planes (1).Data (From_Row * 16 * Wide .. (First + Count) * 16 * Wide - 1);
         if Level > 0 then
            for Row in First .. First + Count - 1 loop
               for Col in 0 .. P.Cols - 1 loop
                  Filter_Macroblock ([Coder.Trial, others => <>], P.Grid.all, P.Key, Level, Row, Col, 1);
               end loop;
            end loop;
         end if;
         for Row in First .. First + Count - 1 loop
            for Col in 0 .. P.Cols - 1 loop
               Sum := Sum + Unsigned_64
                 (Measures.Squares (From.Planes (0).all, 16 * (Row * Wide + Col), Wide,
                                    Coder.Trial.Data.all, 16 * (Row * Wide + Col), Wide, 16, 16));
            end loop;
         end loop;
         Tried (Level) := Sum;
      end Try;
   begin
      if Coder.Want.Effort_Level = Fast then
         return Guess;
      end if;
      Best := (if P.Key then Guess else Coder.Level);
      Try (Best);
      while Step > (if Coder.Want.Effort_Level = Encoders.Best then 0 else 1) loop
         declare
            Middle : constant Natural := Best;
            Next   : array (0 .. 1) of Natural;
         begin
            Next := [Natural'Max (0, Middle - Step), Natural'Min (63, Middle + Step)];
            for L of Next loop
               Try (L);
               if Tried (L) < Tried (Best) then
                  Best := L;
               end if;
            end loop;
            exit when Step = 1;
            Step := Step / 2;
         end;
      end loop;
      return Best;
   end Best_Level;

   ---------------------------------------------------------------------------------------------------------------
   --  Writing.

   --  How often each branch was taken in a picture.
   type Tree_Counts is array (Natural range 0 .. 3) of Branch;
   type Statistics is record
      Tokens  : Token_Counts := [others => [others => [others => [others => [0, 0]]]]];
      Vectors : Vector_Counts := [others => [others => [0, 0]]];
      Y_Mode, UV_Mode : Tree_Counts := [others => [0, 0]];
      Skip, Inter, Last, Golden : Branch := [0, 0];
   end record;
   type Statistics_Access is access Statistics;
   procedure Release is new Ada.Unchecked_Deallocation (Statistics, Statistics_Access);

   function Start_Of (P : Work_Picture; Row, Col : Natural; Block : Block_Index; Levels : Macroblock_Levels)
     return Context
   is
      Place : constant Block_Place := Place_Of (Block);

      function Has (B : Block_Index) return Natural is (Boolean'Pos (Levels.Ends (B) > 0));
      Above, Left : Natural;
   begin
      case Block is
         when 0 .. 15 =>
            Above := (if Block >= 4 then Has (Block - 4) else P.Flows (Row - 1, Col).Below (Place.Above));
            Left := (if Block mod 4 > 0 then Has (Block - 1) else P.Flows (Row, Col - 1).Right (Place.Left));
         when 16 .. 23 =>
            Above := (if Block mod 4 >= 2 then Has (Block - 2) else P.Flows (Row - 1, Col).Below (Place.Above));
            Left := (if Block mod 2 > 0 then Has (Block - 1) else P.Flows (Row, Col - 1).Right (Place.Left));
         when 24 =>
            Above := P.Flows (Row - 1, Col).Below (8);
            Left := P.Flows (Row, Col - 1).Right (8);
      end case;
      return Context (Above + Left);
   end Start_Of;

   --  Go through the blocks of a macroblock in their order.
   generic
      with procedure Coded (Levels : Level_List; Ending : End_Position; Kind : Block_Type; Start : Context);
   procedure Through_Blocks (P : Work_Picture; Row, Col : Natural);

   procedure Through_Blocks (P : Work_Picture; Row, Col : Natural) is
      Has_Second : constant Boolean := P.Grid (Row, Col).Y_Mode not in B_Pred | Split_MV;
      L : Macroblock_Levels renames P.Levels (Row, Col);
   begin
      if Has_Second then
         Coded (L.Levels (24), L.Ends (24), 1, Start_Of (P, Row, Col, 24, L));
      end if;
      for B in 0 .. 23 loop
         Coded (L.Levels (B), L.Ends (B), Kind_Of (B, Has_Second), Start_Of (P, Row, Col, B, L));
      end loop;
   end Through_Blocks;

   procedure Count_All (P : Work_Picture; S : in out Statistics) is

      procedure Count (B : in out Branch; Value : Boolean) is
      begin
         B (Boolean'Pos (Value)) := B (Boolean'Pos (Value)) + 1;
      end Count;

      procedure Add_Y (Node : Natural; Value : Bin) is
      begin
         S.Y_Mode (Node) (Value) := S.Y_Mode (Node) (Value) + 1;
      end Add_Y;
      procedure Add_UV (Node : Natural; Value : Bin) is
      begin
         S.UV_Mode (Node) (Value) := S.UV_Mode (Node) (Value) + 1;
      end Add_UV;
      procedure Count_Y is new Follow (Add_Y);
      procedure Count_UV is new Follow (Add_UV);

      procedure Add (Levels : Level_List; Ending : End_Position; Kind : Block_Type; Start : Context) is
      begin
         Count_Block (Levels, Ending, Kind, Start, S.Tokens);
      end Add;
      procedure Count_Blocks is new Through_Blocks (Add);

      Around      : Surroundings;
      Left, Above : Motion_Vector;
      Probs       : Prob_List (0 .. 2);
   begin
      for Row in 0 .. P.Rows - 1 loop
         for Col in 0 .. P.Cols - 1 loop
            declare
               M         : MB_Info renames P.Grid (Row, Col);
               Partition : constant Natural := (if M.Y_Mode = Split_MV then Partition_Of (M) else 0);
            begin
               Count (S.Skip, M.Skip);
               if not M.Skip then
                  Count_Blocks (P, Row, Col);
               end if;
               if not P.Key then
                  Count (S.Inter, M.Ref > 0);
                  if M.Ref = 0 then
                     Count_Y (Y_Mode_Tree, MB_Mode'Pos (M.Y_Mode));
                     Count_UV (UV_Mode_Tree, MB_Mode'Pos (M.UV_Mode));
                  else
                     Count (S.Last, M.Ref > 1);
                     if M.Ref > 1 then
                        Count (S.Golden, M.Ref > 2);
                     end if;
                     if M.Y_Mode in New_MV | Split_MV then
                        Around := Look_Around (P.Grid.all, Row, Col);
                        if M.Y_Mode = New_MV then
                           Count_Difference
                             ((M.MV.Row - Around.Best.Row) / 2, (M.MV.Col - Around.Best.Col) / 2, S.Vectors);
                        else
                           for B in 0 .. 15 loop
                              if Is_First (Partition, B) then
                                 Look_Around (P.Grid.all, Row, Col, B, M, Left, Above, Probs);
                                 if Sub_Leaf (M.MVs (B), Left, Above) = 3 then
                                    Count_Difference
                                      ((M.MVs (B).Row - Around.Best.Row) / 2, (M.MVs (B).Col - Around.Best.Col) / 2,
                                       S.Vectors);
                                 end if;
                              end if;
                           end loop;
                        end if;
                     end if;
                  end if;
               end if;
            end;
         end loop;
      end loop;
   end Count_All;

   --  The probability of a branch for this picture: a new one if it saves more than it takes to say it.
   procedure Choose (Counts : Branch; Update : Prob; Digits_Of : Positive; Old : Prob; New_One : out Prob;
                     Changed : out Boolean)
   is
      Best : Probability := Best_Probability (Counts);
      Said : constant Integer_64 := Integer_64 (Digits_Of * One_Bit + Cost (1, Update) - Cost (0, Update));
   begin
      if Digits_Of = 7 then
         --  Vectors have even ones.
         Best := Integer'Max (1, 2 * (Best / 2));
      end if;
      Changed := Best /= Old and then Cost_Of (Counts, Old) - Cost_Of (Counts, Best) > Said;
      New_One := (if Changed then Best else Old);
   end Choose;

   procedure Write_Modes (Coder : in out VP8_Encoder; Prob_Skip : Probability) is
      P : Work_Picture renames Coder.Work.all;
      E : Bool_Encoder renames Coder.Header;
      Around      : Surroundings;
      Left, Above : Motion_Vector;
      Probs       : Prob_List (0 .. 2);
      Leaf        : Natural;

      procedure Put_Vector (V : Motion_Vector) is
      begin
         Write_Difference (E, (V.Row - Around.Best.Row) / 2, (V.Col - Around.Best.Col) / 2, Coder.Probs.MV);
      end Put_Vector;

      --  The modes of subblocks as a key picture sees them.
      procedure Put_Sub_Modes (Row, Col : Natural; M : MB_Info) is
         Nodes : Prob_List (0 .. 8);
         A, L  : Intra_Bmode;
      begin
         for B in 0 .. 15 loop
            A := (if B >= 4 then M.Bmodes (B - 4) else P.Grid (Row - 1, Col).Bmodes (B + 12));
            L := (if B mod 4 /= 0 then M.Bmodes (B - 1) else P.Grid (Row, Col - 1).Bmodes (B + 3));
            for N in Bmode_Node loop
               Nodes (Natural (N)) := (if P.Key then KF_Bmode_Probs (A, L, N) else Default_Bmode_Probs (Natural (N)));
            end loop;
            Write_Leaf (E, Bmode_Tree, Nodes, Intra_Bmode'Pos (M.Bmodes (B)));
         end loop;
      end Put_Sub_Modes;
   begin
      for Row in 0 .. P.Rows - 1 loop
         for Col in 0 .. P.Cols - 1 loop
            declare
               M         : MB_Info renames P.Grid (Row, Col);
               Partition : constant Natural := (if M.Y_Mode = Split_MV then Partition_Of (M) else 0);
            begin
               Put (E, Boolean'Pos (M.Skip), Prob_Skip);
               if P.Key then
                  Write_Leaf (E, KF_Y_Mode_Tree, KF_Y_Mode_Probs, MB_Mode'Pos (M.Y_Mode));
                  if M.Y_Mode = B_Pred then
                     Put_Sub_Modes (Row, Col, M);
                  end if;
                  Write_Leaf (E, UV_Mode_Tree, KF_UV_Mode_Probs, MB_Mode'Pos (M.UV_Mode));
               elsif M.Ref = 0 then
                  Put (E, 0, Coder.Inter);
                  Write_Leaf (E, Y_Mode_Tree, Prob_List (Coder.Probs.Y_Mode), MB_Mode'Pos (M.Y_Mode));
                  if M.Y_Mode = B_Pred then
                     Put_Sub_Modes (Row, Col, M);
                  end if;
                  Write_Leaf (E, UV_Mode_Tree, Prob_List (Coder.Probs.UV_Mode), MB_Mode'Pos (M.UV_Mode));
               else
                  Put (E, 1, Coder.Inter);
                  Put (E, Boolean'Pos (M.Ref > 1), Coder.Of_Last);
                  if M.Ref > 1 then
                     Put (E, Boolean'Pos (M.Ref > 2), Coder.Of_Golden);
                  end if;
                  Around := Look_Around (P.Grid.all, Row, Col);
                  Write_Leaf (E, MV_Ref_Tree, Around.Probs, Leaf_Of (M.Y_Mode));
                  if M.Y_Mode = New_MV then
                     Put_Vector (M.MV);
                  elsif M.Y_Mode = Split_MV then
                     Write_Leaf (E, Split_Tree, Split_Probs, Partition);
                     for B in 0 .. 15 loop
                        if Is_First (Partition, B) then
                           Look_Around (P.Grid.all, Row, Col, B, M, Left, Above, Probs);
                           Leaf := Sub_Leaf (M.MVs (B), Left, Above);
                           Write_Leaf (E, Sub_MV_Tree, Probs, Leaf);
                           if Leaf = 3 then
                              Put_Vector (M.MVs (B));
                           end if;
                        end if;
                     end loop;
                  end if;
               end if;
            end;
         end loop;
      end loop;
   end Write_Modes;

   --  The tokens of every Count-th row of macroblocks go into one partition.
   type Token_Job
     (P : not null access Work_Picture; Coder : not null access VP8_Encoder) is limited new Worker_Pools.Job with
   record
      Count : Positive := 1;
   end record;
   overriding procedure Run (Item : in out Token_Job; Part : Natural);

   overriding procedure Run (Item : in out Token_Job; Part : Natural) is
      E : Bool_Encoder renames Item.Coder.Partitions (Part);
      procedure Write (Levels : Level_List; Ending : End_Position; Kind : Block_Type; Start : Context) is
      begin
         Write_Block (E, Levels, Ending, Kind, Start, Item.Coder.Probs.Coeff);
      end Write;
      procedure Write_Blocks is new Through_Blocks (Write);
      Row : Natural := Part;
   begin
      Bool_Writing.Start (E);
      while Row < Item.P.Rows loop
         for Col in 0 .. Item.P.Cols - 1 loop
            if not Item.P.Grid (Row, Col).Skip then
               Write_Blocks (Item.P.all, Row, Col);
            end if;
         end loop;
         Row := Row + Item.Count;
      end loop;
      Finish (E);
   end Run;

   procedure Execute (Work : aliased in out Worker_Pools.Job'Class; Parts : Positive; Pool : Worker_Pools.Pool_Access)
   is
   begin
      if Pool = null then
         for Part in 0 .. Parts - 1 loop
            Work.Run (Part);
         end loop;
      else
         Worker_Pools.Execute (Pool.all, Work, Parts);
      end if;
   end Execute;

   ---------------------------------------------------------------------------------------------------------------
   --  A picture.

   --  @enum Key One that decoding can start at.
   --  @enum Golden One that others will be predicted from for longer.
   --  @enum Common One that serves the next.
   type Role is (Key, Golden, Common);

   --  How much larger the steps of a picture are than those of common ones.
   function Factor_Of (Part : Role) return Long_Float is
     (case Part is when Key => 0.56, when Golden => 0.7, when Common => 1.0);

   Golden_Interval : constant := 8;

   --  Write the picture that was analysed.
   --  @param Bits How many it took.
   procedure Write_Picture
     (Coder : aliased in out VP8_Encoder;
      Part  : Role;
      Index : Quant_Index;
      Level : Natural;
      Pool  : Worker_Pools.Pool_Access;
      Unit  : in out Byte_Lists.Byte_List;
      Fits  : out Boolean)
   is
      P       : Work_Picture renames Coder.Work.all;
      E       : Bool_Encoder renames Coder.Header;
      Log     : constant Natural := (if P.Rows < 20 then 0 elsif P.Rows < 40 then 1 elsif P.Rows < 80 then 2 else 3);
      Count   : constant Positive := 2 ** Log;
      S       : Statistics_Access := new Statistics;
      Changed : Boolean;
      Fresh   : Prob;

      --  Three or four probabilities of modes, all or none.
      procedure Put_Modes (Counts : Tree_Counts; Last : Positive; Probs : in out Prob_List) is
         Better : Prob_List (0 .. Last);
         Saved  : Integer_64 := -Integer_64 (8 * One_Bit * (Last + 1));
      begin
         for K in Better'Range loop
            Better (K) := Best_Probability (Counts (K));
            Saved := Saved + Cost_Of (Counts (K), Probs (Probs'First + K)) - Cost_Of (Counts (K), Better (K));
         end loop;
         Put_Flag (E, Saved > 0);
         if Saved > 0 then
            for K in Better'Range loop
               Put_Literal (E, Better (K), 8);
               Probs (Probs'First + K) := Better (K);
            end loop;
         end if;
      end Put_Modes;
   begin
      Count_All (P, S.all);
      Bool_Writing.Start (E);
      if Part = Key then
         Put_Flag (E, False);
         Put_Flag (E, False);
      end if;
      Put_Flag (E, False);                       --  no segments
      Put_Flag (E, False);                       --  the normal filter
      Put_Literal (E, Level, 6);
      Put_Literal (E, 0, 3);
      Put_Flag (E, False);
      Put_Literal (E, Log, 2);
      Put_Literal (E, Index, 7);
      for K in 1 .. 5 loop
         Put_Flag (E, False);
      end loop;
      if Part /= Key then
         Put_Flag (E, Part = Golden);
         Put_Flag (E, False);
         if Part /= Golden then
            Put_Literal (E, 0, 2);
         end if;
         --  The golden picture before becomes the alternate one.
         Put_Literal (E, (if Part = Golden then 2 else 0), 2);
         Put_Flag (E, False);
         Put_Flag (E, False);
      end if;
      Put_Flag (E, True);                        --  keep the probabilities
      if Part /= Key then
         Put_Flag (E, True);                     --  the next is predicted from this one
      end if;
      for I in Block_Type loop
         for J in Band loop
            for K in Context loop
               for L in Token_Node loop
                  Choose (S.Tokens (I, J, K, L), Coeff_Update_Probs (I, J, K, L), 8, Coder.Probs.Coeff (I, J, K, L),
                          Fresh, Changed);
                  Put (E, Boolean'Pos (Changed), Coeff_Update_Probs (I, J, K, L));
                  if Changed then
                     Put_Literal (E, Fresh, 8);
                     Coder.Probs.Coeff (I, J, K, L) := Fresh;
                  end if;
               end loop;
            end loop;
         end loop;
      end loop;
      Put_Flag (E, True);
      Coder.Skipped := Best_Probability (S.Skip);
      Put_Literal (E, Coder.Skipped, 8);
      if Part /= Key then
         Coder.Inter := Best_Probability (S.Inter);
         Coder.Of_Last := Best_Probability (S.Last);
         Coder.Of_Golden := Best_Probability (S.Golden);
         Put_Literal (E, Coder.Inter, 8);
         Put_Literal (E, Coder.Of_Last, 8);
         Put_Literal (E, Coder.Of_Golden, 8);
         Put_Modes (S.Y_Mode, 3, Prob_List (Coder.Probs.Y_Mode));
         Put_Modes (S.UV_Mode, 2, Prob_List (Coder.Probs.UV_Mode));
         for I in MV_Prob_Pair'Range loop
            for J in MV_Probs'Range loop
               Choose (S.Vectors (I, J), MV_Update_Probs (I) (J), 7, Coder.Probs.MV (I) (J), Fresh, Changed);
               Put (E, Boolean'Pos (Changed), MV_Update_Probs (I) (J));
               if Changed then
                  Put_Literal (E, Fresh / 2, 7);
                  Coder.Probs.MV (I) (J) := Fresh;
               end if;
            end loop;
         end loop;
      end if;
      Release (S);
      Write_Modes (Coder, Coder.Skipped);
      Finish (E);
      declare
         Work : aliased Token_Job (Coder.Work.all'Unchecked_Access, Coder'Unchecked_Access);
      begin
         Work.Count := Count;
         Execute (Work, Count, Pool);
      end;

      Unit.Clear;
      Fits := Length (E) < 2 ** 19;
      for K in 0 .. Count - 2 loop
         Fits := Fits and then Length (Coder.Partitions (K)) < 2 ** 24;
      end loop;
      if Fits then
         Unit.Add_LE (Unsigned_64 (Boolean'Pos (Part /= Key) + 16 + 32 * Length (E)), 3);
         if Part = Key then
            Unit.Add_BE (16#9D012A#, 3);
            Unit.Add_LE (Unsigned_64 (Coder.Width), 2);
            Unit.Add_LE (Unsigned_64 (Coder.Height), 2);
         end if;
         Append (E, Unit);
         for K in 0 .. Count - 2 loop
            Unit.Add_LE (Unsigned_64 (Length (Coder.Partitions (K))), 3);
         end loop;
         for K in 0 .. Count - 1 loop
            Append (Coder.Partitions (K), Unit);
         end loop;
      end if;
   end Write_Picture;

   --  What the modes cost with the probabilities of the last picture.
   procedure Prepare (Coder : in out VP8_Encoder; Part : Role; Index : Quant_Index) is
      P : Work_Picture renames Coder.Work.all;
   begin
      P.Factors := Quantiser_For (Index);
      P.Step := Step_Of (Index);
      P.Tokens := Costs_For (Coder.Probs.Coeff);
      for Mode in Intra_Mode loop
         P.Y_Modes (Mode) :=
           (if Part = Key then Leaf_Cost (KF_Y_Mode_Tree, KF_Y_Mode_Probs, MB_Mode'Pos (Mode))
            else Leaf_Cost (Y_Mode_Tree, Prob_List (Coder.Probs.Y_Mode), MB_Mode'Pos (Mode)));
         if Mode /= B_Pred then
            P.UV_Modes (Mode) :=
              Leaf_Cost (UV_Mode_Tree, (if Part = Key then KF_UV_Mode_Probs else Prob_List (Coder.Probs.UV_Mode)),
                         MB_Mode'Pos (Mode));
         end if;
      end loop;
      P.Skips := [Cost (0, Coder.Skipped), Cost (1, Coder.Skipped)];
      if Part = Key then
         P.Choices := [others => 0];
      else
         P.Vectors := Costs_For (Coder.Probs.MV);
         P.Choices :=
           [0 => Cost (0, Coder.Inter),
            1 => Cost (1, Coder.Inter) + Cost (0, Coder.Of_Last),
            2 => Cost (1, Coder.Inter) + Cost (1, Coder.Of_Last) + Cost (0, Coder.Of_Golden),
            3 => Cost (1, Coder.Inter) + Cost (1, Coder.Of_Last) + Cost (1, Coder.Of_Golden)];
      end if;
   end Prepare;

   overriding procedure Encode
     (Coder  : in out VP8_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code)
   is
      This   : Input renames Coder.Inputs (Natural (Coder.Taken mod 2));
      Before : Input renames Coder.Inputs (Natural ((Coder.Taken + 1) mod 2));
      P      : Work_Picture renames Coder.Work.all;
      Costs  : Lookahead.Costs;
      Part   : Role;
      Cut    : Boolean := False;
      Since  : constant Natural_64 := Coder.Taken - Coder.Last_Key;
      Step   : Long_Float := 1.0;
      Factor : Long_Float;
      Index  : Quant_Index;
      Level  : Natural;
      Saved  : Entropy;
      Old_Skip, Old_Inter, Old_Last, Old_Golden : Probability;
      Unit   : Byte_Lists.Byte_List;
      Fits   : Boolean;
      Over   : Long_Float;
      Next   : Reference_Access;
      Turn   : Natural := 0;
   begin
      Status := Ok;
      Work_Budget.Charge
        (Env.Work, Natural_64 (P.Cols) * Natural_64 (P.Rows) * 256
         * (case Coder.Want.Effort_Level is when Fast => 2, when Normal => 3, when Best => 5), Status);
      if Status /= Ok then
         return;
      end if;
      Stills.Take (This.Picture, Frame);
      Lookahead.Draw (This.Small, This.Picture);
      if Coder.Taken = 0 then
         Costs := Lookahead.Compare (This.Small, This.Small, Env.Pool);
      else
         Costs := Lookahead.Compare (This.Small, Before.Small, Env.Pool);
         Cut := Costs.Fresh > 600 and then Costs.Moved * 10 > Costs.Alone * 7;
      end if;
      if Coder.Taken = 0 or else Since >= Natural_64 (Coder.Want.Key_Interval)
        or else (Cut and then Since >= Natural_64'Min (Natural_64 (Coder.Want.Key_Interval) / 10, 12))
      then
         Part := Key;
      elsif Coder.Taken - Coder.Golden_At >= Golden_Interval or else Cut then
         Part := Golden;
      else
         Part := Common;
      end if;

      P.Key := Part = Key;
      P.Plain := False;
      if Part = Key then
         Coder.Probs := (Coeff => Default_Coeff_Probs, MV => Default_MV, Y_Mode => Default_Y_Mode,
                         UV_Mode => Default_UV_Mode);
         P.References := [others => null];
      else
         P.References := Coder.References;
         for A in 2 .. 3 loop
            for B in 1 .. A - 1 loop
               if P.References (A) = P.References (B) then
                  P.References (A) := null;
               end if;
            end loop;
         end loop;
      end if;
      Factor := Factor_Of (Part);
      if Coder.Want.Bit_Rate > 0 then
         Rate_Control.Plan_Step
           (Coder.Control, Long_Float (if Part = Key then Costs.Alone else Costs.Moved), Step);
      else
         Step := Quality_Step (Coder.Want.Quality);
      end if;
      Index := Index_For (Step * Factor);
      Saved := Coder.Probs;
      Old_Skip := Coder.Skipped;
      Old_Inter := Coder.Inter;
      Old_Last := Coder.Of_Last;
      Old_Golden := Coder.Of_Golden;
      loop
         Turn := Turn + 1;
         Prepare (Coder, Part, Index);
         Analyse (P, This.Picture, Coder.Want.Effort_Level, Env.Pool);
         Level := Best_Level (Coder, This.Picture, Index);
         Write_Picture (Coder, Part, Index, Level, Env.Pool, Unit, Fits);
         if Fits then
            exit when Coder.Want.Bit_Rate = 0 or else Index = Quant_Index'Last or else Turn >= 3;
            Over := Rate_Control.Excess (Coder.Control, 8 * Natural_64 (Unit.Length));
            exit when Over <= 1.0;
            Index := Quant_Index'Max (Index_For (Step_Of (Index) * Over), Index + 1);
         elsif P.Plain then
            Videolib.Diagnostics.Add
              (Env.Diagnostics, Videolib.Diagnostics.Encode_Unsupported,
               Detail => "a picture has more modes than a partition of VP8 can hold");
            Status := Unsupported_Feature;
            return;
         else
            P.Plain := True;
         end if;
         Work_Budget.Charge (Env.Work, Natural_64 (P.Cols) * Natural_64 (P.Rows) * 512, Status);
         if Status /= Ok then
            return;
         end if;
         Coder.Probs := Saved;
         Coder.Skipped := Old_Skip;
         Coder.Inter := Old_Inter;
         Coder.Of_Last := Old_Last;
         Coder.Of_Golden := Old_Golden;
      end loop;
      if Coder.Want.Bit_Rate > 0 then
         Rate_Control.Note (Coder.Control, 8 * Natural_64 (Unit.Length), Step_Of (Index), Factor);
      end if;

      if Level > 0 then
         declare
            Work : aliased Filter_Job (Coder.Work.all'Unchecked_Access, P.Rows - 1);
         begin
            Work.Level := Level;
            Execute (Work, P.Rows, Env.Pool);
         end;
      end if;
      Coder.Level := Level;
      for R of Coder.Pool loop
         if not (for some K of Coder.References => K = R) or else Part = Key then
            Next := R;
            exit;
         end if;
      end loop;
      for K in Plane_Index loop
         Motion.Take (Next (K), P.Planes (K).Data.all, P.Planes (K).Width, 0, P.Planes (K).Height - 1);
         Motion.Extend (Next (K));
         if Coder.Want.Rebuild then
            Sink.Rebuilt (Coder.Taken, Natural (K) - 1, P.Planes (K).Data.all, 0, P.Planes (K).Width);
         end if;
      end loop;
      case Part is
         when Key =>
            Coder.References := [others => Next];
            Coder.Last_Key := Coder.Taken;
            Coder.Golden_At := Coder.Taken;
         when Golden =>
            Coder.References := [Next, Next, Coder.References (2)];
            Coder.Golden_At := Coder.Taken;
         when Common =>
            Coder.References (1) := Next;
      end case;
      Sink.Emit (Unit, Coder.Taken, Part = Key);
      Coder.Taken := Coder.Taken + 1;
   end Encode;

   overriding procedure Flush
     (Coder  : in out VP8_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code)
   is
      pragma Unreferenced (Coder, Env, Sink);
   begin
      Status := Ok;
   end Flush;

end Videolib.Internal.Encoders.VP8;
