with Ada.Unchecked_Deallocation;
with Videolib.Internal.Codecs.FFV1;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Work_Budget;
with Videolib.Internal.Worker_Pools;
with Videolib.Pixel_Formats;

package body Videolib.Internal.Encoders.FFV1 is

   use Videolib.Pixel_Formats;
   use type Byte;
   use type Byte_Offset;
   use type Samples.Colour_Model;
   use type Worker_Pools.Pool_Access;

   procedure Free is new Ada.Unchecked_Deallocation (State_Array, State_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Rice_Array, Rice_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Line, Line_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Slice_Array, Slice_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Buffers.Byte_Array_Access);

   --  The slices of a picture beyond this size are at most a quarter of it.
   CIF_Pixels : constant := 101_376;

   ---------------------------------------------------------------------------------------------------------------
   --  Bytes

   procedure Put (Item : in out Output; Value : Unsigned_32) is
   begin
      if Item.Fill = Item.Data'Last then
         declare
            More : constant Buffers.Byte_Array_Access := new Byte_Array (1 .. 2 * Item.Data'Last);
         begin
            More (Item.Data'Range) := Item.Data.all;
            Free (Item.Data);
            Item.Data := More;
         end;
      end if;
      Item.Fill := Item.Fill + 1;
      Item.Data (Item.Fill) := Byte (Value and 255);
   end Put;

   ---------------------------------------------------------------------------------------------------------------
   --  Range coder: the counterpart of the decoder in section 3.8.1. Low is the lower end of the interval above the
   --  bytes written; when it passes 2 ** 16, the carry goes into them.

   --  The alternative table (section 3.8.1.6), which generally does better.
   Alternative : constant Codecs.FFV1.Transition :=
     [0, 10, 10, 10, 10, 16, 16, 16, 28, 16, 16, 29, 42, 49, 20, 49,
      59, 25, 26, 26, 27, 31, 33, 33, 33, 34, 34, 37, 67, 38, 39, 39,
      40, 40, 41, 79, 43, 44, 45, 45, 48, 48, 64, 50, 51, 52, 88, 52,
      53, 74, 55, 57, 58, 58, 74, 60, 101, 61, 62, 84, 66, 66, 68, 69,
      87, 82, 71, 97, 73, 73, 82, 75, 111, 77, 94, 78, 87, 81, 83, 97,
      85, 83, 94, 86, 99, 89, 90, 99, 111, 92, 93, 134, 95, 98, 105, 98,
      105, 110, 102, 108, 102, 118, 103, 106, 106, 113, 109, 112, 114, 112, 116, 125,
      115, 116, 117, 117, 126, 119, 125, 121, 121, 123, 145, 124, 126, 131, 127, 129,
      165, 130, 132, 138, 133, 135, 145, 136, 137, 139, 146, 141, 143, 142, 144, 148,
      147, 155, 151, 149, 151, 150, 152, 157, 153, 154, 156, 168, 158, 162, 161, 160,
      172, 163, 169, 164, 166, 184, 167, 170, 177, 174, 171, 173, 182, 176, 180, 178,
      175, 189, 179, 181, 186, 183, 192, 185, 200, 187, 191, 188, 190, 197, 193, 196,
      197, 194, 195, 196, 198, 202, 199, 201, 210, 203, 207, 204, 205, 206, 208, 214,
      209, 211, 221, 212, 213, 215, 224, 216, 217, 218, 219, 220, 222, 228, 223, 225,
      226, 224, 227, 229, 240, 230, 231, 232, 233, 234, 235, 236, 238, 239, 237, 242,
      241, 243, 242, 244, 245, 246, 247, 248, 249, 250, 251, 252, 252, 253, 254, 255];

   --  Next (True) is for a bit that is 1.
   type Transitions is array (Boolean) of Codecs.FFV1.Transition;

   Usual  : aliased constant Transitions :=
     [True => Codecs.FFV1.Default_Transition, False => Codecs.FFV1.Zero_Of (Codecs.FFV1.Default_Transition)];
   Better : aliased constant Transitions := [True => Alternative, False => Codecs.FFV1.Zero_Of (Alternative)];

   type Range_Coder is record
      Low  : Unsigned_32 := 0;
      Span : Unsigned_32 := 16#FF00#;
      Next : not null access constant Transitions := Usual'Access;
   end record;

   --  Write the upper byte of Low.
   procedure Shift_Out (C : in out Range_Coder; Into : in out Output) is
      K : Byte_Offset := Into.Fill;
   begin
      if C.Low >= 65_536 then
         while Into.Data (K) = 255 loop
            Into.Data (K) := 0;
            K := K - 1;
         end loop;
         Into.Data (K) := Into.Data (K) + 1;
      end if;
      Put (Into, Shift_Right (C.Low, 8));
      C.Low := Shift_Left (C.Low and 255, 8);
   end Shift_Out;

   procedure Put_Bit (C : in out Range_Coder; Into : in out Output; State : in out Unsigned_8; Bit : Boolean)
   with Inline_Always;

   procedure Put_Bit (C : in out Range_Coder; Into : in out Output; State : in out Unsigned_8; Bit : Boolean) is
      Part : constant Unsigned_32 := Shift_Right (C.Span * Unsigned_32 (State), 8);
   begin
      if Bit then
         C.Low := C.Low + (C.Span - Part);
         C.Span := Part;
         State := C.Next (True) (Natural (State));
      else
         C.Span := C.Span - Part;
         State := C.Next (False) (Natural (State));
      end if;
      if C.Span < 256 then
         Shift_Out (C, Into);
         C.Span := C.Span * 256;
      end if;
   end Put_Bit;

   --  Write what the decoder needs for the bits so far, whatever comes after it: as Span is at least 256, a number
   --  whose lower byte is free lies in the interval.
   procedure Finish (C : in out Range_Coder; Into : in out Output) is
   begin
      C.Low := (C.Low + 255) and not 255;
      Shift_Out (C, Into);
   end Finish;

   --  End a slice in sentinel mode (section 3.8.1.1.1).
   procedure Finish_Marked (C : in out Range_Coder; Into : in out Output) is
      Mark : Unsigned_8 := 129;
   begin
      Put_Bit (C, Into, Mark, False);
      Finish (C, Into);
   end Finish_Marked;

   subtype Context_States is State_Array (0 .. Context_Size - 1);

   --  Figure 21, the other way round.
   procedure Put_Symbol
     (C : in out Range_Coder; Into : in out Output; States : in out Context_States; Value : Integer; Signed : Boolean)
   is
      Size : constant Unsigned_32 := Unsigned_32 (abs Value);
      E    : Natural := 0;
   begin
      Put_Bit (C, Into, States (0), Value = 0);
      if Value = 0 then
         return;
      end if;
      while Shift_Right (Size, E) > 1 loop
         E := E + 1;
      end loop;
      for K in 0 .. E - 1 loop
         Put_Bit (C, Into, States (1 + Natural'Min (K, 9)), True);
      end loop;
      Put_Bit (C, Into, States (1 + Natural'Min (E, 9)), False);
      for K in reverse 0 .. E - 1 loop
         Put_Bit (C, Into, States (22 + Natural'Min (K, 9)), (Shift_Right (Size, K) and 1) = 1);
      end loop;
      if Signed then
         Put_Bit (C, Into, States (11 + Natural'Min (E, 10)), Value < 0);
      end if;
   end Put_Symbol;

   ---------------------------------------------------------------------------------------------------------------
   --  Golomb-Rice codes (section 3.8.2)

   type Bit_Writer is record
      Held  : Unsigned_64 := 0;
      Count : Natural := 0;
   end record;

   procedure Put_Bits (W : in out Bit_Writer; Into : in out Output; Value : Unsigned_32; Size : Natural) is
   begin
      W.Held := Shift_Left (W.Held, Size) or Unsigned_64 (Value);
      W.Count := W.Count + Size;
      while W.Count >= 8 loop
         W.Count := W.Count - 8;
         Put (Into, Unsigned_32 (Shift_Right (W.Held, W.Count) and 255));
      end loop;
   end Put_Bits;

   function Half (V : Integer) return Integer is ((V - V mod 2) / 2);

   --  V modulo 2 ** Width, as a signed number.
   function Wrap (V : Integer; Width : Positive) return Integer is
      M : constant Integer := V mod 2 ** Width;
   begin
      return (if M >= 2 ** (Width - 1) then M - 2 ** Width else M);
   end Wrap;

   Longest_Prefix : constant := 12;

   procedure Put_Rice
     (W : in out Bit_Writer; Into : in out Output; S : in out Rice_State; Value : Integer; Width : Positive)
   is
      V      : constant Integer := Wrap (Value - S.Bias, Width);
      Sent   : constant Integer := (if 2 * S.Drift < -S.Count then -1 - V else V);
      Folded : constant Unsigned_32 := Unsigned_32 (if Sent < 0 then 2 * abs Sent - 1 else 2 * Sent);
      I      : Integer := S.Count;
      K      : Natural := 0;
   begin
      while I < S.Error_Sum loop
         K := K + 1;
         I := I + I;
      end loop;
      if Shift_Right (Folded, K) < Longest_Prefix then
         Put_Bits (W, Into, 1, Natural (Shift_Right (Folded, K)) + 1);
         Put_Bits (W, Into, Folded and (2 ** K - 1), K);
      else
         Put_Bits (W, Into, 0, Longest_Prefix);
         Put_Bits (W, Into, Folded - (Longest_Prefix - 1), Width);
      end if;
      --  The state goes on as the decoder's does.
      S.Error_Sum := S.Error_Sum + abs V;
      S.Drift := S.Drift + V;
      if S.Count = 128 then
         S.Count := Half (S.Count);
         S.Drift := Half (S.Drift);
         S.Error_Sum := Half (S.Error_Sum);
      end if;
      S.Count := S.Count + 1;
      if S.Drift <= -S.Count then
         S.Bias := Integer'Max (S.Bias - 1, -128);
         S.Drift := Integer'Max (S.Drift + S.Count, -S.Count + 1);
      elsif S.Drift > 0 then
         S.Bias := Integer'Min (S.Bias + 1, 127);
         S.Drift := Integer'Min (S.Drift - S.Count, 0);
      end if;
   end Put_Rice;

   Log2_Run : constant array (0 .. 40) of Natural :=
     [0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 9, 10, 11, 12, 13, 14, 15,
      16, 17, 18, 19, 20, 21, 22, 23, 24];

   ---------------------------------------------------------------------------------------------------------------
   --  Contexts. A difference of neighbours is put into one of a few classes; Runs has how many values from 0 on each of
   --  them takes, the last to 127.

   type Run_List is array (Positive range <>) of Positive;

   Fine_8    : constant Run_List := [1, 1, 3, 7, 15, 101];
   Coarse_8  : constant Run_List := [1, 4, 123];
   Fine_16   : constant Run_List := [1, 5, 14, 30, 78];
   Coarse_16 : constant Run_List := [1, 12, 115];
   None      : constant Run_List := [1 => 128];

   --  The classes used for each of the five differences.
   function Runs_Of (Deep, Many : Boolean; Which : Natural) return Run_List is
     (if Which <= 1 then (if Deep then Fine_16 else Fine_8)
      elsif Which = 2 and then not Many then (if Deep then Fine_16 else Fine_8)
      elsif not Many then None
      elsif Deep then Coarse_16 else Coarse_8);

   procedure Make_Tables (Coder : in out FFV1_Encoder; Many : Boolean) is
      Scale : Positive := 1;
   begin
      for T in Coder.Tables'Range loop
         declare
            Runs : constant Run_List := Runs_Of (Coder.Bits > 8, Many, T);
            Q    : Quantiser renames Coder.Tables (T);
            At_V : Natural := 0;
         begin
            for K in Runs'Range loop
               for N in 1 .. Runs (K) loop
                  Q (Unsigned_8 (At_V)) := Scale * (K - 1);
                  At_V := At_V + 1;
               end loop;
            end loop;
            for N in Unsigned_8 range 1 .. 127 loop
               Q (0 - N) := -Q (N);
            end loop;
            Q (128) := -Q (127);
            Scale := Scale * (2 * Runs'Length - 1);
         end;
      end loop;
      Coder.Contexts := (Scale + 1) / 2;
   end Make_Tables;

   ---------------------------------------------------------------------------------------------------------------
   --  The configuration record (section 4.3)

   procedure Write_Configuration
     (Coder : FFV1_Encoder; Many : Boolean; Private_Data : in out Videolib.Tracks.Byte_Vectors.Vector)
   is
      C      : Range_Coder;
      Into   : Output;
      States : State_Array (0 .. Context_Size - 1) := [others => 128];

      procedure U (Value : Natural) is
      begin
         Put_Symbol (C, Into, States, Value, Signed => False);
      end U;

      procedure B (Value : Boolean) is
      begin
         Put_Bit (C, Into, States (0), Value);
      end B;

      Chroma : constant Boolean := Coder.Shape.Model /= Samples.Gray;
   begin
      Into.Data := new Byte_Array (1 .. 1_024);
      U (3);
      U (4);
      U (if Coder.Golomb then 0 else 2);
      if not Coder.Golomb then
         for K in 1 .. 255 loop
            Put_Symbol (C, Into, States, Integer (Alternative (K)) - Integer (Codecs.FFV1.Default_Transition (K)),
                        Signed => True);
         end loop;
      end if;
      U (if Coder.Shape.Model = Samples.RGB then 1 else 0);
      U (Coder.Bits);
      B (Chroma);
      U (Coder.Shape.Log2_H);
      U (Coder.Shape.Log2_V);
      B (Coder.Shape.Has (4));
      U (Coder.Columns - 1);
      U (Coder.Rows - 1);
      U (1);
      for T in Coder.Tables'Range loop
         declare
            Own : State_Array (0 .. Context_Size - 1) := [others => 128];
         begin
            for Length of Runs_Of (Coder.Bits > 8, Many, T) loop
               Put_Symbol (C, Into, Own, Length - 1, Signed => False);
            end loop;
         end;
      end loop;
      B (False);   --  the contexts begin with 128
      U (1);       --  slices have a CRC
      U (if Coder.Interval = 1 then 1 else 0);
      Finish (C, Into);
      declare
         Sum : constant Unsigned_32 := Codecs.FFV1.CRC (Into.Data (1 .. Into.Fill));
      begin
         for K in reverse 0 .. 3 loop
            Put (Into, Shift_Right (Sum, 8 * K));
         end loop;
      end;
      Private_Data.Clear;
      for K in 1 .. Into.Fill loop
         Private_Data.Append (Into.Data (K));
      end loop;
      Free (Into.Data);
   end Write_Configuration;

   ---------------------------------------------------------------------------------------------------------------
   --  Storage

   procedure Release (Coder : in out FFV1_Encoder) is
   begin
      if Coder.Slices /= null then
         for S of Coder.Slices.all loop
            for K in Slot loop
               Free (S.States (K));
               Free (S.Rice (K));
            end loop;
            for L of S.Rows loop
               Free (L);
            end loop;
            Free (S.Bytes.Data);
         end loop;
         Free (Coder.Slices);
      end if;
      if Coder.Reserved > 0 then
         Memory_Budget.Release (Coder.Account, Coder.Reserved);
         Coder.Reserved := 0;
      end if;
   end Release;

   function Slot_Of (C : Samples.Component) return Slot is (C / 2);

   procedure Make_Slices
     (Coder : in out FFV1_Encoder; Width, Height : Positive; Env : Codecs.Environment; Status : out Status_Code)
   is
      Count : constant Positive := Coder.Columns * Coder.Rows;
      Slots : constant Positive := (if Coder.Shape.Has (4) then 3 elsif Coder.Shape.Has (2) then 2 else 1);
      Room  : constant Byte_Count :=
        Byte_Count (Count * Slots) * Byte_Count (Coder.Contexts) * (if Coder.Golomb then 16 else Context_Size)
        + Byte_Count (Coder.Rows) * 12 * 4 * Byte_Count (Width + 3 * Coder.Columns)
        --  The bytes of the slices, whose rooms may double while they grow.
        + 6 * Byte_Count (Width) * Byte_Count (Height) * (if Coder.Bits > 8 then 2 else 1);
   begin
      Coder.Account := Env.Account;
      Memory_Budget.Reserve (Coder.Account, Room, Status);
      if Status /= Ok then
         return;
      end if;
      Coder.Reserved := Room;
      Coder.Slices := new Slice_Array (0 .. Count - 1);
      for K in Coder.Slices'Range loop
         declare
            S : Slice renames Coder.Slices (K);
         begin
            S.Column := K mod Coder.Columns;
            S.Row := K / Coder.Columns;
            S.X := S.Column * Width / Coder.Columns;
            S.Y := S.Row * Height / Coder.Rows;
            S.Width := (S.Column + 1) * Width / Coder.Columns - S.X;
            S.Height := (S.Row + 1) * Height / Coder.Rows - S.Y;
            for C in Samples.Component loop
               if Coder.Shape.Has (C) then
                  if Coder.Golomb then
                     if S.Rice (Slot_Of (C)) = null then
                        S.Rice (Slot_Of (C)) := new Rice_Array (0 .. Coder.Contexts - 1);
                     end if;
                  elsif S.States (Slot_Of (C)) = null then
                     S.States (Slot_Of (C)) := new State_Array (0 .. Coder.Contexts * Context_Size - 1);
                  end if;
                  for R in 0 .. 2 loop
                     S.Rows (C, R) := new Line'(-2 .. S.Width => 0);
                  end loop;
               end if;
            end loop;
            S.Bytes.Data := new Byte_Array (1 .. Byte_Offset (S.Width) * Byte_Offset (S.Height) + 1_024);
         end;
      end loop;
   exception
      when Storage_Error =>
         Release (Coder);
         Status := Out_Of_Memory;
   end Make_Slices;

   --  How many parts Size is cut into, at least Wish. Cuts between two chroma samples are avoided where a number not
   --  much larger does; in any case the last part must reach the last chroma sample (see Complete_Chroma in the
   --  decoder).
   function Parts (Size : Positive; Shift : Natural; Wish : Positive) return Positive is
      Unit : constant Positive := 2 ** Shift;

      function Whole (N : Positive) return Boolean is
        (for all K in 1 .. N - 1 => (K * Size / N) mod Unit = 0);

      function Complete (N : Positive) return Boolean is
         Start : constant Natural := (N - 1) * Size / N;
      begin
         return Start / Unit + (Size - Start + Unit - 1) / Unit >= (Size + Unit - 1) / Unit;
      end Complete;

      First : constant Positive := Positive'Min (Wish, Size);
   begin
      for N in First .. Positive'Min (First + 3, Size) loop
         if Whole (N) then
            return N;
         end if;
      end loop;
      --  With Size parts, each one sample wide, the last always is complete.
      return N : Positive := First do
         while not Complete (N) loop
            N := N + 1;
         end loop;
      end return;
   end Parts;

   overriding procedure Configure
     (Coder  : in out FFV1_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code)
   is
      Width  : constant Positive := Like.Visible_Width;
      Height : constant Positive := Like.Visible_Height;
      Pixels : constant Positive := Width * Height;
      Wish   : constant Positive :=
        (if Want.Slices > 0 then Positive'Max (Want.Slices, (if Pixels > CIF_Pixels then 4 else 1))
         elsif Pixels <= 16_384 then 1
         elsif Pixels <= 1_000_000 then 4
         else 16);
      Down   : Positive := 1;
      Many   : constant Boolean := Want.Effort_Level = Best;
      Deep   : constant Boolean := Like.Layout.Bit_Depth > 8;
   begin
      Release (Coder);
      Coder.Shape := Samples.Shape_Of (Like.Layout.Format);
      Coder.Bits := Like.Layout.Bit_Depth;
      Coder.Golomb := Want.Effort_Level = Fast and then not Deep;
      Coder.Interval := Want.Key_Interval;
      Coder.Number := 0;
      while Down * Down < Wish loop
         Down := Down + 1;
      end loop;
      Coder.Rows := Parts (Height, Coder.Shape.Log2_V, Down);
      Coder.Columns := Parts (Width, Coder.Shape.Log2_H, (Wish + Down - 1) / Down);
      Make_Tables (Coder, Many);
      Make_Slices (Coder, Width, Height, Env, Status);
      if Status /= Ok then
         return;
      end if;
      Track.Codec := Videolib.FFV1;
      Write_Configuration (Coder, Many, Track.Codec_Private);
      Track.Video.Format_Known := True;
      Track.Video.Bit_Depth := Coder.Bits;
      Track.Video.Alpha := Coder.Shape.Has (4);
      Track.Video.Native_Format :=
        (case Coder.Shape.Model is
            when Samples.RGB =>
              (if Coder.Shape.Has (4) then (if Deep then GBRA_16 else GBRA_8) else (if Deep then GBR_16 else GBR_8)),
            when Samples.Gray =>
              (if Coder.Shape.Has (4) then (if Deep then Gray_Alpha_16 else Gray_Alpha_8)
               else (if Deep then Gray_16 else Gray_8)),
            when Samples.YCbCr =>
              (if Like.Layout.Format = YUYV_422 then YUV422_8 else Like.Layout.Format));
   end Configure;

   ---------------------------------------------------------------------------------------------------------------
   --  Slices

   function Median (A, B, C : Integer) return Integer is
     (Integer'Max (Integer'Min (A, B), Integer'Min (Integer'Max (A, B), C)))
   with Inline;

   procedure Encode_Slice
     (Coder   : FFV1_Encoder;
      S       : in out Slice;
      Storage : Buffers.Shared_Buffer;
      Info    : Videolib.Frames.Frame_Info;
      Key     : Boolean)
   is
      C      : Range_Coder;
      W      : Bit_Writer;
      RGB    : constant Boolean := Coder.Shape.Model = Samples.RGB;
      Width  : constant Positive := (if RGB then Coder.Bits + 1 else Coder.Bits);
      --  Whether samples are predicted as if they were signed (section 3.3.1).
      Signed : constant Boolean := not RGB and then Coder.Bits = 16;
      Mask   : constant Unsigned_16 := Unsigned_16 (2 ** Coder.Bits - 1);
      Run    : Natural := 0;   --  run_index

      function Turned (V : Integer) return Integer is (if V >= 32_768 then V - 65_536 else V);

      --  The class of a difference in table T.
      function Class (T : Natural; Difference : Integer) return Integer is
        (Coder.Tables (T) (Unsigned_8 (Unsigned_32'Mod (Difference) and 255)))
      with Inline;

      --  Encode the line Now with the ones above it, which has Size samples.
      procedure Put_Line (Now, Above, Above_2 : Line; K : Slot; Size : Positive) is
         Pending : Natural := 0;       --  samples of a run without error not written yet
         Running : Boolean := False;
      begin
         for X in 0 .. Size - 1 loop
            declare
               L    : constant Integer := Now (X - 1);
               T    : constant Integer := Above (X);
               TL   : constant Integer := Above (X - 1);
               Ctx  : constant Integer :=
                 Class (0, L - TL) + Class (1, TL - T) + Class (2, T - Above (X + 1)) + Class (3, Now (X - 2) - L)
                 + Class (4, Above_2 (X) - T);
               Slack : constant Integer :=
                 (if Signed then Now (X) - Median (Turned (L), Turned (T), Turned (L) + Turned (T) - Turned (TL))
                  else Now (X) - Median (L, T, L + T - TL));
               Diff : constant Integer := Wrap ((if Ctx < 0 then -Slack else Slack), Width);
               From : constant Natural := abs Ctx;
            begin
               if not Coder.Golomb then
                  Put_Symbol (C, S.Bytes, S.States (K) (From * Context_Size .. From * Context_Size + Context_Size - 1),
                              Diff, Signed => True);
               else
                  Running := Running or else Ctx = 0;
                  if not Running then
                     Put_Rice (W, S.Bytes, S.Rice (K) (From), Diff, Width);
                  elsif Diff = 0 then
                     Pending := Pending + 1;
                     if Pending = 2 ** Log2_Run (Run) then
                        Put_Bits (W, S.Bytes, 1, 1);
                        Pending := 0;
                        Run := Natural'Min (Run + 1, Log2_Run'Last);
                     end if;
                  else
                     Put_Bits (W, S.Bytes, 0, 1);
                     Put_Bits (W, S.Bytes, Unsigned_32 (Pending), Log2_Run (Run));
                     Run := Natural'Max (Run, 1) - 1;
                     Pending := 0;
                     Running := False;
                     Put_Rice (W, S.Bytes, S.Rice (K) (From), (if Diff > 0 then Diff - 1 else Diff), Width);
                  end if;
               end if;
            end;
         end loop;
         if Pending > 0 then
            --  A run that would go on beyond the line.
            Put_Bits (W, S.Bytes, 1, 1);
         end if;
      end Put_Line;

      --  The lines of component P for its row Y: the one to fill, and those above.
      function Row_Of (P : Samples.Component; Y : Natural; Back : Natural) return Line_Access is
        (S.Rows (P, (Y + 3 - Back) mod 3));

      --  Set the borders of a line whose samples are there (section 3.1).
      procedure Border (Now : in out Line; Above : Line; Size : Positive) is
      begin
         Now (-2) := 0;
         Now (-1) := Above (0);
         Now (Size) := Now (Size - 1);
      end Border;

      procedure Clear_Rows (P : Samples.Component) is
      begin
         for R in 0 .. 2 loop
            S.Rows (P, R).all := [others => 0];
         end loop;
      end Clear_Rows;

      procedure Put_Row (P : Samples.Component; Y : Natural; Size : Positive) is
         Now   : constant Line_Access := Row_Of (P, Y, 0);
         Above : constant Line_Access := Row_Of (P, Y, 1);
      begin
         Border (Now.all, Above.all, Size);
         Put_Line (Now.all, Above.all, Row_Of (P, Y, 2).all, Slot_Of (P), Size);
      end Put_Row;

      procedure Put_Header is
         States : State_Array (0 .. Context_Size - 1) := [others => 128];

         procedure U (Value : Natural) is
         begin
            Put_Symbol (C, S.Bytes, States, Value, Signed => False);
         end U;
      begin
         if S.Column = 0 and then S.Row = 0 then
            declare
               First : Unsigned_8 := 128;
            begin
               Put_Bit (C, S.Bytes, First, Key);
            end;
         end if;
         if not Coder.Golomb then
            C.Next := Better'Access;
         end if;
         U (S.Column);
         U (S.Row);
         U (0);
         U (0);
         for K in 1 .. (if Coder.Shape.Has (4) then 3 else 2) loop
            U (0);   --  the only set of tables
         end loop;
         U (if not Info.Interlaced then 3 elsif Info.Top_First then 1 else 2);
         U (if Info.Aspect_Known then Natural (Info.Sample_Aspect.Numerator) else 0);
         U (if Info.Aspect_Known then Natural (Info.Sample_Aspect.Denominator) else 1);
      end Put_Header;
   begin
      S.Bytes.Fill := 0;
      if Key then
         for K in Slot loop
            if S.States (K) /= null then
               S.States (K).all := [others => 128];
            elsif S.Rice (K) /= null then
               S.Rice (K).all := [others => (others => <>)];
            end if;
         end loop;
      end if;
      Put_Header;
      if Coder.Golomb then
         Finish_Marked (C, S.Bytes);
      end if;
      for P in Samples.Component loop
         if Coder.Shape.Has (P) then
            Clear_Rows (P);
         end if;
      end loop;
      if RGB then
         declare
            type Row_Set is array (Samples.Component) of Samples.Sample_Row (0 .. S.Width - 1);
            Source : Row_Set;
            --  With 9 to 15 bits and without alpha, green and blue change places (figure 9).
            Changed : constant Boolean := Coder.Bits in 9 .. 15 and then not Coder.Shape.Has (4);
            Base    : constant Samples.Component := (if Changed then 2 else 1);
            Other   : constant Samples.Component := (if Changed then 1 else 2);
         begin
            for Y in 0 .. S.Height - 1 loop
               for P in Samples.Component loop
                  if Coder.Shape.Has (P) then
                     Samples.Read_Row (Storage, Info, Coder.Shape, P, S.Y + Y, S.X, Source (P));
                  end if;
               end loop;
               for X in 0 .. S.Width - 1 loop
                  declare
                     G  : constant Integer := Integer (Source (Base) (X) and Mask);
                     Cb : constant Integer := Integer (Source (Other) (X) and Mask) - G;
                     Cr : constant Integer := Integer (Source (3) (X) and Mask) - G;
                  begin
                     Row_Of (1, Y, 0) (X) := G + Half (Half (Cb + Cr));
                     Row_Of (2, Y, 0) (X) := Cb + 2 ** Coder.Bits;
                     Row_Of (3, Y, 0) (X) := Cr + 2 ** Coder.Bits;
                  end;
               end loop;
               if Coder.Shape.Has (4) then
                  for X in 0 .. S.Width - 1 loop
                     Row_Of (4, Y, 0) (X) := Integer (Source (4) (X) and Mask);
                  end loop;
               end if;
               for P in Samples.Component loop
                  if Coder.Shape.Has (P) then
                     Put_Row (P, Y, S.Width);
                  end if;
               end loop;
            end loop;
         end;
      else
         for P in Samples.Component loop
            if Coder.Shape.Has (P) then
               declare
                  Fewer  : constant Boolean := P in 2 .. 3;
                  Across : constant Positive := (if Fewer then 2 ** Coder.Shape.Log2_H else 1);
                  Down   : constant Positive := (if Fewer then 2 ** Coder.Shape.Log2_V else 1);
                  Size   : constant Positive := (S.Width + Across - 1) / Across;
                  Source : Samples.Sample_Row (0 .. Size - 1);
               begin
                  Run := 0;
                  for Y in 0 .. (S.Height + Down - 1) / Down - 1 loop
                     Samples.Read_Row (Storage, Info, Coder.Shape, P, S.Y / Down + Y, S.X / Across, Source);
                     declare
                        Now : Line renames Row_Of (P, Y, 0).all;
                     begin
                        for X in Source'Range loop
                           Now (X) := Integer (Source (X) and Mask);
                        end loop;
                     end;
                     Put_Row (P, Y, Size);
                  end loop;
               end;
            end if;
         end loop;
      end if;
      if Coder.Golomb then
         Put_Bits (W, S.Bytes, 0, (8 - W.Count) mod 8);
      else
         Finish_Marked (C, S.Bytes);
      end if;
      --  The footer (section 4.9).
      declare
         Size : constant Unsigned_32 := Unsigned_32 (S.Bytes.Fill);
      begin
         for K in reverse 0 .. 2 loop
            Put (S.Bytes, Shift_Right (Size, 8 * K));
         end loop;
         Put (S.Bytes, 0);
         declare
            Sum : constant Unsigned_32 := Codecs.FFV1.CRC (S.Bytes.Data (1 .. S.Bytes.Fill));
         begin
            for K in reverse 0 .. 3 loop
               Put (S.Bytes, Shift_Right (Sum, 8 * K));
            end loop;
         end;
      end;
   end Encode_Slice;

   type Slice_Job (Coder : not null access FFV1_Encoder) is new Worker_Pools.Job with record
      Storage : Buffers.Shared_Buffer;
      Info    : Videolib.Frames.Frame_Info;
      Key     : Boolean := False;
   end record;

   overriding procedure Run (Item : in out Slice_Job; Part : Natural);

   overriding procedure Run (Item : in out Slice_Job; Part : Natural) is
   begin
      Encode_Slice (Item.Coder.all, Item.Coder.Slices (Part), Item.Storage, Item.Info, Item.Key);
   end Run;

   overriding procedure Encode
     (Coder  : in out FFV1_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code)
   is
      Key    : constant Boolean := Coder.Number mod Natural_64 (Coder.Interval) = 0;
      Work   : aliased Slice_Job (Coder'Unchecked_Access);
      Packet : Byte_Lists.Byte_List;
   begin
      Work.Storage := Frame_Bridge.Storage (Frame);
      Work.Info := Frame.Info;
      Work.Key := Key;
      Status := Ok;
      Work_Budget.Charge
        (Env.Work, Natural_64 (Work.Info.Visible_Width) * Natural_64 (Work.Info.Visible_Height), Status);
      if Status /= Ok then
         return;
      end if;
      if Env.Pool = null then
         for K in Coder.Slices'Range loop
            Run (Work, K);
         end loop;
      else
         Worker_Pools.Execute (Env.Pool.all, Work, Coder.Slices'Length);
      end if;
      for S of Coder.Slices.all loop
         if S.Bytes.Fill >= 2 ** 24 then
            --  Its size has 24 bits.
            Status := Over_Limit;
            return;
         end if;
         Packet.Add (S.Bytes.Data (1 .. S.Bytes.Fill));
      end loop;
      Sink.Emit (Packet, Coder.Number, Key);
      Coder.Number := Coder.Number + 1;
   end Encode;

   overriding procedure Flush
     (Coder  : in out FFV1_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code)
   is
      pragma Unreferenced (Coder, Env, Sink);
   begin
      Status := Ok;
   end Flush;

   overriding procedure Close (Coder : in out FFV1_Encoder) is
   begin
      Release (Coder);
   end Close;

end Videolib.Internal.Encoders.FFV1;
