with Ada.Streams;
with Interfaces;
with Videolib.Colour;
with Videolib.Pixel_Formats;
with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs.VC3_Tables;
with Videolib.Internal.Fine_Transforms;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Packet_Bridge;
with Videolib.Internal.Slice_Bits;
pragma Elaborate_All (Videolib.Internal.Codecs.VC3_Tables);

package body Videolib.Internal.Codecs.VC3 is

   use Interfaces;
   use VC3_Tables;
   use Videolib.Colour;
   use Videolib.Diagnostics;
   use Videolib.Pixel_Formats;
   use type Ada.Streams.Stream_Element_Offset;
   use type Worker_Pools.Pool_Access;

   subtype Byte is Ada.Streams.Stream_Element;

   type Position_Table is array (Natural range 0 .. 63) of Natural range 0 .. 63;

   --  Where in a block the coefficients of the scan belong (Figure 48, turned around).
   Zig_Zag : constant Position_Table :=
     [0,  1,  8,  16, 9,  2,  3,  10, 17, 24, 32, 25, 18, 11, 4,  5,
      12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6,  7,  14, 21, 28,
      35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
      58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63];

   Codes : constant All_Tables := Make_Tables;

   --  The header has at least this many bytes (section 7.2).
   Least_Header : constant := 640;
   --  Where the offsets of the macroblock rows are.
   Row_Offsets  : constant := 16#170#;

   type Chroma_Kind is (Half_Width, Quarter, Full);

   --  What the header of a coding unit says.
   type Unit_Header is record
      Size            : Byte_Offset := 0;
      Id              : Natural := 0;
      Kind            : Compression;
      New_Kind        : Boolean := False;
      Variable        : Boolean := False;
      Has_Checksum    : Boolean := False;
      --  The rows and columns of the unit, which is a field if Field is not 0 (1 for the first).
      Width, Height   : Natural := 0;
      Field           : Natural range 0 .. 2 := 0;
      Interlaced      : Boolean := False;
      Mixed           : Boolean := False;
      Bits            : Natural := 8;
      Chroma          : Chroma_Kind := Half_Width;
      RGB             : Boolean := False;
      Volume          : Natural := 0;
      Alpha           : Boolean := False;
      Exact_Alpha     : Boolean := False;
      Aspect_Width    : Natural := 0;
      Aspect_Height   : Natural := 0;
      Rows, Columns   : Natural := 0;
   end record;

   function Get (Data : Byte_Array; At_Byte : Byte_Offset; Bytes : Positive) return Natural_64 is
      Value : Natural_64 := 0;
   begin
      for K in 0 .. Byte_Offset (Bytes) - 1 loop
         Value := 256 * Value + Natural_64 (Data (At_Byte + K));
      end loop;
      return Value;
   end Get;

   type Checksum_Table is array (Unsigned_8) of Unsigned_32;

   function Make_Checksums return Checksum_Table is
      Result : Checksum_Table;
   begin
      for B in Unsigned_8 loop
         declare
            V : Unsigned_32 := Shift_Left (Unsigned_32 (B), 24);
         begin
            for K in 1 .. 8 loop
               V := (if (V and 16#8000_0000#) /= 0 then Shift_Left (V, 1) xor 16#04C1_1DB7# else Shift_Left (V, 1));
            end loop;
            Result (B) := V;
         end;
      end loop;
      return Result;
   end Make_Checksums;

   Checksums : constant Checksum_Table := Make_Checksums;

   --  Section 7.4: zero if the bytes, their checksum included, are undamaged.
   function Checksum (Data : Byte_Array) return Unsigned_32 is
      V : Unsigned_32 := 0;
   begin
      for B of Data loop
         V := Shift_Left (V, 8) xor Checksums (Unsigned_8 (Shift_Right (V, 24)) xor Unsigned_8 (B));
      end loop;
      return V;
   end Checksum;

   overriding procedure Configure
     (Codec  : in out VC3_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code)
   is
      pragma Unreferenced (Env);
   begin
      if Track.Codec /= Videolib.VC3 then
         Status := Invalid_Argument;
         return;
      end if;
      Codec.Track := Track;
      Codec.Configured := True;
      Status := Ok;
   end Configure;

   ---------------------------------------------------------------------------------------------------------------
   --  Colours of macroblocks in RGB pictures that are coded as YCbCr (section 7.3.1.1).

   --  What red, green and blue take from the chroma of limited range, times 2 ** 16.
   type Conversion is record
      Red_From_Red, Green_From_Blue, Green_From_Red, Blue_From_Blue : Integer_32;
   end record;

   --  How much more a step of luma is than one of chroma: 876 against 896 levels of 1024.
   Steps : constant := 876.0 / 896.0;

   BT709 : constant Conversion :=
     (Red_From_Red    => Integer_32 (65_536.0 * Steps * 2.0 * (1.0 - 0.2126)),
      Green_From_Blue => Integer_32 (65_536.0 * Steps * 2.0 * (1.0 - 0.0722) * 0.0722 / 0.7152),
      Green_From_Red  => Integer_32 (65_536.0 * Steps * 2.0 * (1.0 - 0.2126) * 0.2126 / 0.7152),
      Blue_From_Blue  => Integer_32 (65_536.0 * Steps * 2.0 * (1.0 - 0.0722)));

   BT2020 : constant Conversion :=
     (Red_From_Red    => Integer_32 (65_536.0 * Steps * 2.0 * (1.0 - 0.2627)),
      Green_From_Blue => Integer_32 (65_536.0 * Steps * 2.0 * (1.0 - 0.0593) * 0.0593 / 0.6780),
      Green_From_Red  => Integer_32 (65_536.0 * Steps * 2.0 * (1.0 - 0.2627) * 0.2627 / 0.6780),
      Blue_From_Blue  => Integer_32 (65_536.0 * Steps * 2.0 * (1.0 - 0.0593)));

   --  Value divided by 65536 and rounded.
   function Scaled_Down (Value : Integer_32) return Integer_32 is
     ((Value + 32_768 - (Value + 32_768) mod 65_536) / 65_536)
   with Inline;

   ---------------------------------------------------------------------------------------------------------------

   overriding procedure Decode
     (Codec  : in out VC3_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Packet      : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Item);
      Payload     : Buffers.Shared_Buffer;
      First, Last : Byte_Offset;
      Header      : Unit_Header;
      Output      : Frame_Layout;
      Storage     : Buffers.Shared_Buffer;

      procedure Fail (Text : String; Result : Status_Code := Malformed) is
      begin
         Add (Env.Diagnostics, (if Result = Unsupported_Feature then Codec_Unsupported_Tool else Codec_Bad_Bitstream),
              Detail => "VC-3: " & Text);
         Status := Result;
      end Fail;

      --  Read the header of the coding unit that begins at From.
      procedure Read_Header (Data : Byte_Array; From : Byte_Offset; H : out Unit_Header) is
         function Field (Offset : Byte_Offset; Bytes : Positive := 1) return Natural is
           (Natural (Get (Data, From + Offset, Bytes)));
         Version, Form : Natural;
      begin
         H := (others => <>);
         if Last - From + 1 < Least_Header + 4 then
            Fail ("the packet is too short for a coding unit", Truncated);
            return;
         end if;
         Version := Field (4);
         if Field (0, 2) /= 0 or else Field (2, 2) < Least_Header then
            Fail ("the packet doesn't begin with a coding unit");
            return;
         elsif Version not in 1 .. 3 then
            Fail ("header version" & Version'Image & " is not known", Unsupported_Feature);
            return;
         elsif Field (16#28#, 2) /= 0 then
            Fail ("damaged compression ID");
            return;
         end if;
         H.Size := Byte_Offset (Field (2, 2));
         H.Id := Field (16#2A#, 2);
         H.Kind := Compression_Of (H.Id);
         H.New_Kind := H.Id >= 1270;
         if not H.Kind.Known then
            Fail ("compression ID" & H.Id'Image & " is not known", Unsupported_Feature);
            return;
         end if;
         H.Variable := H.New_Kind and then Field (5) / 16 mod 2 = 1;
         H.Mixed := H.Id = 1260 and then Field (6) / 32 mod 2 = 1;
         H.Has_Checksum := Field (6) / 16 mod 2 = 1;
         H.Alpha := H.New_Kind and then Field (7) mod 2 = 1;
         H.Exact_Alpha := H.Id = 1270 and then H.Alpha and then Field (7) / 2 mod 2 = 1;
         H.Height := Field (16#18#, 2);
         H.Width := Field (16#1A#, 2);
         Form := Field (16#21#) / 32;
         if Form not in 1 .. 3 then
            Fail ("reserved number of bits");
            return;
         end if;
         H.Bits := 6 + 2 * Form;
         H.Interlaced := Field (16#22#) / 4 mod 2 = 1;
         H.Aspect_Width := 256 * (Field (16#1C#) / 16) + Field (16#1F#);
         H.Aspect_Height := 256 * (Field (16#1C#) mod 16) + Field (16#20#);
         Form := Field (16#2C#);
         H.RGB := Form mod 2 = 1 and then H.Id in 1256 | 1270;
         H.RGB := H.RGB or else (H.Id in 1256 | 1270 and then Codec.Track.Video.Colour.Matrix = Identity_Matrix);
         H.Volume := Form / 2 mod 4;
         H.Chroma := (if H.Id in 1256 | 1270 then Full elsif H.New_Kind and then Form / 32 mod 4 = 1 then Quarter
                      else Half_Width);
         if H.Id not in 1256 | 1270 and then Form / 32 mod 4 >= 2 then
            Fail ("a sampling that the compression ID doesn't have");
            return;
         end if;
         if H.Kind.Unit_Size > 0 then
            H.Field := (if Field (5) mod 4 = 3 then 2 else 1);
            H.Interlaced := True;
         elsif H.Id = 1260 and then H.Height <= 544 then
            --  Its lines are those of a field, though a unit is a frame.
            H.Height := 2 * H.Height;
         end if;
         if H.Kind.Thin and then H.Width in 1_280 | 1_920 then
            --  Encoders give the width of the picture shown instead of what Table C.1 says.
            H.Width := H.Width / 4 * 3;
         end if;
         if H.Width = 0 or else H.Height = 0 then
            Fail ("a frame without a size");
            return;
         end if;
         H.Columns := (H.Width + 15) / 16;
         H.Rows := (H.Height + 15) / 16;
         if Field (16#16C#, 2) /= H.Rows then
            Fail ("the header has" & Integer'Image (Field (16#16C#, 2)) & " macroblock rows for" & H.Rows'Image);
            return;
         elsif Row_Offsets + 4 * Byte_Offset (H.Rows) > H.Size or else H.Size > Last - From - 3 then
            Fail ("damaged header size");
            return;
         end if;
         --  Section 6.3: the rows that fill up the last macroblocks belong to no picture.
         if not H.New_Kind and then H.Height in 544 | 1088 then
            H.Height := (if H.Height = 544 then 540 else 1080);
         end if;
      end Read_Header;

      --  Decode the coding unit from From to Stop, whose first row is row Top of the frame.
      procedure Decode_Unit
        (Data : Buffers.Byte_Array_Access; H : Unit_Header; From, Stop : Byte_Offset; Top, Step : Natural)
      is
         Tables  : Set_Tables renames Codes (H.Kind.Codes);
         Payload : constant Byte_Offset := From + H.Size;
         Finish  : constant Byte_Offset := Stop - 4;
         Highest : constant Integer_32 := 2 ** H.Bits - 1;
         Middle  : constant Integer_32 := 2 ** (H.Bits - 1);
         --  Table 14: coefficients of 12 bits are a quarter of what the transform needs.
         Drop    : constant Integer := (if H.Bits = 12 then -2 else 0);
         type Flag_Array is array (Natural range 0 .. H.Rows - 1) of Boolean;
         Damage  : Flag_Array := [others => False];

         function Row_Start (Row : Natural) return Natural_64 is
           (Get (Data.all, From + Row_Offsets + 4 * Byte_Offset (Row), 4));

         function Clamped (Value : Integer_32) return Integer_32 is
           (Integer_32'Max (0, Integer_32'Min (Highest, Value)))
         with Inline;

         --  Put a sample into the frame. X and Line are within the unit.
         procedure Put_Sample (Plane : Plane_Number; X, Line : Natural; Value : Integer_32) with Inline;

         procedure Put_Sample (Plane : Plane_Number; X, Line : Natural; Value : Integer_32) is
            O  : Plane_Layout renames Output.Planes (Plane);
            Y  : constant Natural := Top + Line * Step;
            To : Byte_Offset;
         begin
            if X < O.Width and then Y < O.Height then
               To := 1 + Byte_Offset (O.Offset + Byte_Count (Y) * O.Stride + Byte_Count (X * O.Element_Bytes));
               Storage.Data (To) := Byte (Unsigned_32 (Value) and 255);
               if O.Element_Bytes = 2 then
                  Storage.Data (To + 1) := Byte (Shift_Right (Unsigned_32 (Value), 8));
               end if;
            end if;
         end Put_Sample;

         --  Put a block that begins at X, Line and has every Each-th line.
         procedure Put (Plane : Plane_Number; X, Line : Natural; Each : Positive; Block : Fine_Transforms.Block) is
         begin
            for J in 0 .. 7 loop
               for I in 0 .. 7 loop
                  Put_Sample (Plane, X + I, Line + J * Each, Clamped (Block (8 * J + I) + Middle));
               end loop;
            end loop;
         end Put;

         --  Read a block of coefficients (sections 8.2.1 to 8.2.7) and transform it.
         procedure Read_Block
           (Reader     : in out Slice_Bits.Reader;
            Weights    : Weight_Table;
            Scale      : Integer_32;
            Prediction : in out Integer_32;
            Block      : out Fine_Transforms.Block;
            Valid      : in out Boolean)
         is
            Code  : Code_Entry;
            Size  : Natural;
            Place : Natural := 0;
         begin
            Block := [others => 0];
            Slice_Bits.Fill (Reader);
            Code := Tables.DC (Slice_Bits.Peek (Reader, 10));
            Slice_Bits.Skip (Reader, Natural (Code.Length));
            Size := Natural (Code.Symbol);
            if Size > 0 then
               declare
                  Value : constant Integer_32 := Integer_32 (Slice_Bits.Peek (Reader, Size));
               begin
                  Prediction :=
                    Prediction + (if Value >= 2 ** (Size - 1) then Value else Value + 1 - 2 ** Size);
               end;
               Slice_Bits.Skip (Reader, Size);
               if abs Prediction > 2 ** 16 then
                  Valid := False;
                  return;
               end if;
            end if;
            Block (0) := Prediction;
            loop
               Slice_Bits.Fill (Reader);
               Code := Tables.Amplitude.Short (Slice_Bits.Peek (Reader, 10));
               if Code.Length = 0 then
                  Code := Tables.Amplitude.Long (Slice_Bits.Peek (Reader, 16));
               end if;
               Slice_Bits.Skip (Reader, Natural (Code.Length));
               exit when Code.Symbol = 0;
               declare
                  Meaning   : constant Natural := Natural (Code.Symbol) - 1;
                  Amplitude : Integer_32 := Integer_32 (Meaning mod 64 + 1);
                  Negative  : constant Boolean := Slice_Bits.Peek (Reader, 1) = 1;
                  Weight    : Integer_32;
               begin
                  Slice_Bits.Skip (Reader, 1);
                  if Meaning / 128 = 1 then
                     Amplitude := Amplitude + 64 * Integer_32 (Slice_Bits.Peek (Reader, (if H.Bits = 8 then 4 else 6)));
                     Slice_Bits.Skip (Reader, (if H.Bits = 8 then 4 else 6));
                  end if;
                  if Meaning / 64 mod 2 = 1 then
                     Code := Tables.Run (Slice_Bits.Peek (Reader, 10));
                     Slice_Bits.Skip (Reader, Natural (Code.Length));
                     Place := Place + Natural (Code.Symbol);
                  end if;
                  Place := Place + 1;
                  if Place > 63 or else Reader.Left < 0 then
                     Valid := False;
                     return;
                  end if;
                  --  Formula 8.1.
                  Weight := Weights (Zig_Zag (Place)) * Scale;
                  Amplitude := Amplitude * Weight + Weight / 2;
                  if Weights (Zig_Zag (Place)) /= H.Kind.Divisor then
                     Amplitude := Amplitude + H.Kind.Divisor / 2;
                  end if;
                  Amplitude := Amplitude / H.Kind.Divisor;
                  Block (Zig_Zag (Place)) := (if Negative then -Amplitude else Amplitude);
               end;
            end loop;
            if Reader.Left < 0 then
               Valid := False;
               return;
            end if;
            Fine_Transforms.Inverse (Block, Drop);
         end Read_Block;

         type Component is (Y, Blue, Red);
         type Predictions is array (Component) of Integer_32;
         type Block_List is array (Natural range 0 .. 11) of Fine_Transforms.Block;

         procedure Read_Macroblock
           (Reader : in out Slice_Bits.Reader; Column, Row : Natural; Before : in out Predictions;
            Valid  : in out Boolean)
         is
            Head   : Natural;
            Scale  : Integer_32;
            Count  : constant Positive := (case H.Chroma is when Half_Width => 8, when Quarter => 6, when Full => 12);
            Blocks : Block_List;
            X      : constant Natural := 16 * Column;
            Line   : constant Natural := 16 * Row;
         begin
            Slice_Bits.Take (Reader, 12, Head);
            Scale := Integer_32 (if H.Id = 1260 then Head / 2 mod 1_024 else Head / 2);
            for K in 0 .. Count - 1 loop
               declare
                  Part : constant Component :=
                    (if H.Chroma = Full then Component'Val (K / 2 mod 3)
                     elsif K mod 4 < 2 then Y elsif K mod 4 = 2 then Blue else Red);
               begin
                  Read_Block (Reader, (if Part = Y then H.Kind.Luma.all else H.Kind.Chroma.all), Scale, Before (Part),
                              Blocks (K), Valid);
                  if not Valid then
                     return;
                  end if;
               end;
            end loop;
            if H.Chroma /= Full then
               declare
                  --  Figures 13 and 14: a macroblock may have the lines of each field apart.
                  Apart : constant Boolean := H.Mixed and then Head >= 2_048;
                  Each  : constant Positive := (if Apart then 2 else 1);
                  Lower : constant Natural := Line + (if Apart then 1 else 8);
               begin
                  Put (1, X, Line, Each, Blocks (0));
                  Put (1, X + 8, Line, Each, Blocks (1));
                  Put (1, X, Lower, Each, Blocks (4));
                  Put (1, X + 8, Lower, Each, Blocks (5));
                  if H.Chroma = Quarter then
                     Put (2, X / 2, Line / 2, 1, Blocks (2));
                     Put (3, X / 2, Line / 2, 1, Blocks (3));
                  else
                     Put (2, X / 2, Line, Each, Blocks (2));
                     Put (3, X / 2, Line, Each, Blocks (3));
                     Put (2, X / 2, Lower, Each, Blocks (6));
                     Put (3, X / 2, Lower, Each, Blocks (7));
                  end if;
               end;
            elsif not H.RGB or else Head mod 2 = 0 or else H.Volume = 3 then
               for K in Blocks'Range loop
                  --  The channels are red, green and blue; the planes begin with green.
                  Put ((case K / 2 mod 3 is when 0 => (if H.RGB then 3 else 1), when 1 => (if H.RGB then 1 else 2),
                        when others => (if H.RGB then 2 else 3)),
                       X + 8 * (K mod 2), Line + 8 * (K / 6), 1, Blocks (K));
               end loop;
            else
               declare
                  Factors : constant Conversion := (if H.Volume = 0 then BT709 else BT2020);
               begin
                  for Part in 0 .. 3 loop
                     for J in 0 .. 7 loop
                        for I in 0 .. 7 loop
                           declare
                              K : constant Natural := Part mod 2 + 6 * (Part / 2);
                              P : constant Natural := 8 * J + I;
                              Luma     : constant Integer_32 := Clamped (Blocks (K) (P) + Middle);
                              Blueness : constant Integer_32 := Clamped (Blocks (K + 2) (P) + Middle) - Middle;
                              Redness  : constant Integer_32 := Clamped (Blocks (K + 4) (P) + Middle) - Middle;
                              X_At     : constant Natural := X + 8 * (Part mod 2) + I;
                              Line_At  : constant Natural := Line + 8 * (Part / 2) + J;
                           begin
                              Put_Sample (1, X_At, Line_At,
                                          Clamped (Luma - Scaled_Down (Factors.Green_From_Blue * Blueness
                                                                       + Factors.Green_From_Red * Redness)));
                              Put_Sample (2, X_At, Line_At,
                                          Clamped (Luma + Scaled_Down (Factors.Blue_From_Blue * Blueness)));
                              Put_Sample (3, X_At, Line_At,
                                          Clamped (Luma + Scaled_Down (Factors.Red_From_Red * Redness)));
                           end;
                        end loop;
                     end loop;
                  end loop;
               end;
            end if;
         end Read_Macroblock;

         --  Read the exact transparency of a macroblock (sections 7.3.1.2 and 8.3). Plain is the bit that says that it
         --  is not compressed.
         procedure Read_Exact_Alpha
           (Reader : in out Slice_Bits.Reader; Column, Row : Natural; Plain : Natural; Valid : in out Boolean)
         is
            Head  : Natural;
            Value : Natural;
            Done  : Natural := 0;
            Modulus : constant Positive := 2 ** H.Bits;

            --  The scan of Figure 16 goes there and back.
            procedure Put_Next (Alpha : Natural) is
               Line : constant Natural := Done / 16;
               X    : constant Natural := (if Line mod 2 = 0 then Done mod 16 else 15 - Done mod 16);
            begin
               Put_Sample (4, 16 * Column + X, 16 * Row + Line, Integer_32 (Alpha));
               Done := Done + 1;
            end Put_Next;
         begin
            Slice_Bits.Take (Reader, 4, Head);
            if Head mod 2 = Plain then
               while Done < 256 loop
                  Slice_Bits.Take (Reader, H.Bits, Value);
                  Put_Next (Value);
               end loop;
            else
               declare
                  Rice         : constant Positive := H.Bits / 2 - 2;
                  Older, Newer : Natural := Modulus / 2 - 1;
                  Straight     : Boolean;
                  Zeros        : Natural;
                  Run          : Natural;
                  Difference   : Natural;
                  Next         : Natural;
               begin
                  while Done < 256 loop
                     Slice_Bits.Fill (Reader);
                     Straight := Slice_Bits.Peek (Reader, 1) = 1;
                     Slice_Bits.Skip (Reader, 1);
                     Zeros := Slice_Bits.Zeros (Reader);
                     if Zeros > 8 then
                        Valid := False;
                        return;
                     end if;
                     Run := Natural (Slice_Bits.Peek (Reader, 2 * Zeros + 1));
                     Slice_Bits.Skip (Reader, 2 * Zeros + 1);
                     Slice_Bits.Take (Reader, 1, Head);
                     if Head = 1 then
                        Difference := 0;
                        loop
                           Slice_Bits.Take (Reader, 1, Head);
                           exit when Head = 0;
                           Difference := Difference + 2 ** Rice;
                           if Difference >= Modulus then
                              Valid := False;
                              return;
                           end if;
                        end loop;
                        Slice_Bits.Take (Reader, Rice, Value);
                        Difference := Difference + Value;
                     else
                        Slice_Bits.Take (Reader, H.Bits, Difference);
                     end if;
                     if Run > 256 - Done or else Reader.Left < 0 then
                        Valid := False;
                        return;
                     end if;
                     Difference := (if Difference mod 2 = 1 then Modulus - 1 - Difference / 2 else Difference / 2);
                     for K in 1 .. Run loop
                        Next :=
                          (if Straight then (2 * Newer + Modulus - Older + Difference) mod Modulus
                           else (Newer + Difference) mod Modulus);
                        Older := Newer;
                        Newer := Next;
                        Put_Next (Next);
                     end loop;
                  end loop;
               end;
            end if;
            Valid := Valid and then Reader.Left >= 0;
         end Read_Exact_Alpha;

         procedure Decode_Row (Row : Natural; Valid : in out Boolean) is
            Reader : Slice_Bits.Reader;
            Start  : constant Natural_64 := Row_Start (Row);
            Ends   : Natural_64 := Natural_64 (Finish - Payload + 1);
            Before : Predictions := [others => 0];
         begin
            if Row < H.Rows - 1 and then Row_Start (Row + 1) in Start + 1 .. Ends then
               Ends := Row_Start (Row + 1);
            end if;
            if Start >= Ends then
               Valid := False;
               return;
            end if;
            Slice_Bits.Open (Reader, Data, Payload + Byte_Offset (Start), Payload + Byte_Offset (Ends) - 1);
            for Column in 0 .. H.Columns - 1 loop
               Read_Macroblock (Reader, Column, Row, Before, Valid);
               if not Valid then
                  return;
               end if;
            end loop;
            if H.Exact_Alpha then
               --  Section 7.3.1.2 and Figure 50 contradict each other about which value of the bit means what: the
               --  one that ends where the row does is right.
               declare
                  Again : constant Slice_Bits.Reader := Reader;
               begin
                  for Plain in 0 .. 1 loop
                     Reader := Again;
                     Valid := True;
                     for Column in 0 .. H.Columns - 1 loop
                        Read_Exact_Alpha (Reader, Column, Row, Plain, Valid);
                        exit when not Valid;
                     end loop;
                     exit when Valid and then (Row = H.Rows - 1 or else Reader.Left < 32);
                     Valid := False;
                  end loop;
               end;
            elsif H.Alpha then
               declare
                  Block : Fine_Transforms.Block;
                  Head  : Natural;
               begin
                  Before (Y) := 0;
                  for Column in 0 .. H.Columns - 1 loop
                     Slice_Bits.Take (Reader, 12, Head);
                     for K in 0 .. 3 loop
                        Read_Block (Reader, Weights_RGB, Integer_32 (Head / 2), Before (Y), Block, Valid);
                        if not Valid then
                           return;
                        end if;
                        Put (4, 16 * Column + 8 * (K mod 2), 16 * Row + 8 * (K / 2), 1, Block);
                     end loop;
                  end loop;
               end;
            end if;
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
         if H.Has_Checksum and then Checksum (Data (From .. Stop)) /= 0 then
            Add (Env.Diagnostics, Codec_Checksum_Mismatch, Warning, "VC-3: the checksum of a coding unit is wrong");
         end if;
         if Env.Pool = null or else H.Rows < 2 then
            for Row in 0 .. H.Rows - 1 loop
               Run (Job, Row);
            end loop;
         else
            Worker_Pools.Execute (Env.Pool.all, Job, H.Rows);
         end if;
         for Row in Damage'Range loop
            if Damage (Row) then
               Fail ("damaged macroblock row" & Row'Image);
               return;
            end if;
         end loop;
      end Decode_Unit;

      Frame_Height : Positive;
      Fields       : Boolean;
      Stop         : Byte_Offset;
   begin
      if not Codec.Configured then
         Status := Invalid_State;
         return;
      end if;
      Status := Ok;
      Packet_Bridge.Storage_Of (Item, Payload, First, Last);
      if Buffers.Is_Null (Payload) then
         Fail ("empty packet", Truncated);
         return;
      end if;
      Read_Header (Payload.Data.all, First, Header);
      if Status /= Ok then
         return;
      end if;
      Fields := Header.Field > 0;
      Frame_Height := (if Fields then 2 * Header.Height else Header.Height);
      if Header.Width > Env.Bounds.Max_Side or else Frame_Height > Env.Bounds.Max_Side
        or else Positive_64 (Header.Width) * Positive_64 (Frame_Height) > Env.Bounds.Max_Frame_Pixels
      then
         Fail ("picture larger than the limits allow", Over_Limit);
         return;
      end if;
      Work_Budget.Charge
        (Env.Work,
         Natural_64 (Header.Width) * Natural_64 (Frame_Height)
         * (2 + Boolean'Pos (Header.Chroma = Full) + Boolean'Pos (Header.Alpha)), Status);
      if Status /= Ok then
         return;
      end if;
      declare
         Deep : constant Boolean := Header.Bits > 8;
      begin
         Compute_Layout
           ((if Header.RGB then
               (if Header.Alpha then (if Deep then GBRA_16 else GBRA_8) elsif Deep then GBR_16 else GBR_8)
             else
               (case Header.Chroma is
                   when Full       =>
                     (if Header.Alpha then (if Deep then YUVA444_16 else YUVA444_8) elsif Deep then YUV444_16
                      else YUV444_8),
                   when Half_Width =>
                     (if Header.Alpha then (if Deep then YUVA422_16 else YUVA422_8) elsif Deep then YUV422_16
                      else YUV422_8),
                   when Quarter    =>
                     (if Header.Alpha then (if Deep then YUVA420_16 else YUVA420_8) elsif Deep then YUV420_16
                      else YUV420_8))),
            Header.Width, Frame_Height, Header.Bits, 16, Output, Status);
      end;
      if Status /= Ok then
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, Output.Total_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      if not Fields then
         Decode_Unit (Payload.Data, Header, First, Last, 0, 1);
      else
         Stop := First + Header.Kind.Unit_Size - 1;
         if Stop >= Last then
            Fail ("the second field is missing", Truncated);
            return;
         end if;
         declare
            Second : Unit_Header;
         begin
            Read_Header (Payload.Data.all, Stop + 1, Second);
            if Status /= Ok then
               return;
            elsif Second.Id /= Header.Id or else Second.Width /= Header.Width or else Second.Height /= Header.Height
              or else Second.Bits /= Header.Bits or else Second.Field = Header.Field
            then
               Fail ("the second field doesn't belong to the first");
               return;
            end if;
            --  The first field has the first line.
            Decode_Unit (Payload.Data, Header, First, Stop, Header.Field - 1, 2);
            if Status = Ok then
               Decode_Unit (Payload.Data, Second, Stop + 1, Last, Second.Field - 1, 2);
            end if;
         end;
      end if;
      if Status /= Ok then
         return;
      end if;
      declare
         V       : Videolib.Tracks.Video_Description renames Codec.Track.Video;
         Info    : Videolib.Frames.Frame_Info;
         Colours : Colour_Description;
      begin
         if Header.RGB then
            Colours.Matrix := Identity_Matrix;
            Colours.Matrix_Source := From_Codec;
         end if;
         if Header.Volume < 3 then
            if not Header.RGB then
               Colours.Matrix := Matrix_From_Code (case Header.Volume is when 0 => 1, when 1 => 9, when others => 10);
               Colours.Matrix_Source := From_Codec;
            end if;
            Colours.Primaries := Primaries_From_Code (if Header.Volume = 0 then 1 else 9);
            Colours.Primaries_Source := From_Codec;
         end if;
         if V.Colour.Sample_Range = Unknown_Range then
            --  Tables 1 and 2: black is at 16 of 256 levels, unless the container knows better.
            Colours.Sample_Range := Limited_Range;
            Colours.Range_Source := From_Codec;
         end if;
         Info.Layout := Output;
         Info.Visible_Width := Header.Width;
         Info.Visible_Height := Frame_Height;
         if V.Aspect_Known then
            Info.Aspect_Known := True;
            Info.Sample_Aspect := V.Sample_Aspect;
         elsif Header.New_Kind and then Header.Aspect_Width > 0 and then Header.Aspect_Height > 0 then
            Info.Aspect_Known := True;
            Info.Sample_Aspect := (Positive_64 (Header.Aspect_Width), Positive_64 (Header.Aspect_Height));
         elsif not Header.New_Kind then
            Info.Aspect_Known := True;
            Info.Sample_Aspect := (if Header.Kind.Thin then (4, 3) else (1, 1));
         end if;
         Info.Display := V.Display;
         Info.Interlaced := Header.Interlaced;
         Info.Top_First := True;
         Info.Colour := Merge (Colours, V.Colour, Env.Diagnostics);
         Info.PTS := (if Packet.PTS.Known then Packet.PTS else Packet.DTS);
         Info.Duration := Packet.Duration;
         Info.Time_Base := Packet.Time_Base;
         Info.Keyframe := True;
         Sink.Emit (Frame_Bridge.Make (Info, Storage));
      end;
   end Decode;

   overriding procedure Flush
     (Codec  : in out VC3_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      pragma Unreferenced (Codec, Env, Sink);
   begin
      --  Every frame leaves at once.
      Status := Ok;
   end Flush;

   overriding procedure Reset (Codec : in out VC3_Decoder; Env : in out Environment) is null;

   overriding procedure Close (Codec : in out VC3_Decoder) is
   begin
      Codec.Configured := False;
   end Close;

end Videolib.Internal.Codecs.VC3;
