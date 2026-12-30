with System;
with Ada.Strings.Unbounded;
with Videolib.Cards;
with Videolib.Internal.Codecs.VP9.Card;
with Interfaces;
with Videolib.Internal.Codecs.VP9_Transforms;
with Videolib.Internal.Edge_Filters;
with Videolib.Internal.Row_Copies;
with Ada.Unchecked_Deallocation;
with Videolib.Colour;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Pixel_Formats;
with Videolib.Internal.Buffers;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Packet_Bridge;
with Videolib.Internal.Sample_Filters;

package body Videolib.Internal.Codecs.VP9 is

   procedure Copy_Row is new Videolib.Internal.Row_Copies (Natural, Interfaces.Unsigned_8, Pixel_Array);

   use type Videolib.Cards.Card_Use;
   use type Ada.Streams.Stream_Element_Offset;
   use type Buffers.Byte_Array_Access;
   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_64;
   use type Worker_Pools.Pool_Access;
   use Videolib.Diagnostics;

   Output_Alignment : constant := 16;

   --  Symbol values (sections 3 and 7).
   Intra_Frame  : constant := 0;
   Last_Frame   : constant := 1;
   Golden_Frame : constant := 2;
   Altref_Frame : constant := 3;
   None         : constant := -1;

   Block_8x8     : constant := 3;
   Block_16x16   : constant := 6;
   Block_64x64   : constant := 12;

   DC_Pred    : constant := 0;
   V_Pred     : constant := 1;
   H_Pred     : constant := 2;
   D45_Pred   : constant := 3;
   D135_Pred  : constant := 4;
   D117_Pred  : constant := 5;
   D153_Pred  : constant := 6;
   D207_Pred  : constant := 7;
   D63_Pred   : constant := 8;
   TM_Pred    : constant := 9;
   Nearest_MV : constant := 10;
   Near_MV    : constant := 11;
   Zero_MV    : constant := 12;
   New_MV     : constant := 13;

   Tx_4x4   : constant := 0;
   Tx_8x8   : constant := 1;
   Tx_16x16 : constant := 2;
   Tx_32x32 : constant := 3;

   Tx_Mode_Select : constant := 4;
   Switchable     : constant := 4;

   Single_Reference      : constant := 0;
   Compound_Reference    : constant := 1;
   Reference_Mode_Select : constant := 2;

   Seg_Lvl_Alt_Q     : constant := 0;
   Seg_Lvl_Alt_L     : constant := 1;
   Seg_Lvl_Ref_Frame : constant := 2;
   Seg_Lvl_Skip      : constant := 3;

   ---------------------------------------------------------------------------------------------------------------
   --  Arithmetic of section 4.

   function Clip3 (Low, High, X : Integer) return Integer is
     (if X < Low then Low elsif X > High then High else X);

   --  Arithmetic shift right (floor (X / 2 ** N)), the ">>" of section 4.4.
   function Shift (X : Integer; N : Natural) return Integer is
     (if X >= 0 then X / 2 ** N else -((-X - 1) / 2 ** N) - 1)
   with Pre => N <= 30;

   function Round2 (X : Integer; N : Positive) return Integer is (Shift (X + 2 ** (N - 1), N))
   with Pre => N <= 30;

   ---------------------------------------------------------------------------------------------------------------
   --  Plain bit reading for the uncompressed header (section 9.1). Reading past the end sets Overrun.

   type Bit_Reader is record
      Data    : Buffers.Byte_Array_Access;
      First   : Byte_Offset := 1;
      Last    : Byte_Offset := 0;
      Bit     : Natural_64 := 0;
      Overrun : Boolean := False;
   end record;

   function Read_Bit (R : in out Bit_Reader) return Natural is
      Index : constant Byte_Offset := R.First + Byte_Offset (R.Bit / 8);
      Value : Natural;
   begin
      if R.Data = null or else Index > R.Last then
         R.Overrun := True;
         return 0;
      end if;
      Value := (Natural (R.Data (Index)) / 2 ** (7 - Natural (R.Bit mod 8))) mod 2;
      R.Bit := R.Bit + 1;
      return Value;
   end Read_Bit;

   --  f(N).
   function F (R : in out Bit_Reader; N : Natural) return Natural
   with Pre => N <= 30
   is
      Value : Natural := 0;
   begin
      for I in 1 .. N loop
         Value := Value * 2 + Read_Bit (R);
      end loop;
      return Value;
   end F;

   --  s(N): a magnitude then a sign bit.
   function S (R : in out Bit_Reader; N : Natural) return Integer
   with Pre => N <= 30
   is
      Value : constant Integer := F (R, N);
   begin
      return (if Read_Bit (R) = 1 then -Value else Value);
   end S;

   ---------------------------------------------------------------------------------------------------------------
   --  Boolean decoder (section 9.2). Value holds BoolValue followed by Fill bits of look-ahead; bytes past the
   --  end of the partition read as zero, which is what BoolMaxBits running out gives.

   type Bool_Decoder is record
      Data  : Buffers.Byte_Array_Access;
      Next  : Byte_Offset := 1;
      Last  : Byte_Offset := 0;
      Value : Interfaces.Unsigned_64 := 0;
      Fill  : Natural := 0;
      Span  : Natural := 255;
   end record;

   procedure Refill (D : in out Bool_Decoder) is
      Byte : Interfaces.Unsigned_64;
   begin
      while D.Fill <= 48 loop
         if D.Data /= null and then D.Next <= D.Last then
            Byte := Interfaces.Unsigned_64 (D.Data (D.Next));
            D.Next := D.Next + 1;
         else
            Byte := 0;
         end if;
         D.Value := D.Value * 256 + Byte;
         D.Fill := D.Fill + 8;
      end loop;
   end Refill;

   function Read_Bool (D : in out Bool_Decoder; P : Prob) return Boolean is
      Split  : constant Positive := 1 + (D.Span - 1) * P / 256;
      Scaled : constant Interfaces.Unsigned_64 := Interfaces.Shift_Left (Interfaces.Unsigned_64 (Split), D.Fill);
      Bit    : Boolean;
   begin
      if D.Value < Scaled then
         D.Span := Split;
         Bit := False;
      else
         D.Span := D.Span - Split;
         D.Value := D.Value - Scaled;
         Bit := True;
      end if;
      while D.Span < 128 loop
         D.Span := D.Span * 2;
         D.Fill := D.Fill - 1;
      end loop;
      if D.Fill < 8 then
         Refill (D);
      end if;
      return Bit;
   end Read_Bool;

   function Read_Bit (D : in out Bool_Decoder; P : Prob) return Natural is (if Read_Bool (D, P) then 1 else 0);

   --  L(N) (section 9.2.4).
   function Read_Literal (D : in out Bool_Decoder; N : Natural) return Natural is
      Value : Natural := 0;
   begin
      for I in 1 .. N loop
         Value := Value * 2 + Read_Bit (D, 128);
      end loop;
      return Value;
   end Read_Literal;

   --  init_bool (section 9.2.1): False when Size is zero or the marker bit is set.
   function Init_Bool
     (D : out Bool_Decoder; Data : Buffers.Byte_Array_Access; First : Byte_Offset; Size : Byte_Count)
      return Boolean is
   begin
      D := (Data => Data, Next => First, Last => First + Byte_Offset (Size) - 1, Value => 0, Fill => 0,
            Span => 255);
      if Size < 1 then
         return False;
      end if;
      D.Value := Interfaces.Unsigned_64 (Data (First));
      D.Next := First + 1;
      Refill (D);
      return not Read_Bool (D, 128);
   end Init_Bool;

   ---------------------------------------------------------------------------------------------------------------
   --  Trees (section 9.3): positive entries are node indices, others negated leaf values.

   type Tree is array (Natural range <>) of Integer;
   type Prob_List is array (Natural range <>) of Prob;
   type Count_List is array (Natural range <>) of Natural_64;

   function Read_Tree (D : in out Bool_Decoder; T : Tree; P : Prob_List) return Natural is
      N : Integer := 0;
   begin
      loop
         N := T (N + Read_Bit (D, P (P'First + N / 2)));
         exit when N <= 0;
      end loop;
      return -N;
   end Read_Tree;

   Partition_Tree      : constant Tree := [0, 2, -1, 4, -2, -3];
   Cols_Partition_Tree : constant Tree := [-1, -3];
   Rows_Partition_Tree : constant Tree := [-2, -3];
   Intra_Mode_Tree     : constant Tree :=
     [-DC_Pred, 2, -TM_Pred, 4, -V_Pred, 6, 8, 12, -H_Pred, 10, -D135_Pred, -D117_Pred, -D45_Pred, 14,
      -D63_Pred, 16, -D153_Pred, -D207_Pred];
   Segment_Tree        : constant Tree := [2, 4, 6, 8, 10, 12, 0, -1, -2, -3, -4, -5, -6, -7];
   Binary_Tree         : constant Tree := [0, -1];
   Tx_Size_32_Tree     : constant Tree := [0, 2, -1, 4, -2, -3];
   Tx_Size_16_Tree     : constant Tree := [0, 2, -1, -2];
   Tx_Size_8_Tree      : constant Tree := [0, -1];
   --  Leaves are inter_mode values: y_mode - NEARESTMV.
   Inter_Mode_Tree     : constant Tree := [-2, 2, 0, 4, -1, -3];
   Interp_Filter_Tree  : constant Tree := [0, 2, -1, -2];
   MV_Joint_Tree       : constant Tree := [0, 2, -1, 4, -2, -3];
   MV_Class_Tree       : constant Tree :=
     [0, 2, -1, 4, 6, 8, -2, -3, 10, 12, -4, -5, -6, 14, 16, 18, -7, -8, -9, -10];
   MV_Fr_Tree          : constant Tree := [0, 2, -1, 4, -2, -3];
   Token_Tree          : constant Tree :=
     [0, 2, -1, 4, 6, 10, -2, 8, -3, -4, 12, 14, -5, -6, 16, 18, -7, -8, -9, -10];
   Small_Token_Tree    : constant Tree := [0, 0, 0, 4, -1, -2];

   ---------------------------------------------------------------------------------------------------------------
   --  Probability adaptation (section 8.4).

   Count_Sat         : constant := 20;
   Max_Update_Factor : constant := 128;

   function Merge_Prob (Pre : Prob; Ct0, Ct1 : Natural_64; Saturation, Max_Update : Natural) return Prob is
      Den    : constant Natural_64 := Ct0 + Ct1;
      P      : constant Natural_64 :=
        (if Den = 0 then 128 else Natural_64'Max (1, Natural_64'Min (255, (Ct0 * 256 + Den / 2) / Den)));
      Count  : constant Natural_64 := Natural_64'Min (Den, Natural_64 (Saturation));
      Factor : constant Natural_64 := Natural_64 (Max_Update) * Count / Natural_64 (Saturation);
   begin
      return Prob ((Natural_64 (Pre) * (256 - Factor) + P * Factor + 128) / 256);
   end Merge_Prob;

   function Merge_Probs
     (T : Tree; I : Natural; Probs : in out Prob_List; Counts : Count_List; Saturation, Max_Update : Natural)
      return Natural_64
   is
      Left_Node  : constant Integer := T (I);
      Left       : constant Natural_64 :=
        (if Left_Node <= 0 then Counts (Counts'First - Left_Node)
         else Merge_Probs (T, Left_Node, Probs, Counts, Saturation, Max_Update));
      Right_Node : constant Integer := T (I + 1);
      Right      : constant Natural_64 :=
        (if Right_Node <= 0 then Counts (Counts'First - Right_Node)
         else Merge_Probs (T, Right_Node, Probs, Counts, Saturation, Max_Update));
   begin
      Probs (Probs'First + I / 2) :=
        Merge_Prob (Probs (Probs'First + I / 2), Left, Right, Saturation, Max_Update);
      return Left + Right;
   end Merge_Probs;

   procedure Adapt_Probs (T : Tree; Probs : in out Prob_List; Counts : Count_List) is
      Total : constant Natural_64 := Merge_Probs (T, 0, Probs, Counts, Count_Sat, Max_Update_Factor)
      with Unreferenced;
   begin
      null;
   end Adapt_Probs;

   function Adapt_Prob (P : Prob; Ct0, Ct1 : Natural_64) return Prob is
     (Merge_Prob (P, Ct0, Ct1, Count_Sat, Max_Update_Factor));

   ---------------------------------------------------------------------------------------------------------------
   --  Storage.

   procedure Free is new Ada.Unchecked_Deallocation (Pixel_Array, Pixel_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Deep_Array, Deep_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Mode_Grid, Mode_Grid_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Previous_Grid, Previous_Grid_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Segment_Grid, Segment_Grid_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Context_Line, Context_Line_Access);

   procedure Free_Picture (Codec : in out VP9_Decoder; B : Buffer_Index) is
      Pic : Picture renames Codec.Pool (B);
   begin
      for P of Pic.Planes loop
         Free (P.Data);
         Free (P.Deep);
         P.Stride := 0;
         P.Rows := 0;
      end loop;
      if Pic.Bytes > 0 then
         Memory_Budget.Release (Codec.Account, Pic.Bytes);
      end if;
      Pic.Bytes := 0;
      Pic.Width := 0;
      Pic.Height := 0;
   end Free_Picture;

   --  Give buffer B planes for a Width x Height frame, whole superblocks, reusing them when they fit exactly.
   procedure Prepare_Picture
     (Codec         : in out VP9_Decoder;
      B             : Buffer_Index;
      Width, Height : Positive;
      Format        : Sample_Format;
      Status        : out Status_Code)
   is
      Pic    : Picture renames Codec.Pool (B);
      Stride : constant Positive := ((Width + 63) / 64) * 64;
      Rows   : constant Positive := ((Height + 63) / 64) * 64;
      Deep   : constant Boolean := Format.Depth > 8;
      Luma   : constant Byte_Count := Byte_Count (Stride) * Byte_Count (Rows);
      Bytes  : constant Byte_Count :=
        (Luma + 2 * Luma / 2 ** (Format.Shift_X + Format.Shift_Y)) * (if Deep then 2 else 1);
   begin
      Status := Ok;
      if Pic.Bytes > 0 and then Pic.Format = Format and then Pic.Planes (0).Stride = Stride
        and then Pic.Planes (0).Rows = Rows
      then
         Pic.Width := Width;
         Pic.Height := Height;
         return;
      end if;
      Free_Picture (Codec, B);
      Memory_Budget.Reserve (Codec.Account, Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      Pic.Bytes := Bytes;
      begin
         for P in Plane_Index loop
            declare
               Across : constant Positive := (if P = 0 then Stride else Stride / 2 ** Format.Shift_X);
               Down   : constant Positive := (if P = 0 then Rows else Rows / 2 ** Format.Shift_Y);
            begin
               Pic.Planes (P).Stride := Across;
               Pic.Planes (P).Rows := Down;
               if Deep then
                  Pic.Planes (P).Deep := new Deep_Array'(0 .. Across * Down - 1 => 0);
               else
                  Pic.Planes (P).Data := new Pixel_Array'(0 .. Across * Down - 1 => 0);
               end if;
            end;
         end loop;
      exception
         when Storage_Error =>
            Free_Picture (Codec, B);
            Status := Out_Of_Memory;
            return;
      end;
      Pic.Format := Format;
      Pic.Width := Width;
      Pic.Height := Height;
   end Prepare_Picture;

   procedure Release_Grids (Codec : in out VP9_Decoder) is
   begin
      Free (Codec.Grid);
      Free (Codec.Previous);
      Free (Codec.Prev_Segments);
      for P in Plane_Index loop
         Free (Codec.Above_Nonzero (P));
      end loop;
      Free (Codec.Above_Part);
      Free (Codec.Above_Seg_Pred);
      for T of Codec.Tiles loop
         for P in Plane_Index loop
            Free (T.Left_Nonzero (P));
         end loop;
         Free (T.Left_Part);
         Free (T.Left_Seg_Pred);
      end loop;
      if Codec.Grid_Bytes > 0 then
         Memory_Budget.Release (Codec.Account, Codec.Grid_Bytes);
      end if;
      Codec.Grid_Bytes := 0;
   end Release_Grids;

   --  Allocate the per-block state for the frame size in the header, cleared (section 7.2.6).
   procedure Allocate_Grids (Codec : in out VP9_Decoder; Status : out Status_Code) is
      H     : Frame_Header renames Codec.Header;
      Rows  : constant Positive := H.SB_Rows * 8;
      Cols  : constant Positive := H.SB_Cols * 8;
      Cells : constant Byte_Count := Byte_Count (Rows) * Byte_Count (Cols);
      Bytes : constant Byte_Count :=
        Cells * Byte_Count (Mode_Info'Max_Size_In_Storage_Elements + Previous_Info'Max_Size_In_Storage_Elements
                            + Natural'Size / 8)
        + Byte_Count (Rows + Cols) * 2 * 8 * Byte_Count (Natural'Size / 8 * 3 + 2 * Natural'Size / 8)
        --  The left lines of the other tile contexts.
        + Byte_Count (Codec.Contexts - 1) * Byte_Count (Rows) * 8 * Byte_Count (Natural'Size / 8);
   begin
      Release_Grids (Codec);
      Memory_Budget.Reserve (Codec.Account, Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      Codec.Grid_Bytes := Bytes;
      begin
         Codec.Grid := new Mode_Grid (0 .. Rows - 1, 0 .. Cols - 1);
         Codec.Previous := new Previous_Grid (0 .. Rows - 1, 0 .. Cols - 1);
         Codec.Prev_Segments := new Segment_Grid'(0 .. Rows - 1 => [0 .. Cols - 1 => 0]);
         for P in Plane_Index loop
            Codec.Above_Nonzero (P) := new Context_Line'(0 .. Cols * 2 - 1 => 0);
         end loop;
         Codec.Above_Part := new Context_Line'(0 .. Cols - 1 => 0);
         Codec.Above_Seg_Pred := new Context_Line'(0 .. Cols - 1 => 0);
         for T of Codec.Tiles (0 .. Codec.Contexts - 1) loop
            for P in Plane_Index loop
               T.Left_Nonzero (P) := new Context_Line'(0 .. Rows * 2 - 1 => 0);
            end loop;
            T.Left_Part := new Context_Line'(0 .. Rows - 1 => 0);
            T.Left_Seg_Pred := new Context_Line'(0 .. Rows - 1 => 0);
         end loop;
      exception
         when Storage_Error =>
            Release_Grids (Codec);
            Status := Out_Of_Memory;
      end;
   end Allocate_Grids;

   procedure Release_Storage (Codec : in out VP9_Decoder) is
   begin
      for B in Buffer_Index loop
         Free_Picture (Codec, B);
         Codec.Pool (B).Users := 0;
      end loop;
      Codec.Slots := [others => (Valid => False, Buffer => 0)];
      Release_Grids (Codec);
      Codec.Sized := False;
   end Release_Storage;

   --  Forget every reference and all inter-frame state (Configure and Reset).
   procedure Clear_State (Codec : in out VP9_Decoder) is
   begin
      for B in Buffer_Index loop
         Codec.Pool (B).Users := 0;
      end loop;
      Codec.Slots := [others => (Valid => False, Buffer => 0)];
      Codec.Saved := [others => (others => <>)];
      Codec.Probs := (others => <>);
      Codec.Delta_Enabled := False;
      Codec.Ref_Delta := [1, 0, -1, -1];
      Codec.Mode_Delta := [0, 0];
      Codec.Seg_Enabled := False;
      Codec.Seg_Update_Map := False;
      Codec.Seg_Temporal := False;
      Codec.Seg_Abs := False;
      Codec.Feature_On := [others => [others => False]];
      Codec.Feature_Data := [others => [others => 0]];
      Codec.Last_Key := False;
      Codec.Sized := False;
      Codec.Last_Width := 0;
      Codec.Last_Height := 0;
      Codec.Last_Shown := False;
   end Clear_State;

   ---------------------------------------------------------------------------------------------------------------
   --  Diagnostics.

   procedure Fail
     (Env    : in out Environment;
      Status : out Status_Code;
      Code   : Diagnostic_Code;
      Detail : String;
      Result : Status_Code := Malformed) is
   begin
      Add (Env.Diagnostics, Code, Detail => "VP9: " & Detail);
      Status := Result;
   end Fail;

   ---------------------------------------------------------------------------------------------------------------
   --  Uncompressed header (section 6.2).

   procedure Setup_Past_Independence (Codec : in out VP9_Decoder) is
   begin
      Codec.Feature_On := [others => [others => False]];
      Codec.Feature_Data := [others => [others => 0]];
      Codec.Seg_Abs := False;
      if Codec.Prev_Segments /= null then
         Codec.Prev_Segments.all := [others => [others => 0]];
      end if;
      Codec.Delta_Enabled := True;
      Codec.Ref_Delta := [1, 0, -1, -1];
      Codec.Mode_Delta := [0, 0];
      Codec.Probs := (others => <>);
   end Setup_Past_Independence;

   procedure Leave_Card (Codec : in out VP9_Decoder; Env : in out Environment) is
   begin
      Card.Close (Codec);
      Env.On_Card := False;
   end Leave_Card;

   --  A key frame needs nothing from before it: the moment to go to the graphics card, to another session on it, or
   --  to leave it.
   procedure Choose_Card (Codec : in out VP9_Decoder; Env : in out Environment; Status : out Status_Code) is
      H      : Frame_Header renames Codec.Header;
      Reason : Ada.Strings.Unbounded.Unbounded_String;
      Room   : Boolean;
   begin
      Status := Ok;
      if Env.Card = Videolib.Cards.Off or else Codec.Card_Given_Up then
         return;
      elsif Codec.Card /= null then
         if Card.Fits (Codec) then
            return;
         end if;
         Leave_Card (Codec, Env);
      elsif Codec.Asked_Width = H.Width and then Codec.Asked_Height = H.Height and then Codec.Asked_Format = H.Format
        and then Env.Card /= Videolib.Cards.Require
      then
         return;
      end if;
      Release_Storage (Codec);
      Codec.Asked_Width := H.Width;
      Codec.Asked_Height := H.Height;
      Codec.Asked_Format := H.Format;
      Card.Open (Codec, Room, Reason);
      if Codec.Card /= null then
         Env.On_Card := True;
      elsif Env.Card = Videolib.Cards.Require then
         Fail (Env, Status, Codec_Card_Not_Used, Ada.Strings.Unbounded.To_String (Reason),
               (if Room then Unsupported_Feature else Over_Limit));
      else
         Add (Env.Diagnostics, Codec_Card_Not_Used, Videolib.Diagnostics.Information,
              Detail => Ada.Strings.Unbounded.To_String (Reason));
      end if;
   end Choose_Card;

   --  compute_image_size (sections 6.2.6 and 7.2.6), with the limits and the per-block storage.
   procedure Compute_Image_Size (Codec : in out VP9_Decoder; Env : in out Environment; Status : out Status_Code) is
      H         : Frame_Header renames Codec.Header;
      Same_Size : constant Boolean :=
        Codec.Sized and then H.Width = Codec.Last_Width and then H.Height = Codec.Last_Height;
      Was_Sized : constant Boolean := Codec.Sized;
   begin
      Status := Ok;
      if H.Width > Env.Bounds.Max_Side or else H.Height > Env.Bounds.Max_Side
        or else Positive_64 (H.Width) * Positive_64 (H.Height) > Env.Bounds.Max_Frame_Pixels
      then
         Fail (Env, Status, Generic_Limit, "frame size beyond the limits", Over_Limit);
         return;
      end if;
      H.MI_Cols := (H.Width + 7) / 8;
      H.MI_Rows := (H.Height + 7) / 8;
      H.SB_Cols := (H.MI_Cols + 7) / 8;
      H.SB_Rows := (H.MI_Rows + 7) / 8;
      H.Use_Prev_MVs := Same_Size and then Codec.Last_Shown and then not H.Error_Resilient and then not H.Is_Intra;
      if H.Key then
         Choose_Card (Codec, Env, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      if Was_Sized and then not Same_Size then
         Add (Env.Diagnostics, Codec_Dimension_Change, Warning,
              "VP9 frame size changed to" & Natural'Image (H.Width) & " x" & Natural'Image (H.Height));
      end if;
      if Codec.Card = null and then (not Same_Size or else Codec.Grid = null) then
         Allocate_Grids (Codec, Status);
         if Status = Out_Of_Memory then
            Add (Env.Diagnostics, Out_Of_Memory_Condition, Detail => "VP9 block state");
            return;
         elsif Status /= Ok then
            Add (Env.Diagnostics, Generic_Limit, Detail => "VP9 block state exceeds the memory budget");
            return;
         end if;
      end if;
      Codec.Sized := True;
      Codec.Last_Width := H.Width;
      Codec.Last_Height := H.Height;
      Codec.Last_Shown := H.Show_Frame;
   end Compute_Image_Size;

   procedure Read_Uncompressed_Header
     (Codec : in out VP9_Decoder; Env : in out Environment; R : in out Bit_Reader; Status : out Status_Code)
   is
      H : Frame_Header renames Codec.Header;

      function Sync_Code_Ok return Boolean is
         B0 : constant Natural := F (R, 8);
         B1 : constant Natural := F (R, 8);
         B2 : constant Natural := F (R, 8);
      begin
         return B0 = 16#49# and then B1 = 16#83# and then B2 = 16#42#;
      end Sync_Code_Ok;

      procedure Frame_Size is
      begin
         H.Width := F (R, 16) + 1;
         H.Height := F (R, 16) + 1;
      end Frame_Size;

      procedure Render_Size is
      begin
         if F (R, 1) = 1 then
            declare
               Render_Width  : constant Natural := F (R, 16) with Unreferenced;
               Render_Height : constant Natural := F (R, 16) with Unreferenced;
            begin
               null;
            end;
         end if;
      end Render_Size;

      Profile : Natural;

      --  color_config (section 6.2.2).
      procedure Read_Colour is
      begin
         H.Format.Depth := (if Profile < 2 then 8 elsif F (R, 1) = 1 then 12 else 10);
         H.Colour_Space := F (R, 3);
         if H.Colour_Space /= 7 then
            H.Colour_Range := F (R, 1);
            H.Format.Shift_X := 1;
            H.Format.Shift_Y := 1;
            if Profile mod 2 = 1 then
               H.Format.Shift_X := F (R, 1);
               H.Format.Shift_Y := F (R, 1);
               if H.Format.Shift_X = 1 and then H.Format.Shift_Y = 1 then
                  Fail (Env, Status, Codec_Bad_Bitstream, "4:2:0 in profile" & Natural'Image (Profile));
                  return;
               end if;
            end if;
         elsif Profile mod 2 = 1 then
            H.Colour_Range := 1;
            H.Format.Shift_X := 0;
            H.Format.Shift_Y := 0;
         else
            Fail (Env, Status, Codec_Bad_Bitstream, "sRGB colour space in profile" & Natural'Image (Profile));
            return;
         end if;
         if Profile mod 2 = 1 and then F (R, 1) /= 0 then
            Fail (Env, Status, Codec_Bad_Bitstream, "reserved bit after the chroma format is set");
         end if;
      end Read_Colour;
   begin
      Status := Ok;
      if F (R, 2) /= 2 then
         Fail (Env, Status, Codec_Bad_Bitstream, "frame marker is not 2");
         return;
      end if;
      Profile := F (R, 1);
      Profile := Profile + 2 * F (R, 1);
      H.Profile := Profile;
      if Profile = 3 and then F (R, 1) /= 0 then
         Fail (Env, Status, Codec_Bad_Bitstream, "reserved bit after profile 3 is set");
         return;
      end if;
      H.Show_Existing := F (R, 1) = 1;
      if H.Show_Existing then
         H.Show_Index := Slot_Index (F (R, 3));
         H.Header_Size := 0;
         H.Refresh_Flags := 0;
         H.Filter_Level := 0;
         return;
      end if;
      H.Last_Was_Key := Codec.Last_Key;
      H.Key := F (R, 1) = 0;
      if Codec.Recovering then
         if not H.Key then
            return;
         end if;
         Codec.Recovering := False;
      end if;
      Codec.Last_Key := H.Key;
      H.Show_Frame := F (R, 1) = 1;
      H.Error_Resilient := F (R, 1) = 1;
      H.Intra_Only := False;
      H.Reset_Context := 0;
      H.Allow_HP := False;
      H.Interp_Filter := 0;
      if Env.Bounds.Max_Reference_Frames < 8 then
         Fail (Env, Status, Generic_Limit, "eight reference slots exceed Max_Reference_Frames", Over_Limit);
         return;
      end if;
      if H.Key then
         if not Sync_Code_Ok then
            Fail (Env, Status, Codec_Bad_Bitstream, "missing frame sync code");
            return;
         end if;
         Read_Colour;
         if Status /= Ok then
            return;
         end if;
         H.Is_Intra := True;
         Frame_Size;
         Compute_Image_Size (Codec, Env, Status);
         if Status /= Ok then
            return;
         end if;
         Render_Size;
         H.Refresh_Flags := 255;
      else
         H.Intra_Only := (if H.Show_Frame then False else F (R, 1) = 1);
         H.Is_Intra := H.Intra_Only;
         H.Reset_Context := (if H.Error_Resilient then 0 else F (R, 2));
         if H.Intra_Only then
            if not Sync_Code_Ok then
               Fail (Env, Status, Codec_Bad_Bitstream, "missing frame sync code");
               return;
            end if;
            if Profile > 0 then
               Read_Colour;
               if Status /= Ok then
                  return;
               end if;
            else
               H.Colour_Space := 1;
               H.Colour_Range := 0;
               H.Format := (Depth => 8, Shift_X => 1, Shift_Y => 1);
            end if;
            H.Refresh_Flags := F (R, 8);
            Frame_Size;
            Compute_Image_Size (Codec, Env, Status);
            if Status /= Ok then
               return;
            end if;
            Render_Size;
         else
            H.Refresh_Flags := F (R, 8);
            for I in 1 .. 3 loop
               H.Ref_Index (I) := Slot_Index (F (R, 3));
               H.Sign_Bias (I) := F (R, 1);
            end loop;
            for I in 1 .. 3 loop
               if not Codec.Slots (H.Ref_Index (I)).Valid then
                  Fail (Env, Status, Codec_Missing_Reference,
                        "an inter frame refers to the empty slot" & Slot_Index'Image (H.Ref_Index (I)));
                  return;
               elsif Codec.Pool (Codec.Slots (H.Ref_Index (I)).Buffer).Format /= H.Format then
                  Fail (Env, Status, Codec_Bad_Bitstream,
                        "a reference frame has another bit depth or chroma format");
                  return;
               end if;
            end loop;
            --  frame_size_with_refs.
            declare
               Found : Boolean := False;
            begin
               for I in 1 .. 3 loop
                  if F (R, 1) = 1 then
                     H.Width := Codec.Pool (Codec.Slots (H.Ref_Index (I)).Buffer).Width;
                     H.Height := Codec.Pool (Codec.Slots (H.Ref_Index (I)).Buffer).Height;
                     Found := True;
                     exit;
                  end if;
               end loop;
               if not Found then
                  Frame_Size;
               end if;
               Compute_Image_Size (Codec, Env, Status);
               if Status /= Ok then
                  return;
               end if;
               Render_Size;
            end;
            --  Section 7.2.5: at least one reference must be within the scaling range.
            declare
               Usable : Boolean := False;
            begin
               for I in 1 .. 3 loop
                  declare
                     Ref : Picture renames Codec.Pool (Codec.Slots (H.Ref_Index (I)).Buffer);
                  begin
                     if 2 * H.Width >= Ref.Width and then 2 * H.Height >= Ref.Height
                       and then H.Width <= 16 * Ref.Width and then H.Height <= 16 * Ref.Height
                     then
                        Usable := True;
                     end if;
                  end;
               end loop;
               if not Usable then
                  Fail (Env, Status, Codec_Bad_Bitstream, "no reference frame has a usable size");
                  return;
               end if;
            end;
            H.Allow_HP := F (R, 1) = 1;
            if F (R, 1) = 1 then
               H.Interp_Filter := Switchable;
            else
               declare
                  --  literal_to_type: EIGHTTAP_SMOOTH, EIGHTTAP, EIGHTTAP_SHARP, BILINEAR.
                  Literal_To_Type : constant array (0 .. 3) of Natural := [1, 0, 2, 3];
               begin
                  H.Interp_Filter := Literal_To_Type (F (R, 2));
               end;
            end if;
         end if;
      end if;

      if H.Error_Resilient then
         H.Refresh_Context := False;
         H.Parallel_Mode := True;
      else
         H.Refresh_Context := F (R, 1) = 1;
         H.Parallel_Mode := F (R, 1) = 1;
      end if;
      H.Context_Index := F (R, 2);
      H.Coded_Context := H.Context_Index;
      if H.Is_Intra or else H.Error_Resilient then
         Setup_Past_Independence (Codec);
         if H.Key or else H.Error_Resilient or else H.Reset_Context = 3 then
            Codec.Saved := [others => Codec.Probs];
         elsif H.Reset_Context = 2 then
            Codec.Saved (H.Context_Index) := Codec.Probs;
         end if;
         H.Context_Index := 0;
      end if;

      --  loop_filter_params.
      H.Filter_Level := F (R, 6);
      H.Sharpness := F (R, 3);
      Codec.Delta_Enabled := F (R, 1) = 1;
      H.Ref_Update := 0;
      H.Mode_Update := 0;
      H.Delta_Update := Codec.Delta_Enabled and then F (R, 1) = 1;
      if H.Delta_Update then
         for I in Ref_Deltas'Range loop
            if F (R, 1) = 1 then
               H.Ref_Update := H.Ref_Update + 2 ** (I - Ref_Deltas'First);
               Codec.Ref_Delta (I) := S (R, 6);
            end if;
         end loop;
         for I in Mode_Deltas'Range loop
            if F (R, 1) = 1 then
               H.Mode_Update := H.Mode_Update + 2 ** (I - Mode_Deltas'First);
               Codec.Mode_Delta (I) := S (R, 6);
            end if;
         end loop;
      end if;

      --  quantization_params.
      H.Base_Q := F (R, 8);
      H.Delta_Y_DC := (if F (R, 1) = 1 then S (R, 4) else 0);
      H.Delta_UV_DC := (if F (R, 1) = 1 then S (R, 4) else 0);
      H.Delta_UV_AC := (if F (R, 1) = 1 then S (R, 4) else 0);
      H.Lossless := H.Base_Q = 0 and then H.Delta_Y_DC = 0 and then H.Delta_UV_DC = 0 and then H.Delta_UV_AC = 0;

      --  segmentation_params.
      Codec.Seg_Enabled := F (R, 1) = 1;
      H.Seg_Update_Data := False;
      if Codec.Seg_Enabled then
         Codec.Seg_Update_Map := F (R, 1) = 1;
         if Codec.Seg_Update_Map then
            for I in Tree_Probs'Range loop
               Codec.Seg_Tree (I) := (if F (R, 1) = 1 then F (R, 8) else 255);
            end loop;
            Codec.Seg_Temporal := F (R, 1) = 1;
            for I in Pred_Probs'Range loop
               Codec.Seg_Pred (I) := (if Codec.Seg_Temporal and then F (R, 1) = 1 then F (R, 8) else 255);
            end loop;
         end if;
         H.Seg_Update_Data := F (R, 1) = 1;
         if H.Seg_Update_Data then
            Codec.Seg_Abs := F (R, 1) = 1;
            for I in Feature_Flags'Range (1) loop
               for J in Feature_Flags'Range (2) loop
                  declare
                     Bits   : constant array (0 .. 3) of Natural := [8, 6, 2, 0];
                     Signed : constant array (0 .. 3) of Boolean := [True, True, False, False];
                     Value  : Integer := 0;
                  begin
                     Codec.Feature_On (I, J) := F (R, 1) = 1;
                     if Codec.Feature_On (I, J) then
                        Value := F (R, Bits (J));
                        if Signed (J) and then F (R, 1) = 1 then
                           Value := -Value;
                        end if;
                     end if;
                     Codec.Feature_Data (I, J) := Value;
                  end;
               end loop;
            end loop;
         end if;
      else
         Codec.Seg_Update_Map := False;
         Codec.Seg_Temporal := False;
      end if;

      --  tile_info.
      declare
         Min_Log2 : Natural := 0;
         Max_Log2 : Natural := 1;
      begin
         while 64 * 2 ** Min_Log2 < H.SB_Cols loop
            Min_Log2 := Min_Log2 + 1;
         end loop;
         while H.SB_Cols / 2 ** Max_Log2 >= 4 loop
            Max_Log2 := Max_Log2 + 1;
         end loop;
         Max_Log2 := Max_Log2 - 1;
         H.Tile_Cols_Log2 := Min_Log2;
         while H.Tile_Cols_Log2 < Max_Log2 loop
            exit when F (R, 1) = 0;
            H.Tile_Cols_Log2 := H.Tile_Cols_Log2 + 1;
         end loop;
         H.Tile_Rows_Log2 := F (R, 1);
         if H.Tile_Rows_Log2 = 1 then
            H.Tile_Rows_Log2 := H.Tile_Rows_Log2 + F (R, 1);
         end if;
         if H.Tile_Cols_Log2 > 6 then
            Fail (Env, Status, Codec_Bad_Bitstream, "more than 64 tile columns");
            return;
         end if;
      end;
      H.Header_Size := F (R, 16);
      if R.Overrun then
         Fail (Env, Status, Codec_Bad_Bitstream, "uncompressed header runs past the frame");
      end if;
   end Read_Uncompressed_Header;

   ---------------------------------------------------------------------------------------------------------------
   --  Compressed header (section 6.3).

   function Inv_Recenter_Nonneg (V, M : Integer) return Integer is
     (if V > 2 * M then V elsif V mod 2 = 1 then M - (V + 1) / 2 else M + V / 2);

   function Diff_Update_Prob (D : in out Bool_Decoder; P : Prob) return Prob is
      Delta_Prob : Natural;
   begin
      if not Read_Bool (D, 252) then
         return P;
      end if;
      if Read_Literal (D, 1) = 0 then
         Delta_Prob := Read_Literal (D, 4);
      elsif Read_Literal (D, 1) = 0 then
         Delta_Prob := Read_Literal (D, 4) + 16;
      elsif Read_Literal (D, 1) = 0 then
         Delta_Prob := Read_Literal (D, 5) + 32;
      else
         Delta_Prob := Read_Literal (D, 7);
         if Delta_Prob >= 65 then
            Delta_Prob := 2 * Delta_Prob - 1 + Read_Literal (D, 1);
         else
            Delta_Prob := Delta_Prob + 64;
         end if;
      end if;
      declare
         V : constant Integer := Inv_Map_Table (Delta_Prob);
         M : constant Integer := P - 1;
      begin
         if 2 * M <= 255 then
            return 1 + Inv_Recenter_Nonneg (V, M);
         else
            return 255 - Inv_Recenter_Nonneg (V, 254 - M);
         end if;
      end;
   end Diff_Update_Prob;

   function Update_MV_Prob (D : in out Bool_Decoder; P : Prob) return Prob is
     (if Read_Bool (D, 252) then 2 * Read_Literal (D, 7) + 1 else P);

   procedure Read_Compressed_Header (Codec : in out VP9_Decoder; D : in out Bool_Decoder) is
      H : Frame_Header renames Codec.Header;
      P : Prob_Context renames Codec.Probs;
   begin
      if H.Lossless then
         H.Tx_Mode := 0;
      else
         H.Tx_Mode := Read_Literal (D, 2);
         if H.Tx_Mode = 3 then
            H.Tx_Mode := H.Tx_Mode + Read_Literal (D, 1);
         end if;
      end if;
      if H.Tx_Mode = Tx_Mode_Select then
         for Max_Tx in 1 .. 3 loop
            for I in 0 .. 1 loop
               for J in 0 .. Max_Tx - 1 loop
                  P.Tx (Max_Tx, I, J) := Diff_Update_Prob (D, P.Tx (Max_Tx, I, J));
               end loop;
            end loop;
         end loop;
      end if;
      for Tx in 0 .. Tx_Mode_To_Biggest_Tx_Size (H.Tx_Mode) loop
         if Read_Literal (D, 1) = 1 then
            for I in 0 .. 1 loop
               for J in 0 .. 1 loop
                  for K in 0 .. 5 loop
                     for L in 0 .. (if K = 0 then 2 else 5) loop
                        for M in 0 .. 2 loop
                           P.Coef (Tx, I, J, K, L, M) := Diff_Update_Prob (D, P.Coef (Tx, I, J, K, L, M));
                        end loop;
                     end loop;
                  end loop;
               end loop;
            end loop;
         end if;
      end loop;
      for I in P.Skip'Range loop
         P.Skip (I) := Diff_Update_Prob (D, P.Skip (I));
      end loop;
      H.Reference_Mode := Single_Reference;
      if H.Is_Intra then
         return;
      end if;
      for I in P.Inter_Mode'Range (1) loop
         for J in P.Inter_Mode'Range (2) loop
            P.Inter_Mode (I, J) := Diff_Update_Prob (D, P.Inter_Mode (I, J));
         end loop;
      end loop;
      if H.Interp_Filter = Switchable then
         for I in P.Interp_Filter'Range (1) loop
            for J in P.Interp_Filter'Range (2) loop
               P.Interp_Filter (I, J) := Diff_Update_Prob (D, P.Interp_Filter (I, J));
            end loop;
         end loop;
      end if;
      for I in P.Is_Inter'Range loop
         P.Is_Inter (I) := Diff_Update_Prob (D, P.Is_Inter (I));
      end loop;
      --  frame_reference_mode.
      if H.Sign_Bias (2) /= H.Sign_Bias (1) or else H.Sign_Bias (3) /= H.Sign_Bias (1) then
         if Read_Literal (D, 1) = 1 then
            H.Reference_Mode := (if Read_Literal (D, 1) = 0 then Compound_Reference else Reference_Mode_Select);
            --  setup_compound_reference_mode.
            if H.Sign_Bias (Last_Frame) = H.Sign_Bias (Golden_Frame) then
               H.Comp_Fixed_Ref := Altref_Frame;
               H.Comp_Var_Ref := [Last_Frame, Golden_Frame];
            elsif H.Sign_Bias (Last_Frame) = H.Sign_Bias (Altref_Frame) then
               H.Comp_Fixed_Ref := Golden_Frame;
               H.Comp_Var_Ref := [Last_Frame, Altref_Frame];
            else
               H.Comp_Fixed_Ref := Last_Frame;
               H.Comp_Var_Ref := [Golden_Frame, Altref_Frame];
            end if;
         end if;
      end if;
      if H.Reference_Mode = Reference_Mode_Select then
         for I in P.Comp_Mode'Range loop
            P.Comp_Mode (I) := Diff_Update_Prob (D, P.Comp_Mode (I));
         end loop;
      end if;
      if H.Reference_Mode /= Compound_Reference then
         for I in P.Single_Ref'Range (1) loop
            P.Single_Ref (I, 0) := Diff_Update_Prob (D, P.Single_Ref (I, 0));
            P.Single_Ref (I, 1) := Diff_Update_Prob (D, P.Single_Ref (I, 1));
         end loop;
      end if;
      if H.Reference_Mode /= Single_Reference then
         for I in P.Comp_Ref'Range loop
            P.Comp_Ref (I) := Diff_Update_Prob (D, P.Comp_Ref (I));
         end loop;
      end if;
      for I in P.Y_Mode'Range (1) loop
         for J in P.Y_Mode'Range (2) loop
            P.Y_Mode (I, J) := Diff_Update_Prob (D, P.Y_Mode (I, J));
         end loop;
      end loop;
      for I in P.Partition'Range (1) loop
         for J in P.Partition'Range (2) loop
            P.Partition (I, J) := Diff_Update_Prob (D, P.Partition (I, J));
         end loop;
      end loop;
      --  mv_probs.
      for J in P.MV_Joint'Range loop
         P.MV_Joint (J) := Update_MV_Prob (D, P.MV_Joint (J));
      end loop;
      for I in 0 .. 1 loop
         P.MV_Sign (I) := Update_MV_Prob (D, P.MV_Sign (I));
         for J in P.MV_Class'Range (2) loop
            P.MV_Class (I, J) := Update_MV_Prob (D, P.MV_Class (I, J));
         end loop;
         P.MV_Class0_Bit (I) := Update_MV_Prob (D, P.MV_Class0_Bit (I));
         for J in P.MV_Bits'Range (2) loop
            P.MV_Bits (I, J) := Update_MV_Prob (D, P.MV_Bits (I, J));
         end loop;
      end loop;
      for I in 0 .. 1 loop
         for J in 0 .. 1 loop
            for K in 0 .. 2 loop
               P.MV_Class0_Fr (I, J, K) := Update_MV_Prob (D, P.MV_Class0_Fr (I, J, K));
            end loop;
         end loop;
         for K in 0 .. 2 loop
            P.MV_Fr (I, K) := Update_MV_Prob (D, P.MV_Fr (I, K));
         end loop;
      end loop;
      if H.Allow_HP then
         for I in 0 .. 1 loop
            P.MV_Class0_Hp (I) := Update_MV_Prob (D, P.MV_Class0_Hp (I));
            P.MV_Hp (I) := Update_MV_Prob (D, P.MV_Hp (I));
         end loop;
      end if;
   end Read_Compressed_Header;

   ---------------------------------------------------------------------------------------------------------------
   --  Frame contexts (section 7.1.2).

   --  load_probs: everything but the transform size and skip probabilities.
   procedure Load_Probs (Codec : in out VP9_Decoder; Index : Natural) is
      Tx   : constant Default_Tx_Probs_Table := Codec.Probs.Tx;
      Skip : constant Default_Skip_Prob_Table := Codec.Probs.Skip;
   begin
      Codec.Probs := Codec.Saved (Index);
      Codec.Probs.Tx := Tx;
      Codec.Probs.Skip := Skip;
   end Load_Probs;

   --  load_probs2: the transform size and skip probabilities.
   procedure Load_Probs2 (Codec : in out VP9_Decoder; Index : Natural) is
   begin
      Codec.Probs.Tx := Codec.Saved (Index).Tx;
      Codec.Probs.Skip := Codec.Saved (Index).Skip;
   end Load_Probs2;

   --  adapt_coef_probs (section 8.4.3).
   procedure Adapt_Coef_Probs (Codec : in out VP9_Decoder) is
      H      : Frame_Header renames Codec.Header;
      Factor : constant Natural := (if not H.Is_Intra and then H.Last_Was_Key then 128 else 112);
   begin
      for T in 0 .. 3 loop
         for I in 0 .. 1 loop
            for J in 0 .. 1 loop
               for K in 0 .. 5 loop
                  for L in 0 .. (if K = 0 then 2 else 5) loop
                     declare
                        Probs  : Prob_List (0 .. 2);
                        Tokens : Count_List (0 .. 2);
                        More   : Count_List (0 .. 1);
                        Total  : Natural_64 with Unreferenced;
                     begin
                        for M in 0 .. 2 loop
                           Probs (M) := Codec.Probs.Coef (T, I, J, K, L, M);
                           Tokens (M) := Codec.Counts.Token (T, I, J, K, L, M);
                        end loop;
                        More := [Codec.Counts.More_Coefs (T, I, J, K, L, 0),
                                 Codec.Counts.More_Coefs (T, I, J, K, L, 1)];
                        Total := Merge_Probs (Small_Token_Tree, 2, Probs, Tokens, 24, Factor);
                        Total := Merge_Probs (Binary_Tree, 0, Probs, More, 24, Factor);
                        for M in 0 .. 2 loop
                           Codec.Probs.Coef (T, I, J, K, L, M) := Probs (M);
                        end loop;
                     end;
                  end loop;
               end loop;
            end loop;
         end loop;
      end loop;
   end Adapt_Coef_Probs;

   --  adapt_noncoef_probs (section 8.4.4).
   procedure Adapt_Noncoef_Probs (Codec : in out VP9_Decoder) is
      H : Frame_Header renames Codec.Header;
      P : Prob_Context renames Codec.Probs;
      C : Symbol_Counts renames Codec.Counts;
   begin
      for I in P.Is_Inter'Range loop
         P.Is_Inter (I) := Adapt_Prob (P.Is_Inter (I), C.Is_Inter (I, 0), C.Is_Inter (I, 1));
      end loop;
      for I in P.Comp_Mode'Range loop
         P.Comp_Mode (I) := Adapt_Prob (P.Comp_Mode (I), C.Comp_Mode (I, 0), C.Comp_Mode (I, 1));
      end loop;
      for I in P.Comp_Ref'Range loop
         P.Comp_Ref (I) := Adapt_Prob (P.Comp_Ref (I), C.Comp_Ref (I, 0), C.Comp_Ref (I, 1));
      end loop;
      for I in P.Single_Ref'Range (1) loop
         for J in 0 .. 1 loop
            P.Single_Ref (I, J) := Adapt_Prob (P.Single_Ref (I, J), C.Single_Ref (I, J, 0), C.Single_Ref (I, J, 1));
         end loop;
      end loop;
      for I in P.Inter_Mode'Range (1) loop
         declare
            Probs  : Prob_List (0 .. 2) := [P.Inter_Mode (I, 0), P.Inter_Mode (I, 1), P.Inter_Mode (I, 2)];
            Counts : constant Count_List (0 .. 3) :=
              [C.Inter_Mode (I, 0), C.Inter_Mode (I, 1), C.Inter_Mode (I, 2), C.Inter_Mode (I, 3)];
         begin
            Adapt_Probs (Inter_Mode_Tree, Probs, Counts);
            for J in 0 .. 2 loop
               P.Inter_Mode (I, J) := Probs (J);
            end loop;
         end;
      end loop;
      for I in P.Y_Mode'Range (1) loop
         declare
            Probs  : Prob_List (0 .. 8);
            Counts : Count_List (0 .. 9);
         begin
            for J in 0 .. 8 loop
               Probs (J) := P.Y_Mode (I, J);
            end loop;
            for J in 0 .. 9 loop
               Counts (J) := C.Intra_Mode (I, J);
            end loop;
            Adapt_Probs (Intra_Mode_Tree, Probs, Counts);
            for J in 0 .. 8 loop
               P.Y_Mode (I, J) := Probs (J);
            end loop;
         end;
      end loop;
      for I in P.UV_Mode'Range (1) loop
         declare
            Probs  : Prob_List (0 .. 8);
            Counts : Count_List (0 .. 9);
         begin
            for J in 0 .. 8 loop
               Probs (J) := P.UV_Mode (I, J);
            end loop;
            for J in 0 .. 9 loop
               Counts (J) := C.UV_Mode (I, J);
            end loop;
            Adapt_Probs (Intra_Mode_Tree, Probs, Counts);
            for J in 0 .. 8 loop
               P.UV_Mode (I, J) := Probs (J);
            end loop;
         end;
      end loop;
      for I in P.Partition'Range (1) loop
         declare
            Probs  : Prob_List (0 .. 2) := [P.Partition (I, 0), P.Partition (I, 1), P.Partition (I, 2)];
            Counts : constant Count_List (0 .. 3) :=
              [C.Partition (I, 0), C.Partition (I, 1), C.Partition (I, 2), C.Partition (I, 3)];
         begin
            Adapt_Probs (Partition_Tree, Probs, Counts);
            for J in 0 .. 2 loop
               P.Partition (I, J) := Probs (J);
            end loop;
         end;
      end loop;
      for I in P.Skip'Range loop
         P.Skip (I) := Adapt_Prob (P.Skip (I), C.Skip (I, 0), C.Skip (I, 1));
      end loop;
      if H.Interp_Filter = Switchable then
         for I in P.Interp_Filter'Range (1) loop
            declare
               Probs  : Prob_List (0 .. 1) := [P.Interp_Filter (I, 0), P.Interp_Filter (I, 1)];
               Counts : constant Count_List (0 .. 2) :=
                 [C.Interp_Filter (I, 0), C.Interp_Filter (I, 1), C.Interp_Filter (I, 2)];
            begin
               Adapt_Probs (Interp_Filter_Tree, Probs, Counts);
               P.Interp_Filter (I, 0) := Probs (0);
               P.Interp_Filter (I, 1) := Probs (1);
            end;
         end loop;
      end if;
      if H.Tx_Mode = Tx_Mode_Select then
         for I in 0 .. 1 loop
            declare
               P8  : Prob_List (0 .. 0) := [P.Tx (1, I, 0)];
               P16 : Prob_List (0 .. 1) := [P.Tx (2, I, 0), P.Tx (2, I, 1)];
               P32 : Prob_List (0 .. 2) := [P.Tx (3, I, 0), P.Tx (3, I, 1), P.Tx (3, I, 2)];
            begin
               Adapt_Probs (Tx_Size_8_Tree, P8, [C.Tx_Size (1, I, 0), C.Tx_Size (1, I, 1)]);
               Adapt_Probs (Tx_Size_16_Tree, P16, [C.Tx_Size (2, I, 0), C.Tx_Size (2, I, 1), C.Tx_Size (2, I, 2)]);
               Adapt_Probs (Tx_Size_32_Tree, P32,
                            [C.Tx_Size (3, I, 0), C.Tx_Size (3, I, 1), C.Tx_Size (3, I, 2), C.Tx_Size (3, I, 3)]);
               P.Tx (1, I, 0) := P8 (0);
               P.Tx (2, I, 0) := P16 (0);
               P.Tx (2, I, 1) := P16 (1);
               for J in 0 .. 2 loop
                  P.Tx (3, I, J) := P32 (J);
               end loop;
            end;
         end loop;
      end if;
      declare
         Probs : Prob_List (0 .. 2) := [P.MV_Joint (0), P.MV_Joint (1), P.MV_Joint (2)];
      begin
         Adapt_Probs (MV_Joint_Tree, Probs, [C.MV_Joint (0), C.MV_Joint (1), C.MV_Joint (2), C.MV_Joint (3)]);
         for J in 0 .. 2 loop
            P.MV_Joint (J) := Probs (J);
         end loop;
      end;
      for I in 0 .. 1 loop
         P.MV_Sign (I) := Adapt_Prob (P.MV_Sign (I), C.MV_Sign (I, 0), C.MV_Sign (I, 1));
         declare
            Probs  : Prob_List (0 .. 9);
            Counts : Count_List (0 .. 10);
         begin
            for J in 0 .. 9 loop
               Probs (J) := P.MV_Class (I, J);
            end loop;
            for J in 0 .. 10 loop
               Counts (J) := C.MV_Class (I, J);
            end loop;
            Adapt_Probs (MV_Class_Tree, Probs, Counts);
            for J in 0 .. 9 loop
               P.MV_Class (I, J) := Probs (J);
            end loop;
         end;
         P.MV_Class0_Bit (I) := Adapt_Prob (P.MV_Class0_Bit (I), C.MV_Class0_Bit (I, 0), C.MV_Class0_Bit (I, 1));
         for J in 0 .. 9 loop
            P.MV_Bits (I, J) := Adapt_Prob (P.MV_Bits (I, J), C.MV_Bits (I, J, 0), C.MV_Bits (I, J, 1));
         end loop;
         for J in 0 .. 1 loop
            declare
               Probs : Prob_List (0 .. 2) := [P.MV_Class0_Fr (I, J, 0), P.MV_Class0_Fr (I, J, 1),
                                              P.MV_Class0_Fr (I, J, 2)];
            begin
               Adapt_Probs (MV_Fr_Tree, Probs, [C.MV_Class0_Fr (I, J, 0), C.MV_Class0_Fr (I, J, 1),
                                                C.MV_Class0_Fr (I, J, 2), C.MV_Class0_Fr (I, J, 3)]);
               for K in 0 .. 2 loop
                  P.MV_Class0_Fr (I, J, K) := Probs (K);
               end loop;
            end;
         end loop;
         declare
            Probs : Prob_List (0 .. 2) := [P.MV_Fr (I, 0), P.MV_Fr (I, 1), P.MV_Fr (I, 2)];
         begin
            Adapt_Probs (MV_Fr_Tree, Probs, [C.MV_Fr (I, 0), C.MV_Fr (I, 1), C.MV_Fr (I, 2), C.MV_Fr (I, 3)]);
            for K in 0 .. 2 loop
               P.MV_Fr (I, K) := Probs (K);
            end loop;
         end;
         if H.Allow_HP then
            P.MV_Class0_Hp (I) := Adapt_Prob (P.MV_Class0_Hp (I), C.MV_Class0_Hp (I, 0), C.MV_Class0_Hp (I, 1));
            P.MV_Hp (I) := Adapt_Prob (P.MV_Hp (I), C.MV_Hp (I, 0), C.MV_Hp (I, 1));
         end if;
      end loop;
   end Adapt_Noncoef_Probs;

   ---------------------------------------------------------------------------------------------------------------
   --  Tile decoding (section 6.4 and the prediction and reconstruction of section 8.5 and 8.6) and the loop
   --  filter (section 8.8) live in subunits.

   --  Add the symbol counts of one tile context to the frame's (section 8.4.2: counts are sums over every
   --  tile, so the order of the parts does not matter).
   procedure Add_Counts (Into : in out Symbol_Counts; From : Symbol_Counts) is
   begin
      for I in Into.Intra_Mode'Range (1) loop
         for J in Into.Intra_Mode'Range (2) loop
            Into.Intra_Mode (I, J) := Into.Intra_Mode (I, J) + From.Intra_Mode (I, J);
         end loop;
      end loop;
      for I in Into.UV_Mode'Range (1) loop
         for J in Into.UV_Mode'Range (2) loop
            Into.UV_Mode (I, J) := Into.UV_Mode (I, J) + From.UV_Mode (I, J);
         end loop;
      end loop;
      for I in Into.Partition'Range (1) loop
         for J in Into.Partition'Range (2) loop
            Into.Partition (I, J) := Into.Partition (I, J) + From.Partition (I, J);
         end loop;
      end loop;
      for I in Into.Interp_Filter'Range (1) loop
         for J in Into.Interp_Filter'Range (2) loop
            Into.Interp_Filter (I, J) := Into.Interp_Filter (I, J) + From.Interp_Filter (I, J);
         end loop;
      end loop;
      for I in Into.Inter_Mode'Range (1) loop
         for J in Into.Inter_Mode'Range (2) loop
            Into.Inter_Mode (I, J) := Into.Inter_Mode (I, J) + From.Inter_Mode (I, J);
         end loop;
      end loop;
      for I in Into.Tx_Size'Range (1) loop
         for J in Into.Tx_Size'Range (2) loop
            for K in Into.Tx_Size'Range (3) loop
               Into.Tx_Size (I, J, K) := Into.Tx_Size (I, J, K) + From.Tx_Size (I, J, K);
            end loop;
         end loop;
      end loop;
      for I in Into.Is_Inter'Range (1) loop
         for J in Into.Is_Inter'Range (2) loop
            Into.Is_Inter (I, J) := Into.Is_Inter (I, J) + From.Is_Inter (I, J);
         end loop;
      end loop;
      for I in Into.Comp_Mode'Range (1) loop
         for J in Into.Comp_Mode'Range (2) loop
            Into.Comp_Mode (I, J) := Into.Comp_Mode (I, J) + From.Comp_Mode (I, J);
         end loop;
      end loop;
      for I in Into.Single_Ref'Range (1) loop
         for J in Into.Single_Ref'Range (2) loop
            for K in Into.Single_Ref'Range (3) loop
               Into.Single_Ref (I, J, K) := Into.Single_Ref (I, J, K) + From.Single_Ref (I, J, K);
            end loop;
         end loop;
      end loop;
      for I in Into.Comp_Ref'Range (1) loop
         for J in Into.Comp_Ref'Range (2) loop
            Into.Comp_Ref (I, J) := Into.Comp_Ref (I, J) + From.Comp_Ref (I, J);
         end loop;
      end loop;
      for I in Into.Skip'Range (1) loop
         for J in Into.Skip'Range (2) loop
            Into.Skip (I, J) := Into.Skip (I, J) + From.Skip (I, J);
         end loop;
      end loop;
      for I in Into.MV_Joint'Range loop
         Into.MV_Joint (I) := Into.MV_Joint (I) + From.MV_Joint (I);
      end loop;
      for I in Into.MV_Sign'Range (1) loop
         for J in Into.MV_Sign'Range (2) loop
            Into.MV_Sign (I, J) := Into.MV_Sign (I, J) + From.MV_Sign (I, J);
         end loop;
      end loop;
      for I in Into.MV_Class'Range (1) loop
         for J in Into.MV_Class'Range (2) loop
            Into.MV_Class (I, J) := Into.MV_Class (I, J) + From.MV_Class (I, J);
         end loop;
      end loop;
      for I in Into.MV_Class0_Bit'Range (1) loop
         for J in Into.MV_Class0_Bit'Range (2) loop
            Into.MV_Class0_Bit (I, J) := Into.MV_Class0_Bit (I, J) + From.MV_Class0_Bit (I, J);
         end loop;
      end loop;
      for I in Into.MV_Class0_Fr'Range (1) loop
         for J in Into.MV_Class0_Fr'Range (2) loop
            for K in Into.MV_Class0_Fr'Range (3) loop
               Into.MV_Class0_Fr (I, J, K) := Into.MV_Class0_Fr (I, J, K) + From.MV_Class0_Fr (I, J, K);
            end loop;
         end loop;
      end loop;
      for I in Into.MV_Class0_Hp'Range (1) loop
         for J in Into.MV_Class0_Hp'Range (2) loop
            Into.MV_Class0_Hp (I, J) := Into.MV_Class0_Hp (I, J) + From.MV_Class0_Hp (I, J);
         end loop;
      end loop;
      for I in Into.MV_Bits'Range (1) loop
         for J in Into.MV_Bits'Range (2) loop
            for K in Into.MV_Bits'Range (3) loop
               Into.MV_Bits (I, J, K) := Into.MV_Bits (I, J, K) + From.MV_Bits (I, J, K);
            end loop;
         end loop;
      end loop;
      for I in Into.MV_Fr'Range (1) loop
         for J in Into.MV_Fr'Range (2) loop
            Into.MV_Fr (I, J) := Into.MV_Fr (I, J) + From.MV_Fr (I, J);
         end loop;
      end loop;
      for I in Into.MV_Hp'Range (1) loop
         for J in Into.MV_Hp'Range (2) loop
            Into.MV_Hp (I, J) := Into.MV_Hp (I, J) + From.MV_Hp (I, J);
         end loop;
      end loop;
      for I in Into.Token'Range (1) loop
         for J in Into.Token'Range (2) loop
            for K in Into.Token'Range (3) loop
               for L in Into.Token'Range (4) loop
                  for M in Into.Token'Range (5) loop
                     for N in Into.Token'Range (6) loop
                        Into.Token (I, J, K, L, M, N) := Into.Token (I, J, K, L, M, N) + From.Token (I, J, K, L, M, N);
                     end loop;
                  end loop;
               end loop;
            end loop;
         end loop;
      end loop;
      for I in Into.More_Coefs'Range (1) loop
         for J in Into.More_Coefs'Range (2) loop
            for K in Into.More_Coefs'Range (3) loop
               for L in Into.More_Coefs'Range (4) loop
                  for M in Into.More_Coefs'Range (5) loop
                     for N in Into.More_Coefs'Range (6) loop
                        Into.More_Coefs (I, J, K, L, M, N) :=
                          Into.More_Coefs (I, J, K, L, M, N) + From.More_Coefs (I, J, K, L, M, N);
                     end loop;
                  end loop;
               end loop;
            end loop;
         end loop;
      end loop;
   end Add_Counts;

   subtype Tile_Detail is String (1 .. 80);

   --  The mode info rows and columns of one tile.
   --  @field Row_Start The first row.
   --  @field Row_End One past the last row.
   --  @field Col_Start The first column.
   --  @field Col_End One past the last column.
   type Tile_Area is record
      Row_Start, Row_End, Col_Start, Col_End : Natural := 0;
   end record;

   --  How one tile ended: a bitstream error with its detail, or not.
   --  @field Failed Whether the tile was not decoded completely.
   --  @field Length The detail's length.
   --  @field Detail The detail.
   type Tile_Result is record
      Failed : Boolean := False;
      Length : Natural := 0;
      Detail : Tile_Detail := [others => ' '];
   end record;

   --  The transform size of the chroma planes of a block (get_uv_tx_size of section 6.4.22): the largest one up to
   --  the luma size that fits the block there. Worked out from the sides, since some 4:2:2 and 4:4:0 blocks have
   --  a shape that is no block size.
   function Chroma_Tx_Size (MI_Size, Tx_Size : Natural; Format : Sample_Format) return Natural is
      Side : Positive;
      Fits : Natural := Tx_4x4;
   begin
      if MI_Size >= Block_8x8 then
         Side := Natural'Min (Num_4x4_Blocks_Wide_Lookup (MI_Size) / 2 ** Format.Shift_X,
                              Num_4x4_Blocks_High_Lookup (MI_Size) / 2 ** Format.Shift_Y);
         while Fits < Tx_Size and then 2 ** (Fits + 1) <= Side loop
            Fits := Fits + 1;
         end loop;
      end if;
      return Fits;
   end Chroma_Tx_Size;

   function Pixels_Of (Item : Plane) return Pixel_Access is (Item.Data);
   function Deep_Of (Item : Plane) return Deep_Access is (Item.Deep);

   --  Decode one tile (section 6.4.2 decode_tile, with the prediction and reconstruction of sections 8.5 and
   --  8.6) with the left contexts and counts of Tile. It writes only the tile's columns of the above contexts,
   --  the mode grid and the current picture, and reads other shared state only.
   --  Row_Done is called after every superblock row with the number of the frame's rows then decoded there.
   --  Rows of three tables.
   function Key_Mode_Row (Above_Mode, Left_Mode : Natural) return Prob_List is
     [for J in 0 .. 8 => Kf_Y_Mode_Probs (Above_Mode, Left_Mode, J)];
   function Key_UV_Mode_Row (Y_Mode : Natural) return Prob_List is [for J in 0 .. 8 => Kf_Uv_Mode_Probs (Y_Mode, J)];
   function Filter_Taps (Filter, Phase : Natural) return Sample_Filters.Tap_Set is
     [for T in Sample_Filters.Tap_Set'Range => Sample_Filters.Tap (Subpel_Filters (Filter, Phase, T))];

   --  Sample is the type of the picture's samples, and Samples_Of gives those of a plane.
   generic
      type Sample is mod <>;
      type Sample_Array is array (Natural range <>) of Sample;
      type Sample_Access is access Sample_Array;
      with function Samples_Of (Item : Plane) return Sample_Access;
      with procedure Interpolate
        (Source : Sample_Array;
         From   : Natural;
         Step   : Positive;
         Taps   : Sample_Filters.Tap_Set;
         Depth  : Positive;
         Width  : Positive;
         Rows   : Positive;
         Result : in out Sample_Array);
      with procedure Average (A, B : Sample_Array; Width, Rows : Positive; Result : in out Sample_Array);
      with procedure Add_Inverse
        (Coefficients : in out VP9_Transforms.Block;
         Log2         : VP9_Transforms.Log2_Size;
         Kind         : VP9_Transforms.Transform_Type;
         Lossless     : Boolean;
         Rows         : Positive;
         Pixels       : in out Sample_Array;
         First        : Natural;
         Stride       : Positive;
         Depth        : Positive);
   procedure Decode_Tile_Of
     (Codec    : in out VP9_Decoder;
      Tile     : in out Tile_Context;
      Data     : Buffers.Byte_Array_Access;
      First    : Byte_Offset;
      Size     : Byte_Count;
      Area     : Tile_Area;
      Row_Done : not null access procedure (Rows : Natural);
      Result   : out Tile_Result);
   procedure Decode_Tile_Of
     (Codec    : in out VP9_Decoder;
      Tile     : in out Tile_Context;
      Data     : Buffers.Byte_Array_Access;
      First    : Byte_Offset;
      Size     : Byte_Count;
      Area     : Tile_Area;
      Row_Done : not null access procedure (Rows : Natural);
      Result   : out Tile_Result) is separate;

   procedure Add_Pixel_Inverse
     (Coefficients : in out VP9_Transforms.Block;
      Log2         : VP9_Transforms.Log2_Size;
      Kind         : VP9_Transforms.Transform_Type;
      Lossless     : Boolean;
      Rows         : Positive;
      Pixels       : in out Pixel_Array;
      First        : Natural;
      Stride       : Positive;
      Depth        : Positive)
   with Inline
   is
      pragma Unreferenced (Depth);
   begin
      VP9_Transforms.Add_Inverse_2D (Coefficients, Log2, Kind, Lossless, Rows, Pixels, First, Stride);
   end Add_Pixel_Inverse;

   procedure Decode_Pixel_Tile is new Decode_Tile_Of
     (Interfaces.Unsigned_8, Pixel_Array, Pixel_Access, Pixels_Of, VP9_Samples.Filter, VP9_Samples.Average,
      Add_Pixel_Inverse);
   procedure Decode_Deep_Tile is new Decode_Tile_Of
     (Interfaces.Unsigned_16, Deep_Array, Deep_Access, Deep_Of, VP9_Samples.Filter, VP9_Samples.Average,
      VP9_Transforms.Add_Inverse_2D);

   procedure Decode_Tile
     (Codec    : in out VP9_Decoder;
      Tile     : in out Tile_Context;
      Data     : Buffers.Byte_Array_Access;
      First    : Byte_Offset;
      Size     : Byte_Count;
      Area     : Tile_Area;
      Row_Done : not null access procedure (Rows : Natural);
      Result   : out Tile_Result) is
   begin
      if Codec.Header.Format.Depth > 8 then
         Decode_Deep_Tile (Codec, Tile, Data, First, Size, Area, Row_Done, Result);
      else
         Decode_Pixel_Tile (Codec, Tile, Data, First, Size, Area, Row_Done, Result);
      end if;
   end Decode_Tile;

   function Tile_Offset (Tile : Natural; MIs : Natural; Log2 : Natural) return Natural is
     (Natural'Min (((Tile * ((MIs + 7) / 8)) / 2 ** Log2) * 8, MIs));

   --  The loop filter (section 8.8).
   package Loop_Filter is

      Max_Loop_Filter : constant := 63;

      --  The filter level by segment, reference frame and mode type.
      type Level_Table is array (0 .. 7, 0 .. 3, 0 .. 1) of Natural range 0 .. Max_Loop_Filter;

      --  The levels of the current frame (section 8.8.1).
      --  @param Codec The decoder, with the frame's headers read.
      --  @return The table.
      function Levels (Codec : VP9_Decoder) return Level_Table;

      --  Filter one superblock of the current picture. It reads and writes samples of its own area and of the eight
      --  before its left and top edges only, and reads the modes of its own area.
      --  @param Codec The decoder.
      --  @param Levels The frame's levels.
      --  @param SB_Row The superblock's row.
      --  @param SB_Col The superblock's column.
      procedure Filter_Superblock (Codec : in out VP9_Decoder; Levels : Level_Table; SB_Row, SB_Col : Natural);
   end Loop_Filter;

   package body Loop_Filter is separate;

   --  Decode tiles syntax (section 6.4) and the loop filter of the frame. The tile sizes are read and the work of
   --  every tile charged first, in raster order; a tile whose size or charge fails ends the frame there. The tiles
   --  before it are then decoded: in raster order on the serial path, or by tile column on the pool, since a tile
   --  reads only the above contexts and blocks of its own column range (clear_above_context is per frame,
   --  is_inside and the intra edges stop at the tile's columns) and earlier tile rows of its column, and the
   --  counts are sums. Either way the frame fails with the first failing tile in raster order, else with the size
   --  or charge failure, else with a refused filter charge, so statuses and diagnostics do not depend on the
   --  worker count.
   procedure Decode_Tiles
     (Codec  : in out VP9_Decoder;
      Env    : in out Environment;
      Data   : Buffers.Byte_Array_Access;
      First  : Byte_Offset;
      Size   : Byte_Count;
      Status : out Status_Code)
   is
      H         : Frame_Header renames Codec.Header;
      Tile_Cols : constant Positive := 2 ** H.Tile_Cols_Log2;
      Tile_Rows : constant Positive := 2 ** H.Tile_Rows_Log2;
      Count     : constant Positive := Tile_Cols * Tile_Rows;

      type Tile_Entry is record
         Position : Byte_Offset := 1;
         Size     : Byte_Count := 0;
         Area     : Tile_Area;
         Result   : Tile_Result;
      end record;

      type Tile_Table is array (0 .. Count - 1) of Tile_Entry;

      Tiles       : Tile_Table;
      Decodable   : Natural := Count;
      Stop_Status : Status_Code := Ok;
      Stop_Detail : Tile_Result;
      Position    : Byte_Offset := First;
      Remaining   : Byte_Count := Size;

      SB_Rows       : constant Positive := (H.MI_Rows + 7) / 8;
      SB_Cols       : constant Positive := (H.MI_Cols + 7) / 8;
      Levels        : constant Loop_Filter.Level_Table := Loop_Filter.Levels (Codec);
      Filter_Status : Status_Code := Ok;

      --  Whether the frame is filtered, known once the filter is charged.
      function Filtering return Boolean is
        (H.Filter_Level > 0 and then Decodable = Count and then Filter_Status = Ok);

      procedure Stop_At (Index : Natural; Detail : String) is
      begin
         Decodable := Index;
         Stop_Status := Malformed;
         Stop_Detail := (Failed => True, Length => Detail'Length, Detail => [others => ' ']);
         Stop_Detail.Detail (1 .. Detail'Length) := Detail;
      end Stop_At;
   begin
      Status := Ok;
      for Pl in Plane_Index loop
         Codec.Above_Nonzero (Pl).all := [others => 0];
      end loop;
      Codec.Above_Part.all := [others => 0];
      Codec.Above_Seg_Pred.all := [others => 0];
      for Index in 0 .. Count - 1 loop
         declare
            Tile_Row  : constant Natural := Index / Tile_Cols;
            Tile_Col  : constant Natural := Index mod Tile_Cols;
            Tile_Size : Byte_Count := 0;
         begin
            if Index = Count - 1 then
               Tile_Size := Remaining;
            else
               if Remaining < 4 then
                  Stop_At (Index, "tile size runs past the frame");
                  exit;
               end if;
               for I in 0 .. 3 loop
                  Tile_Size := Tile_Size * 256 + Byte_Count (Data (Position + Byte_Offset (I)));
               end loop;
               Position := Position + 4;
               Remaining := Remaining - 4;
               if Tile_Size > Remaining then
                  Stop_At (Index, "tile larger than the rest of the frame");
                  exit;
               end if;
            end if;
            Tiles (Index).Position := Position;
            Tiles (Index).Size := Tile_Size;
            Tiles (Index).Area :=
              (Row_Start => Tile_Offset (Tile_Row, H.MI_Rows, H.Tile_Rows_Log2),
               Row_End   => Tile_Offset (Tile_Row + 1, H.MI_Rows, H.Tile_Rows_Log2),
               Col_Start => Tile_Offset (Tile_Col, H.MI_Cols, H.Tile_Cols_Log2),
               Col_End   => Tile_Offset (Tile_Col + 1, H.MI_Cols, H.Tile_Cols_Log2));
            Position := Position + Byte_Offset (Tile_Size);
            Remaining := Remaining - Tile_Size;
         end;
      end loop;
      for Index in 0 .. Decodable - 1 loop
         declare
            A       : Tile_Area renames Tiles (Index).Area;
            Charged : Status_Code := Ok;
         begin
            Work_Budget.Charge
              (Env.Work, Natural_64 ((A.Row_End - A.Row_Start + 7) / 8) * Natural_64 ((A.Col_End - A.Col_Start + 7) / 8)
                 * 6_144, Charged);
            if Charged /= Ok then
               Decodable := Index;
               Stop_Status := Charged;
               Stop_Detail := (others => <>);
               exit;
            end if;
         end;
      end loop;
      if Decodable = Count and then H.Filter_Level > 0 then
         --  Charged on every path before anything is decoded; a refusal is reported only once the tiles are good.
         Work_Budget.Charge (Env.Work, Natural_64 (SB_Rows) * Natural_64 (SB_Cols) * 4_096, Filter_Status);
      end if;
      for K in 0 .. Codec.Contexts - 1 loop
         Codec.Tiles (K).Counts := (others => <>);
      end loop;
      if Codec.Workers = null or else Codec.Contexts = 1 or else (Tile_Cols = 1 and then SB_Rows < 2) then
         --  The serial reference path: tiles in the raster order of the specification, then superblocks in raster
         --  order (section 8.8).
         declare
            procedure Row_Done (Rows : Natural) is null;
         begin
            for Index in 0 .. Decodable - 1 loop
               Decode_Tile (Codec, Codec.Tiles (0), Data, Tiles (Index).Position, Tiles (Index).Size,
                            Tiles (Index).Area, Row_Done'Access, Tiles (Index).Result);
               exit when Tiles (Index).Result.Failed;
            end loop;
         end;
         if Filtering and then (for all T of Tiles => not T.Result.Failed) then
            for SB_Row in 0 .. SB_Rows - 1 loop
               for SB_Col in 0 .. SB_Cols - 1 loop
                  Loop_Filter.Filter_Superblock (Codec, Levels, SB_Row, SB_Col);
               end loop;
            end loop;
         end if;
      else
         --  Parts 0 .. Columns - 1 decode the tile columns; the parts after them filter one superblock row each,
         --  while later rows are still being decoded.
         --
         --  Intra prediction reads unfiltered samples of the current picture: of its own superblock row and of the
         --  last sample row of the one above. Filtering superblock row r changes sample rows 64r - 8 .. 64r + 63
         --  at most (chroma likewise at 32), so it may start once every tile column has decoded row r + 1; what is
         --  decoded after that reads from row 64 (r + 2) - 1 on. It reads the modes of row r only, which are final.
         --
         --  Two superblocks touch common samples only if their rows and their columns each differ by at most 1.
         --  (r, c) is filtered once (r - 1, c + 1) is, or that whole row: all that touch its samples and precede it
         --  in raster order are then done, and those of row r - 1 still to come are at c + 2 or beyond and touch
         --  none. The samples are therefore those of the serial path.
         declare
            Columns     : constant Positive := Natural'Min (Codec.Contexts, Tile_Cols);
            Filter_Rows : constant Natural := (if Filtering then SB_Rows else 0);

            --  The superblock rows decoded of each tile column, and the superblocks filtered of each row.
            Decoded  : Worker_Pools.Progress (Last_Part => Tile_Cols - 1);
            Filtered : Worker_Pools.Progress (Last_Part => SB_Rows - 1);

            --  Set before the progress of a tile column that failed is published: the frame is lost, so the rows
            --  not filtered yet, which may hold no valid modes, are left alone.
            Abandoned : Boolean := False with Atomic;

            type Frame_Job is new Worker_Pools.Job with null record;

            overriding procedure Run (Item : in out Frame_Job; Part : Natural);

            --  Decode tile column Col from its first tile row down, with context Context.
            procedure Decode_Column (Context, Col : Natural) is
               procedure Row_Done (Rows : Natural) is
               begin
                  Worker_Pools.Publish (Decoded, Col, Rows);
               end Row_Done;
            begin
               for Row in 0 .. Tile_Rows - 1 loop
                  declare
                     Index : constant Natural := Row * Tile_Cols + Col;
                  begin
                     exit when Index >= Decodable;
                     Decode_Tile (Codec, Codec.Tiles (Context), Data, Tiles (Index).Position, Tiles (Index).Size,
                                  Tiles (Index).Area, Row_Done'Access, Tiles (Index).Result);
                     if Tiles (Index).Result.Failed then
                        Abandoned := True;
                        exit;
                     end if;
                  end;
               end loop;
               Worker_Pools.Publish (Decoded, Col, SB_Rows);
            end Decode_Column;

            procedure Filter_Row (SB_Row : Natural) is
               Above   : Natural := 0;
               Ignored : Natural;
            begin
               for Col in 0 .. Tile_Cols - 1 loop
                  Worker_Pools.Wait (Decoded, Col, Natural'Min (SB_Row + 2, SB_Rows), Ignored);
               end loop;
               for SB_Col in 0 .. SB_Cols - 1 loop
                  exit when Abandoned;
                  if SB_Row > 0 and then Above < Natural'Min (SB_Col + 2, SB_Cols) then
                     Worker_Pools.Wait (Filtered, SB_Row - 1, Natural'Min (SB_Col + 2, SB_Cols), Above);
                  end if;
                  Loop_Filter.Filter_Superblock (Codec, Levels, SB_Row, SB_Col);
                  Worker_Pools.Publish (Filtered, SB_Row, SB_Col + 1);
               end loop;
               Worker_Pools.Publish (Filtered, SB_Row, SB_Cols);
            end Filter_Row;

            overriding procedure Run (Item : in out Frame_Job; Part : Natural) is
               pragma Unreferenced (Item);
               Col : Natural := Part;
            begin
               if Part < Columns then
                  while Col < Tile_Cols loop
                     Decode_Column (Part, Col);
                     Col := Col + Columns;
                  end loop;
               else
                  Filter_Row (Part - Columns);
               end if;
            exception
               when others =>
                  --  Release the parts that wait for this one before the pool re-raises this in the caller.
                  Abandoned := True;
                  if Part < Columns then
                     while Col < Tile_Cols loop
                        Worker_Pools.Publish (Decoded, Col, SB_Rows);
                        Col := Col + Columns;
                     end loop;
                  else
                     Worker_Pools.Publish (Filtered, Part - Columns, SB_Cols);
                  end if;
                  raise;
            end Run;

            Job : aliased Frame_Job;
         begin
            Worker_Pools.Execute (Codec.Workers.all, Job, Columns + Filter_Rows);
         end;
      end if;
      Codec.Counts := Codec.Tiles (0).Counts;
      for K in 1 .. Codec.Contexts - 1 loop
         Add_Counts (Codec.Counts, Codec.Tiles (K).Counts);
      end loop;
      for Index in 0 .. Decodable - 1 loop
         if Tiles (Index).Result.Failed then
            Fail (Env, Status, Codec_Bad_Bitstream, Tiles (Index).Result.Detail (1 .. Tiles (Index).Result.Length));
            return;
         end if;
      end loop;
      if Stop_Detail.Failed then
         Fail (Env, Status, Codec_Bad_Bitstream, Stop_Detail.Detail (1 .. Stop_Detail.Length));
      else
         Status := (if Stop_Status /= Ok then Stop_Status else Filter_Status);
      end if;
   end Decode_Tiles;

   ---------------------------------------------------------------------------------------------------------------
   --  Output (section 8.9).

   procedure Emit_Picture
     (Codec  : in out VP9_Decoder;
      Env    : in out Environment;
      B      : Buffer_Index;
      Key    : Boolean;
      Item   : Videolib.Packets.Packet;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      use Videolib.Pixel_Formats;
      Pic     : Picture renames Codec.Pool (B);
      Deep    : constant Boolean := Pic.Format.Depth > 8;
      P_Info  : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Item);
      Output  : Frame_Layout;
      Storage : Buffers.Shared_Buffer;
      Samples : System.Address := System.Null_Address;
   begin
      if Codec.Card /= null then
         Card.Fetch (Codec, B, Samples, Status);
         if Status = Io_Error then
            --  The card failed: the picture is lost.
            Status := Ok;
            return;
         elsif Status /= Ok then
            Fail (Env, Status, Codec_Bad_Bitstream, "the graphics card could not decode a picture");
            return;
         end if;
      end if;
      Compute_Layout
        (YUV_Format (Pic.Format.Shift_X, Pic.Format.Shift_Y, Deep), Pic.Width, Pic.Height, Pic.Format.Depth,
         Output_Alignment, Output, Status);
      if Status /= Ok then
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, Output.Total_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      if Codec.Card /= null then
         Card.Hand_Out (Codec, B, Samples, Output, Storage);
      else
         for P in Plane_Index loop
            declare
               Target : Byte_Array renames Storage.Data.all;
               Source : Plane renames Pic.Planes (P);
               O      : constant Plane_Layout := Output.Planes (Plane_Number (Natural (P) + 1));
            begin
               for Row in 0 .. O.Height - 1 loop
                  declare
                     To   : constant Byte_Offset := 1 + Byte_Offset (O.Offset + Byte_Count (Row) * O.Stride);
                     From : constant Natural := Row * Source.Stride;
                  begin
                     if Deep then
                        for X in 0 .. O.Width - 1 loop
                           Target (To + 2 * Byte_Offset (X)) :=
                             Ada.Streams.Stream_Element (Source.Deep (From + X) and 255);
                           Target (To + 2 * Byte_Offset (X) + 1) :=
                             Ada.Streams.Stream_Element (Interfaces.Shift_Right (Source.Deep (From + X), 8));
                        end loop;
                     else
                        Copy_Row (Source.Data (From .. From + O.Width - 1),
                                  Target (To .. To + Byte_Offset (O.Width) - 1));
                     end if;
                  end;
               end loop;
            end;
         end loop;
      end if;
      declare
         use Videolib.Colour;
         Info  : Videolib.Frames.Frame_Info;
         V     : Videolib.Tracks.Video_Description renames Codec.Track.Video;
         Coded : Colour_Description;
      begin
         --  Section 7.2.2: colour space and range.
         case Pic.Colour_Space is
            when 1 | 3  => Coded.Matrix := BT601_Matrix;
            when 2      => Coded.Matrix := BT709_Matrix;
            when 4      => Coded.Matrix := SMPTE240M_Matrix;
            when 5      => Coded.Matrix := BT2020_NCL_Matrix;
            when 6      => Coded.Matrix := Other_Matrix;
            when 7      =>
               --  sRGB (IEC 61966-2-1).
               Coded.Matrix := Identity_Matrix;
               Coded.Primaries := BT709_Primaries;
               Coded.Primaries_Source := From_Codec;
               Coded.Transfer := SRGB_Transfer;
               Coded.Transfer_Source := From_Codec;
            when others => null;
         end case;
         if Coded.Matrix /= Unknown_Matrix then
            Coded.Matrix_Source := From_Codec;
         end if;
         Coded.Sample_Range := (if Pic.Colour_Range = 1 then Full_Range else Limited_Range);
         Coded.Range_Source := From_Codec;
         Info.Layout := Output;
         Info.Visible_Width := Pic.Width;
         Info.Visible_Height := Pic.Height;
         Info.Aspect_Known := V.Aspect_Known;
         Info.Sample_Aspect := V.Sample_Aspect;
         Info.Display := V.Display;
         Info.Colour := Merge (Coded, V.Colour, Env.Diagnostics);
         Info.PTS := (if P_Info.PTS.Known then P_Info.PTS else P_Info.DTS);
         Info.Duration := P_Info.Duration;
         Info.Time_Base := P_Info.Time_Base;
         Info.Keyframe := Key;
         Sink.Emit (Frame_Bridge.Make (Info, Storage));
      end;
      Status := Ok;
   end Emit_Picture;

   --  What follows the uncompressed header, decoded into Codec.Current by the processor.
   procedure Decode_Contents
     (Codec        : in out VP9_Decoder;
      Env          : in out Environment;
      Data         : Buffers.Byte_Array_Access;
      First        : Byte_Offset;
      Size         : Byte_Count;
      Header_Bytes : Byte_Count;
      Status       : out Status_Code)
   is
      H     : Frame_Header renames Codec.Header;
      Tiles : constant Byte_Count := Header_Bytes + Byte_Count (H.Header_Size);
      D     : Bool_Decoder;
   begin
      Load_Probs (Codec, H.Context_Index);
      Load_Probs2 (Codec, H.Context_Index);
      Codec.Counts := (others => <>);
      if not Init_Bool (D, Data, First + Byte_Offset (Header_Bytes), Byte_Count (H.Header_Size)) then
         Fail (Env, Status, Codec_Bad_Bitstream, "compressed header has a set marker bit");
         return;
      end if;
      Read_Compressed_Header (Codec, D);
      Decode_Tiles (Codec, Env, Data, First + Byte_Offset (Tiles), Size - Tiles, Status);
      if Status /= Ok then
         return;
      end if;

      --  refresh_probs (section 6.1.2).
      if not H.Error_Resilient and then not H.Parallel_Mode then
         Load_Probs (Codec, H.Context_Index);
         Adapt_Coef_Probs (Codec);
         if not H.Is_Intra then
            Load_Probs2 (Codec, H.Context_Index);
            Adapt_Noncoef_Probs (Codec);
         end if;
      end if;
      if H.Refresh_Context then
         Codec.Saved (H.Context_Index) := Codec.Probs;
      end if;

      --  Section 8.1 step 3: the segmentation map persists.
      if Codec.Seg_Enabled and then Codec.Seg_Update_Map then
         for Row in 0 .. H.MI_Rows - 1 loop
            for Col in 0 .. H.MI_Cols - 1 loop
               Codec.Prev_Segments (Row, Col) := Codec.Grid (Row, Col).Segment;
            end loop;
         end loop;
      end if;
      for Row in 0 .. H.MI_Rows - 1 loop
         for Col in 0 .. H.MI_Cols - 1 loop
            declare
               M : Mode_Info renames Codec.Grid (Row, Col);
            begin
               Codec.Previous (Row, Col) := (Refs => M.Refs, MVs => [M.Sub_MVs (0, 3), M.Sub_MVs (1, 3)]);
            end;
         end loop;
      end loop;
   end Decode_Contents;

   ---------------------------------------------------------------------------------------------------------------
   --  One frame (section 6.1 and 8.1). Shown is the buffer to present, if any.

   procedure Decode_Frame
     (Codec  : in out VP9_Decoder;
      Env    : in out Environment;
      Data   : Buffers.Byte_Array_Access;
      First  : Byte_Offset;
      Size   : Byte_Count;
      Shown  : out Boolean;
      Key    : out Boolean;
      Which  : out Buffer_Index;
      Status : out Status_Code)
   is
      H : Frame_Header renames Codec.Header;
      R : Bit_Reader := (Data => Data, First => First, Last => First + Byte_Offset (Size) - 1, Bit => 0,
                         Overrun => False);
      Header_Bytes : Byte_Count;
   begin
      Shown := False;
      Key := False;
      Which := 0;
      Read_Uncompressed_Header (Codec, Env, R, Status);
      if Status /= Ok or else Codec.Recovering then
         return;
      end if;
      if H.Show_Existing then
         if not Codec.Slots (H.Show_Index).Valid then
            Fail (Env, Status, Codec_Missing_Reference,
                  "show_existing_frame names the empty slot" & Slot_Index'Image (H.Show_Index));
            return;
         end if;
         Shown := True;
         Which := Codec.Slots (H.Show_Index).Buffer;
         return;
      end if;
      Header_Bytes := Byte_Count ((R.Bit + 7) / 8);
      if H.Header_Size = 0 then
         Fail (Env, Status, Codec_Bad_Bitstream, "empty compressed header");
         return;
      elsif Header_Bytes + Byte_Count (H.Header_Size) > Size then
         Fail (Env, Status, Codec_Bad_Bitstream, "compressed header runs past the frame");
         return;
      end if;

      --  The picture to decode into: a buffer no slot holds.
      declare
         Found : Boolean := False;
      begin
         for B in Buffer_Index loop
            if Codec.Pool (B).Users = 0 then
               Codec.Current := B;
               Found := True;
               exit;
            end if;
         end loop;
         pragma Assert (Found, "nine buffers and eight slots always leave one free");
      end;
      if Codec.Card /= null then
         declare
            Pic : Picture renames Codec.Pool (Codec.Current);
         begin
            Pic.Width := H.Width;
            Pic.Height := H.Height;
            Pic.Format := H.Format;
         end;
         Card.Decode_Picture
           (Codec, Data (First .. First + Byte_Offset (Size) - 1), Natural (Header_Bytes));
      else
         Prepare_Picture (Codec, Codec.Current, H.Width, H.Height, H.Format, Status);
      end if;
      if Status = Out_Of_Memory then
         Add (Env.Diagnostics, Out_Of_Memory_Condition, Detail => "VP9 frame buffer");
         return;
      elsif Status /= Ok then
         Add (Env.Diagnostics, Generic_Limit, Detail => "VP9 frame buffer exceeds the memory budget");
         return;
      end if;
      Codec.Pool (Codec.Current).Colour_Space := H.Colour_Space;
      Codec.Pool (Codec.Current).Colour_Range := H.Colour_Range;

      if Codec.Card = null then
         Decode_Contents (Codec, Env, Data, First, Size, Header_Bytes, Status);
         if Status /= Ok then
            return;
         end if;
      end if;

      --  Reference update (section 8.10).
      for I in Slot_Index loop
         if (H.Refresh_Flags / 2 ** Natural (I)) mod 2 = 1 then
            if Codec.Slots (I).Valid then
               Codec.Pool (Codec.Slots (I).Buffer).Users := Codec.Pool (Codec.Slots (I).Buffer).Users - 1;
            end if;
            Codec.Slots (I) := (Valid => True, Buffer => Codec.Current);
            Codec.Pool (Codec.Current).Users := Codec.Pool (Codec.Current).Users + 1;
         end if;
      end loop;
      Shown := H.Show_Frame;
      Key := H.Key;
      Which := Codec.Current;
      Status := Ok;
   end Decode_Frame;

   ---------------------------------------------------------------------------------------------------------------

   overriding procedure Configure
     (Codec  : in out VP9_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code) is
   begin
      if Track.Codec /= Videolib.VP9 then
         Status := Invalid_Argument;
         return;
      end if;
      Release_Storage (Codec);
      Clear_State (Codec);
      Card.Close (Codec);
      Codec.Card_Broken := False;
      Codec.Card_Given_Up := False;
      Codec.Recovering := False;
      Codec.Asked_Width := 0;
      Codec.Asked_Height := 0;
      Codec.Track := Track;
      Codec.Account := Env.Account;
      Codec.Workers := Env.Pool;
      Codec.Contexts := 1 + (if Env.Pool = null then 0 else Worker_Pools.Helpers (Env.Pool.all));
      Status := Ok;
   end Configure;

   --  The card failed: go on without it at the next key frame.
   procedure Give_Up_Card (Codec : in out VP9_Decoder; Env : in out Environment; Status : in out Status_Code) is
   begin
      Clear_State (Codec);
      Leave_Card (Codec, Env);
      Codec.Card_Broken := False;
      Codec.Card_Given_Up := True;
      Codec.Recovering := True;
      if Env.Card = Videolib.Cards.Require then
         Fail (Env, Status, Codec_Card_Lost, "the graphics card stopped working", Io_Error);
      else
         Add (Env.Diagnostics, Codec_Card_Lost, Videolib.Diagnostics.Warning,
              Detail => "decoding goes on without the graphics card at the next key frame");
      end if;
   end Give_Up_Card;

   overriding procedure Decode
     (Codec  : in out VP9_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Payload     : Buffers.Shared_Buffer;
      First, Last : Byte_Offset;
      Max_Frames  : constant := 8;
      type Frame_Span is record
         First : Byte_Offset := 1;
         Size  : Byte_Count := 0;
      end record;
      Frames      : array (1 .. Max_Frames) of Frame_Span;
      Count       : Natural := 1;
      Show        : Boolean := False;
      Show_Key    : Boolean := False;
      Show_Buffer : Buffer_Index := 0;
   begin
      Packet_Bridge.Storage_Of (Item, Payload, First, Last);
      if Buffers.Is_Null (Payload) or else Last < First then
         Fail (Env, Status, Codec_Bad_Bitstream, "empty frame");
         return;
      end if;
      Frames (1) := (First => First, Size => Byte_Count (Last - First + 1));

      --  Annex B: a superframe index ends the chunk. Frame sizes are little-endian, as all producers write
      --  them (the f(SzBytes) of section B.2.1 counts bytes).
      declare
         Data   : Byte_Array renames Payload.Data.all;
         Marker : constant Natural := Natural (Data (Last));
      begin
         if Marker / 32 = 2#110# then
            declare
               Size_Bytes : constant Positive := (Marker / 8) mod 4 + 1;
               Number     : constant Positive := Marker mod 8 + 1;
               Index_Size : constant Byte_Count := 2 + Byte_Count (Number * Size_Bytes);
               Total      : constant Byte_Count := Byte_Count (Last - First + 1);
            begin
               if Total >= Index_Size and then Natural (Data (Last - Byte_Offset (Index_Size) + 1)) = Marker then
                  declare
                     At_Byte : Byte_Offset := Last - Byte_Offset (Index_Size) + 2;
                     Start   : Byte_Offset := First;
                     Remain  : Byte_Count := Total - Index_Size;
                  begin
                     for I in 1 .. Number loop
                        declare
                           Frame_Size : Byte_Count := 0;
                        begin
                           for J in 0 .. Size_Bytes - 1 loop
                              Frame_Size := Frame_Size + Byte_Count (Data (At_Byte)) * 256 ** J;
                              At_Byte := At_Byte + 1;
                           end loop;
                           if Frame_Size = 0 or else Frame_Size > Remain then
                              Fail (Env, Status, Codec_Bad_Bitstream, "superframe index names an impossible size");
                              return;
                           end if;
                           Frames (I) := (First => Start, Size => Frame_Size);
                           Start := Start + Byte_Offset (Frame_Size);
                           Remain := Remain - Frame_Size;
                        end;
                     end loop;
                     Count := Number;
                  end;
               end if;
            end;
         end if;
      end;

      for I in 1 .. Count loop
         declare
            Shown : Boolean;
            Key   : Boolean;
            Which : Buffer_Index;
         begin
            Decode_Frame (Codec, Env, Payload.Data, Frames (I).First, Frames (I).Size, Shown, Key, Which, Status);
            if Codec.Card_Broken then
               Give_Up_Card (Codec, Env, Status);
               return;
            elsif Status /= Ok then
               return;
            end if;
            if Shown then
               Show := True;
               Show_Key := Key;
               Show_Buffer := Which;
            end if;
         end;
      end loop;

      --  A packet presents one picture: the last frame of a superframe that is shown (the lower spatial layers
      --  of a scalable stream are decoded, not displayed).
      if Show then
         Emit_Picture (Codec, Env, Show_Buffer, Show_Key, Item, Sink, Status);
         if Codec.Card_Broken then
            Give_Up_Card (Codec, Env, Status);
         end if;
      else
         Status := Ok;
      end if;
   end Decode;

   overriding procedure Flush
     (Codec  : in out VP9_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Status := Ok;
   end Flush;

   overriding procedure Reset (Codec : in out VP9_Decoder; Env : in out Environment) is
   begin
      Clear_State (Codec);
   end Reset;

   overriding procedure Close (Codec : in out VP9_Decoder) is
   begin
      Card.Close (Codec);
      Release_Storage (Codec);
   end Close;

end Videolib.Internal.Codecs.VP9;
