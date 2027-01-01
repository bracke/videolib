with Ada.Streams;
with Interfaces;
with Videolib.Colour;
with Videolib.Pixel_Formats;
with Videolib.Internal.Buffers;
with Videolib.Internal.Fine_Transforms;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Packet_Bridge;
with Videolib.Internal.Slice_Bits;

package body Videolib.Internal.Codecs.ProRes is

   use Interfaces;
   use Videolib.Diagnostics;
   use Videolib.Pixel_Formats;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element_Array;
   use type Worker_Pools.Pool_Access;

   subtype Byte is Ada.Streams.Stream_Element;

   type Position_Table is array (Natural range 0 .. 63) of Natural range 0 .. 63;
   type Weight_Table is array (Natural range 0 .. 63) of Integer_32;

   --  Where in a block the coefficients of the scan belong (Figures 4 and 5, turned around).
   Frame_Scan : constant Position_Table :=
     [0,  1,  8,  9,  2,  3,  10, 11, 16, 17, 24, 25, 18, 19, 26, 27,
      4,  5,  12, 20, 13, 6,  7,  14, 21, 28, 29, 22, 15, 23, 30, 31,
      32, 33, 40, 48, 41, 34, 35, 42, 49, 56, 57, 50, 43, 36, 37, 44,
      51, 58, 59, 52, 45, 38, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63];

   Field_Scan : constant Position_Table :=
     [0,  8,  1,  9,  16, 24, 17, 25, 2,  10, 3,  11, 18, 26, 19, 27,
      32, 40, 33, 34, 41, 48, 56, 49, 42, 35, 43, 50, 57, 58, 51, 59,
      4,  12, 5,  6,  13, 20, 28, 21, 14, 7,  15, 22, 29, 36, 44, 37,
      30, 23, 31, 38, 45, 52, 60, 53, 46, 39, 47, 54, 61, 62, 55, 63];

   --  What a frame's header says (section 5.1.1).
   type Frame_Header is record
      Width, Height  : Natural := 0;
      Full_Chroma    : Boolean := False;
      Fields         : Boolean := False;
      Top_First      : Boolean := True;
      Aspect_Code    : Natural := 0;
      Primaries      : Natural := 0;
      Transfer       : Natural := 0;
      Matrix         : Natural := 0;
      --  How many bits transparency has; none if zero.
      Alpha_Bits     : Natural := 0;
      Luma, Chroma   : Weight_Table := [others => 4];
   end record;

   --  A code that begins as a Golomb-Rice code and goes on as an exponential one (section 7.1.1.1): up to Last_Quotient
   --  zeros in front it has Rice bits behind the one, then more. No Rice part if Last_Quotient is negative.
   type Code_Book is record
      Last_Quotient : Integer;
      Rice          : Natural;
      Exponent      : Natural;
   end record;

   type Book_Table is array (Natural range <>) of Code_Book;

   --  Tables 9 to 11.
   DC_Books : constant Book_Table (0 .. 3) := [(-1, 0, 0), (-1, 0, 1), (1, 2, 3), (-1, 0, 3)];

   Run_Books : constant Book_Table (0 .. 15) :=
     [0 | 1 => (2, 0, 1), 2 | 3 => (1, 0, 1), 4 => (-1, 0, 0), 5 .. 8 => (1, 1, 2), 9 .. 14 => (-1, 0, 1),
      15 => (-1, 0, 2)];

   Level_Books : constant Book_Table (0 .. 8) :=
     [0 => (2, 0, 2), 1 => (1, 0, 1), 2 => (2, 0, 1), 3 => (-1, 0, 0), 4 .. 7 => (-1, 0, 1), 8 => (-1, 0, 2)];

   --  The most zeros a code can begin with; no value of a stream needs as many.
   Most_Zeros : constant := 20;

   --  Read a value; Valid becomes False if there is none.
   procedure Read_Symbol
     (Bits : in out Slice_Bits.Reader; Book : Code_Book; Value : out Natural; Valid : in out Boolean)
   with Inline;

   procedure Read_Symbol
     (Bits : in out Slice_Bits.Reader; Book : Code_Book; Value : out Natural; Valid : in out Boolean)
   is
      Zeros : Natural;
   begin
      Slice_Bits.Fill (Bits);
      Zeros := Slice_Bits.Zeros (Bits);
      if Zeros <= Book.Last_Quotient then
         Value := Natural (Slice_Bits.Peek (Bits, Zeros + 1 + Book.Rice)) - 2 ** Book.Rice
           + Zeros * 2 ** Book.Rice;
         Slice_Bits.Skip (Bits, Zeros + 1 + Book.Rice);
      elsif Zeros > Most_Zeros then
         Value := 0;
         Valid := False;
      else
         declare
            Before : constant Natural := Book.Last_Quotient + 1;
            Length : constant Natural := 2 * Zeros - Before + Book.Exponent + 1;
         begin
            Value := Natural (Slice_Bits.Peek (Bits, Length)) - 2 ** Book.Exponent + Before * 2 ** Book.Rice;
            Slice_Bits.Skip (Bits, Length);
         end;
      end if;
   end Read_Symbol;

   --  Table 8 turned around.
   function Signed (Symbol : Natural) return Integer is
     (if Symbol mod 2 = 0 then Symbol / 2 else -(Symbol / 2) - 1)
   with Inline;

   ---------------------------------------------------------------------------------------------------------------

   function Get (Data : Byte_Array; At_Byte : Byte_Offset; Bytes : Positive) return Natural_64 is
      Value : Natural_64 := 0;
   begin
      for K in 0 .. Byte_Offset (Bytes) - 1 loop
         Value := 256 * Value + Natural_64 (Data (At_Byte + K));
      end loop;
      return Value;
   end Get;

   overriding procedure Configure
     (Codec  : in out ProRes_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code)
   is
      pragma Unreferenced (Env);
   begin
      if Track.Codec /= Videolib.ProRes then
         Status := Invalid_Argument;
         return;
      end if;
      Codec.Track := Track;
      Codec.Configured := True;
      Status := Ok;
   end Configure;

   overriding procedure Decode
     (Codec  : in out ProRes_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Packet      : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Item);
      Payload     : Buffers.Shared_Buffer;
      First, Last : Byte_Offset;
      Header      : Frame_Header;
      Output      : Frame_Layout;
      Storage     : Buffers.Shared_Buffer;

      procedure Fail (Text : String; Result : Status_Code := Malformed) is
      begin
         Add (Env.Diagnostics, (if Result = Unsupported_Feature then Codec_Unsupported_Tool else Codec_Bad_Bitstream),
              Detail => "ProRes: " & Text);
         Status := Result;
      end Fail;

      --  Read the frame's header, which Data holds from its first byte on.
      procedure Read_Header (Data : Byte_Array) is
         Size    : constant Byte_Offset := Data'Length;
         Next    : Byte_Offset := Data'First + 20;
         Version : constant Natural_64 := Get (Data, Data'First + 2, 2);
         Flags   : constant Natural := Natural (Data (Data'First + 12));
         Alpha   : constant Natural := Natural (Data (Data'First + 17)) mod 16;
         Loads   : constant Natural := Natural (Data (Data'First + 19));

         procedure Read_Weights (Table : out Weight_Table) is
         begin
            Table := [others => 4];
            if Next + 63 > Data'First + Size - 1 then
               Fail ("the frame header is too short for its tables");
               return;
            end if;
            for K in Table'Range loop
               Table (K) := Integer_32 (Data (Next + Byte_Offset (K)));
               if Table (K) = 0 then
                  Fail ("a quantization weight is zero");
                  return;
               end if;
            end loop;
            Next := Next + 64;
         end Read_Weights;
      begin
         if Version > 1 then
            Fail ("bitstream version" & Version'Image & " is not known", Unsupported_Feature);
            return;
         end if;
         Header.Width := Natural (Get (Data, Data'First + 8, 2));
         Header.Height := Natural (Get (Data, Data'First + 10, 2));
         if Flags / 64 < 2 then
            Fail ("reserved chroma format");
            return;
         elsif Flags / 4 mod 4 = 3 then
            Fail ("reserved interlace mode");
            return;
         elsif Alpha > 2 then
            Fail ("reserved kind of transparency");
            return;
         elsif Header.Width = 0 or else Header.Height = 0 then
            Fail ("a frame without a size");
            return;
         end if;
         Header.Full_Chroma := Flags / 64 = 3;
         Header.Fields := Flags / 4 mod 4 /= 0;
         Header.Top_First := Flags / 4 mod 4 /= 2;
         Header.Aspect_Code := Natural (Data (Data'First + 13)) / 16;
         Header.Primaries := Natural (Data (Data'First + 14));
         Header.Transfer := Natural (Data (Data'First + 15));
         Header.Matrix := Natural (Data (Data'First + 16));
         Header.Alpha_Bits := 8 * Alpha;
         if Loads / 2 mod 2 = 1 then
            Read_Weights (Header.Luma);
         end if;
         if Loads mod 2 = 1 and then Status = Ok then
            Read_Weights (Header.Chroma);
         else
            Header.Chroma := Header.Luma;
         end if;
      end Read_Header;

      --  Decode the picture at Next, whose first row is row Top of the frame, and leave Next behind it.
      procedure Decode_Picture (Data : Buffers.Byte_Array_Access; Next : in out Byte_Offset; Stop : Byte_Offset;
                                Top : Natural)
      is
         Step       : constant Positive := (if Header.Fields then 2 else 1);
         Height     : constant Natural := (Header.Height - Top + Step - 1) / Step;
         Columns    : constant Positive := (Header.Width + 15) / 16;
         Rows       : constant Natural := (Height + 15) / 16;
         Scan       : Position_Table renames Position_Table'(if Header.Fields then Field_Scan else Frame_Scan);
         Bits       : constant Positive := Output.Bit_Depth;
         Highest    : constant Integer_32 := 2 ** Bits - 1;
         Middle     : constant Integer_32 := 2 ** (Bits - 1);
         Head       : Byte_Offset;
         Picture    : Byte_Offset;
         Slice_Size : Positive;
         In_Row     : Natural := 0;
      begin
         if Stop - Next + 1 < 8 then
            Fail ("the frame ends before a picture", Truncated);
            return;
         end if;
         Head := Byte_Offset (Data (Next) / 8);
         Picture := Byte_Offset (Get (Data.all, Next + 1, 4));
         if Head < 8 or else Picture < Head or else Picture > Stop - Next + 1 then
            Fail ("damaged picture header");
            return;
         end if;
         Slice_Size := 2 ** (Natural (Data (Next + 7)) / 16 mod 4);
         --  The slices of a row: as many of the desired size as fit, then smaller ones.
         declare
            Left : Natural := Columns;
            Size : Positive := Slice_Size;
         begin
            loop
               In_Row := In_Row + Left / Size;
               Left := Left mod Size;
               exit when Left = 0;
               Size := Size / 2;
            end loop;
         end;
         if Picture - Head < 2 * Byte_Offset (In_Row) * Byte_Offset (Rows) then
            Fail ("the picture is too short for its slice table");
            return;
         end if;
         declare
            Table : constant Byte_Offset := Next + Head;
            type Offset_Array is array (Natural range 0 .. Natural'Max (Rows, 1) - 1) of Byte_Offset;
            type Flag_Array is array (Natural range 0 .. Natural'Max (Rows, 1) - 1) of Boolean;
            Starts : Offset_Array;
            Damage : Flag_Array := [others => False];
            Place  : Byte_Offset := Table + 2 * Byte_Offset (In_Row) * Byte_Offset (Rows);

            --  The size of a slice.
            function Coded_Size (Row, Number : Natural) return Byte_Offset is
              (Byte_Offset (Get (Data.all, Table + 2 * Byte_Offset (Row * In_Row + Number), 2)));

            --  Put a block of a plane into the frame, whose upper left corner is at X, Y of the picture.
            procedure Put (Plane : Plane_Number; X, Y : Natural; Block : Fine_Transforms.Block) is
               O     : Plane_Layout renames Output.Planes (Plane);
               Lines : constant Natural := Natural'Min (8, (if Y >= Height then 0 else Height - Y));
               Count : constant Natural := Natural'Min (8, (if X >= O.Width then 0 else O.Width - X));
            begin
               for J in 0 .. Lines - 1 loop
                  declare
                     To : Byte_Offset :=
                       1 + Byte_Offset (O.Offset + Byte_Count (Top + (Y + J) * Step) * O.Stride + 2 * Byte_Count (X));
                  begin
                     for I in 0 .. Count - 1 loop
                        declare
                           Value : constant Unsigned_32 :=
                             Unsigned_32
                               (Integer_32'Max (0, Integer_32'Min (Highest - Middle, Block (8 * J + I)) + Middle));
                        begin
                           Storage.Data (To) := Byte (Value and 255);
                           Storage.Data (To + 1) := Byte (Shift_Right (Value, 8));
                           To := To + 2;
                        end;
                     end loop;
                  end;
               end loop;
            end Put;

            --  Read the coefficients of Count blocks from a part of a slice (section 5.3.2) and give them out.
            procedure Decode_Part
              (Plane        : Plane_Number;
               Column, Row  : Natural;
               Macroblocks  : Positive;
               From, To     : Byte_Offset;
               Scale        : Integer_32;
               Weights      : Weight_Table;
               Valid        : in out Boolean)
            is
               type Block_Array is array (Natural range <>) of Fine_Transforms.Block;
               Wide    : constant Boolean := Plane = 1 or else Header.Full_Chroma;
               Each    : constant Positive := (if Wide then 4 else 2);
               Count   : constant Positive := Each * Macroblocks;
               Blocks  : Block_Array (0 .. Count - 1) := [others => [others => 0]];
               Reader  : Slice_Bits.Reader;
               Symbol  : Natural;
               Level   : Integer;
               Before  : Integer := 3;
               DC      : Integer;
               Run     : Natural := 4;
               Amount  : Natural := 1;
               Place   : Natural := Count - 1;
               Scales  : Weight_Table;

               --  A coefficient in eighths (section 7.3).
               function Scaled (Value : Integer; Weight : Integer_32) return Integer_32 is
                 (Integer_32
                    (Integer_64'Max
                       (-Fine_Transforms.Largest,
                        Integer_64'Min (Fine_Transforms.Largest, Integer_64 (Value) * Integer_64 (Weight)))))
               with Inline;
            begin
               for K in Scales'Range loop
                  Scales (K) := Weights (Scan (K)) * Scale;
               end loop;
               Slice_Bits.Open (Reader, Data, From, To);
               if Reader.Left = 0 and then Plane /= 1 then
                  --  Some encoders leave out the chroma of gray pictures.
                  for K in 0 .. (if Wide then 2 else 1) * Macroblocks - 1 loop
                     Put (Plane, 8 * ((if Wide then 2 else 1) * Column + K), 16 * Row, Blocks (0));
                     Put (Plane, 8 * ((if Wide then 2 else 1) * Column + K), 16 * Row + 8, Blocks (0));
                  end loop;
                  return;
               end if;
               Read_Symbol (Reader, (-1, 0, 5), Symbol, Valid);
               DC := Signed (Symbol);
               Blocks (0) (0) := Scaled (DC, Scales (0));
               for K in 1 .. Count - 1 loop
                  exit when not Valid;
                  Read_Symbol (Reader, DC_Books (Integer'Min (3, abs Before)), Symbol, Valid);
                  Level := Signed (Symbol);
                  Before := (if Before < 0 then -Level else Level);
                  DC := DC + Before;
                  if abs DC > 2 ** 20 then
                     Valid := False;
                     return;
                  end if;
                  Blocks (K) (0) := Scaled (DC, Scales (0));
               end loop;
               loop
                  exit when not Valid or else Reader.Left <= 0;
                  if Reader.Left < 32 then
                     Slice_Bits.Fill (Reader);
                     exit when Slice_Bits.Peek (Reader, Natural (Reader.Left)) = 0;
                  end if;
                  Read_Symbol (Reader, Run_Books (Natural'Min (15, Run)), Run, Valid);
                  Place := Place + Run + 1;
                  if not Valid or else Place >= 64 * Count then
                     Valid := False;
                     return;
                  end if;
                  Read_Symbol (Reader, Level_Books (Natural'Min (8, Amount)), Amount, Valid);
                  Slice_Bits.Fill (Reader);
                  Level := (if Slice_Bits.Peek (Reader, 1) = 1 then -Amount - 1 else Amount + 1);
                  Slice_Bits.Skip (Reader, 1);
                  Blocks (Place mod Count) (Scan (Place / Count)) := Scaled (Level, Scales (Place / Count));
               end loop;
               if not Valid or else Reader.Left < 0 then
                  Valid := False;
                  return;
               end if;
               for K in Blocks'Range loop
                  Fine_Transforms.Inverse (Blocks (K), 12 - Bits);
                  declare
                     Within : constant Natural := K mod Each;
                     --  Figures 6 to 8.
                     Across : constant Natural :=
                       (if Plane = 1 then Within mod 2 elsif Wide then Within / 2 else 0);
                     Down   : constant Natural := (if Plane = 1 then Within / 2 else Within mod 2);
                  begin
                     Put (Plane, (if Wide then 16 else 8) * (Column + K / Each) + 8 * Across, 16 * Row + 8 * Down,
                          Blocks (K));
                  end;
               end loop;
            end Decode_Part;

            --  Read the transparency of a slice (sections 5.3.3 and 7.1.2).
            procedure Decode_Alpha
              (Column, Row : Natural; Macroblocks : Positive; From, To : Byte_Offset; Valid : in out Boolean)
            is
               O       : Plane_Layout renames Output.Planes (4);
               Reader  : Slice_Bits.Reader;
               Across  : constant Positive := 16 * Macroblocks;
               Lines   : constant Positive := Natural'Min (16, Height - 16 * Row);
               Total   : constant Positive := Across * Lines;
               Modulus : constant Positive := 2 ** Header.Alpha_Bits;
               --  The bits of a small difference.
               Small   : constant Positive := (if Header.Alpha_Bits = 8 then 4 else 7);
               Done    : Natural := 0;
               Alpha   : Integer := -1;
               Code    : Natural;
               Run     : Positive;
               Value   : Unsigned_32;
            begin
               Slice_Bits.Open (Reader, Data, From, To);
               while Done < Total loop
                  Slice_Bits.Fill (Reader);
                  if Slice_Bits.Peek (Reader, 1) = 1 then
                     Code := Natural (Slice_Bits.Peek (Reader, 1 + Header.Alpha_Bits)) - Modulus;
                     Slice_Bits.Skip (Reader, 1 + Header.Alpha_Bits);
                     Alpha := (Alpha + Code) mod Modulus;
                  else
                     Code := Natural (Slice_Bits.Peek (Reader, 1 + Small));
                     Slice_Bits.Skip (Reader, 1 + Small);
                     Alpha := (Alpha + (if Code mod 2 = 0 then Code / 2 + 1 else -(Code / 2) - 1)) mod Modulus;
                  end if;
                  Slice_Bits.Fill (Reader);
                  if Slice_Bits.Peek (Reader, 1) = 1 then
                     Run := 1;
                     Slice_Bits.Skip (Reader, 1);
                  elsif Slice_Bits.Peek (Reader, 5) /= 0 then
                     Run := Natural (Slice_Bits.Peek (Reader, 5)) + 1;
                     Slice_Bits.Skip (Reader, 5);
                  else
                     Run := Natural (Slice_Bits.Peek (Reader, 16)) + 1;
                     Slice_Bits.Skip (Reader, 16);
                  end if;
                  --  A widespread encoder drops the last bits of the data. They are taken as zeros if they are the
                  --  end of the last value.
                  if Run > Total - Done
                    or else (Reader.Left < 0 and then (Reader.Left < -32 or else Done + Run < Total))
                  then
                     Valid := False;
                     return;
                  end if;
                  --  Section 7.5.2.
                  Value :=
                    Unsigned_32
                      ((Natural_64 (Highest) * Natural_64 (Alpha) + Natural_64 ((Modulus - 1) / 2))
                       / Natural_64 (Modulus - 1));
                  for K in Done .. Done + Run - 1 loop
                     declare
                        X : constant Natural := 16 * Column + K mod Across;
                        To : constant Byte_Offset :=
                          1 + Byte_Offset (O.Offset
                                           + Byte_Count (Top + (16 * Row + K / Across) * Step) * O.Stride
                                           + 2 * Byte_Count (X));
                     begin
                        if X < Header.Width then
                           Storage.Data (To) := Byte (Value and 255);
                           Storage.Data (To + 1) := Byte (Shift_Right (Value, 8));
                        end if;
                     end;
                  end loop;
                  Done := Done + Run;
               end loop;
            end Decode_Alpha;

            procedure Decode_Row (Row : Natural; Valid : in out Boolean) is
               Column : Natural := 0;
               Number : Natural := 0;
               Size   : Positive := Slice_Size;
               From   : Byte_Offset := Starts (Row);
            begin
               while Column < Columns loop
                  while Size > Columns - Column loop
                     Size := Size / 2;
                  end loop;
                  declare
                     Length : constant Byte_Offset := Coded_Size (Row, Number);
                     Least  : constant Byte_Offset := (if Header.Alpha_Bits > 0 then 8 else 6);
                     Start  : Byte_Offset;
                     Scale  : Natural;
                     Luma, Blue, Red : Byte_Offset;
                  begin
                     if Length < Least or else Byte_Offset (Data (From) / 8) not in Least .. Length then
                        Valid := False;
                        return;
                     end if;
                     Start := Byte_Offset (Data (From) / 8);
                     Scale := Natural (Data (From + 1));
                     Luma := Byte_Offset (Get (Data.all, From + 2, 2));
                     Blue := Byte_Offset (Get (Data.all, From + 4, 2));
                     if Luma + Blue > Length - Start or else Scale not in 1 .. 224 then
                        Valid := False;
                        return;
                     end if;
                     Red := (if Header.Alpha_Bits > 0 then Byte_Offset (Get (Data.all, From + 6, 2))
                             else Length - Start - Luma - Blue);
                     if Red > Length - Start - Luma - Blue then
                        Valid := False;
                        return;
                     elsif Scale > 128 then
                        Scale := 128 + 4 * (Scale - 128);
                     end if;
                     Start := From + Start;
                     Decode_Part (1, Column, Row, Size, Start, Start + Luma - 1, Integer_32 (Scale), Header.Luma,
                                  Valid);
                     Start := Start + Luma;
                     if Valid then
                        Decode_Part (2, Column, Row, Size, Start, Start + Blue - 1, Integer_32 (Scale), Header.Chroma,
                                     Valid);
                     end if;
                     Start := Start + Blue;
                     if Valid then
                        Decode_Part (3, Column, Row, Size, Start, Start + Red - 1, Integer_32 (Scale), Header.Chroma,
                                     Valid);
                     end if;
                     Start := Start + Red;
                     if Valid and then Header.Alpha_Bits > 0 then
                        Decode_Alpha (Column, Row, Size, Start, From + Length - 1, Valid);
                     end if;
                     exit when not Valid;
                     From := From + Length;
                  end;
                  Column := Column + Size;
                  Number := Number + 1;
               end loop;
            end Decode_Row;

            type Row_Job is new Worker_Pools.Job with null record;

            overriding procedure Run (Item : in out Row_Job; Part : Natural);

            overriding procedure Run (Item : in out Row_Job; Part : Natural) is
               pragma Unreferenced (Item);
               Valid : Boolean := True;
            begin
               Decode_Row (Part, Valid);
               Damage (Part) := not Valid;
            end Run;

            Job : aliased Row_Job;
         begin
            for Row in 0 .. Rows - 1 loop
               Starts (Row) := Place;
               for Number in 0 .. In_Row - 1 loop
                  Place := Place + Coded_Size (Row, Number);
               end loop;
               if Place > Next + Picture then
                  Fail ("the slices are longer than the picture");
                  return;
               end if;
            end loop;
            if Env.Pool = null or else Rows < 2 then
               for Row in 0 .. Rows - 1 loop
                  Run (Job, Row);
               end loop;
            else
               Worker_Pools.Execute (Env.Pool.all, Job, Rows);
            end if;
            for Row in 0 .. Rows - 1 loop
               if Damage (Row) then
                  Fail ("a damaged slice in macroblock row" & Row'Image);
                  return;
               end if;
            end loop;
         end;
         Next := Next + Picture;
      end Decode_Picture;

      Length : Byte_Offset;
      Head   : Byte_Offset;
      Next   : Byte_Offset;
   begin
      if not Codec.Configured then
         Status := Invalid_State;
         return;
      end if;
      Status := Ok;
      Packet_Bridge.Storage_Of (Item, Payload, First, Last);
      if Buffers.Is_Null (Payload) or else Last - First + 1 < 28 then
         Fail ("the packet is too short for a frame", Truncated);
         return;
      elsif Payload.Data (First + 4 .. First + 7) = [16#69#, 16#63#, 16#70#, 16#66#] then
         Length := Byte_Offset (Get (Payload.Data.all, First, 4));
         if Length > Last - First + 1 then
            Fail ("the packet ends within the frame", Truncated);
            return;
         elsif Length < 28 then
            Fail ("damaged frame size");
            return;
         end if;
         Last := First + Length - 1;
         First := First + 8;
      elsif Env.Container /= Matroska then
         --  Matroska leaves out the size and the identifier.
         Fail ("the packet doesn't begin with a frame");
         return;
      end if;
      Head := Byte_Offset (Get (Payload.Data.all, First, 2));
      if Head < 20 or else Head > Last - First + 1 then
         Fail ("damaged frame header");
         return;
      end if;
      Read_Header (Payload.Data (First .. First + Head - 1));
      if Status /= Ok then
         return;
      elsif Header.Width > Env.Bounds.Max_Side or else Header.Height > Env.Bounds.Max_Side
        or else Positive_64 (Header.Width) * Positive_64 (Header.Height) > Env.Bounds.Max_Frame_Pixels
      then
         Fail ("picture larger than the limits allow", Over_Limit);
         return;
      end if;
      Work_Budget.Charge
        (Env.Work,
         Natural_64 (Header.Width) * Natural_64 (Header.Height)
         * (2 + Boolean'Pos (Header.Full_Chroma) + Boolean'Pos (Header.Alpha_Bits > 0)), Status);
      if Status /= Ok then
         return;
      end if;
      Compute_Layout
        ((if Header.Alpha_Bits > 0 then (if Header.Full_Chroma then YUVA444_16 else YUVA422_16)
          elsif Header.Full_Chroma then YUV444_16 else YUV422_16),
         Header.Width, Header.Height,
         (if Header.Alpha_Bits = 16 then 16 elsif Header.Full_Chroma then 12 else 10), 16, Output, Status);
      if Status /= Ok then
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, Output.Total_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      Next := First + Head;
      Decode_Picture (Payload.Data, Next, Last,
                      (if Header.Fields and then not Header.Top_First then 1 else 0));
      if Status = Ok and then Header.Fields then
         Decode_Picture (Payload.Data, Next, Last, (if Header.Top_First then 1 else 0));
      end if;
      if Status /= Ok then
         return;
      end if;
      declare
         use Videolib.Colour;
         V       : Videolib.Tracks.Video_Description renames Codec.Track.Video;
         Info    : Videolib.Frames.Frame_Info;
         Colours : Colour_Description;
      begin
         if Header.Matrix not in 0 | 2 then
            Colours.Matrix := Matrix_From_Code (Header.Matrix);
            Colours.Matrix_Source := From_Codec;
         end if;
         if Header.Primaries not in 0 | 2 then
            Colours.Primaries := Primaries_From_Code (Header.Primaries);
            Colours.Primaries_Source := From_Codec;
         end if;
         if Header.Transfer not in 0 | 2 then
            Colours.Transfer := Transfer_From_Code (Header.Transfer);
            Colours.Transfer_Source := From_Codec;
         end if;
         --  Section 7.5.1: black is at 16 of 256 levels.
         Colours.Sample_Range := Limited_Range;
         Colours.Range_Source := From_Codec;
         Info.Layout := Output;
         Info.Visible_Width := Header.Width;
         Info.Visible_Height := Header.Height;
         Info.Aspect_Known := V.Aspect_Known;
         Info.Sample_Aspect := V.Sample_Aspect;
         if not V.Aspect_Known and then Header.Aspect_Code in 1 .. 3 then
            Info.Aspect_Known := True;
            Info.Sample_Aspect :=
              (case Header.Aspect_Code is
                  when 2      => (4 * Positive_64 (Header.Height), 3 * Positive_64 (Header.Width)),
                  when 3      => (16 * Positive_64 (Header.Height), 9 * Positive_64 (Header.Width)),
                  when others => (1, 1));
         end if;
         Info.Display := V.Display;
         Info.Interlaced := Header.Fields;
         Info.Top_First := Header.Top_First;
         Info.Colour := Merge (Colours, V.Colour, Env.Diagnostics);
         Info.PTS := (if Packet.PTS.Known then Packet.PTS else Packet.DTS);
         Info.Duration := Packet.Duration;
         Info.Time_Base := Packet.Time_Base;
         Info.Keyframe := True;
         Sink.Emit (Frame_Bridge.Make (Info, Storage));
      end;
   end Decode;

   overriding procedure Flush
     (Codec  : in out ProRes_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      pragma Unreferenced (Codec, Env, Sink);
   begin
      --  Every frame leaves at once.
      Status := Ok;
   end Flush;

   overriding procedure Reset (Codec : in out ProRes_Decoder; Env : in out Environment) is null;

   overriding procedure Close (Codec : in out ProRes_Decoder) is
   begin
      Codec.Configured := False;
   end Close;

end Videolib.Internal.Codecs.ProRes;
