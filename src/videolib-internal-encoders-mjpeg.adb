with Ada.Unchecked_Deallocation;
with Jpeglib.Coefficients.Encoding;
with Jpeglib.Errors;
with Jpeglib.Results;
with Jpeglib.Streams;
with Videolib.Colour;
with Videolib.Diagnostics;
with Videolib.Internal.Buffers;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Work_Budget;
with Videolib.Internal.Worker_Pools;
with Videolib.Pixel_Formats;

package body Videolib.Internal.Encoders.MJPEG is

   use Videolib.Pixel_Formats;
   use type Byte_Offset;
   use type Samples.Colour_Model;
   use type Worker_Pools.Pool_Access;

   type Blocks_Access is access Jpeglib.Coefficients.DCT_Block_Array;

   type Cell is limited new Jpeglib.Streams.Destination with record
      Frame  : Videolib.Frames.Frame;
      Blocks : Blocks_Access;
      Bytes  : Byte_Lists.Byte_List;
      Good   : Boolean := False;
   end record;

   overriding function Write
     (Object : in out Cell; Buffer : Jpeglib.Streams.Byte_Array) return Jpeglib.Streams.Destination_Result;
   overriding function Offset (Object : Cell) return Jpeglib.Destination_Offset is
     (Jpeglib.Destination_Offset (Object.Bytes.Length));
   overriding function Flush (Object : in out Cell) return Jpeglib.Errors.Error is
     (Jpeglib.Errors.Make (Jpeglib.Errors.No_Error));

   procedure Free is new Ada.Unchecked_Deallocation (Jpeglib.Coefficients.DCT_Block_Array, Blocks_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Cell, Cell_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Cell_Array, Cells_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Level_Table, Level_Access);

   overriding function Write
     (Object : in out Cell; Buffer : Jpeglib.Streams.Byte_Array) return Jpeglib.Streams.Destination_Result
   is
      Copy : Byte_Array (1 .. Buffer'Length);
      K    : Byte_Offset := 0;
   begin
      for B of Buffer loop
         K := K + 1;
         Copy (K) := Byte (B);
      end loop;
      Object.Bytes.Add (Copy);
      return (Result => Jpeglib.Errors.Make (Jpeglib.Errors.No_Error), Count => Buffer'Length);
   end Write;

   ---------------------------------------------------------------------------------------------------------------
   --  Quantisation: the example tables of ISO/IEC 10918-1 Annex K, scaled as jpeglib and most programs do.

   Luma_Table : constant Quantiser :=
     [16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24, 40, 57, 69, 56,
      14, 17, 22, 29, 51, 87, 80, 62, 18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92,
      49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99];

   Chroma_Table : constant Quantiser :=
     [17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99, 99, 99, 99, 99,
      47, 66, 99, 99, 99, 99, 99, 99, others => 99];

   function Scaled (Table : Quantiser; Quality : Positive) return Quantiser is
      Scale : constant Integer_32 :=
        (if Quality < 50 then 5_000 / Integer_32 (Quality) else 200 - 2 * Integer_32 (Quality));
   begin
      return [for K in Table'Range => Integer_32'Max (1, Integer_32'Min (255, (Table (K) * Scale + 50) / 100))];
   end Scaled;

   ---------------------------------------------------------------------------------------------------------------
   --  Forward transform (ISO/IEC 10918-1 section A.3.3)

   type Block is array (0 .. 63) of Integer_32;

   --  cos (K * Pi / 16) / 2 in units of 2 ** -14.
   C1 : constant := 8_035;
   C2 : constant := 7_568;
   C3 : constant := 6_811;
   C4 : constant := 5_793;
   C5 : constant := 4_551;
   C6 : constant := 3_135;
   C7 : constant := 1_598;

   --  Transform eight values, Step apart from First on.
   procedure Transform (B : in out Block; First, Step : Natural)
   with Inline;

   procedure Transform (B : in out Block; First, Step : Natural) is
      function V (K : Natural) return Integer_32 is (B (First + K * Step));
      S0 : constant Integer_32 := V (0) + V (7);
      S1 : constant Integer_32 := V (1) + V (6);
      S2 : constant Integer_32 := V (2) + V (5);
      S3 : constant Integer_32 := V (3) + V (4);
      D0 : constant Integer_32 := V (0) - V (7);
      D1 : constant Integer_32 := V (1) - V (6);
      D2 : constant Integer_32 := V (2) - V (5);
      D3 : constant Integer_32 := V (3) - V (4);
   begin
      B (First) := (S0 + S1 + S2 + S3) * C4;
      B (First + 4 * Step) := (S0 - S1 - S2 + S3) * C4;
      B (First + 2 * Step) := (S0 - S3) * C2 + (S1 - S2) * C6;
      B (First + 6 * Step) := (S0 - S3) * C6 - (S1 - S2) * C2;
      B (First + Step) := D0 * C1 + D1 * C3 + D2 * C5 + D3 * C7;
      B (First + 3 * Step) := D0 * C3 - D1 * C7 - D2 * C1 - D3 * C5;
      B (First + 5 * Step) := D0 * C5 - D1 * C1 + D2 * C7 + D3 * C3;
      B (First + 7 * Step) := D0 * C7 - D1 * C5 + D2 * C3 - D3 * C1;
   end Transform;

   --  Four bits below one are kept between the two passes; what is left is in units of 2 ** -18.
   Kept   : constant := 4;
   Before : constant := 2 ** (14 - Kept);
   Unit   : constant := 2 ** (14 + Kept);

   procedure Quantise (B : in out Block; Q : Quantiser; Result : out Jpeglib.Coefficients.DCT_Block) is
   begin
      for Row in 0 .. 7 loop
         Transform (B, 8 * Row, 1);
      end loop;
      for V of B loop
         V := (V + (if V < 0 then -Before / 2 else Before / 2)) / Before;
      end loop;
      for Column in 0 .. 7 loop
         Transform (B, Column, 8);
      end loop;
      for K in B'Range loop
         declare
            Size : constant Integer_32 := Q (K) * Unit;
            Level : constant Integer_32 := (abs B (K) + Size / 2) / Size;
         begin
            Result (Jpeglib.Coefficient_Index (K))
              := Jpeglib.Coefficients.Quantized_Coefficient (if B (K) < 0 then -Level else Level);
         end;
      end loop;
   end Quantise;

   ---------------------------------------------------------------------------------------------------------------
   --  Colours

   function Clip (V : Integer_32) return Integer_32 is (Integer_32'Max (0, Integer_32'Min (255, V)));

   --  A / B rounded to the nearest number, halves away from zero.
   function Rounded (A, B : Integer_64) return Integer_32 is
     (Integer_32 (if A < 0 then -((B / 2 - A) / B) else (A + B / 2) / B));

   --  The 8-bit full range levels of samples of Bits bits.
   function Levels (Bits : Positive; Narrow, Is_Chroma : Boolean) return Level_Access is
      Result : constant Level_Access := new Level_Table (0 .. Unsigned_16 (2 ** Bits - 1));
      Step   : constant Integer_64 := 2 ** (Bits - 8);
   begin
      for V in Result'Range loop
         Result (V) :=
           (if not Narrow then Rounded (Integer_64 (V) * 255, 2 ** Bits - 1)
            elsif Is_Chroma then Clip (128 + Rounded ((Integer_64 (V) - 128 * Step) * 255, 224 * Step))
            else Clip (Rounded ((Integer_64 (V) - 16 * Step) * 255, 219 * Step)));
      end loop;
      return Result;
   end Levels;

   --  From a matrix with the luma weights Red and Blue to BT.601.
   function Mix_From (Red, Blue : Long_Float) return Mixing is
      Green : constant Long_Float := 1.0 - Red - Blue;
      --  R, G and B less Y, for Cb and for Cr.
      G_Cb  : constant Long_Float := -2.0 * Blue * (1.0 - Blue) / Green;
      B_Cb  : constant Long_Float := 2.0 * (1.0 - Blue);
      R_Cr  : constant Long_Float := 2.0 * (1.0 - Red);
      G_Cr  : constant Long_Float := -2.0 * Red * (1.0 - Red) / Green;
      Y_Cb  : constant Long_Float := 0.587 * G_Cb + 0.114 * B_Cb;
      Y_Cr  : constant Long_Float := 0.299 * R_Cr + 0.587 * G_Cr;

      function Fixed (V : Long_Float) return Integer_32 is (Integer_32 (V * 65_536.0));
   begin
      return (Needed => True,
              Y_Cb   => Fixed (Y_Cb),
              Y_Cr   => Fixed (Y_Cr),
              Cb_Cb  => Fixed ((B_Cb - Y_Cb) / 1.772),
              Cb_Cr  => Fixed (-Y_Cr / 1.772),
              Cr_Cb  => Fixed (-Y_Cb / 1.402),
              Cr_Cr  => Fixed ((R_Cr - Y_Cr) / 1.402));
   end Mix_From;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures

   Many : constant := 8;   --  the lines of a block

   type Level_Lines is array (Natural range <>, Natural range <>) of Integer_32;

   procedure Encode_Picture (Coder : MJPEG_Encoder; Into : in out Cell) is
      Info     : constant Videolib.Frames.Frame_Info := Into.Frame.Info;
      Storage  : constant Buffers.Shared_Buffer := Frame_Bridge.Storage (Into.Frame);
      S        : Samples.Shape renames Coder.Shape;
      Coloured : constant Boolean := S.Model /= Samples.Gray;
      Across   : constant Positive := 2 ** Coder.Log2_H;
      Down     : constant Positive := 2 ** Coder.Log2_V;
      Units    : constant Positive := (Coder.Width + Many * Across - 1) / (Many * Across);
      Bands    : constant Positive := (Coder.Height + Many * Down - 1) / (Many * Down);
      Wide     : constant Positive := Units * Across;   --  blocks of luma in a row
      Luma     : constant Positive := Wide * Bands * Down;
      Full     : constant Positive := Coder.Width;
      Fewer    : constant Positive := (Coder.Width + Across - 1) / Across;
      Longer   : constant Positive := (Coder.Height + Down - 1) / Down;

      --  Chroma samples of the source for one of the image, down the picture (4:1:0).
      Repeat_V : constant Natural := S.Log2_V - Coder.Log2_V;
      Repeat_H : constant Natural := S.Log2_H - Coder.Log2_H;

      Colours  : Level_Lines (1 .. 2, 0 .. Fewer - 1);
      At_Row   : Integer := -1;

      --  Read a row of the image's chroma, or of all colours of RGB.
      procedure Read_Colours (Row : Natural) is
         Line : array (1 .. 2) of Samples.Sample_Row (0 .. Samples.Columns (Info, S, 2) - 1);
      begin
         if At_Row = Row then
            return;
         end if;
         At_Row := Row;
         for C in 1 .. 2 loop
            Samples.Read_Row (Storage, Info, S, C + 1, Row / 2 ** Repeat_V, 0, Line (C));
         end loop;
         for X in 0 .. Fewer - 1 loop
            for C in 1 .. 2 loop
               Colours (C, X) := Coder.Chroma (Line (C) (X / 2 ** Repeat_H));
            end loop;
         end loop;
      end Read_Colours;

      --  The levels of component C of the image in row Row.
      procedure Read_Line (C : Samples.Component; Row : Natural; Line : out Level_Table) is
         Source : Samples.Sample_Row (0 .. Full - 1);
      begin
         if S.Model = Samples.RGB then
            declare
               type Three is array (1 .. 3) of Samples.Sample_Row (0 .. Full - 1);
               RGB : Three;
            begin
               for K in 1 .. 3 loop
                  Samples.Read_Row (Storage, Info, S, K, Row, 0, RGB (K));
               end loop;
               for X in Line'Range loop
                  declare
                     G : constant Integer_32 := Coder.Luma (RGB (1) (Natural (X)));
                     B : constant Integer_32 := Coder.Luma (RGB (2) (Natural (X)));
                     R : constant Integer_32 := Coder.Luma (RGB (3) (Natural (X)));
                  begin
                     Line (X) :=
                       (case C is
                          when 1 => (19_595 * R + 38_470 * G + 7_471 * B + 32_768) / 65_536,
                          when 2 => Clip ((32_768 * B - 11_059 * R - 21_709 * G + 8_421_376) / 65_536),
                          when others => Clip ((32_768 * R - 27_439 * G - 5_329 * B + 8_421_376) / 65_536));
                  end;
               end loop;
            end;
         elsif C = 1 then
            Samples.Read_Row (Storage, Info, S, 1, Row, 0, Source);
            for X in Line'Range loop
               Line (X) := Coder.Luma (Source (Natural (X)));
            end loop;
            if Coder.Mix.Needed then
               Read_Colours (Row / Down);
               for X in Line'Range loop
                  declare
                     At_X : constant Natural := Natural (X) / Across;
                  begin
                     Line (X) :=
                       Clip ((Line (X) * 65_536 + Coder.Mix.Y_Cb * (Colours (1, At_X) - 128)
                              + Coder.Mix.Y_Cr * (Colours (2, At_X) - 128) + 32_768) / 65_536);
                  end;
               end loop;
            end if;
         else
            Read_Colours (Row);
            for X in Line'Range loop
               declare
                  Cb : constant Integer_32 := Colours (1, Natural (X)) - 128;
                  Cr : constant Integer_32 := Colours (2, Natural (X)) - 128;
                  M  : Mixing renames Coder.Mix;
               begin
                  Line (X) :=
                    (if not M.Needed then (if C = 2 then Cb else Cr) + 128
                     else Clip (((if C = 2 then M.Cb_Cb * Cb + M.Cb_Cr * Cr else M.Cr_Cb * Cb + M.Cr_Cr * Cr)
                                 + 8_421_376) / 65_536));
               end;
            end loop;
         end if;
      end Read_Line;

      --  The blocks of component C from Base on; what lies beyond the picture repeats its edge.
      procedure Put_Component (C : Samples.Component; Base : Positive; Columns, Lines : Positive; Q : Quantiser) is
         Size   : constant Positive := (if C = 1 then Full else Fewer);
         Rows   : constant Positive := (if C = 1 then Coder.Height else Longer);
         Band   : Level_Lines (0 .. Many - 1, 0 .. Size - 1);
         Line   : Level_Table (0 .. Unsigned_16 (Size - 1));
         Values : Block;
         Place  : Positive := Base;
      begin
         for Down_Block in 0 .. Lines - 1 loop
            for Y in 0 .. Many - 1 loop
               if Down_Block * Many + Y < Rows then
                  Read_Line (C, Down_Block * Many + Y, Line);
               end if;
               for X in 0 .. Size - 1 loop
                  Band (Y, X) := Line (Unsigned_16 (X)) - 128;
               end loop;
            end loop;
            for Block_Column in 0 .. Columns - 1 loop
               for Y in 0 .. Many - 1 loop
                  for X in 0 .. Many - 1 loop
                     Values (Many * Y + X) := Band (Y, Natural'Min (Block_Column * Many + X, Size - 1));
                  end loop;
               end loop;
               Quantise (Values, Q, Into.Blocks (Place));
               Place := Place + 1;
            end loop;
         end loop;
      end Put_Component;

      function Code (Own_Tables : Boolean) return Jpeglib.Results.Result is
        (if Coloured
         then Jpeglib.Coefficients.Encoding.Encode_YCbCr_Baseline
                (Into, Jpeglib.Image_Width (Coder.Width), Jpeglib.Image_Height (Coder.Height), Into.Blocks.all,
                 [1      => (Jpeglib.Block_Count (Wide), Jpeglib.Block_Count (Bands * Down)),
                  2 .. 3 => (Jpeglib.Block_Count (Units), Jpeglib.Block_Count (Bands))],
                 Quality => Coder.Quality, Optimize_Huffman => Own_Tables)
         else Jpeglib.Coefficients.Encoding.Encode_Grayscale_Baseline
                (Into, Jpeglib.Image_Width (Coder.Width), Jpeglib.Image_Height (Coder.Height), Into.Blocks.all,
                 Quality => Coder.Quality, Optimize_Huffman => Own_Tables));

      Result : Jpeglib.Results.Result;
   begin
      Into.Bytes.Clear;
      Put_Component (1, 1, Wide, Bands * Down, Coder.Luma_Q);
      if Coloured then
         Put_Component (2, Luma + 1, Units, Bands, Coder.Chroma_Q);
         Put_Component (3, Luma + Units * Bands + 1, Units, Bands, Coder.Chroma_Q);
      end if;
      Result := Code (Own_Tables => False);
      if Coder.Smaller and then Jpeglib.Results.Succeeded (Result) then
         --  Tables made for the picture are not always better than the usual ones.
         declare
            Usual : Byte_Lists.Byte_List;
         begin
            Usual.Add_List (Into.Bytes);
            Into.Bytes.Clear;
            Result := Code (Own_Tables => True);
            if Into.Bytes.Length > Usual.Length then
               Into.Bytes.Clear;
               Into.Bytes.Add_List (Usual);
            end if;
         end;
      end if;
      Into.Good := Jpeglib.Results.Succeeded (Result);
   end Encode_Picture;

   ---------------------------------------------------------------------------------------------------------------

   procedure Release (Coder : in out MJPEG_Encoder) is
   begin
      if Coder.Cells /= null then
         for C of Coder.Cells.all loop
            if C /= null then
               Free (C.Blocks);
               Free (C);
            end if;
         end loop;
         Free (Coder.Cells);
      end if;
      Free (Coder.Luma);
      Free (Coder.Chroma);
      if Coder.Reserved > 0 then
         Memory_Budget.Release (Coder.Account, Coder.Reserved);
         Coder.Reserved := 0;
      end if;
      Coder.Filled := 0;
   end Release;

   overriding procedure Configure
     (Coder  : in out MJPEG_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code)
   is
      use Videolib.Colour;
      Format  : constant Pixel_Format := Like.Layout.Format;
      Bits    : constant Positive := Like.Layout.Bit_Depth;
      RGB     : Boolean;
      Colours : Colour_Description;
      Narrow : Boolean;
      Blocks  : Positive;
      Count   : Positive := (if Env.Pool = null then 1 else Worker_Pools.Helpers (Env.Pool.all) + 1);
      Each    : Byte_Count;
   begin
      Release (Coder);
      Coder.Number := 0;
      Coder.Shape := Samples.Shape_Of (Format);
      RGB := Coder.Shape.Model = Samples.RGB;
      Coder.Width := Like.Visible_Width;
      Coder.Height := Like.Visible_Height;
      Coder.Quality := Want.Quality;
      Coder.Smaller := Want.Effort_Level = Best;
      Coder.Luma_Q := Scaled (Luma_Table, Want.Quality);
      Coder.Chroma_Q := Scaled (Chroma_Table, Want.Quality);
      Coder.Log2_H := Coder.Shape.Log2_H;
      Coder.Log2_V := Coder.Shape.Log2_V;
      if Coder.Log2_V > 1 then
         --  jpeglib has no images with a chroma row for four rows.
         Coder.Log2_H := 1;
         Coder.Log2_V := 1;
      end if;
      if Coder.Shape.Has (4) and then not Want.Drop_Alpha then
         Videolib.Diagnostics.Add
           (Env.Diagnostics, Videolib.Diagnostics.Encode_Unsupported, Detail => "Motion JPEG has no alpha");
         Status := Unsupported_Feature;
         return;
      end if;
      Colours := Resolve (Like.Colour, Coder.Height, RGB, Env.Diagnostics);
      Narrow := not RGB and then Colours.Sample_Range /= Full_Range;
      Coder.Mix := (others => <>);
      if Coder.Shape.Model = Samples.YCbCr then
         case Colours.Matrix is
            when BT601_Matrix | BT470BG_Matrix => null;
            when BT709_Matrix => Coder.Mix := Mix_From (0.2126, 0.0722);
            when FCC_Matrix => Coder.Mix := Mix_From (0.30, 0.11);
            when SMPTE240M_Matrix => Coder.Mix := Mix_From (0.212, 0.087);
            when BT2020_NCL_Matrix => Coder.Mix := Mix_From (0.2627, 0.0593);
            when others =>
               Videolib.Diagnostics.Add
                 (Env.Diagnostics, Videolib.Diagnostics.Colour_Unsupported,
                  Detail => "Motion JPEG cannot be made from the matrix " & Colours.Matrix'Image);
               Status := Unsupported_Feature;
               return;
         end case;
      end if;

      declare
         Unit_W : constant Positive := Many * 2 ** Coder.Log2_H;
         Unit_H : constant Positive := Many * 2 ** Coder.Log2_V;
         Units  : constant Positive := ((Coder.Width + Unit_W - 1) / Unit_W) * ((Coder.Height + Unit_H - 1) / Unit_H);
      begin
         Blocks := Units * (2 ** (Coder.Log2_H + Coder.Log2_V) + (if Coder.Shape.Model = Samples.Gray then 0 else 2));
      end;
      --  The coefficients, and as much as a picture without any savings takes.
      Each := Byte_Count (Blocks) * (4 * 64 + 2 * 64) + Like.Layout.Total_Bytes;
      loop
         Memory_Budget.Reserve (Env.Account, Byte_Count (Count) * Each, Status);
         exit when Status = Ok or else Count = 1;
         Count := Count - 1;
      end loop;
      if Status /= Ok then
         return;
      end if;
      Coder.Account := Env.Account;
      Coder.Reserved := Byte_Count (Count) * Each;
      begin
         Coder.Luma := Levels (Bits, Narrow, Is_Chroma => False);
         Coder.Chroma := Levels (Bits, Narrow, Is_Chroma => True);
         Coder.Cells := new Cell_Array (1 .. Count);
         for C of Coder.Cells.all loop
            C := new Cell;
            C.Blocks := new Jpeglib.Coefficients.DCT_Block_Array (1 .. Blocks);
         end loop;
      exception
         when Storage_Error =>
            Release (Coder);
            Status := Out_Of_Memory;
            return;
      end;

      Track.Codec := Videolib.MJPEG;
      Track.Video.Format_Known := True;
      Track.Video.Bit_Depth := 8;
      Track.Video.Alpha := False;
      Track.Video.Native_Format :=
        (if RGB then YUV444_8 elsif Coder.Shape.Model = Samples.Gray then Gray_8
         elsif Coder.Log2_H = 2 then YUV411_8
         else YUV_Format (Coder.Log2_H, Coder.Log2_V, Deep => False));
      Track.Video.Colour.Sample_Range := Full_Range;
      Track.Video.Colour.Range_Source := From_Codec;
      Track.Video.Colour.Matrix := BT601_Matrix;
      Track.Video.Colour.Matrix_Source := From_Codec;
   end Configure;

   type Cell_Job (Coder : not null access MJPEG_Encoder) is new Worker_Pools.Job with null record;

   overriding procedure Run (Item : in out Cell_Job; Part : Natural);

   overriding procedure Run (Item : in out Cell_Job; Part : Natural) is
   begin
      Encode_Picture (Item.Coder.all, Item.Coder.Cells (Part + 1).all);
   end Run;

   --  Encode the pictures collected and give their packets.
   procedure Complete
     (Coder  : in out MJPEG_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code)
   is
      Work : aliased Cell_Job (Coder'Unchecked_Access);
   begin
      Status := Ok;
      if Env.Pool = null or else Coder.Filled = 1 then
         for K in 1 .. Coder.Filled loop
            Encode_Picture (Coder, Coder.Cells (K).all);
         end loop;
      elsif Coder.Filled > 1 then
         Worker_Pools.Execute (Env.Pool.all, Work, Coder.Filled);
      end if;
      for K in 1 .. Coder.Filled loop
         declare
            C : Cell renames Coder.Cells (K).all;
         begin
            C.Frame.Release;
            if Status = Ok and then not C.Good then
               Videolib.Diagnostics.Add
                 (Env.Diagnostics, Videolib.Diagnostics.Encode_Failed, Detail => "jpeglib refused a picture");
               Status := Over_Limit;
            elsif Status = Ok then
               Sink.Emit (C.Bytes, Coder.Number, True);
               Coder.Number := Coder.Number + 1;
            end if;
         end;
      end loop;
      Coder.Filled := 0;
   end Complete;

   overriding procedure Encode
     (Coder  : in out MJPEG_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code) is
   begin
      Status := Ok;
      Work_Budget.Charge (Env.Work, Natural_64 (Coder.Width) * Natural_64 (Coder.Height), Status);
      if Status /= Ok then
         return;
      end if;
      Coder.Filled := Coder.Filled + 1;
      Coder.Cells (Coder.Filled).Frame := Frame;
      if Coder.Filled = Coder.Cells'Length then
         Complete (Coder, Env, Sink, Status);
      end if;
   end Encode;

   overriding procedure Flush
     (Coder  : in out MJPEG_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code) is
   begin
      Complete (Coder, Env, Sink, Status);
   end Flush;

   overriding procedure Close (Coder : in out MJPEG_Encoder) is
   begin
      Release (Coder);
   end Close;

end Videolib.Internal.Encoders.MJPEG;
