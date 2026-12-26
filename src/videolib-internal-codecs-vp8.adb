with Videolib.Internal.Edge_Filters;
with Interfaces;
with Videolib.Internal.Row_Copies;
with Ada.Unchecked_Deallocation;
with Videolib.Colour;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Pixel_Formats;
with Videolib.Internal.Buffers;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Packet_Bridge;

package body Videolib.Internal.Codecs.VP8 is

   procedure Copy_Row is new Videolib.Internal.Row_Copies (Natural, Interfaces.Unsigned_8, Pixel_Array);

   use type Ada.Streams.Stream_Element;
   use type Videolib.Internal.Worker_Pools.Pool_Access;
   use type Ada.Streams.Stream_Element_Offset;
   use type Buffers.Byte_Array_Access;
   use Videolib.Diagnostics;

   Output_Alignment : constant := 16;

   ---------------------------------------------------------------------------------------------------------------
   --  Arithmetic of the reference algorithms.

   --  Arithmetic shift right (floor division by 2 ** N), as the RFC code assumes for ">>".
   function Shift (X : Integer; N : Natural) return Integer is
     (if X >= 0 then X / 2 ** N else -((-X - 1) / 2 ** N) - 1);

   function Clamp_255 (X : Integer) return Interfaces.Unsigned_8 is
     (if X < 0 then 0 elsif X > 255 then 255 else Interfaces.Unsigned_8 (X));

   function Clamp (X, Low, High : Integer) return Integer is (Integer'Max (Low, Integer'Min (High, X)));

   --  The value a 16-bit signed integer holds when X is stored in it (RFC 6386 section 14.1: dequantized
   --  coefficients and transform results are 16-bit).
   function Wrap_16 (X : Integer) return Integer is ((X + 32_768) mod 65_536 - 32_768);

   ---------------------------------------------------------------------------------------------------------------
   --  Boolean entropy decoder (RFC 6386 section 7.3). Reading past the end of a partition yields zero bytes.

   type Bool_Decoder is record
      Data  : Buffers.Byte_Array_Access;
      Next  : Byte_Offset := 1;
      Last  : Byte_Offset := 0;
      Value : Natural := 0;
      Span  : Natural := 255;
      Bits  : Natural := 0;
   end record;

   function Next_Byte (D : in out Bool_Decoder) return Natural is
   begin
      if D.Data /= null and then D.Next <= D.Last then
         D.Next := D.Next + 1;
         return Natural (D.Data (D.Next - 1));
      end if;
      return 0;
   end Next_Byte;

   procedure Start (D : out Bool_Decoder; Data : Buffers.Byte_Array_Access; First, Last : Byte_Offset) is
   begin
      D := (Data => Data, Next => First, Last => Last, Value => 0, Span => 255, Bits => 0);
      D.Value := Next_Byte (D) * 256;
      declare
         Low : constant Natural := Next_Byte (D);
      begin
         D.Value := D.Value + Low;
      end;
   end Start;

   --  The coded value of a conforming partition is below one (RFC 6386 section 7.3), so its first two bytes
   --  are below Span * 256; decoding keeps that true. A start that breaks it is malformed input, and decoding
   --  from it would let the value grow without bound.
   function Valid_Start (D : Bool_Decoder) return Boolean is (D.Value < D.Span * 256);

   function Read_Bool (D : in out Bool_Decoder; P : Prob) return Boolean is
      Split : constant Positive := 1 + (D.Span - 1) * P / 256;
      Big   : constant Positive := Split * 256;
      Bit   : Boolean;
   begin
      if D.Value >= Big then
         Bit := True;
         D.Span := D.Span - Split;
         D.Value := D.Value - Big;
      else
         Bit := False;
         D.Span := Split;
      end if;
      while D.Span < 128 loop
         D.Value := D.Value * 2;
         D.Span := D.Span * 2;
         D.Bits := D.Bits + 1;
         if D.Bits = 8 then
            D.Bits := 0;
            declare
               Low : constant Natural := Next_Byte (D);
            begin
               D.Value := D.Value + Low;
            end;
         end if;
      end loop;
      return Bit;
   end Read_Bool;

   function Bit (D : in out Bool_Decoder; P : Prob) return Natural is
   begin
      return (if Read_Bool (D, P) then 1 else 0);
   end Bit;

   function Flag (D : in out Bool_Decoder) return Boolean is
   begin
      return Read_Bool (D, 128);
   end Flag;

   --  An unsigned N-bit literal, most significant bit first.
   function Literal (D : in out Bool_Decoder; N : Natural) return Natural is
      Value : Natural := 0;
   begin
      for I in 1 .. N loop
         Value := Value * 2 + Bit (D, 128);
      end loop;
      return Value;
   end Literal;

   --  A flag, then (when set) an N-bit magnitude and a sign; 0 when the flag is clear.
   function Optional_Signed (D : in out Bool_Decoder; N : Natural) return Integer is
      Value : Integer;
   begin
      if not Flag (D) then
         return 0;
      end if;
      Value := Literal (D, N);
      return (if Flag (D) then -Value else Value);
   end Optional_Signed;

   type Tree is array (Natural range <>) of Integer;
   type Prob_List is array (Natural range <>) of Prob;

   --  Tree decoding (RFC 6386 section 8.1): positive entries are node indices, others negated leaf values.
   function Read_Tree (D : in out Bool_Decoder; T : Tree; P : Prob_List) return Natural is
      I : Integer := 0;
   begin
      loop
         I := T (I + Bit (D, P (P'First + I / 2)));
         exit when I <= 0;
      end loop;
      return -I;
   end Read_Tree;

   ---------------------------------------------------------------------------------------------------------------
   --  Trees and constant probabilities (RFC 6386 sections 8 to 17).

   --  Leaves are MB_Mode'Pos values (DC 0, V 1, H 2, TM 3, B 4).
   KF_Y_Mode_Tree : constant Tree := [-4, 2, 4, 6, 0, -1, -2, -3];
   Y_Mode_Tree    : constant Tree := [0, 2, 4, 6, -1, -2, -3, -4];
   UV_Mode_Tree   : constant Tree := [0, 2, -1, 4, -2, -3];

   --  Leaves are Intra_Bmode'Pos values.
   Bmode_Tree : constant Tree := [0, 2, -1, 4, -2, 6, 8, 12, -3, 10, -5, -6, -4, 14, -7, 16, -8, -9];

   Segment_Tree  : constant Tree := [2, 4, 0, -1, -2, -3];
   Small_MV_Tree : constant Tree := [2, 8, 4, 6, 0, -1, -2, -3, 10, 12, -4, -5, -6, -7];

   --  Leaves: 0 zero, 1 nearest, 2 near, 3 new, 4 split.
   MV_Ref_Tree : constant Tree := [0, 2, -1, 4, -2, 6, -3, -4];

   --  Leaves are partition identifiers: 0 top/bottom, 1 left/right, 2 quarters, 3 sixteen.
   Split_Tree : constant Tree := [-3, 2, -2, 4, 0, -1];

   --  Leaves: 0 left, 1 above, 2 zero, 3 new.
   Sub_MV_Tree : constant Tree := [0, 2, -1, 4, -2, -3];

   --  Leaves: 0 to 4 the literal values, 5 to 10 categories 1 to 6, 11 end of block.
   Coeff_Tree : constant Tree :=
     [-11, 2, 0, 4, -1, 6, 8, 12, -2, 10, -3, -4, 14, 16, -5, -6, 18, 20, -7, -8, -9, -10];
   End_Of_Block : constant := 11;

   KF_Y_Mode_Probs     : constant Prob_List := [145, 156, 163, 128];
   KF_UV_Mode_Probs    : constant Prob_List := [142, 114, 183];
   Default_Bmode_Probs : constant Prob_List := [120, 90, 79, 133, 87, 85, 80, 111, 151];
   Split_Probs         : constant Prob_List := [110, 111, 150];

   Default_Y_Mode  : constant Y_Mode_Probs := [112, 86, 140, 37];
   Default_UV_Mode : constant UV_Mode_Probs := [162, 101, 204];

   Default_MV : constant MV_Prob_Pair :=
     [[162, 128, 225, 146, 172, 147, 214, 39, 156, 128, 129, 132, 75, 145, 178, 206, 239, 254, 254],
      [164, 128, 204, 170, 119, 235, 140, 230, 228, 128, 130, 130, 74, 148, 180, 203, 236, 254, 254]];

   MV_Update_Probs : constant MV_Prob_Pair :=
     [[237, 246, 253, 253, 254, 254, 254, 254, 254, 254, 254, 254, 254, 254, 250, 250, 252, 254, 254],
      [231, 243, 245, 253, 254, 254, 254, 254, 254, 254, 254, 254, 254, 254, 251, 251, 254, 254, 254]];

   type Mode_Context_Table is array (0 .. 5, 0 .. 3) of Prob;
   Mode_Contexts : constant Mode_Context_Table :=
     [[7, 1, 1, 143], [14, 18, 14, 107], [135, 64, 57, 68], [60, 56, 128, 65], [159, 134, 128, 34],
      [234, 188, 128, 28]];

   type Sub_MV_Table is array (0 .. 4, 0 .. 2) of Prob;
   Sub_MV_Probs : constant Sub_MV_Table :=
     [[147, 136, 18], [106, 145, 1], [179, 121, 1], [223, 1, 34], [208, 1, 1]];

   type Partition_Table is array (0 .. 3, 0 .. 15) of Natural;
   Partitions_Of : constant Partition_Table :=
     [[0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1],
      [0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1],
      [0, 0, 1, 1, 0, 0, 1, 1, 2, 2, 3, 3, 2, 2, 3, 3],
      [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]];
   Partition_Parts : constant array (0 .. 3) of Positive := [2, 2, 4, 16];

   type Position_Table is array (0 .. 15) of Natural;
   Zigzag : constant Position_Table := [0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15];

   type Band_Table is array (0 .. 15) of Band;
   Bands : constant Band_Table := [0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6, 7];

   Cat_1 : constant Prob_List := [0 => 159];
   Cat_2 : constant Prob_List := [165, 145];
   Cat_3 : constant Prob_List := [173, 148, 140];
   Cat_4 : constant Prob_List := [176, 155, 140, 135];
   Cat_5 : constant Prob_List := [180, 157, 141, 134, 130];
   Cat_6 : constant Prob_List := [254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129];

   package Filters renames Videolib.Internal.Sample_Filters;

   type Filter_Taps is array (0 .. 5) of Integer;
   type Filter_Table is array (0 .. 7) of Filter_Taps;

   Six_Tap : constant Filter_Table :=
     [[0, 0, 128, 0, 0, 0], [0, -6, 123, 12, -1, 0], [2, -11, 108, 36, -8, 1], [0, -9, 93, 50, -6, 0],
      [3, -16, 77, 77, -16, 3], [0, -6, 50, 93, -9, 0], [1, -8, 36, 108, -11, 2], [0, -1, 12, 123, -6, 0]];

   Bilinear : constant Filter_Table :=
     [[0, 0, 128, 0, 0, 0], [0, 0, 112, 16, 0, 0], [0, 0, 96, 32, 0, 0], [0, 0, 80, 48, 0, 0],
      [0, 0, 64, 64, 0, 0], [0, 0, 48, 80, 0, 0], [0, 0, 32, 96, 0, 0], [0, 0, 16, 112, 0, 0]];

   ---------------------------------------------------------------------------------------------------------------
   --  Storage.

   procedure Free is new Ada.Unchecked_Deallocation (Pixel_Array, Pixel_Access);
   procedure Free is new Ada.Unchecked_Deallocation (MB_Grid, MB_Grid_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Row_Coeffs, Row_Coeffs_Access);

   --  The rows that may be in progress at the same time: 0 on the serial path, which needs no row store.
   function Row_Tasks (Codec : VP8_Decoder) return Natural is
     (if Codec.Workers = null then 0 else Worker_Pools.Helpers (Codec.Workers.all) + 1);

   procedure Release_Storage (Codec : in out VP8_Decoder) is
   begin
      for Slot of Codec.Pool loop
         for P of Slot loop
            Free (P.Data);
            P.Width := 0;
            P.Height := 0;
         end loop;
      end loop;
      Free (Codec.Grid);
      for Store of Codec.Row_Stores loop
         Free (Store);
      end loop;
      if Codec.Pool_Bytes + Codec.Grid_Bytes > 0 then
         Memory_Budget.Release (Codec.Account, Codec.Pool_Bytes + Codec.Grid_Bytes);
      end if;
      Codec.Pool_Bytes := 0;
      Codec.Grid_Bytes := 0;
      Codec.Width := 0;
      Codec.Height := 0;
      Codec.MB_Cols := 0;
      Codec.MB_Rows := 0;
      Codec.Has_Key := False;
   end Release_Storage;

   --  Allocate the four pictures, the macroblock grid and the row stores for a Width x Height stream.
   procedure Allocate (Codec : in out VP8_Decoder; Width, Height : Positive; Status : out Status_Code) is
      Cols       : constant Positive := (Width + 15) / 16;
      Rows       : constant Positive := (Height + 15) / 16;
      Luma       : constant Byte_Count := Byte_Count (Cols * 16) * Byte_Count (Rows * 16);
      Chroma     : constant Byte_Count := Byte_Count (Cols * 8) * Byte_Count (Rows * 8);
      Pool_Bytes : constant Byte_Count := 4 * (Luma + 2 * Chroma);
      Grid_Bytes : constant Byte_Count :=
        Byte_Count (Rows + 1) * Byte_Count (Cols + 1) * Byte_Count (MB_Info'Max_Size_In_Storage_Elements)
        + Byte_Count (Row_Tasks (Codec)) * Byte_Count (Cols) * Byte_Count (MB_Coeffs'Max_Size_In_Storage_Elements);
   begin
      Release_Storage (Codec);
      Memory_Budget.Reserve (Codec.Account, Pool_Bytes + Grid_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      Codec.Pool_Bytes := Pool_Bytes;
      Codec.Grid_Bytes := Grid_Bytes;
      begin
         for Slot of Codec.Pool loop
            Slot (1) := (Data => new Pixel_Array'(0 .. Natural (Luma) - 1 => 0), Width => Cols * 16,
                         Height => Rows * 16);
            for P in Plane_Index range 2 .. 3 loop
               Slot (P) := (Data => new Pixel_Array'(0 .. Natural (Chroma) - 1 => 0), Width => Cols * 8,
                            Height => Rows * 8);
            end loop;
         end loop;
         Codec.Grid := new MB_Grid (-1 .. Rows - 1, -1 .. Cols - 1);
         for K in 0 .. Row_Tasks (Codec) - 1 loop
            Codec.Row_Stores (K) := new Row_Coeffs'(0 .. Cols - 1 => [others => [others => 0]]);
         end loop;
      exception
         when Storage_Error =>
            Release_Storage (Codec);
            Status := Out_Of_Memory;
            return;
      end;
      Codec.Width := Width;
      Codec.Height := Height;
      Codec.MB_Cols := Cols;
      Codec.MB_Rows := Rows;
      Status := Ok;
   end Allocate;

   ---------------------------------------------------------------------------------------------------------------
   --  Transforms (RFC 6386 sections 14.3 and 14.4).


   procedure Inverse_WHT (Input : Block_Coeffs; Output : out Block_Coeffs) is
      T : Block_Coeffs;
   begin
      for I in 0 .. 3 loop
         declare
            A1 : constant Integer := Input (I) + Input (12 + I);
            B1 : constant Integer := Input (4 + I) + Input (8 + I);
            C1 : constant Integer := Input (4 + I) - Input (8 + I);
            D1 : constant Integer := Input (I) - Input (12 + I);
         begin
            T (I) := Wrap_16 (A1 + B1);
            T (4 + I) := Wrap_16 (C1 + D1);
            T (8 + I) := Wrap_16 (A1 - B1);
            T (12 + I) := Wrap_16 (D1 - C1);
         end;
      end loop;
      for I in 0 .. 3 loop
         declare
            R  : constant Natural := 4 * I;
            A1 : constant Integer := T (R) + T (R + 3);
            B1 : constant Integer := T (R + 1) + T (R + 2);
            C1 : constant Integer := T (R + 1) - T (R + 2);
            D1 : constant Integer := T (R) - T (R + 3);
         begin
            Output (R) := Wrap_16 (Shift (A1 + B1 + 3, 3));
            Output (R + 1) := Wrap_16 (Shift (C1 + D1 + 3, 3));
            Output (R + 2) := Wrap_16 (Shift (A1 - B1 + 3, 3));
            Output (R + 3) := Wrap_16 (Shift (D1 - C1 + 3, 3));
         end;
      end loop;
   end Inverse_WHT;

   Cos_Minus_1 : constant := 20_091;
   Sin_Root_2  : constant := 35_468;

   procedure Inverse_DCT (Input : Block_Coeffs; Output : out Block_Coeffs) is
      T : Block_Coeffs;
   begin
      for I in 0 .. 3 loop
         declare
            I4 : constant Integer := Input (4 + I);
            I12 : constant Integer := Input (12 + I);
            A1 : constant Integer := Input (I) + Input (8 + I);
            B1 : constant Integer := Input (I) - Input (8 + I);
            C1 : constant Integer := Shift (I4 * Sin_Root_2, 16) - (I12 + Shift (I12 * Cos_Minus_1, 16));
            D1 : constant Integer := I4 + Shift (I4 * Cos_Minus_1, 16) + Shift (I12 * Sin_Root_2, 16);
         begin
            T (I) := Wrap_16 (A1 + D1);
            T (12 + I) := Wrap_16 (A1 - D1);
            T (4 + I) := Wrap_16 (B1 + C1);
            T (8 + I) := Wrap_16 (B1 - C1);
         end;
      end loop;
      for I in 0 .. 3 loop
         declare
            R  : constant Natural := 4 * I;
            A1 : constant Integer := T (R) + T (R + 2);
            B1 : constant Integer := T (R) - T (R + 2);
            C1 : constant Integer :=
              Shift (T (R + 1) * Sin_Root_2, 16) - (T (R + 3) + Shift (T (R + 3) * Cos_Minus_1, 16));
            D1 : constant Integer :=
              T (R + 1) + Shift (T (R + 1) * Cos_Minus_1, 16) + Shift (T (R + 3) * Sin_Root_2, 16);
         begin
            Output (R) := Wrap_16 (Shift (A1 + D1 + 4, 3));
            Output (R + 3) := Wrap_16 (Shift (A1 - D1 + 4, 3));
            Output (R + 1) := Wrap_16 (Shift (B1 + C1 + 4, 3));
            Output (R + 2) := Wrap_16 (Shift (B1 - C1 + 4, 3));
         end;
      end loop;
   end Inverse_DCT;

   --  Add the inverse transform of Coeffs to the 4x4 block at (X, Y) of P (RFC 6386 section 14.5).
   procedure Add_Residual (P : Plane; X, Y : Natural; Coeffs : Block_Coeffs) is
      Residue : Block_Coeffs;
   begin
      if (for all C of Coeffs (1 .. 15) => C = 0) then
         if Coeffs (0) = 0 then
            return;
         end if;
         --  A lone first coefficient gives every sample the same residue.
         Residue := [others => Wrap_16 (Shift (Coeffs (0) + 4, 3))];
      else
         Inverse_DCT (Coeffs, Residue);
      end if;
      for R in 0 .. 3 loop
         for C in 0 .. 3 loop
            declare
               At_Pixel : constant Natural := (Y + R) * P.Width + X + C;
            begin
               P.Data (At_Pixel) := Clamp_255 (Integer (P.Data (At_Pixel)) + Residue (4 * R + C));
            end;
         end loop;
      end loop;
   end Add_Residual;

   ---------------------------------------------------------------------------------------------------------------
   --  Intra prediction (RFC 6386 section 12).

   type Edge_Row is array (-1 .. 19) of Integer;
   type Edge_Column is array (0 .. 15) of Integer;

   function Pixel (P : Plane; X, Y : Natural) return Integer is (Integer (P.Data (Y * P.Width + X)));

   procedure Put (P : Plane; X, Y : Natural; Value : Integer) is
   begin
      P.Data (Y * P.Width + X) := Clamp_255 (Value);
   end Put;

   procedure Put_Row (P : Plane; X, Y : Natural; Row : Pixel_Array) is
      To : constant Natural := Y * P.Width + X;
   begin
      P.Data (To .. To + Row'Length - 1) := Row;
   end Put_Row;

   --  The row above and the column left of the Size x Size block at (X, Y), with the out-of-frame values
   --  127 (above, including the corner on the top row) and 129 (left, including the corner below the top
   --  row). Above (Size .. Size + 3) is the above-right extension used by subblock prediction: the row above
   --  the next macroblock, or its last pixel repeated in the rightmost column, or 127 on the top row.
   procedure Edges
     (P       : Plane;
      X, Y    : Natural;
      Size    : Positive;
      Top     : Boolean;
      Left    : Boolean;
      Right   : Boolean;
      Above   : out Edge_Row;
      Beside  : out Edge_Column) is
   begin
      Above := [others => 127];
      Beside := [others => 129];
      if not Top then
         Above (-1) := (if Left then 129 else Pixel (P, X - 1, Y - 1));
         for C in 0 .. Size - 1 loop
            Above (C) := Pixel (P, X + C, Y - 1);
         end loop;
         if Size = 16 then
            for C in 16 .. 19 loop
               Above (C) := (if Right then Pixel (P, X + 15, Y - 1) else Pixel (P, X + C, Y - 1));
            end loop;
         end if;
      end if;
      if not Left then
         for R in 0 .. Size - 1 loop
            Beside (R) := Pixel (P, X - 1, Y + R);
         end loop;
      end if;
   end Edges;

   --  Whole-block prediction for luma (Size 16) and chroma (Size 8).
   procedure Predict_Block
     (P      : Plane;
      X, Y   : Natural;
      Size   : Positive;
      Mode   : Intra_Mode;
      Top    : Boolean;
      Left   : Boolean;
      Above  : Edge_Row;
      Beside : Edge_Column)
   is
      Log : constant Natural := (if Size = 16 then 4 else 3);
   begin
      case Mode is
         when DC_Pred =>
            declare
               Sum   : Integer := 0;
               Value : Integer;
            begin
               if not Top then
                  for C in 0 .. Size - 1 loop
                     Sum := Sum + Above (C);
                  end loop;
               end if;
               if not Left then
                  for R in 0 .. Size - 1 loop
                     Sum := Sum + Beside (R);
                  end loop;
               end if;
               if Top and then Left then
                  Value := 128;
               elsif Top or else Left then
                  Value := (Sum + 2 ** (Log - 1)) / 2 ** Log;
               else
                  Value := (Sum + 2 ** Log) / 2 ** (Log + 1);
               end if;
               for R in 0 .. Size - 1 loop
                  Put_Row (P, X, Y + R, [0 .. Size - 1 => Clamp_255 (Value)]);
               end loop;
            end;
         when V_Pred =>
            declare
               Row : constant Pixel_Array (0 .. Size - 1) := [for C in 0 .. Size - 1 => Clamp_255 (Above (C))];
            begin
               for R in 0 .. Size - 1 loop
                  Put_Row (P, X, Y + R, Row);
               end loop;
            end;
         when H_Pred =>
            for R in 0 .. Size - 1 loop
               Put_Row (P, X, Y + R, [0 .. Size - 1 => Clamp_255 (Beside (R))]);
            end loop;
         when TM_Pred =>
            for R in 0 .. Size - 1 loop
               declare
                  Step : constant Integer := Beside (R) - Above (-1);
               begin
                  Put_Row (P, X, Y + R, [for C in 0 .. Size - 1 => Clamp_255 (Step + Above (C))]);
               end;
            end loop;
         when B_Pred =>
            raise Program_Error with "B_PRED is predicted per subblock";
      end case;
   end Predict_Block;

   type Sub_Above is array (-1 .. 7) of Integer;
   type Sub_Left is array (0 .. 3) of Integer;
   type Sub_Block is array (0 .. 3, 0 .. 3) of Integer;

   function Avg_3 (X, Y, Z : Integer) return Integer is ((X + Y + Y + Z + 2) / 4);
   function Avg_2 (X, Y : Integer) return Integer is ((X + Y + 1) / 2);

   --  The subblock modes of RFC 6386 section 12.3.
   procedure Predict_Subblock (Mode : Intra_Bmode; A : Sub_Above; L : Sub_Left; B : out Sub_Block) is
      P : constant Integer := A (-1);
      E : constant array (0 .. 8) of Integer := [L (3), L (2), L (1), L (0), P, A (0), A (1), A (2), A (3)];
   begin
      case Mode is
         when B_DC =>
            declare
               V : Integer := 4;
            begin
               for I in 0 .. 3 loop
                  V := V + A (I) + L (I);
               end loop;
               B := [others => [others => V / 8]];
            end;
         when B_TM =>
            for R in 0 .. 3 loop
               for C in 0 .. 3 loop
                  B (R, C) := Integer (Clamp_255 (L (R) + A (C) - P));
               end loop;
            end loop;
         when B_VE =>
            for C in 0 .. 3 loop
               for R in 0 .. 3 loop
                  B (R, C) := Avg_3 (A (C - 1), A (C), A (C + 1));
               end loop;
            end loop;
         when B_HE =>
            for C in 0 .. 3 loop
               B (0, C) := Avg_3 (P, L (0), L (1));
               B (1, C) := Avg_3 (L (0), L (1), L (2));
               B (2, C) := Avg_3 (L (1), L (2), L (3));
               B (3, C) := Avg_3 (L (2), L (3), L (3));
            end loop;
         when B_LD =>
            for R in 0 .. 3 loop
               for C in 0 .. 3 loop
                  B (R, C) :=
                    (if R + C < 6 then Avg_3 (A (R + C), A (R + C + 1), A (R + C + 2))
                     else Avg_3 (A (6), A (7), A (7)));
               end loop;
            end loop;
         when B_RD =>
            for R in 0 .. 3 loop
               for C in 0 .. 3 loop
                  B (R, C) := Avg_3 (E (3 - R + C), E (4 - R + C), E (5 - R + C));
               end loop;
            end loop;
         when B_VR =>
            B (3, 0) := Avg_3 (E (1), E (2), E (3));
            B (2, 0) := Avg_3 (E (2), E (3), E (4));
            B (3, 1) := Avg_3 (E (3), E (4), E (5));
            B (1, 0) := B (3, 1);
            B (2, 1) := Avg_2 (E (4), E (5));
            B (0, 0) := B (2, 1);
            B (3, 2) := Avg_3 (E (4), E (5), E (6));
            B (1, 1) := B (3, 2);
            B (2, 2) := Avg_2 (E (5), E (6));
            B (0, 1) := B (2, 2);
            B (3, 3) := Avg_3 (E (5), E (6), E (7));
            B (1, 2) := B (3, 3);
            B (2, 3) := Avg_2 (E (6), E (7));
            B (0, 2) := B (2, 3);
            B (1, 3) := Avg_3 (E (6), E (7), E (8));
            B (0, 3) := Avg_2 (E (7), E (8));
         when B_VL =>
            B (0, 0) := Avg_2 (A (0), A (1));
            B (1, 0) := Avg_3 (A (0), A (1), A (2));
            B (2, 0) := Avg_2 (A (1), A (2));
            B (0, 1) := B (2, 0);
            B (1, 1) := Avg_3 (A (1), A (2), A (3));
            B (3, 0) := B (1, 1);
            B (2, 1) := Avg_2 (A (2), A (3));
            B (0, 2) := B (2, 1);
            B (3, 1) := Avg_3 (A (2), A (3), A (4));
            B (1, 2) := B (3, 1);
            B (2, 2) := Avg_2 (A (3), A (4));
            B (0, 3) := B (2, 2);
            B (3, 2) := Avg_3 (A (3), A (4), A (5));
            B (1, 3) := B (3, 2);
            B (2, 3) := Avg_3 (A (4), A (5), A (6));
            B (3, 3) := Avg_3 (A (5), A (6), A (7));
         when B_HD =>
            B (3, 0) := Avg_2 (E (0), E (1));
            B (3, 1) := Avg_3 (E (0), E (1), E (2));
            B (2, 0) := Avg_2 (E (1), E (2));
            B (3, 2) := B (2, 0);
            B (2, 1) := Avg_3 (E (1), E (2), E (3));
            B (3, 3) := B (2, 1);
            B (2, 2) := Avg_2 (E (2), E (3));
            B (1, 0) := B (2, 2);
            B (2, 3) := Avg_3 (E (2), E (3), E (4));
            B (1, 1) := B (2, 3);
            B (1, 2) := Avg_2 (E (3), E (4));
            B (0, 0) := B (1, 2);
            B (1, 3) := Avg_3 (E (3), E (4), E (5));
            B (0, 1) := B (1, 3);
            B (0, 2) := Avg_3 (E (4), E (5), E (6));
            B (0, 3) := Avg_3 (E (5), E (6), E (7));
         when B_HU =>
            B (0, 0) := Avg_2 (L (0), L (1));
            B (0, 1) := Avg_3 (L (0), L (1), L (2));
            B (0, 2) := Avg_2 (L (1), L (2));
            B (1, 0) := B (0, 2);
            B (0, 3) := Avg_3 (L (1), L (2), L (3));
            B (1, 1) := B (0, 3);
            B (1, 2) := Avg_2 (L (2), L (3));
            B (2, 0) := B (1, 2);
            B (1, 3) := Avg_3 (L (2), L (3), L (3));
            B (2, 1) := B (1, 3);
            B (2, 2) := L (3);
            B (2, 3) := L (3);
            B (3, 0) := L (3);
            B (3, 1) := L (3);
            B (3, 2) := L (3);
            B (3, 3) := L (3);
      end case;
   end Predict_Subblock;

   ---------------------------------------------------------------------------------------------------------------
   --  Inter prediction (RFC 6386 section 18). Reference pixels outside the macroblock-aligned plane repeat the
   --  nearest edge pixel.

   procedure Predict_Inter
     (Ref    : Plane;
      Dst    : Plane;
      X, Y   : Natural;
      W, H   : Positive;
      Vector : Motion_Vector;
      Taps   : Filter_Table)
   is
      FX : constant Natural := Vector.Col mod 8;
      FY : constant Natural := Vector.Row mod 8;
      IX : constant Integer := X + (Vector.Col - FX) / 8;
      IY : constant Integer := Y + (Vector.Row - FY) / 8;

      --  Whether the six-tap window of every sample lies inside the reference, so no position needs clamping.
      Inside : constant Boolean :=
        IX >= 2 and then IY >= 2 and then IX + W + 2 < Ref.Width and then IY + H + 2 < Ref.Height;

      function Fetch (C, R : Integer) return Integer is
        (if Inside then Integer (Ref.Data (R * Ref.Width + C))
         else Integer (Ref.Data (Clamp (R, 0, Ref.Height - 1) * Ref.Width + Clamp (C, 0, Ref.Width - 1))));

      --  The taps of a phase as those of an eight-tap filter.
      function Eight (Phase : Natural) return Filters.Tap_Set is
        [for K in Filters.Tap_Set'Range => (if K in Filter_Taps'Range then Filters.Tap (Taps (Phase) (K)) else 0)];
   begin
      pragma Assert ((for all K in Filter_Taps'Range => Taps (0) (K) = (if K = 2 then 128 else 0)),
                     "phase 0 of both filter tables is the sample itself");
      --  Phase 0 is the single tap 128, which (128 v + 64) >> 7 = v leaves unchanged: a pass with phase 0 is a copy
      --  and is skipped, giving the samples of the two-pass filter exactly.
      if FX = 0 and then FY = 0 then
         if IX >= 0 and then IY >= 0 and then IX + W <= Ref.Width and then IY + H <= Ref.Height then
            --  Rows of the reference itself.
            for R in 0 .. H - 1 loop
               declare
                  From : constant Natural := (IY + R) * Ref.Width + IX;
                  To   : constant Natural := (Y + R) * Dst.Width + X;
               begin
                  Dst.Data (To .. To + W - 1) := Ref.Data (From .. From + W - 1);
               end;
            end loop;
         else
            for R in 0 .. H - 1 loop
               for C in 0 .. W - 1 loop
                  Dst.Data ((Y + R) * Dst.Width + X + C) := Interfaces.Unsigned_8 (Fetch (IX + C, IY + R));
               end loop;
            end loop;
         end if;
         return;
      end if;
      declare
         Stride : constant := Filters.Stride;
         --  The block from two columns before to three after it, and the same rows around it.
         Around, Across, Final : Filters.Window;
      begin
         for R in (if FY = 0 then 2 else 0) .. (if FY = 0 then H + 1 else H + 4) loop
            if Inside then
               declare
                  From : constant Natural := (IY + R - 2) * Ref.Width + IX - 2;
               begin
                  Around (R * Stride .. R * Stride + W + 4) := Ref.Data (From .. From + W + 4);
               end;
            else
               for C in 0 .. W + 4 loop
                  Around (R * Stride + C) := Interfaces.Unsigned_8 (Fetch (IX + C - 2, IY + R - 2));
               end loop;
            end if;
         end loop;
         if FY = 0 then
            Filters.Filter (Around, 2 * Stride, 1, Eight (FX), W, H, Final);
         elsif FX = 0 then
            Filters.Filter (Around, 2, Stride, Eight (FY), W, H, Final);
         else
            Filters.Filter (Around, 0, 1, Eight (FX), W, H + 5, Across);
            Filters.Filter (Across, 0, Stride, Eight (FY), W, H, Final);
         end if;
         for R in 0 .. H - 1 loop
            declare
               To : constant Natural := (Y + R) * Dst.Width + X;
            begin
               Dst.Data (To .. To + W - 1) := Final (R * Stride .. R * Stride + W - 1);
            end;
         end loop;
      end;
   end Predict_Inter;

   ---------------------------------------------------------------------------------------------------------------
   --  Loop filter (RFC 6386 section 15).

   --  Filter Count samples (8 or 16) of an edge of P. Q0 is the index of the first pixel after the edge in the
   --  first segment, Across the index step across the edge and Along the step to the next segment.
   procedure Filter_Edge
     (P         : Plane;
      Q0        : Natural;
      Across    : Positive;
      Along     : Positive;
      Count     : Positive;
      Kind      : Edge_Filters.Filter_Kind;
      Edge      : Natural;
      Interior  : Natural;
      Hev_Limit : Natural) is
   begin
      for Part in 0 .. Count / 8 - 1 loop
         Edge_Filters.Filter
           (P.Data.all, Q0 + 8 * Part * Along, Across, Along, 8, Kind, Interfaces.Unsigned_16 (Edge),
            Interfaces.Unsigned_16 (Interior), Interfaces.Unsigned_16 (Hev_Limit));
      end loop;
   end Filter_Edge;

   ---------------------------------------------------------------------------------------------------------------
   --  Frame decoding.

   type Factor_Pair is array (0 .. 1) of Integer;
   type Dequant is record
      Y1, Y2, UV : Factor_Pair := [others => 0];
   end record;
   type Dequant_Table is array (0 .. 3) of Dequant;

   type Context_Set is array (0 .. 8) of Natural range 0 .. 1;
   type Context_Row is array (Natural range <>) of Context_Set;

   type Partition_Decoders is array (0 .. 7) of Bool_Decoder;
   type Sign_Biases is array (Reference) of Boolean;

   function Little_24 (Data : Byte_Array; At_Byte : Byte_Offset) return Natural is
     (Natural (Data (At_Byte)) + 256 * Natural (Data (At_Byte + 1)) + 65_536 * Natural (Data (At_Byte + 2)));

   procedure Decode_Frame
     (Codec   : in out VP8_Decoder;
      Env     : in out Environment;
      Data    : Buffers.Byte_Array_Access;
      First   : Byte_Offset;
      Last    : Byte_Offset;
      Key     : out Boolean;
      Shown   : out Boolean;
      Current : out Picture_Slot;
      Status  : out Status_Code)
   is
      Size        : constant Byte_Count := (if Last >= First then Byte_Count (Last - First + 1) else 0);
      Tag         : Natural;
      Version     : Natural;
      Part0       : Natural;
      Header_Size : Byte_Count;
      BD          : Bool_Decoder;
      Parts       : Partition_Decoders;
      Part_Count  : Positive := 1;

      Simple_Filter   : Boolean;
      Filter_Level    : Natural;
      Sharpness       : Natural;
      Q_Index         : Integer;
      Y1_DC, Y2_DC, Y2_AC, UV_DC, UV_AC : Integer;
      Refresh_Golden  : Boolean := True;
      Refresh_Alt     : Boolean := True;
      Refresh_Last    : Boolean := True;
      Refresh_Entropy : Boolean;
      Copy_Golden     : Natural := 0;
      Copy_Alt        : Natural := 0;
      Sign_Bias       : Sign_Biases := [others => False];
      Skip_Enabled    : Boolean;
      Prob_Skip       : Prob := 0;
      Prob_Intra      : Prob := 0;
      Prob_Last       : Prob := 0;
      Prob_Golden     : Prob := 0;
      Saved           : Entropy;
      Factors         : Dequant_Table;

      procedure Fail (Code : Diagnostic_Code; Detail : String; Result : Status_Code := Malformed) is
      begin
         Add (Env.Diagnostics, Code, Detail => "VP8: " & Detail);
         Status := Result;
      end Fail;

   begin
      Key := False;
      Shown := False;
      Current := 0;
      if Size < 3 then
         Fail (Codec_Bad_Bitstream, "frame shorter than its tag");
         return;
      end if;
      Tag := Little_24 (Data.all, First);
      Key := Tag mod 2 = 0;
      Version := (Tag / 2) mod 8;
      Shown := (Tag / 16) mod 2 = 1;
      Part0 := Tag / 32;
      Header_Size := (if Key then 10 else 3);
      if Version > 3 then
         Fail (Codec_Unsupported_Tool, "bitstream version" & Natural'Image (Version), Unsupported_Profile);
         return;
      elsif Size < Byte_Count (Part0) + Header_Size then
         Fail (Codec_Bad_Bitstream, "first partition larger than the frame");
         return;
      elsif not Key and then not Codec.Has_Key then
         Fail (Codec_Missing_Reference, "an inter frame needs a preceding key frame");
         return;
      end if;

      if Key then
         if Data (First + 3) /= 16#9D# or else Data (First + 4) /= 16#01# or else Data (First + 5) /= 16#2A# then
            Fail (Codec_Bad_Bitstream, "missing key frame start code");
            return;
         end if;
         declare
            Width  : constant Natural := Little_24 (Data.all, First + 6) mod 16_384;
            Height : constant Natural := (Natural (Data (First + 8)) + 256 * Natural (Data (First + 9))) mod 16_384;
         begin
            if Width = 0 or else Height = 0 then
               Fail (Codec_Bad_Bitstream, "zero frame size");
               return;
            elsif Env.Bounds.Max_Reference_Frames < 3 then
               Fail (Generic_Limit, "three reference pictures exceed Max_Reference_Frames", Over_Limit);
               return;
            elsif Width > Env.Bounds.Max_Side or else Height > Env.Bounds.Max_Side
              or else Positive_64 (Width) * Positive_64 (Height) > Env.Bounds.Max_Frame_Pixels
            then
               Fail (Generic_Limit, "frame size beyond the limits", Over_Limit);
               return;
            end if;
            if Width /= Codec.Width or else Height /= Codec.Height then
               if Codec.Width /= 0 then
                  Add (Env.Diagnostics, Codec_Dimension_Change, Warning,
                       "VP8 frame size changed to" & Natural'Image (Width) & " x" & Natural'Image (Height));
               end if;
               Allocate (Codec, Width, Height, Status);
               if Status = Out_Of_Memory then
                  Add (Env.Diagnostics, Out_Of_Memory_Condition, Detail => "VP8 frame buffers");
                  return;
               elsif Status /= Ok then
                  Add (Env.Diagnostics, Generic_Limit, Detail => "VP8 frame buffers exceed the memory budget");
                  return;
               end if;
            end if;
         end;
      end if;

      Start (BD, Data, First + Byte_Offset (Header_Size),
             First + Byte_Offset (Header_Size) + Byte_Offset (Part0) - 1);
      if not Valid_Start (BD) then
         Fail (Codec_Bad_Bitstream, "first partition does not start with a valid arithmetic code value");
         return;
      end if;

      --  Frame header (RFC 6386 section 9 and 19.2).
      if Key then
         declare
            Colour_Space : constant Natural := Literal (BD, 1);
            --  clamping_type 1 promises that no clamping is needed; clamping anyway gives the same result.
            Clamping     : constant Natural := Literal (BD, 1) with Unreferenced;
         begin
            if Colour_Space /= 0 then
               Fail (Codec_Unsupported_Tool, "reserved colour space", Unsupported_Profile);
               return;
            end if;
         end;
         Codec.Seg_Enabled := False;
         Codec.Seg_Update_Map := False;
         Codec.Seg_Abs := False;
         Codec.Seg_Quant := [others => 0];
         Codec.Seg_Filter := [others => 0];
         Codec.Delta_Enabled := False;
         Codec.Ref_Delta := [others => 0];
         Codec.Mode_Delta := [others => 0];
      end if;

      Codec.Seg_Enabled := Flag (BD);
      if Codec.Seg_Enabled then
         Codec.Seg_Update_Map := Flag (BD);
         declare
            Update_Data : constant Boolean := Flag (BD);
         begin
            if Update_Data then
               Codec.Seg_Abs := Flag (BD);
               for I in Segment_Values'Range loop
                  Codec.Seg_Quant (I) := Optional_Signed (BD, 7);
               end loop;
               for I in Segment_Values'Range loop
                  Codec.Seg_Filter (I) := Optional_Signed (BD, 6);
               end loop;
            end if;
         end;
         if Codec.Seg_Update_Map then
            for I in Tree_Probs'Range loop
               Codec.Seg_Tree (I) := (if Flag (BD) then Literal (BD, 8) else 255);
            end loop;
         end if;
      else
         Codec.Seg_Update_Map := False;
      end if;

      Simple_Filter := Flag (BD);
      Filter_Level := Literal (BD, 6);
      Sharpness := Literal (BD, 3);
      Codec.Delta_Enabled := Flag (BD);
      if Codec.Delta_Enabled and then Flag (BD) then
         for I in Delta_Values'Range loop
            if Flag (BD) then
               Codec.Ref_Delta (I) := Literal (BD, 6);
               if Flag (BD) then
                  Codec.Ref_Delta (I) := -Codec.Ref_Delta (I);
               end if;
            end if;
         end loop;
         for I in Delta_Values'Range loop
            if Flag (BD) then
               Codec.Mode_Delta (I) := Literal (BD, 6);
               if Flag (BD) then
                  Codec.Mode_Delta (I) := -Codec.Mode_Delta (I);
               end if;
            end if;
         end loop;
      end if;

      --  Token partitions follow the first partition: N - 1 three-byte sizes, then the data.
      Part_Count := 2 ** Literal (BD, 2);
      declare
         Table     : constant Byte_Offset := First + Byte_Offset (Header_Size) + Byte_Offset (Part0);
         Remaining : Byte_Count := Size - Header_Size - Byte_Count (Part0);
         At_Data   : Byte_Offset := Table + Byte_Offset (3 * (Part_Count - 1));
      begin
         if Remaining < Byte_Count (3 * (Part_Count - 1)) then
            Fail (Codec_Bad_Bitstream, "partition sizes truncated", Truncated);
            return;
         end if;
         Remaining := Remaining - Byte_Count (3 * (Part_Count - 1));
         for I in 0 .. Part_Count - 1 loop
            declare
               Length : constant Byte_Count :=
                 (if I < Part_Count - 1 then Byte_Count (Little_24 (Data.all, Table + Byte_Offset (3 * I)))
                  else Remaining);
            begin
               if Length > Remaining then
                  Fail (Codec_Bad_Bitstream, "token partition" & Natural'Image (I) & " truncated", Truncated);
                  return;
               end if;
               Start (Parts (I), Data, At_Data, At_Data + Byte_Offset (Length) - 1);
               if not Valid_Start (Parts (I)) then
                  Fail (Codec_Bad_Bitstream, "token partition" & Natural'Image (I)
                        & " does not start with a valid arithmetic code value");
                  return;
               end if;
               At_Data := At_Data + Byte_Offset (Length);
               Remaining := Remaining - Length;
            end;
         end loop;
      end;

      Q_Index := Literal (BD, 7);
      Y1_DC := Optional_Signed (BD, 4);
      Y2_DC := Optional_Signed (BD, 4);
      Y2_AC := Optional_Signed (BD, 4);
      UV_DC := Optional_Signed (BD, 4);
      UV_AC := Optional_Signed (BD, 4);

      if not Key then
         Refresh_Golden := Flag (BD);
         Refresh_Alt := Flag (BD);
         Copy_Golden := (if Refresh_Golden then 0 else Literal (BD, 2));
         Copy_Alt := (if Refresh_Alt then 0 else Literal (BD, 2));
         Sign_Bias (2) := Flag (BD);
         Sign_Bias (3) := Flag (BD);
      end if;
      Refresh_Entropy := Flag (BD);
      if not Key then
         Refresh_Last := Flag (BD);
      end if;

      if Key then
         Codec.Probs := (Coeff => Default_Coeff_Probs, MV => Default_MV, Y_Mode => Default_Y_Mode,
                         UV_Mode => Default_UV_Mode);
      end if;
      Saved := Codec.Probs;

      for I in Block_Type loop
         for J in Band loop
            for K in Context loop
               for L in Token_Node loop
                  if Read_Bool (BD, Coeff_Update_Probs (I, J, K, L)) then
                     Codec.Probs.Coeff (I, J, K, L) := Literal (BD, 8);
                  end if;
               end loop;
            end loop;
         end loop;
      end loop;

      Skip_Enabled := Flag (BD);
      if Skip_Enabled then
         Prob_Skip := Literal (BD, 8);
      end if;
      if not Key then
         Prob_Intra := Literal (BD, 8);
         Prob_Last := Literal (BD, 8);
         Prob_Golden := Literal (BD, 8);
         if Flag (BD) then
            for I in Y_Mode_Probs'Range loop
               Codec.Probs.Y_Mode (I) := Literal (BD, 8);
            end loop;
         end if;
         if Flag (BD) then
            for I in UV_Mode_Probs'Range loop
               Codec.Probs.UV_Mode (I) := Literal (BD, 8);
            end loop;
         end if;
         for I in MV_Prob_Pair'Range loop
            for J in MV_Probs'Range loop
               if Read_Bool (BD, MV_Update_Probs (I) (J)) then
                  declare
                     V : constant Natural := Literal (BD, 7);
                  begin
                     Codec.Probs.MV (I) (J) := (if V = 0 then 1 else 2 * V);
                  end;
               end if;
            end loop;
         end loop;
      end if;

      --  Dequantization factors per segment (RFC 6386 sections 9.6 and 14.1).
      for S in Dequant_Table'Range loop
         declare
            Q : Integer := Q_Index;
            function DC (Q : Integer) return Integer is (DC_Quant (Clamp (Q, 0, 127)));
            function AC (Q : Integer) return Integer is (AC_Quant (Clamp (Q, 0, 127)));
         begin
            if Codec.Seg_Enabled then
               Q := (if Codec.Seg_Abs then Codec.Seg_Quant (S) else Q + Codec.Seg_Quant (S));
            end if;
            Q := Clamp (Q, 0, 127);
            Factors (S).Y1 := [DC (Q + Y1_DC), AC (Q)];
            Factors (S).Y2 := [2 * DC (Q + Y2_DC), Integer'Max (8, AC (Q + Y2_AC) * 155 / 100)];
            Factors (S).UV := [Integer'Min (132, DC (Q + UV_DC)), AC (Q + UV_AC)];
         end;
      end loop;

      Status := Ok;

      --  The picture to decode into: one that no reference holds.
      for S in Picture_Slot loop
         if not Codec.Has_Key or else (S /= Codec.Last_Slot and then S /= Codec.Golden_Slot
                                       and then S /= Codec.Alt_Slot)
         then
            Current := S;
            exit;
         end if;
      end loop;

      declare
         Grid  : MB_Grid renames Codec.Grid.all;
         Cur   : Picture renames Codec.Pool (Current);
         Cols  : constant Positive := Codec.MB_Cols;
         Rows  : constant Positive := Codec.MB_Rows;
         Taps  : constant Filter_Table := (if Version = 0 then Six_Tap else Bilinear);
         Full_Pixel : constant Boolean := Version = 3;
         Above_Ctx : Context_Row (0 .. Cols - 1) := [others => [others => 0]];
         Left_Ctx  : Context_Set;

         function Slot_Of (R : Reference) return Picture_Slot is
           (case R is
               when 1 => Codec.Last_Slot,
               when 2 => Codec.Golden_Slot,
               when others => Codec.Alt_Slot);

         --  The subblock mode context of block B from the macroblock above or to the left (RFC 6386 section
         --  11.3): their subblock modes, or the equivalent of a whole-block mode.
         function Above_Mode (Row, Col : Integer; B : Natural) return Intra_Bmode is
           (if B >= 4 then Grid (Row, Col).Bmodes (B - 4) else Grid (Row - 1, Col).Bmodes (B + 12));

         function Left_Mode (Row, Col : Integer; B : Natural) return Intra_Bmode is
           (if B mod 4 /= 0 then Grid (Row, Col).Bmodes (B - 1) else Grid (Row, Col - 1).Bmodes (B + 3));

         function Whole_To_Sub (M : MB_Mode) return Intra_Bmode is
           (case M is
               when V_Pred => B_VE,
               when H_Pred => B_HE,
               when TM_Pred => B_TM,
               when others => B_DC);

         --  Motion vector decoding (RFC 6386 section 17).
         function Read_Component (P : MV_Probs) return Integer is
            X : Natural := 0;
         begin
            if Read_Bool (BD, P (0)) then
               for I in 0 .. 2 loop
                  X := X + Bit (BD, P (9 + I)) * 2 ** I;
               end loop;
               for I in reverse 4 .. 9 loop
                  X := X + Bit (BD, P (9 + I)) * 2 ** I;
               end loop;
               if X < 16 or else Read_Bool (BD, P (9 + 3)) then
                  X := X + 8;
               end if;
            else
               X := Read_Tree (BD, Small_MV_Tree, Prob_List (P (2 .. 8)));
            end if;
            if X /= 0 and then Read_Bool (BD, P (1)) then
               return -(2 * X);
            end if;
            return 2 * X;
         end Read_Component;

         function Read_MV return Motion_Vector is
            Row : constant Integer := Read_Component (Codec.Probs.MV (0));
         begin
            return (Row => Row, Col => Read_Component (Codec.Probs.MV (1)));
         end Read_MV;

         procedure Inter_Modes (Row, Col : Natural; M : in out MB_Info) is
            Above      : MB_Info renames Grid (Row - 1, Col);
            Left       : MB_Info renames Grid (Row, Col - 1);
            Above_Left : MB_Info renames Grid (Row - 1, Col - 1);
            Near       : array (0 .. 3) of Motion_Vector := [others => (0, 0)];
            Counts     : array (0 .. 3) of Natural := [others => 0];
            Last_Found : Natural := 0;
            To_Left    : constant Integer := -((Col + 1) * 128);
            To_Right   : constant Integer := (Cols - Col) * 128;
            To_Top     : constant Integer := -((Row + 1) * 128);
            To_Bottom  : constant Integer := (Rows - Row) * 128;

            function Clamped (V : Motion_Vector) return Motion_Vector is
              ((Row => Clamp (V.Row, To_Top, To_Bottom), Col => Clamp (V.Col, To_Left, To_Right)));

            function Biased (N : MB_Info) return Motion_Vector is
              (if Sign_Bias (N.Ref) /= Sign_Bias (M.Ref) then (Row => -N.MV.Row, Col => -N.MV.Col) else N.MV);

            procedure Census (N : MB_Info; Weight : Positive; First_Neighbour : Boolean) is
            begin
               if N.Ref = 0 then
                  return;
               end if;
               if N.MV /= (0, 0) then
                  declare
                     V : constant Motion_Vector := Biased (N);
                  begin
                     if First_Neighbour or else V /= Near (Last_Found) then
                        Last_Found := Last_Found + 1;
                        Near (Last_Found) := V;
                     end if;
                     Counts (Last_Found) := Counts (Last_Found) + Weight;
                  end;
               elsif First_Neighbour then
                  --  The above neighbour's zero vector counts where the cursor stands, which is index 0.
                  Counts (Last_Found) := Counts (Last_Found) + Weight;
               else
                  Counts (0) := Counts (0) + Weight;
               end if;
            end Census;

            Probs : Prob_List (0 .. 3);
            Mode  : Natural;
         begin
            M.Ref := (if Read_Bool (BD, Prob_Last) then 2 + Bit (BD, Prob_Golden) else 1);

            --  find_near_mvs (RFC 6386 section 16.3).
            Census (Above, 2, True);
            Census (Left, 2, False);
            Census (Above_Left, 1, False);
            if Counts (3) > 0 and then Near (Last_Found) = Near (1) then
               Counts (1) := Counts (1) + 1;
            end if;
            Counts (3) := (Boolean'Pos (Above.Y_Mode = Split_MV) + Boolean'Pos (Left.Y_Mode = Split_MV)) * 2
              + Boolean'Pos (Above_Left.Y_Mode = Split_MV);
            if Counts (2) > Counts (1) then
               declare
                  T : constant Natural := Counts (1);
                  V : constant Motion_Vector := Near (1);
               begin
                  Counts (1) := Counts (2);
                  Counts (2) := T;
                  Near (1) := Near (2);
                  Near (2) := V;
               end;
            end if;
            if Counts (1) >= Counts (0) then
               Near (0) := Near (1);
            end if;
            for I in Probs'Range loop
               Probs (I) := Mode_Contexts (Counts (I), I);
            end loop;

            Mode := Read_Tree (BD, MV_Ref_Tree, Probs);
            case Mode is
               when 0 =>
                  M.Y_Mode := Zero_MV;
                  M.MV := (0, 0);
               when 1 =>
                  M.Y_Mode := Nearest_MV;
                  M.MV := Clamped (Near (1));
               when 2 =>
                  M.Y_Mode := Near_MV;
                  M.MV := Clamped (Near (2));
               when 3 =>
                  M.Y_Mode := New_MV;
                  declare
                     Best  : constant Motion_Vector := Clamped (Near (0));
                     Offset : constant Motion_Vector := Read_MV;
                  begin
                     M.MV := (Row => Best.Row + Offset.Row, Col => Best.Col + Offset.Col);
                  end;
               when others =>
                  M.Y_Mode := Split_MV;
                  declare
                     Best      : constant Motion_Vector := Clamped (Near (0));
                     Partition : constant Natural := Read_Tree (BD, Split_Tree, Split_Probs);
                     Filled    : array (0 .. 15) of Boolean := [others => False];
                  begin
                     for J in 0 .. Partition_Parts (Partition) - 1 loop
                        declare
                           K : Natural := 0;
                        begin
                           while Partitions_Of (Partition, K) /= J loop
                              K := K + 1;
                           end loop;
                           declare
                              L_MV : constant Motion_Vector :=
                                (if K mod 4 /= 0 then M.MVs (K - 1)
                                 elsif Left.Y_Mode = Split_MV then Left.MVs (K + 3) else Left.MV);
                              A_MV : constant Motion_Vector :=
                                (if K >= 4 then M.MVs (K - 4)
                                 elsif Above.Y_Mode = Split_MV then Above.MVs (K + 12) else Above.MV);
                              Lez : constant Boolean := L_MV = (0, 0);
                              Aez : constant Boolean := A_MV = (0, 0);
                              Lea : constant Boolean := L_MV = A_MV;
                              Ctx : constant Natural :=
                                (if Lea and then Lez then 4 elsif Lea then 3 elsif Aez then 2 elsif Lez then 1 else 0);
                              Sub : constant Natural :=
                                Read_Tree (BD, Sub_MV_Tree,
                                           [Sub_MV_Probs (Ctx, 0), Sub_MV_Probs (Ctx, 1), Sub_MV_Probs (Ctx, 2)]);
                              V   : Motion_Vector;
                           begin
                              case Sub is
                                 when 0 =>
                                    V := L_MV;
                                 when 1 =>
                                    V := A_MV;
                                 when 2 =>
                                    V := (0, 0);
                                 when others =>
                                    declare
                                       Offset : constant Motion_Vector := Read_MV;
                                    begin
                                       V := (Row => Best.Row + Offset.Row, Col => Best.Col + Offset.Col);
                                    end;
                              end case;
                              for B in K .. 15 loop
                                 if Partitions_Of (Partition, B) = J then
                                    M.MVs (B) := V;
                                    Filled (B) := True;
                                 end if;
                              end loop;
                           end;
                        end;
                     end loop;
                     pragma Assert (for all F of Filled => F);
                     M.MV := M.MVs (15);
                  end;
            end case;
            M.UV_Mode := M.Y_Mode;
         end Inter_Modes;

         procedure Read_Modes (Row, Col : Natural) is
            M : MB_Info renames Grid (Row, Col);
         begin
            if Codec.Seg_Update_Map then
               M.Segment := Read_Tree (BD, Segment_Tree, Prob_List (Codec.Seg_Tree));
            elsif Key then
               M.Segment := 0;
            end if;
            M.Skip := (if Skip_Enabled then Read_Bool (BD, Prob_Skip) else False);
            if Key then
               M.Y_Mode := MB_Mode'Val (Read_Tree (BD, KF_Y_Mode_Tree, KF_Y_Mode_Probs));
               if M.Y_Mode = B_Pred then
                  for B in 0 .. 15 loop
                     declare
                        A : constant Intra_Bmode := Above_Mode (Row, Col, B);
                        L : constant Intra_Bmode := Left_Mode (Row, Col, B);
                        P : Prob_List (0 .. 8);
                     begin
                        for N in Bmode_Node loop
                           P (Natural (N)) := KF_Bmode_Probs (A, L, N);
                        end loop;
                        M.Bmodes (B) := Intra_Bmode'Val (Read_Tree (BD, Bmode_Tree, P));
                     end;
                  end loop;
               else
                  M.Bmodes := [others => Whole_To_Sub (M.Y_Mode)];
               end if;
               M.UV_Mode := MB_Mode'Val (Read_Tree (BD, UV_Mode_Tree, KF_UV_Mode_Probs));
               M.Ref := 0;
               M.MV := (0, 0);
            elsif Read_Bool (BD, Prob_Intra) then
               Inter_Modes (Row, Col, M);
            else
               M.Y_Mode := MB_Mode'Val (Read_Tree (BD, Y_Mode_Tree, Prob_List (Codec.Probs.Y_Mode)));
               if M.Y_Mode = B_Pred then
                  for B in 0 .. 15 loop
                     M.Bmodes (B) := Intra_Bmode'Val (Read_Tree (BD, Bmode_Tree, Default_Bmode_Probs));
                  end loop;
               else
                  M.Bmodes := [others => Whole_To_Sub (M.Y_Mode)];
               end if;
               M.UV_Mode := MB_Mode'Val (Read_Tree (BD, UV_Mode_Tree, Prob_List (Codec.Probs.UV_Mode)));
               M.Ref := 0;
               M.MV := (0, 0);
            end if;
         end Read_Modes;

         --  Coefficient tokens of one macroblock (RFC 6386 section 13).
         procedure Read_Tokens
           (TD : in out Bool_Decoder; M : in out MB_Info; Col : Natural; Coeffs : in out MB_Coeffs)
         is
            Above  : Context_Set renames Above_Ctx (Col);
            Q      : Dequant renames Factors (if Codec.Seg_Enabled then M.Segment else 0);
            Has_Y2 : constant Boolean := M.Y_Mode not in B_Pred | Split_MV;
            Any    : Boolean := False;

            procedure Block (Index : Natural; Kind : Block_Type; L_Ctx, A_Ctx : Natural; F : Factor_Pair) is
               First_Pos : constant Natural := (if Kind = 0 then 1 else 0);
               Pos       : Natural := First_Pos;
               Ctx       : Natural := Left_Ctx (L_Ctx) + Above (A_Ctx);
               Node      : Natural := 0;
               Token     : Natural;
               Value     : Natural;
            begin
               while Pos < 16 loop
                  --  Read the token, starting below the end-of-block branch after a zero token.
                  declare
                     I : Integer := Node;
                  begin
                     loop
                        I := Coeff_Tree (I + Bit (TD, Codec.Probs.Coeff (Kind, Bands (Pos), Context (Ctx),
                                                                         Token_Node (I / 2))));
                        exit when I <= 0;
                     end loop;
                     Token := -I;
                  end;
                  exit when Token = End_Of_Block;
                  if Token = 0 then
                     Ctx := 0;
                     Node := 2;
                  else
                     if Token <= 4 then
                        Value := Token;
                     else
                        declare
                           function Extra (P : Prob_List; Base : Natural) return Natural is
                              V : Natural := 0;
                           begin
                              for B of P loop
                                 V := V * 2 + Bit (TD, B);
                              end loop;
                              return Base + V;
                           end Extra;
                        begin
                           Value :=
                             (case Token is
                                 when 5 => Extra (Cat_1, 5),
                                 when 6 => Extra (Cat_2, 7),
                                 when 7 => Extra (Cat_3, 11),
                                 when 8 => Extra (Cat_4, 19),
                                 when 9 => Extra (Cat_5, 35),
                                 when others => Extra (Cat_6, 67));
                        end;
                     end if;
                     declare
                        Signed : constant Integer := (if Flag (TD) then -Value else Value);
                     begin
                        Coeffs (Index) (Zigzag (Pos)) := Wrap_16 (Signed * F (if Pos = 0 then 0 else 1));
                     end;
                     Ctx := (if Value = 1 then 1 else 2);
                     Node := 0;
                  end if;
                  Pos := Pos + 1;
               end loop;
               Left_Ctx (L_Ctx) := (if Pos > First_Pos then 1 else 0);
               Above (A_Ctx) := Left_Ctx (L_Ctx);
               Any := Any or else Pos > First_Pos;
            end Block;
         begin
            if Has_Y2 then
               Block (24, 1, 8, 8, Q.Y2);
            end if;
            for B in 0 .. 15 loop
               Block (B, (if Has_Y2 then 0 else 3), B / 4, B mod 4, Q.Y1);
            end loop;
            for B in 16 .. 19 loop
               Block (B, 2, 4 + (B - 16) / 2, 4 + (B - 16) mod 2, Q.UV);
            end loop;
            for B in 20 .. 23 loop
               Block (B, 2, 6 + (B - 20) / 2, 6 + (B - 20) mod 2, Q.UV);
            end loop;
            M.Coded := Any;
         end Read_Tokens;

         procedure Reconstruct (Row, Col : Natural; Coeffs : in out MB_Coeffs) is
            M      : MB_Info renames Grid (Row, Col);
            X      : constant Natural := Col * 16;
            Y      : constant Natural := Row * 16;
            CX     : constant Natural := Col * 8;
            CY     : constant Natural := Row * 8;
            Top    : constant Boolean := Row = 0;
            Left   : constant Boolean := Col = 0;
            Right  : constant Boolean := Col = Cols - 1;
            Has_Y2 : constant Boolean := M.Y_Mode not in B_Pred | Split_MV;
         begin
            if Has_Y2 then
               declare
                  DCs : Block_Coeffs;
               begin
                  Inverse_WHT (Coeffs (24), DCs);
                  for B in 0 .. 15 loop
                     Coeffs (B) (0) := DCs (B);
                  end loop;
               end;
            end if;

            if M.Ref = 0 then
               declare
                  Above  : Edge_Row;
                  Beside : Edge_Column;
               begin
                  Edges (Cur (1), X, Y, 16, Top, Left, Right, Above, Beside);
                  if M.Y_Mode = B_Pred then
                     for B in 0 .. 15 loop
                        declare
                           I  : constant Natural := B / 4;
                           J  : constant Natural := B mod 4;
                           SX : constant Natural := X + 4 * J;
                           SY : constant Natural := Y + 4 * I;
                           A  : Sub_Above;
                           L  : Sub_Left;
                           S  : Sub_Block;
                        begin
                           for K in Sub_Above'Range loop
                              declare
                                 C : constant Integer := 4 * J + K;
                              begin
                                 if I = 0 then
                                    A (K) := Above (C);
                                 elsif C = -1 then
                                    A (K) := Beside (4 * I - 1);
                                 elsif C <= 15 then
                                    A (K) := Pixel (Cur (1), X + C, SY - 1);
                                 else
                                    A (K) := Above (C);
                                 end if;
                              end;
                           end loop;
                           for R in Sub_Left'Range loop
                              L (R) := (if J = 0 then Beside (4 * I + R) else Pixel (Cur (1), SX - 1, SY + R));
                           end loop;
                           Predict_Subblock (M.Bmodes (B), A, L, S);
                           for R in 0 .. 3 loop
                              for C in 0 .. 3 loop
                                 Put (Cur (1), SX + C, SY + R, S (R, C));
                              end loop;
                           end loop;
                           Add_Residual (Cur (1), SX, SY, Coeffs (B));
                        end;
                     end loop;
                  else
                     Predict_Block (Cur (1), X, Y, 16, M.Y_Mode, Top, Left, Above, Beside);
                     for B in 0 .. 15 loop
                        Add_Residual (Cur (1), X + 4 * (B mod 4), Y + 4 * (B / 4), Coeffs (B));
                     end loop;
                  end if;
               end;
               for P in Plane_Index range 2 .. 3 loop
                  declare
                     Above  : Edge_Row;
                     Beside : Edge_Column;
                     Base   : constant Natural := (if P = 2 then 16 else 20);
                  begin
                     Edges (Cur (P), CX, CY, 8, Top, Left, Right, Above, Beside);
                     Predict_Block (Cur (P), CX, CY, 8, M.UV_Mode, Top, Left, Above, Beside);
                     for B in 0 .. 3 loop
                        Add_Residual (Cur (P), CX + 4 * (B mod 2), CY + 4 * (B / 2), Coeffs (Base + B));
                     end loop;
                  end;
               end loop;
            else
               declare
                  Ref : Picture renames Codec.Pool (Slot_Of (M.Ref));

                  function Full (V : Integer) return Integer is (if Full_Pixel then V - V mod 8 else V);
               begin
                  if M.Y_Mode = Split_MV then
                     for B in 0 .. 15 loop
                        Predict_Inter (Ref (1), Cur (1), X + 4 * (B mod 4), Y + 4 * (B / 4), 4, 4, M.MVs (B), Taps);
                     end loop;
                     for B in 0 .. 3 loop
                        declare
                           K : constant Natural := 2 * (B mod 2) + 8 * (B / 2);
                           SR : constant Integer := M.MVs (K).Row + M.MVs (K + 1).Row + M.MVs (K + 4).Row
                             + M.MVs (K + 5).Row;
                           SC : constant Integer := M.MVs (K).Col + M.MVs (K + 1).Col + M.MVs (K + 4).Col
                             + M.MVs (K + 5).Col;
                           V  : constant Motion_Vector :=
                             (Row => Full ((if SR < 0 then SR - 4 else SR + 4) / 8),
                              Col => Full ((if SC < 0 then SC - 4 else SC + 4) / 8));
                        begin
                           for P in Plane_Index range 2 .. 3 loop
                              Predict_Inter (Ref (P), Cur (P), CX + 4 * (B mod 2), CY + 4 * (B / 2), 4, 4, V, Taps);
                           end loop;
                        end;
                     end loop;
                  else
                     Predict_Inter (Ref (1), Cur (1), X, Y, 16, 16, M.MV, Taps);
                     declare
                        function Half (V : Integer) return Integer is
                          (Full (if V >= 0 then (V + 1) / 2 else (V - 1) / 2));
                        V : constant Motion_Vector := (Row => Half (M.MV.Row), Col => Half (M.MV.Col));
                     begin
                        for P in Plane_Index range 2 .. 3 loop
                           Predict_Inter (Ref (P), Cur (P), CX, CY, 8, 8, V, Taps);
                        end loop;
                     end;
                  end if;
               end;
               for B in 0 .. 15 loop
                  Add_Residual (Cur (1), X + 4 * (B mod 4), Y + 4 * (B / 4), Coeffs (B));
               end loop;
               for B in 0 .. 3 loop
                  Add_Residual (Cur (2), CX + 4 * (B mod 2), CY + 4 * (B / 2), Coeffs (16 + B));
                  Add_Residual (Cur (3), CX + 4 * (B mod 2), CY + 4 * (B / 2), Coeffs (20 + B));
               end loop;
            end if;
         end Reconstruct;

         --  Loop filter of one macroblock (RFC 6386 sections 15.1 and 15.4).
         procedure Filter_Macroblock (Row, Col : Natural) is
            M     : MB_Info renames Grid (Row, Col);
            Level : Integer := Filter_Level;
         begin
            if Codec.Seg_Enabled then
               Level := (if Codec.Seg_Abs then Codec.Seg_Filter (M.Segment) else Level + Codec.Seg_Filter (M.Segment));
            end if;
            Level := Clamp (Level, 0, 63);
            if Codec.Delta_Enabled then
               Level := Level + Codec.Ref_Delta (M.Ref);
               if M.Ref = 0 then
                  if M.Y_Mode = B_Pred then
                     Level := Level + Codec.Mode_Delta (0);
                  end if;
               elsif M.Y_Mode = Zero_MV then
                  Level := Level + Codec.Mode_Delta (1);
               elsif M.Y_Mode = Split_MV then
                  Level := Level + Codec.Mode_Delta (3);
               else
                  Level := Level + Codec.Mode_Delta (2);
               end if;
               Level := Clamp (Level, 0, 63);
            end if;
            if Level = 0 then
               return;
            end if;
            declare
               Interior : Natural := Level;
               Hev      : Natural := 0;
               Inner    : constant Boolean := M.Coded or else M.Y_Mode in B_Pred | Split_MV;
            begin
               if Sharpness > 0 then
                  Interior := Interior / (if Sharpness > 4 then 4 else 2);
                  Interior := Natural'Min (Interior, 9 - Sharpness);
               end if;
               Interior := Natural'Max (Interior, 1);
               if Level >= 40 then
                  Hev := (if Key then 2 else 3);
               elsif Level >= 20 then
                  Hev := (if Key then 1 else 2);
               elsif Level >= 15 then
                  Hev := 1;
               end if;
               declare
                  MB_Limit  : constant Natural := (Level + 2) * 2 + Interior;
                  Sub_Limit : constant Natural := Level * 2 + Interior;
               begin
                  for P in Plane_Index loop
                     exit when Simple_Filter and then P > 1;
                     declare
                        Pl    : Plane renames Cur (P);
                        Size  : constant Positive := (if P = 1 then 16 else 8);
                        PX    : constant Natural := Col * Size;
                        PY    : constant Natural := Row * Size;
                        W     : constant Positive := Pl.Width;
                        Base  : constant Natural := PY * W + PX;
                        MB_K  : constant Edge_Filters.Filter_Kind :=
                          (if Simple_Filter then Edge_Filters.Simple else Edge_Filters.Macroblock);
                        Sub_K : constant Edge_Filters.Filter_Kind :=
                          (if Simple_Filter then Edge_Filters.Simple else Edge_Filters.Narrow);
                     begin
                        if Col > 0 then
                           Filter_Edge (Pl, Base, 1, W, Size, MB_K, MB_Limit, Interior, Hev);
                        end if;
                        if Inner then
                           for E in 1 .. Size / 4 - 1 loop
                              Filter_Edge (Pl, Base + 4 * E, 1, W, Size, Sub_K, Sub_Limit, Interior, Hev);
                           end loop;
                        end if;
                        if Row > 0 then
                           Filter_Edge (Pl, Base, W, 1, Size, MB_K, MB_Limit, Interior, Hev);
                        end if;
                        if Inner then
                           for E in 1 .. Size / 4 - 1 loop
                              Filter_Edge (Pl, Base + 4 * E * W, W, 1, Size, Sub_K, Sub_Limit, Interior, Hev);
                           end loop;
                        end if;
                     end;
                  end loop;
               end;
            end;
         end Filter_Macroblock;

         --  Read the modes and the coefficients of one macroblock, the next one in raster order.
         procedure Read_Macroblock (Row, Col : Natural; Coeffs : out MB_Coeffs) is
            M : MB_Info renames Grid (Row, Col);
         begin
            Read_Modes (Row, Col);
            Coeffs := [others => [others => 0]];
            if M.Skip then
               for I in 0 .. 7 loop
                  Left_Ctx (I) := 0;
                  Above_Ctx (Col) (I) := 0;
               end loop;
               if M.Y_Mode not in B_Pred | Split_MV then
                  Left_Ctx (8) := 0;
                  Above_Ctx (Col) (8) := 0;
               end if;
               M.Coded := False;
            else
               Read_Tokens (Parts (Row mod Part_Count), M, Col, Coeffs);
            end if;
         end Read_Macroblock;

         --  The serial reference path: macroblocks in raster order, then the loop filter in raster order
         --  (RFC 6386 section 15).
         procedure Decode_Rows is
            Coeffs : MB_Coeffs;
         begin
            for Row in 0 .. Rows - 1 loop
               Work_Budget.Check (Env.Work, Status);
               if Status /= Ok then
                  return;
               end if;
               Left_Ctx := [others => 0];
               for Col in 0 .. Cols - 1 loop
                  Read_Macroblock (Row, Col, Coeffs);
                  Reconstruct (Row, Col, Coeffs);
               end loop;
            end loop;
            if Filter_Level > 0 then
               for Row in 0 .. Rows - 1 loop
                  for Col in 0 .. Cols - 1 loop
                     Filter_Macroblock (Row, Col);
                  end loop;
               end loop;
            end if;
         end Decode_Rows;

         --  The rows as a wavefront, one part each. Part r
         --
         --  - reads row r once row r - 1 is read: modes, contexts and the bool decoders go from row to row;
         --  - reconstructs macroblock (r, c) once (r - 1, c + 1) is reconstructed (or that whole row): intra
         --    prediction reads the row above as far as four samples into the next macroblock;
         --  - filters macroblock (r - 1, c - 1) once (r, c) is reconstructed and (r - 2, c) is filtered; the last part
         --    filters the last row too.
         --
         --  Prediction reads unfiltered samples. Filtering (r - 1, c - 1) writes luma rows 16 (r - 1) - 4 .. 16r - 1
         --  and columns 16 (c - 1) - 4 .. 16c - 1 only (chroma likewise at 8). What is still to be reconstructed reads
         --  there no more: (r, c + 1) and later ones read from column 16c + 15 on, row r - 1 is reconstructed to
         --  c + 1 at least and its later macroblocks read from column 16c + 31 on, and rows beyond r read only
         --  row r and below. Filtering keeps the raster order wherever two macroblocks share samples: those are
         --  neighbours, (r - 2, c - 2 .. c) are filtered before (r - 1, c - 1), and (r - 2, c + 1) and later ones
         --  share no sample with it. The samples are therefore those of the serial path.
         procedure Decode_Row_Wavefront is
            Stores        : constant Positive := Row_Tasks (Codec);
            Parsed        : Worker_Pools.Progress (Last_Part => Rows - 1);
            Reconstructed : Worker_Pools.Progress (Last_Part => Rows - 1);
            Filtered      : Worker_Pools.Progress (Last_Part => Rows - 1);
            Filtering     : constant Boolean := Filter_Level > 0;

            --  Progress is published every so many macroblocks and at a row's end: a waiter only waits longer.
            Step : constant := 4;

            --  Filter the macroblocks of a row; Above is what the row before it had finished when last asked.
            procedure Filter_Next (Row, Col : Natural; Above : in out Natural) is
            begin
               if Row > 0 and then Above < Natural'Min (Col + 2, Cols) then
                  Worker_Pools.Wait (Filtered, Row - 1, Natural'Min (Col + 2, Cols), Above);
               end if;
               Filter_Macroblock (Row, Col);
               if (Col + 1) mod Step = 0 or else Col = Cols - 1 then
                  Worker_Pools.Publish (Filtered, Row, Col + 1);
               end if;
            end Filter_Next;

            --  Release every part that waits for this one.
            procedure Release (Part : Natural) is
            begin
               Worker_Pools.Publish (Parsed, Part, 1);
               Worker_Pools.Publish (Reconstructed, Part, Cols);
               if Part > 0 then
                  Worker_Pools.Publish (Filtered, Part - 1, Cols);
               end if;
            end Release;

            type Row_Job is new Worker_Pools.Job with null record;

            overriding procedure Run (Item : in out Row_Job; Part : Natural);

            overriding procedure Run (Item : in out Row_Job; Part : Natural) is
               pragma Unreferenced (Item);
               Coeffs         : Row_Coeffs renames Codec.Row_Stores (Part mod Stores).all;
               Above          : Natural := 0;
               Above_Filtered : Natural := 0;
               Ignored        : Natural;
            begin
               if Part > 0 then
                  Worker_Pools.Wait (Parsed, Part - 1, 1, Ignored);
               end if;
               if Part >= Stores then
                  --  The row that used this store before.
                  Worker_Pools.Wait (Reconstructed, Part - Stores, Cols, Ignored);
               end if;
               --  Up to the publication of Parsed one part runs at a time, so it alone uses the budget and Status.
               Work_Budget.Check (Env.Work, Status);
               if Status /= Ok then
                  --  Cancelled or timed out: the later rows find the same status, the earlier ones finish.
                  Release (Part);
                  return;
               end if;
               Left_Ctx := [others => 0];
               for Col in 0 .. Cols - 1 loop
                  Read_Macroblock (Part, Col, Coeffs (Col));
               end loop;
               Worker_Pools.Publish (Parsed, Part, 1);

               for Col in 0 .. Cols - 1 loop
                  if Part > 0 and then Above < Natural'Min (Col + 2, Cols) then
                     Worker_Pools.Wait (Reconstructed, Part - 1, Natural'Min (Col + 2, Cols), Above);
                  end if;
                  Reconstruct (Part, Col, Coeffs (Col));
                  if (Col + 1) mod Step = 0 or else Col = Cols - 1 then
                     Worker_Pools.Publish (Reconstructed, Part, Col + 1);
                  end if;
                  if Filtering and then Part > 0 and then Col > 0 then
                     Filter_Next (Part - 1, Col - 1, Above_Filtered);
                  end if;
               end loop;
               if Filtering and then Part > 0 then
                  Filter_Next (Part - 1, Cols - 1, Above_Filtered);
               end if;
               if Filtering and then Part = Rows - 1 then
                  Above_Filtered := 0;
                  for Col in 0 .. Cols - 1 loop
                     Filter_Next (Part, Col, Above_Filtered);
                  end loop;
               end if;
            exception
               when others =>
                  --  Release the parts that wait for this one before the pool re-raises this in the caller.
                  Release (Part);
                  raise;
            end Run;

            Job : aliased Row_Job;
         begin
            Worker_Pools.Execute (Codec.Workers.all, Job, Rows);
         end Decode_Row_Wavefront;

      begin
         --  Charged before anything runs, so that the work limit answers the same on both paths.
         for Row in 0 .. Rows - 1 loop
            Work_Budget.Charge (Env.Work, Natural_64 (Cols) * 384, Status);
         end loop;
         if Filter_Level > 0 then
            Work_Budget.Charge (Env.Work, Natural_64 (Rows) * Natural_64 (Cols) * 256, Status);
         end if;
         if Status /= Ok then
            return;
         end if;
         if Codec.Workers = null or else Rows < 2 then
            Decode_Rows;
         else
            Decode_Row_Wavefront;
         end if;
         if Status /= Ok then
            return;
         end if;
      end;

      if not Refresh_Entropy then
         Codec.Probs := Saved;
      end if;

      --  Reference updates (RFC 6386 section 9.7), in the order of the reference decoder.
      if Key then
         Codec.Last_Slot := Current;
         Codec.Golden_Slot := Current;
         Codec.Alt_Slot := Current;
      else
         case Copy_Alt is
            when 1 => Codec.Alt_Slot := Codec.Last_Slot;
            when 2 => Codec.Alt_Slot := Codec.Golden_Slot;
            when others => null;
         end case;
         case Copy_Golden is
            when 1 => Codec.Golden_Slot := Codec.Last_Slot;
            when 2 => Codec.Golden_Slot := Codec.Alt_Slot;
            when others => null;
         end case;
         if Refresh_Golden then
            Codec.Golden_Slot := Current;
         end if;
         if Refresh_Alt then
            Codec.Alt_Slot := Current;
         end if;
         if Refresh_Last then
            Codec.Last_Slot := Current;
         end if;
      end if;
      Codec.Has_Key := True;
      Status := Ok;
   end Decode_Frame;

   ---------------------------------------------------------------------------------------------------------------

   overriding procedure Configure
     (Codec  : in out VP8_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code) is
   begin
      if Track.Codec /= Videolib.VP8 then
         Status := Invalid_Argument;
         return;
      end if;
      Release_Storage (Codec);
      Codec.Track := Track;
      Codec.Account := Env.Account;
      Codec.Workers := Env.Pool;
      Codec.Has_Key := False;
      Status := Ok;
   end Configure;

   overriding procedure Decode
     (Codec  : in out VP8_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      use Videolib.Pixel_Formats;
      Payload     : Buffers.Shared_Buffer;
      First, Last : Byte_Offset;
      P_Info      : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Item);
      Key, Shown  : Boolean;
      Current     : Picture_Slot;
   begin
      Packet_Bridge.Storage_Of (Item, Payload, First, Last);
      if Buffers.Is_Null (Payload) or else Last < First then
         Add (Env.Diagnostics, Codec_Bad_Bitstream, Detail => "VP8: empty frame");
         Status := Malformed;
         return;
      end if;
      Decode_Frame (Codec, Env, Payload.Data, First, Last, Key, Shown, Current, Status);
      if Status /= Ok then
         --  The references may be incomplete: decoding resumes at the next key frame.
         Codec.Has_Key := False;
         return;
      elsif not Shown then
         return;
      end if;

      declare
         Output  : Frame_Layout;
         Storage : Buffers.Shared_Buffer;
      begin
         Compute_Layout (YUV420_8, Codec.Width, Codec.Height, 8, Output_Alignment, Output, Status);
         if Status /= Ok then
            return;
         end if;
         Buffers.Allocate (Storage, Env.Account, Output.Total_Bytes, Status);
         if Status /= Ok then
            return;
         end if;
         declare
            Target : Byte_Array renames Storage.Data.all;
         begin
            for P in Plane_Index loop
               declare
                  Source : Plane renames Codec.Pool (Current) (P);
                  O      : constant Plane_Layout := Output.Planes (Plane_Number (P));
               begin
                  for Row in 0 .. O.Height - 1 loop
                     declare
                        To   : constant Byte_Offset := 1 + Byte_Offset (O.Offset + Byte_Count (Row) * O.Stride);
                        From : constant Natural := Row * Source.Width;
                     begin
                        Copy_Row (Source.Data (From .. From + O.Width - 1),
                                  Target (To .. To + Byte_Offset (O.Width) - 1));
                     end;
                  end loop;
               end;
            end loop;
         end;
         declare
            Info  : Videolib.Frames.Frame_Info;
            V     : Videolib.Tracks.Video_Description renames Codec.Track.Video;
            Coded : Videolib.Colour.Colour_Description;
         begin
            --  RFC 6386 section 9.2: colour space 0 is YCbCr as in ITU-R BT.601.
            Coded.Matrix := Videolib.Colour.BT601_Matrix;
            Coded.Matrix_Source := Videolib.Colour.From_Codec;
            Info.Layout := Output;
            Info.Visible_Width := Codec.Width;
            Info.Visible_Height := Codec.Height;
            Info.Aspect_Known := V.Aspect_Known;
            Info.Sample_Aspect := V.Sample_Aspect;
            Info.Display := V.Display;
            Info.Colour := Videolib.Colour.Merge (Coded, V.Colour, Env.Diagnostics);
            Info.PTS := (if P_Info.PTS.Known then P_Info.PTS else P_Info.DTS);
            Info.Duration := P_Info.Duration;
            Info.Time_Base := P_Info.Time_Base;
            Info.Keyframe := Key;
            Sink.Emit (Frame_Bridge.Make (Info, Storage));
         end;
      end;
      Status := Ok;
   end Decode;

   overriding procedure Flush
     (Codec  : in out VP8_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Status := Ok;
   end Flush;

   overriding procedure Reset (Codec : in out VP8_Decoder; Env : in out Environment) is
   begin
      Codec.Has_Key := False;
   end Reset;

   overriding procedure Close (Codec : in out VP8_Decoder) is
   begin
      Release_Storage (Codec);
   end Close;

end Videolib.Internal.Codecs.VP8;
