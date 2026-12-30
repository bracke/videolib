with Ada.Unchecked_Conversion;
with Zlib;

package body Videolib_Fixtures.Flash is

   use Interfaces;

   function File_Header (Sound, Pictures : Boolean) return Builder is
      B : Builder;
   begin
      B.Text ("FLV");
      B.U8 (1);
      B.U8 (4 * Boolean'Pos (Sound) + Boolean'Pos (Pictures));
      B.U32_BE (9);
      B.U32_BE (0);
      return B;
   end File_Header;

   procedure Add_Tag (File : in out Builder; Kind : Natural; Time : Natural; Content : Builder) is
   begin
      File.U8 (Kind);
      File.U24_BE (Content.Length);
      File.U24_BE (Time mod 2 ** 24);
      File.U8 (Time / 2 ** 24);
      File.U24_BE (0);
      File.Append (Content);
      File.U32_BE (Unsigned_32 (Content.Length + 11));
   end Add_Tag;

   function Picture (Codec : Natural; Key : Boolean; Data : Byte_Array) return Builder is
      B : Builder;
   begin
      B.U8 ((if Key then 16 else 32) + Codec);
      if Codec in 4 | 5 then
         --  Nothing of the picture is cut off.
         B.U8 (0);
      end if;
      B.Bytes (Data);
      return B;
   end Picture;

   function Named_Picture (Name : String; Key : Boolean; Data : Byte_Array) return Builder is
      B : Builder;
   begin
      --  The mark of a named codec, and "coded pictures without a composition time".
      B.U8 (128 + (if Key then 16 else 32) + 3);
      B.Text (Name);
      B.Bytes (Data);
      return B;
   end Named_Picture;

   function Metadata (Width, Height, Rate, Seconds : Natural) return Builder is
      B : Builder;

      procedure Name (Text : String) is
      begin
         B.U16_BE (Text'Length);
         B.Text (Text);
      end Name;

      function To_Bits is new Ada.Unchecked_Conversion (IEEE_Float_64, Unsigned_64);

      procedure Number (Key : String; Value : Natural) is
      begin
         Name (Key);
         B.U8 (0);
         B.U64_BE (To_Bits (IEEE_Float_64 (Value)));
      end Number;
   begin
      B.U8 (2);
      Name ("onMetaData");
      B.U8 (8);
      B.U32_BE (4);
      Number ("duration", Seconds);
      Number ("width", Width);
      Number ("height", Height);
      Number ("framerate", Rate);
      B.U24_BE (9);
      return B;
   end Metadata;

   ------------------------------------------------------------------------------------------------------------
   --  Screen Video

   Block_Side : constant := 32;
   Columns    : constant := (Screen_Width + Block_Side - 1) / Block_Side;
   Rows       : constant := (Screen_Height + Block_Side - 1) / Block_Side;

   --  Rows from the bottom, three bytes a pixel.
   type Image_Store is array (Natural range 0 .. Screen_Height - 1, Natural range 0 .. Screen_Width - 1,
                              Natural range 0 .. 2) of Byte;
   type Image_List is array (Natural range 0 .. Screen_Frames - 1) of Image_Store;

   --  The colours of the file's own palette: blue, green, red.
   function Own_Colour (Index, Part : Natural) return Byte is
     (Byte (case Part is when 0 => Index, when 1 => 255 - 2 * Index, when others => 2 * Index));

   --  What a pixel is meant to be. Coarse pixels are a colour of the palette, or five bits of each part.
   type Style is (Fine, From_Palette, Mixed);

   procedure Make (File : out Builder; Images : out Image_List) is
      Current, Key : Image_Store := [others => [others => [others => 0]]];
      type Block_Bytes is array (Natural range 0 .. Rows * Columns - 1) of Byte_Vectors.Vector;
      Last, Key_Blocks : Block_Bytes;
      Part : Builder;

      --  Compress Data so that it goes on from Before: the checksum is that of both.
      procedure Add_Compressed (Data, Before : Byte_Vectors.Vector) is
         Input  : Zlib.Byte_Array (1 .. Natural (Data.Length));
         Code   : Zlib.Status_Code;
         A      : Unsigned_32 := 1;
         B      : Unsigned_32 := 0;

         procedure Count (Item : Byte_Vectors.Vector) is
         begin
            for Value of Item loop
               A := (A + Unsigned_32 (Value)) mod 65_521;
               B := (B + A) mod 65_521;
            end loop;
         end Count;
      begin
         for K in Input'Range loop
            Input (K) := Zlib.Byte (Data.Element (K - 1));
         end loop;
         Count (Before);
         Count (Data);
         declare
            Whole : constant Zlib.Byte_Array := Zlib.Deflate_Fixed (Input, Code);
         begin
            for K in Whole'First + (if Before.Is_Empty then 0 else 2) .. Whole'Last - 4 loop
               Part.U8 (Natural (Whole (K)));
            end loop;
         end;
         Part.U32_BE (Shift_Left (B, 16) or A);
      end Add_Compressed;

      --  Rows First .. First + Count - 1 of a block, drawn and compressed.
      --  Way is 0 for compression of its own, 1 to go on from the key picture's block, 2 from the last bytes of the
      --  block at Other_X, Other_Y.
      procedure Block
        (Column, Row, Frame : Natural;
         Look               : Style;
         First, Count       : Natural := 0;
         Way                : Natural := 0;
         Other_X, Other_Y   : Natural := 0)
      is
         Number  : constant Natural := Row * Columns + Column;
         X0      : constant Natural := Column * Block_Side;
         Y0      : constant Natural := Row * Block_Side;
         Width   : constant Positive := Natural'Min (Block_Side, Screen_Width - X0);
         Height  : constant Positive := Natural'Min (Block_Side, Screen_Height - Y0);
         Partial : constant Boolean := Count > 0;
         Data    : Byte_Vectors.Vector;
         Outer   : constant Builder := Part;
      begin
         Part := (others => <>);
         Part.U8 ((if Look = Fine then 0 else 16) + (if Partial then 4 else 0)
                  + (case Way is when 0 => 0, when 1 => 1, when others => 2));
         if Partial then
            Part.U8 (First);
            Part.U8 (Count);
            for Y in Y0 .. Y0 + Height - 1 loop
               for X in X0 .. X0 + Width - 1 loop
                  for C in 0 .. 2 loop
                     Current (Y, X, C) := Key (Y, X, C);
                  end loop;
               end loop;
            end loop;
         end if;
         if Way = 2 then
            Part.U8 (Other_X);
            Part.U8 (Other_Y);
         end if;
         for Y in Y0 + First .. Y0 + First + (if Partial then Count else Height) - 1 loop
            for X in X0 .. X0 + Width - 1 loop
               declare
                  Index : constant Natural := (X / 4 * 7 + Y / 3 * 5 + Frame * 11) mod 128;
                  Bits  : constant Natural := (X * 37 + Y * 101 + Frame * 911) mod 32_768;
               begin
                  if Look = Fine then
                     for C in 0 .. 2 loop
                        Current (Y, X, C) := Byte ((X * (C + 2) + Y * 3 + Frame * 40 + C * 77) mod 256);
                        Data.Append (Current (Y, X, C));
                     end loop;
                  elsif Look = Mixed and then (X / 5 + Y) mod 2 = 1 then
                     Data.Append (Byte (128 + Bits / 256));
                     Data.Append (Byte (Bits mod 256));
                     for C in 0 .. 2 loop
                        declare
                           Five : constant Natural := Bits / 32 ** C mod 32;
                        begin
                           Current (Y, X, C) := Byte (8 * Five + Five / 4);
                        end;
                     end loop;
                  else
                     Data.Append (Byte (Index));
                     for C in 0 .. 2 loop
                        Current (Y, X, C) := Own_Colour (Index, C);
                     end loop;
                  end if;
               end;
            end loop;
         end loop;
         Add_Compressed
           (Data, (case Way is when 0 => Byte_Vectors.Empty_Vector,
                               when 1 => Key_Blocks (Number),
                               when others => Last (Other_Y * Columns + Other_X)));
         Last (Number) := Data;
         declare
            Content : constant Builder := Part;
         begin
            Part := Outer;
            Part.U16_BE (Content.Length);
            Part.Append (Content);
         end;
      end Block;

      --  A block that is that of the key picture again: no rows.
      procedure As_Key (Column, Row : Natural) is
      begin
         Part.U16_BE (3);
         Part.U8 (16 + 4);
         Part.U16_BE (0);
         for Y in Row * Block_Side .. Natural'Min (Screen_Height, (Row + 1) * Block_Side) - 1 loop
            for X in Column * Block_Side .. Natural'Min (Screen_Width, (Column + 1) * Block_Side) - 1 loop
               for C in 0 .. 2 loop
                  Current (Y, X, C) := Key (Y, X, C);
               end loop;
            end loop;
         end loop;
      end As_Key;

      --  A block that stays as in the picture before.
      procedure Same is
      begin
         Part.U16_BE (0);
      end Same;

      procedure Start (Flags : Natural) is
      begin
         Part := (others => <>);
         Part.U16_BE ((Block_Side / 16 - 1) * 4_096 + Screen_Width);
         Part.U16_BE ((Block_Side / 16 - 1) * 4_096 + Screen_Height);
         Part.U8 (Flags);
      end Start;

      procedure Finish_Key is
      begin
         Key := Current;
         Key_Blocks := Last;
      end Finish_Key;

      procedure Finish (Frame : Natural; Is_Key : Boolean) is
      begin
         Images (Frame) := Current;
         Add_Tag (File, Picture_Tag, 100 * Frame, Picture (6, Is_Key, Part.To_Array));
      end Finish;
   begin
      File := File_Header (Sound => False, Pictures => True);
      Add_Tag (File, Script_Tag, 0, Metadata (Screen_Width, Screen_Height, 10, 1));
      --  A key picture with a palette; later blocks go on from earlier ones.
      Start (1);
      declare
         Colours : Byte_Vectors.Vector;
         Outer   : constant Builder := Part;
      begin
         for Index in 0 .. 127 loop
            for C in 0 .. 2 loop
               Colours.Append (Own_Colour (Index, C));
            end loop;
         end loop;
         Part := (others => <>);
         Add_Compressed (Colours, Byte_Vectors.Empty_Vector);
         declare
            Content : constant Builder := Part;
         begin
            Part := Outer;
            Part.U16_BE (Content.Length);
            Part.Append (Content);
         end;
      end;
      Block (0, 0, 0, From_Palette);
      Block (1, 0, 0, Mixed, Way => 2, Other_X => 0, Other_Y => 0);
      Block (2, 0, 0, Fine, Way => 2, Other_X => 1, Other_Y => 0);
      Block (0, 1, 0, Mixed);
      Block (1, 1, 0, From_Palette, Way => 2, Other_X => 2, Other_Y => 0);
      Block (2, 1, 0, Fine);
      Finish_Key;
      Finish (0, True);
      --  Rows that differ from the key picture.
      Start (0);
      Block (0, 0, 1, Mixed, First => 5, Count => 9, Way => 1);
      Same;
      Block (2, 0, 1, Fine, First => 31, Count => 1);
      Block (0, 1, 1, Fine, Way => 1);
      Block (1, 1, 1, From_Palette, First => 0, Count => 8, Way => 2, Other_X => 1, Other_Y => 1);
      Same;
      Finish (1, False);
      --  Others again, from the key picture and not from the last one; the changes come in two halves.
      Start (2);
      Block (0, 0, 2, From_Palette, First => 12, Count => 4);
      Block (1, 0, 2, Mixed, Way => 1);
      As_Key (2, 0);
      Same;
      As_Key (1, 1);
      Same;
      Same;
      Block (1, 0, 3, Fine, First => 2, Count => 3);
      Same;
      Block (0, 1, 3, Mixed, First => 1, Count => 2, Way => 1);
      Same;
      Block (2, 1, 3, Fine, Way => 2, Other_X => 1, Other_Y => 0);
      Finish (2, False);
      --  A key picture whose second half are changes: later pictures refer to the first half.
      Start (2);
      for Row in 0 .. Rows - 1 loop
         for Column in 0 .. Columns - 1 loop
            Block (Column, Row, 4, (if Column = 0 then Fine else Mixed));
         end loop;
      end loop;
      Finish_Key;
      Block (0, 0, 5, Mixed, First => 0, Count => 20);
      Same;
      Block (2, 0, 5, From_Palette);
      Same;
      Same;
      Block (2, 1, 5, Fine, First => 3, Count => 5, Way => 1);
      Finish (3, True);
      Start (0);
      As_Key (0, 0);
      Same;
      Block (2, 0, 6, Mixed, First => 8, Count => 8, Way => 1);
      Same;
      Same;
      As_Key (2, 1);
      Finish (4, False);
      --  Nothing changes.
      Start (0);
      for Number in 1 .. Rows * Columns loop
         Same;
      end loop;
      Finish (5, False);
   end Make;

   function Screen_File return Byte_Array is
      File   : Builder;
      Images : Image_List;
   begin
      Make (File, Images);
      return File.To_Array;
   end Screen_File;

   function Screen_Pixels (Frame : Natural) return Byte_Array is
      File   : Builder;
      Images : Image_List;
      Result : Builder;
   begin
      Make (File, Images);
      for Y in reverse 0 .. Screen_Height - 1 loop
         for X in 0 .. Screen_Width - 1 loop
            for C in 0 .. 2 loop
               Result.U8 (Natural (Images (Frame) (Y, X, C)));
            end loop;
         end loop;
      end loop;
      return Result.To_Array;
   end Screen_Pixels;

   ------------------------------------------------------------------------------------------------------------

   function VP6_File (Seed : Natural) return Byte_Array is
      State : Unsigned_64 := Unsigned_64 (Seed) * 16#9E37_79B9_7F4A_7C15# + 16#1234_5678_9ABC_DEF1#;

      function Next (Limit : Positive) return Natural is
      begin
         State := State xor Shift_Left (State, 13);
         State := State xor Shift_Right (State, 7);
         State := State xor Shift_Left (State, 17);
         return Natural (Shift_Right (State, 20) mod Unsigned_64 (Limit));
      end Next;

      Versions  : constant array (Natural range 0 .. 2) of Positive := [6, 7, 8];
      Width     : constant Positive := 2 + Next (4);
      Height    : constant Positive := 1 + Next (4);
      Version   : constant Positive := Versions (Next (3));
      Profile   : constant Natural := 3 * Next (2);
      Separate_Data : constant Natural := Next (2);
      Has_Offset : constant Boolean := Separate_Data = 1 or else Profile = 0;
      File      : Builder := File_Header (Sound => False, Pictures => True);
   begin
      for Frame in 0 .. VP6_Frames - 1 loop
         declare
            Key    : constant Boolean := Frame in 0 | 7;
            Sparse : constant Boolean := Next (5) >= 3;
            Data   : Builder;
         begin
            Data.U8 ((if Key then 0 else 128) + 2 * 63 + Separate_Data);
            if Key then
               Data.U8 (8 * Version + 2 * Profile);
            end if;
            if Has_Offset then
               Data.U16_BE ((if Next (2) = 0 then 400 else 900));
            end if;
            if Key then
               Data.U8 (Height);
               Data.U8 (Width);
               Data.U8 (Height);
               Data.U8 (Width);
            end if;
            for K in 1 .. 1_600 loop
               declare
                  Value : Unsigned_8 := Unsigned_8 (Next (256));
               begin
                  if Sparse then
                     Value := Value and Unsigned_8 (Next (256)) and Unsigned_8 (Next (256));
                  end if;
                  Data.U8 (Natural (Value));
               end;
            end loop;
            Add_Tag (File, Picture_Tag, 100 * Frame, Picture (4, Key, Data.To_Array));
         end;
      end loop;
      return File.To_Array;
   end VP6_File;

end Videolib_Fixtures.Flash;
