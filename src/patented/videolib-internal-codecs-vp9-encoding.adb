with Ada.Numerics.Long_Elementary_Functions;
with Ada.Unchecked_Deallocation;
with Interfaces;
with Videolib.Colour;
with Videolib.Diagnostics;
with Videolib.Internal.Codecs.VP9.Coding_Blocks;
with Videolib.Internal.Codecs.VP9.Coding_Search;
with Videolib.Internal.Codecs.VP9.Coding_Writer;
with Videolib.Internal.Codecs.VP9.Loop_Filter;
with Videolib.Internal.Codecs.VP9.Shared;
with Videolib.Internal.Encoders.Measures;
with Videolib.Internal.Encoders.Motion;
with Videolib.Internal.Picture_Samples;
with Videolib.Pixel_Formats;

package body Videolib.Internal.Codecs.VP9.Encoding is

   use Interfaces;
   use Coding_Work;
   use VP9.Shared;
   use type Videolib.Colour.Colour_Range;
   use type Worker_Pools.Pool_Access;

   package Motion renames Videolib.Internal.Encoders.Motion;
   package Measures renames Videolib.Internal.Encoders.Measures;

   procedure Free is new Ada.Unchecked_Deallocation (Input, Input_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Work_Frame, Work_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Reference_Planes, Reference_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Coding_Blocks.Level_List, Level_Access);
   procedure Free is new Ada.Unchecked_Deallocation (End_List, End_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Byte_Grid, Byte_Grid_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Pixel_Array, Pixel_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Mode_Grid, Mode_Grid_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Previous_Grid, Previous_Grid_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Context_Line, Context_Line_Access);

   ---------------------------------------------------------------------------------------------------------------

   function Shift_Of (P : Plane_Index) return Natural is (if P = 0 then 0 else 1);

   function Room_For (Coder : VP9_Encoder; Cols, Rows : Positive) return Byte_Count is
      Wide    : constant Positive := 64 * Cols;
      High    : constant Positive := 64 * Rows;
      Samples : constant Byte_Count := Byte_Count (Wide) * Byte_Count (High);
   begin
      return Byte_Count (Coder.Most_Group + 1) * (Stills.Size_Of (Wide, High, 64) + Lookahead.Size_Of (Wide, High))
        + Byte_Count (Coder.Pool'Length) * (4 * Motion.Size_Of (Wide, High) + 2 * Motion.Size_Of (Wide / 2, High / 2))
        + 2 * (Samples + Samples / 2)                       --  the picture, and that for trials
        + 3 * Samples + Samples / 4                         --  levels and their ends
        + Samples / 64 * Byte_Count (Mode_Info'Max_Size_In_Storage_Elements
                                     + Previous_Info'Max_Size_In_Storage_Elements + 1)
        + Byte_Count (Cols) * 1_024
        + Work_Frame'Max_Size_In_Storage_Elements;
   end Room_For;

   overriding procedure Configure
     (Coder  : in out VP9_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code)
   is
      Cols    : constant Positive := (Like.Visible_Width + 63) / 64;
      Rows    : constant Positive := (Like.Visible_Height + 63) / 64;
      Colours : constant Videolib.Colour.Colour_Description := Stills.Colours_Of (Like);

      procedure Refuse (Detail : String; Answer : Status_Code := Unsupported_Feature) is
      begin
         Videolib.Diagnostics.Add
           (Env.Diagnostics, Videolib.Diagnostics.Encode_Unsupported, Detail => Detail);
         Status := Answer;
      end Refuse;
   begin
      Close (Coder);
      Coder.Want := Want;
      if Like.Visible_Width > 65_536 or else Like.Visible_Height > 65_536 then
         Refuse ("pictures of VP9 are at most 65536 samples wide and high");
         return;
      elsif Picture_Samples.Shape_Of (Like.Layout.Format).Has (4) and then not Want.Drop_Alpha then
         Refuse ("VP9 has no alpha");
         return;
      elsif Want.Bit_Rate > 0 and then not Want.Rate_Known then
         Refuse ("a bit rate needs the frame rate", Invalid_Argument);
         return;
      end if;
      Coder.Most_Group := (if Want.Between > 0 then Largest_Group else 1);
      Memory_Budget.Reserve (Env.Account, Room_For (Coder, Cols, Rows), Status);
      if Status /= Ok then
         return;
      end if;
      Coder.Account := Env.Account;
      Coder.Reserved := Room_For (Coder, Cols, Rows);
      begin
         for K in 1 .. Coder.Most_Group + 1 loop
            Coder.Inputs (K) := new Input;
            Stills.Allocate (Coder.Inputs (K).Picture, Like.Visible_Width, Like.Visible_Height, 64);
            Lookahead.Allocate (Coder.Inputs (K).Small, 64 * Cols, 64 * Rows);
         end loop;
         for R of Coder.Pool loop
            R := new Reference_Planes;
            for P in Plane_Index loop
               Motion.Allocate (R (P), 64 * Cols / 2 ** Shift_Of (P), 64 * Rows / 2 ** Shift_Of (P),
                                With_Halves => P = 0);
            end loop;
         end loop;
         Coder.Work := new Work_Frame;
         for P in Plane_Index loop
            declare
               Wide  : constant Positive := 64 * Cols / 2 ** Shift_Of (P);
               Count : constant Positive := Wide * (64 * Rows / 2 ** Shift_Of (P));
            begin
               Coder.Work.Model.Pool (0).Planes (P) :=
                 (Data => new Pixel_Array'(0 .. Count - 1 => 0), Deep => null, Stride => Wide,
                  Rows => 64 * Rows / 2 ** Shift_Of (P));
               Coder.Trial (P) := Coder.Work.Model.Pool (0).Planes (P);
               Coder.Trial (P).Data := null;
               Coder.Trial (P).Data := new Pixel_Array'(0 .. Count - 1 => 0);
               Coder.Work.Levels (P) := new Coding_Blocks.Level_List'(0 .. Count - 1 => 0);
               Coder.Work.Ends (P) := new End_List'(0 .. Count / 16 - 1 => 0);
            end;
            Coder.Work.Model.Above_Nonzero (P) := new Context_Line'(0 .. 16 * Cols - 1 => 0);
         end loop;
         Coder.Work.Model.Above_Part := new Context_Line'(0 .. 8 * Cols - 1 => 0);
         Coder.Work.Model.Grid := new Mode_Grid (0 .. 8 * Rows - 1, 0 .. 8 * Cols - 1);
         Coder.Work.Model.Previous := new Previous_Grid (0 .. 8 * Rows - 1, 0 .. 8 * Cols - 1);
         Coder.Work.UV_Modes := new Byte_Grid'(0 .. 8 * Rows - 1 => [0 .. 8 * Cols - 1 => 0]);
      exception
         when Storage_Error =>
            Close (Coder);
            Status := Out_Of_Memory;
            return;
      end;
      declare
         H : Frame_Header renames Coder.Work.Model.Header;
      begin
         H.Width := Like.Visible_Width;
         H.Height := Like.Visible_Height;
         H.MI_Cols := (H.Width + 7) / 8;
         H.MI_Rows := (H.Height + 7) / 8;
         H.SB_Cols := Cols;
         H.SB_Rows := Rows;
         H.Colour_Space :=
           (case Colours.Matrix is
               when Videolib.Colour.BT601_Matrix | Videolib.Colour.BT470BG_Matrix => 1,
               when Videolib.Colour.BT709_Matrix                                 => 2,
               when Videolib.Colour.SMPTE240M_Matrix                             => 4,
               when Videolib.Colour.BT2020_NCL_Matrix                            => 5,
               when others                                                       => 0);
         H.Colour_Range := (if Colours.Sample_Range = Videolib.Colour.Full_Range then 1 else 0);
         H.Refresh_Context := True;
         H.Interp_Filter := Switchable;
         H.Tile_Cols_Log2 := 0;
         while Cols / 2 ** H.Tile_Cols_Log2 >= 14 or else 64 * 2 ** H.Tile_Cols_Log2 < Cols loop
            H.Tile_Cols_Log2 := H.Tile_Cols_Log2 + 1;
         end loop;
      end;
      Coder.Work.Model.Pool (0).Width := Like.Visible_Width;
      Coder.Work.Model.Pool (0).Height := Like.Visible_Height;
      Coder.Work.Model.Delta_Enabled := True;
      if Want.Bit_Rate > 0 then
         Coder.Control := Rate_Control.Start (Want.Bit_Rate, Want.Rate);
      end if;
      Track.Codec := Videolib.VP9;
      Track.Codec_Private.Clear;
      Track.Video.Format_Known := True;
      Track.Video.Bit_Depth := 8;
      Track.Video.Alpha := False;
      Track.Video.Native_Format := Videolib.Pixel_Formats.YUV420_8;
      Track.Video.Colour := Colours;
   end Configure;

   overriding procedure Close (Coder : in out VP9_Encoder) is
   begin
      for I of Coder.Inputs loop
         if I /= null then
            Stills.Free (I.Picture);
            Lookahead.Free (I.Small);
            Free (I);
         end if;
      end loop;
      for R of Coder.Pool loop
         if R /= null then
            for P of R.all loop
               Motion.Free (P);
            end loop;
            Free (R);
         end if;
      end loop;
      for P of Coder.Trial loop
         Free (P.Data);
      end loop;
      if Coder.Work /= null then
         for P in Plane_Index loop
            Free (Coder.Work.Model.Pool (0).Planes (P).Data);
            Free (Coder.Work.Levels (P));
            Free (Coder.Work.Ends (P));
            Free (Coder.Work.Model.Above_Nonzero (P));
         end loop;
         Free (Coder.Work.Model.Above_Part);
         Free (Coder.Work.Model.Grid);
         Free (Coder.Work.Model.Previous);
         Free (Coder.Work.UV_Modes);
         Free (Coder.Work);
      end if;
      if Coder.Reserved > 0 then
         Memory_Budget.Release (Coder.Account, Coder.Reserved);
         Coder.Reserved := 0;
      end if;
      Coder.Waiting := [others => null];
      Coder.Waiting_Count := 0;
      Coder.Last := null;
      Coder.Taken := 0;
      Coder.Last_Key := 0;
      Coder.Any_Key := False;
      Coder.Held := [others => <>];
      Coder.Level := 0;
      Coder.Unit.Clear;
      Coder.Frames := 0;
   end Close;

   ---------------------------------------------------------------------------------------------------------------
   --  The loop filter.

   --  Rows of superblocks from First_Row, each two superblocks behind the one above.
   type Filter_Job (W : not null access Work_Frame; First_Row, Last_Row : Natural) is
     limited new Worker_Pools.Job with
   record
      Levels   : Loop_Filter.Level_Table;
      Position : Worker_Pools.Progress (Last_Row);
   end record;
   overriding procedure Run (Item : in out Filter_Job; Part : Natural);

   overriding procedure Run (Item : in out Filter_Job; Part : Natural) is
      Cols : constant Positive := Item.W.Model.Header.SB_Cols;
      Done : Natural := 0;
   begin
      for Col in 0 .. Cols - 1 loop
         if Part > 0 and then Done < Natural'Min (Col + 2, Cols) then
            Worker_Pools.Wait (Item.Position, Part - 1, Natural'Min (Col + 2, Cols), Done);
         end if;
         Loop_Filter.Filter_Superblock (Item.W.Model, Item.Levels, Item.First_Row + Part, Col);
         Worker_Pools.Publish (Item.Position, Part, Col + 1);
      end loop;
   exception
      when others =>
         Worker_Pools.Publish (Item.Position, Part, Cols);
         raise;
   end Run;

   procedure Filter_Rows (Coder : VP9_Encoder; First, Last : Natural; Pool : Worker_Pools.Pool_Access) is
      Work : aliased Filter_Job (Coder.Work.all'Unchecked_Access, First, Last);
   begin
      if Coder.Work.Model.Header.Filter_Level = 0 then
         return;
      end if;
      Work.Levels := Loop_Filter.Levels (Coder.Work.Model);
      if Pool = null then
         for Part in 0 .. Last - First loop
            Work.Run (Part);
         end loop;
      else
         Worker_Pools.Execute (Pool.all, Work, Last - First + 1);
      end if;
   end Filter_Rows;

   --  Set the level that brings the picture nearest to its source, tried on some rows.
   procedure Choose_Level (Coder : VP9_Encoder; From : Stills.Still; Pool : Worker_Pools.Pool_Access) is
      use Ada.Numerics.Long_Elementary_Functions;
      W      : Work_Frame renames Coder.Work.all;
      H      : Frame_Header renames W.Model.Header;
      Count  : constant Positive := Positive'Min (H.SB_Rows, Positive'Max (2, H.SB_Rows / 4));
      First  : constant Natural := (H.SB_Rows - Count) / 2;
      Start  : constant Natural := Natural'Max (0, First - 1);
      Guess  : constant Natural := Natural'Min (63, Natural (1.6 * Long_Float (W.Step) ** 0.85));
      Tried  : array (0 .. 63) of Unsigned_64 := [others => Unsigned_64'Last];
      Wide   : constant Positive := Coder.Trial (0).Stride;
      High   : constant Positive := Positive'Min (64 * Count, H.Height - 64 * First);
      Best   : Natural;
      Step   : Positive := 8;

      procedure Move (Back : Boolean) is
         F, L : Natural;
      begin
         for P in Plane_Index loop
            --  The filter changes up to eight rows above the first.
            F := Natural'Max (0, 64 * Start / 2 ** Shift_Of (P) - 8) * Coder.Trial (P).Stride;
            L := 64 * (First + Count) / 2 ** Shift_Of (P) * Coder.Trial (P).Stride - 1;
            if Back then
               W.Model.Pool (0).Planes (P).Data (F .. L) := Coder.Trial (P).Data (F .. L);
            else
               Coder.Trial (P).Data (F .. L) := W.Model.Pool (0).Planes (P).Data (F .. L);
            end if;
         end loop;
      end Move;

      procedure Try (Level : Natural) is
         Sum : Unsigned_64 := 0;
      begin
         if Tried (Level) < Unsigned_64'Last then
            return;
         end if;
         H.Filter_Level := Level;
         Filter_Rows (Coder, Start, First + Count - 1, Pool);
         for Y in 0 .. High / 8 - 1 loop
            for X in 0 .. H.Width / 16 - 1 loop
               Sum := Sum + Unsigned_64
                 (Measures.Squares
                    (From.Planes (0).all, (64 * First + 8 * Y) * Wide + 16 * X, Wide,
                     W.Model.Pool (0).Planes (0).Data.all, (64 * First + 8 * Y) * Wide + 16 * X, Wide, 16, 8));
            end loop;
         end loop;
         Move (True);
         Tried (Level) := Sum;
      end Try;
   begin
      if Coder.Want.Effort_Level = Fast then
         H.Filter_Level := Guess;
         return;
      end if;
      Move (False);
      Best := (if H.Key then Guess else Coder.Level);
      Try (Best);
      while Step > (if Coder.Want.Effort_Level = Encoders.Best then 0 else 1) loop
         for L of Mode_Deltas'[Natural'Max (0, Best - Step), Natural'Min (63, Best + Step)] loop
            Try (L);
            if Tried (L) < Tried (Best) then
               Best := L;
            end if;
         end loop;
         exit when Step = 1;
         Step := Step / 2;
      end loop;
      H.Filter_Level := Best;
   end Choose_Level;

   ---------------------------------------------------------------------------------------------------------------
   --  A frame.

   --  @enum Key One that decoding can start at. @enum Forward The next in order, from earlier ones.
   --  @enum Anchor The hidden last one of a group. @enum Middle One of the middle, hidden. @enum Between The others.
   type Role is (Key, Forward, Anchor, Middle, Between);

   function Factor_Of (Part : Role) return Long_Float is
     (case Part is when Key => 0.56, when Forward => 1.0, when Anchor => 0.6, when Middle => 0.95,
                    when Between => 1.35);

   function Step_Of (Index : Natural) return Long_Float is (Long_Float (Ac_Qlookup (0, Index)) / 8.0);

   --  Not 0, which means coding without loss.
   function Index_For (Step : Long_Float) return Positive is
   begin
      for K in 1 .. 254 loop
         if Step_Of (K) >= Step then
            return K;
         end if;
      end loop;
      return 255;
   end Index_For;

   --  A packet is complete: give it an index if it has more than a frame.
   procedure Emit (Coder : in out VP9_Encoder; Number : Natural_64; Key : Boolean; Sink : in out Packet_Sink'Class) is
      Most  : Byte_Count := 0;
      Bytes : Positive := 1;
   begin
      if Coder.Frames > 1 then
         for K in 1 .. Coder.Frames loop
            Most := Byte_Count'Max (Most, Coder.Sizes (K));
         end loop;
         while Most >= 256 ** Bytes loop
            Bytes := Bytes + 1;
         end loop;
         declare
            Mark : constant Unsigned_64 := Unsigned_64 (16#C0# + 8 * (Bytes - 1) + Coder.Frames - 1);
         begin
            Coder.Unit.Add_LE (Mark, 1);
            for K in 1 .. Coder.Frames loop
               Coder.Unit.Add_LE (Unsigned_64 (Coder.Sizes (K)), Bytes);
            end loop;
            Coder.Unit.Add_LE (Mark, 1);
         end;
      end if;
      Sink.Emit (Coder.Unit, Number, Key);
      Coder.Unit.Clear;
      Coder.Frames := 0;
   end Emit;

   --  Copy the picture to where later ones are predicted from: beyond its last column and row are those again.
   procedure Keep (W : Work_Frame; Into : in out Reference_Planes) is
   begin
      for P in Plane_Index loop
         declare
            From : Plane renames W.Model.Pool (0).Planes (P);
            R    : Motion.Reference_Plane renames Into (P);
            Wide : constant Positive := (W.Model.Header.Width + Shift_Of (P)) / 2 ** Shift_Of (P);
            High : constant Positive := (W.Model.Header.Height + Shift_Of (P)) / 2 ** Shift_Of (P);
            Line : Natural;
         begin
            Motion.Take (R, From.Data.all, From.Stride, 0, High - 1);
            for Y in 0 .. High - 1 loop
               Line := R.Origin + Y * R.Stride;
               R.Data (Line + Wide .. Line + R.Width + Motion.Border - 1) := [others => R.Data (Line + Wide - 1)];
            end loop;
            Line := R.Origin + (High - 1) * R.Stride - Motion.Border;
            for Y in 1 .. R.Height - High loop
               R.Data (Line + Y * R.Stride .. Line + (Y + 1) * R.Stride - 1) :=
                 R.Data (Line .. Line + R.Stride - 1);
            end loop;
            Motion.Extend (R);
            if P = 0 then
               Motion.Fill_Halves (R, 0, R.Height + 2 * Motion.Border - 1);
            end if;
         end;
      end loop;
   end Keep;

   --  Which slots a frame is predicted from, into its header.
   procedure Choose_References (Coder : in out VP9_Encoder; Number : Natural_64; Part : Role) is
      W : Work_Frame renames Coder.Work.all;
      H : Frame_Header renames W.Model.Header;

      --  The nearest before Limit, or after Number, among the first Count slots.
      function Before (Limit : Natural_64; Count : Positive) return Integer is
         Found : Integer := -1;
      begin
         for S in 0 .. Count - 1 loop
            if Coder.Held (S).Valid and then Coder.Held (S).Number < Limit
              and then (Found < 0 or else Coder.Held (S).Number > Coder.Held (Found).Number)
            then
               Found := S;
            end if;
         end loop;
         return Found;
      end Before;

      function After return Integer is
         Found : Integer := -1;
      begin
         for S in Coder.Held'Range loop
            if Coder.Held (S).Valid and then Coder.Held (S).Number > Number
              and then (Found < 0 or else Coder.Held (S).Number < Coder.Held (Found).Number)
            then
               Found := S;
            end if;
         end loop;
         return Found;
      end After;

      Chosen : array (Last_Frame .. Altref_Frame) of Integer := [others => -1];
      Later  : Boolean := False;
   begin
      Chosen (1) := Before (Number, (if Part = Between then Slots else Anchors));
      Chosen (2) := Before (Coder.Held (Chosen (1)).Number, Anchors);
      if Part in Middle | Between then
         Chosen (3) := After;
         Later := Chosen (3) >= 0;
      end if;
      if Chosen (3) < 0 and then Chosen (2) >= 0 then
         Chosen (3) := Before (Coder.Held (Chosen (2)).Number, Anchors);
      end if;
      for R in Chosen'Range loop
         W.Refs (R) := (if Chosen (R) >= 0 then Coder.Held (Chosen (R)).Planes else null);
         H.Ref_Index (R) := Slot_Index (if Chosen (R) >= 0 then Chosen (R) else Chosen (1));
      end loop;
      H.Sign_Bias := [3 => (if Later then 1 else 0), others => 0];
      H.Reference_Mode := (if Later then Reference_Mode_Select else Single_Reference);
      H.Comp_Fixed_Ref := Altref_Frame;
      H.Comp_Var_Ref := [Last_Frame, Golden_Frame];
   end Choose_References;

   procedure Code_Picture
     (Coder  : in out VP9_Encoder;
      Item   : in out Input;
      Part   : Role;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : in out Status_Code)
   is
      W      : Work_Frame renames Coder.Work.all;
      H      : Frame_Header renames W.Model.Header;
      Hidden : constant Boolean := Part in Anchor | Middle;
      Step   : Long_Float := 1.0;
      Factor : constant Long_Float := Factor_Of (Part);
      Index  : Positive;
      Unit   : Byte_Lists.Byte_List;
      Over   : Long_Float;
      Slot   : Natural range 0 .. Slots - 1 := 0;
      Into   : Reference_Access;
   begin
      Work_Budget.Charge
        (Env.Work, Natural_64 (H.SB_Cols) * Natural_64 (H.SB_Rows) * 4_096
         * (case Coder.Want.Effort_Level is when Fast => 2, when Normal => 4, when Best => 8), Status);
      if Status /= Ok then
         return;
      end if;
      H.Last_Was_Key := W.Model.Last_Key;
      H.Key := Part = Key;
      H.Is_Intra := H.Key;
      H.Use_Prev_MVs := not H.Key and then W.Model.Last_Shown;
      H.Show_Frame := not Hidden;
      H.Coded_Context := (case Part is when Key | Forward => 0, when Anchor => 1, when Middle => 2, when Between => 3);
      if Part = Key then
         Coder.Last_Key := Item.Number;
         Coder.Any_Key := True;
         Coder.Held := [others => <>];
         W.Refs := [others => null];
         H.Refresh_Flags := 255;
         H.Reference_Mode := Single_Reference;
      else
         Choose_References (Coder, Item.Number, Part);
         case Part is
            when Middle  => Slot := Anchors;
            when Between => Slot := Anchors + 1;
            when others  =>
               for S in 1 .. Anchors - 1 loop
                  if Coder.Held (Slot).Valid
                    and then (not Coder.Held (S).Valid or else Coder.Held (S).Number < Coder.Held (Slot).Number)
                  then
                     Slot := S;
                  end if;
               end loop;
         end case;
         H.Refresh_Flags := 2 ** Slot;
      end if;

      if Coder.Want.Bit_Rate > 0 then
         Rate_Control.Plan_Step
           (Coder.Control, Long_Float (if H.Key then Item.Costs.Alone else Item.Costs.Moved), Step);
      else
         Step := Quality_Step (Coder.Want.Quality);
      end if;
      Index := Index_For (Step * Factor);
      for Turn in 1 .. 3 loop
         H.Base_Q := Index;
         H.Allow_HP := not H.Key and then Index < 128;
         H.Context_Index := H.Coded_Context;
         W.DC := Dc_Qlookup (0, Index);
         W.AC := Ac_Qlookup (0, Index);
         W.Step := Float (Step_Of (Index));
         Coding_Writer.Start (W);
         Coding_Search.Analyse (W, Item.Picture, Coder.Want.Effort_Level, Env.Pool);
         Choose_Level (Coder, Item.Picture, Env.Pool);
         Unit.Clear;
         Coding_Writer.Write (W, Env.Pool, Unit);
         exit when Coder.Want.Bit_Rate = 0 or else Index = 255 or else Turn = 3;
         Over := Rate_Control.Excess (Coder.Control, 8 * Natural_64 (Unit.Length));
         exit when Over <= 1.0;
         Work_Budget.Charge
           (Env.Work, Natural_64 (H.SB_Cols) * Natural_64 (H.SB_Rows) * 8_192, Status);
         if Status /= Ok then
            return;
         end if;
         Index := Positive'Max (Index_For (Step_Of (Index) * Over), Index + 1);
      end loop;
      if Coder.Want.Bit_Rate > 0 then
         Rate_Control.Note (Coder.Control, 8 * Natural_64 (Unit.Length), Step_Of (Index), Factor);
      end if;
      Filter_Rows (Coder, 0, H.SB_Rows - 1, Env.Pool);
      Coder.Level := H.Filter_Level;
      Coding_Writer.Finish (W);
      W.Model.Last_Shown := H.Show_Frame;
      W.Model.Last_Key := H.Key;

      for R of Coder.Pool loop
         if not (for some S in Coder.Held'Range =>
                   Coder.Held (S).Valid and then Coder.Held (S).Planes = R and then S /= Slot)
         then
            Into := R;
            exit;
         end if;
      end loop;
      Keep (W, Into.all);
      Coder.Held (Slot) := (Planes => Into, Number => Item.Number, Valid => True);
      if Coder.Want.Rebuild then
         for P in Plane_Index loop
            Sink.Rebuilt (Item.Number, Natural (P), W.Model.Pool (0).Planes (P).Data.all, 0,
                          W.Model.Pool (0).Planes (P).Stride);
         end loop;
      end if;
      Coder.Frames := Coder.Frames + 1;
      Coder.Sizes (Coder.Frames) := Byte_Count (Unit.Length);
      Coder.Unit.Add_List (Unit);
      if not Hidden then
         Emit (Coder, Item.Number, H.Key, Sink);
      end if;
   end Code_Picture;

   --  Show a hidden picture.
   procedure Show (Coder : in out VP9_Encoder; Number : Natural_64; Sink : in out Packet_Sink'Class) is
   begin
      for S in Coder.Held'Range loop
         if Coder.Held (S).Valid and then Coder.Held (S).Number = Number then
            Coding_Writer.Write_Existing (Slot_Index (S), Coder.Unit);
            Coder.Frames := Coder.Frames + 1;
            Coder.Sizes (Coder.Frames) := 1;
            Emit (Coder, Number, False, Sink);
            exit;
         end if;
      end loop;
   end Show;

   ---------------------------------------------------------------------------------------------------------------
   --  Groups.

   --  How many of the first Most waiting pictures to code as a group: many where little changes.
   function Group_Size (Coder : VP9_Encoder; Most : Positive) return Positive is
      Alone, Moved : Natural_64 := 0;
   begin
      for I of Coder.Waiting (1 .. Most) loop
         Alone := Alone + I.Costs.Alone;
         Moved := Moved + I.Costs.Moved;
      end loop;
      return (if Moved * 10 <= Alone * 5 then Most
              elsif Moved * 10 <= Alone * 7 then Positive'Min (Most, 4)
              elsif Moved * 10 <= Alone * 9 then Positive'Min (Most, 2)
              else 1);
   end Group_Size;

   --  Code waiting pictures; all of them if there are no more to come.
   procedure Code_Groups
     (Coder  : in out VP9_Encoder;
      Final  : Boolean;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : in out Status_Code)
   is
      Interval : constant Natural_64 := Natural_64 (Coder.Want.Key_Interval);
      Size     : Positive;
      Since    : Natural_64;
      Middle_One : Natural;

      procedure Code (Index : Positive; Part : Role) is
      begin
         if Status = Ok then
            Code_Picture (Coder, Coder.Waiting (Index).all, Part, Env, Sink, Status);
         end if;
      end Code;
   begin
      while Status = Ok and then Coder.Waiting_Count > 0
        and then (Final or else Coder.Waiting_Count >= Coder.Most_Group)
      loop
         Size := 1;
         Since := Coder.Waiting (1).Number - Coder.Last_Key;
         if not Coder.Any_Key or else Since >= Interval
           or else (Coder.Waiting (1).Cut and then Since >= Natural_64'Min (Interval / 10, 12))
         then
            Code (1, Key);
         else
            Size := Positive'Min (Coder.Waiting_Count, Coder.Most_Group);
            Size := Positive (Natural_64'Min (Natural_64 (Size), Interval - Since));
            for K in 2 .. Size loop
               if Coder.Waiting (K).Cut then
                  Size := K - 1;
                  exit;
               end if;
            end loop;
            if Size > 1 then
               Size := Group_Size (Coder, Size);
            end if;
            if Size = 1 then
               Code (1, Forward);
            else
               Middle_One := (if Size >= 5 then (Size + 1) / 2 else 0);
               Code (Size, Anchor);
               if Middle_One > 0 then
                  Code (Middle_One, Middle);
               end if;
               for K in 1 .. Size - 1 loop
                  if K /= Middle_One then
                     Code (K, Between);
                  elsif Status = Ok then
                     Show (Coder, Coder.Waiting (K).Number, Sink);
                  end if;
               end loop;
               if Status = Ok then
                  Show (Coder, Coder.Waiting (Size).Number, Sink);
               end if;
            end if;
         end if;
         for K in Size + 1 .. Coder.Waiting_Count loop
            Coder.Waiting (K - Size) := Coder.Waiting (K);
         end loop;
         Coder.Waiting_Count := Coder.Waiting_Count - Size;
      end loop;
   end Code_Groups;

   overriding procedure Encode
     (Coder  : in out VP9_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code)
   is
      H    : Frame_Header renames Coder.Work.Model.Header;
      Next : Input_Access;
   begin
      Status := Ok;
      Work_Budget.Charge (Env.Work, Natural_64 (H.SB_Cols) * Natural_64 (H.SB_Rows) * 4_096, Status);
      if Status /= Ok then
         return;
      end if;
      for I of Coder.Inputs loop
         if I /= null and then I /= Coder.Last
           and then not (for some W of Coder.Waiting (1 .. Coder.Waiting_Count) => W = I)
         then
            Next := I;
            exit;
         end if;
      end loop;
      Stills.Take (Next.Picture, Frame);
      Lookahead.Draw (Next.Small, Next.Picture);
      Next.Costs :=
        (if Coder.Last = null then Lookahead.Compare (Next.Small, Next.Small, Env.Pool)
         else Lookahead.Compare (Next.Small, Coder.Last.Small, Env.Pool));
      Next.Cut := Coder.Last /= null and then Next.Costs.Fresh > 600
        and then Next.Costs.Moved * 10 > Next.Costs.Alone * 7;
      Next.Number := Coder.Taken;
      Coder.Taken := Coder.Taken + 1;
      Coder.Last := Next;
      Coder.Waiting_Count := Coder.Waiting_Count + 1;
      Coder.Waiting (Coder.Waiting_Count) := Next;
      Code_Groups (Coder, False, Env, Sink, Status);
   end Encode;

   overriding procedure Flush
     (Coder  : in out VP9_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code) is
   begin
      Status := Ok;
      Code_Groups (Coder, True, Env, Sink, Status);
   end Flush;

end Videolib.Internal.Codecs.VP9.Encoding;
