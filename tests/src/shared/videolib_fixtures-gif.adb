package body Videolib_Fixtures.GIF is


   --  The size field of a colour table of Length entries: Length = 2 ** (Field + 1).
   function Table_Field (Length : Natural) return Natural is
      Field : Natural := 0;
   begin
      while 2 ** (Field + 1) < Length loop
         Field := Field + 1;
      end loop;
      if 2 ** (Field + 1) /= Length or else Field > 7 then
         raise Program_Error with "GIF colour tables have 2 to 256 entries, a power of two";
      end if;
      return Field;
   end Table_Field;

   procedure Put_Table (B : in out Builder; Table : Colour_Vectors.Vector) is
   begin
      for C of Table loop
         U8 (B, C.R);
         U8 (B, C.G);
         U8 (B, C.B);
      end loop;
   end Put_Table;

   --  Data sub-blocks of at most 255 bytes, then the terminator.
   procedure Put_Sub_Blocks (B : in out Builder; Data : Byte_Vectors.Vector) is
      I : Natural := 0;
      N : constant Natural := Natural (Data.Length);
   begin
      while I < N loop
         declare
            Size : constant Natural := Natural'Min (255, N - I);
         begin
            U8 (B, Size);
            for K in I .. I + Size - 1 loop
               U8 (B, Natural (Data.Element (K)));
            end loop;
            I := I + Size;
         end;
      end loop;
      U8 (B, 0);
   end Put_Sub_Blocks;

   --  The rows of an image in stored order (GIF89a appendix E for interlacing).
   function Stored_Rows (Height : Positive; Interlaced : Boolean) return Index_Vectors.Vector is
      Rows : Index_Vectors.Vector;
   begin
      if not Interlaced then
         for Y in 0 .. Height - 1 loop
            Rows.Append (Y);
         end loop;
      else
         for Pass in 1 .. 4 loop
            declare
               Start : constant Natural := (case Pass is when 1 => 0, when 2 => 4, when 3 => 2, when others => 1);
               Step  : constant Natural := (case Pass is when 1 | 2 => 8, when 3 => 4, when others => 2);
               Y     : Natural := Start;
            begin
               while Y < Height loop
                  Rows.Append (Y);
                  Y := Y + Step;
               end loop;
            end;
         end loop;
      end if;
      return Rows;
   end Stored_Rows;

   --  LZW image data (GIF89a section 22 and appendix F) using literal codes only.
   procedure Put_Image_Data (B : in out Builder; Img : Image; Colours : Positive) is
      Minimum  : constant Natural := Natural'Max (2, Table_Field (Colours) + 1);
      Clear    : constant Natural := 2 ** Minimum;
      Stop     : constant Natural := Clear + 1;
      Width    : constant Natural := Minimum + 1;
      --  Literals between clear codes: after a clear the decoder adds one entry per code after the first, and
      --  the code width would grow at 2 ** Width; stay three entries short of it.
      Run      : constant Positive := Natural'Max (1, 2 ** Minimum - 3);
      Packed   : Byte_Vectors.Vector;
      Bits     : Natural := 0;
      Count    : Natural := 0;
      Since    : Natural := 0;
      Limit    : constant Natural :=
        (if Img.Truncate_Codes then Img.Width * Img.Height / 2 else Img.Width * Img.Height);

      procedure Code (Value : Natural) is
      begin
         for K in 0 .. Width - 1 loop
            if (Value / 2 ** K) mod 2 = 1 then
               Bits := Bits + 2 ** Count;
            end if;
            Count := Count + 1;
            if Count = 8 then
               Packed.Append (Byte (Bits));
               Bits := 0;
               Count := 0;
            end if;
         end loop;
      end Code;

      Written : Natural := 0;
   begin
      U8 (B, Minimum);
      Code (Clear);
      for Y of Stored_Rows (Img.Height, Img.Interlaced) loop
         for X in 0 .. Img.Width - 1 loop
            exit when Written = Limit;
            if Since = Run then
               Code (Clear);
               Since := 0;
            end if;
            Code (Img.Pixels (Y * Img.Width + X));
            Since := Since + 1;
            Written := Written + 1;
         end loop;
      end loop;
      if not Img.Truncate_Codes then
         Code (Stop);
      end if;
      if Count > 0 then
         Packed.Append (Byte (Bits));
      end if;
      Put_Sub_Blocks (B, Packed);
   end Put_Image_Data;

   function Encode (A : Animation) return Byte_Array is
      B : Builder;
   begin
      Text (B, (if A.GIF87 then "GIF87a" else "GIF89a"));
      U16_LE (B, A.Width);
      U16_LE (B, A.Height);
      U8 (B, (if A.Global.Is_Empty then 0 else 16#80# + 16#70# + Table_Field (Natural (A.Global.Length))));
      U8 (B, A.Background);
      U8 (B, A.Aspect);
      Put_Table (B, A.Global);

      if A.Looping /= No_Loop then
         U8 (B, 16#21#);
         U8 (B, 16#FF#);
         U8 (B, 11);
         Text (B, "NETSCAPE2.0");
         U8 (B, 3);
         U8 (B, 1);
         U16_LE (B, (if A.Looping = Forever_Loop then 0 else A.Loop_Count));
         U8 (B, 0);
      end if;

      for K in 1 .. A.Flood loop
         U8 (B, 16#21#);
         U8 (B, 16#FE#);
         U8 (B, 1);
         Text (B, "x");
         U8 (B, 0);
      end loop;

      for Img of A.Images loop
         if Img.Application then
            U8 (B, 16#21#);
            U8 (B, 16#FF#);
            U8 (B, 11);
            Text (B, "VIDEOLIB1.0");
            U8 (B, 4);
            Text (B, "data");
            U8 (B, 0);
         end if;
         if Img.Plain_Text then
            --  A graphic control that belongs to the plain text, then the plain text itself.
            U8 (B, 16#21#);
            U8 (B, 16#F9#);
            U8 (B, 4);
            U8 (B, 0);
            U16_LE (B, 50);
            U8 (B, 0);
            U8 (B, 0);
            U8 (B, 16#21#);
            U8 (B, 16#01#);
            U8 (B, 12);
            U16_LE (B, 0);
            U16_LE (B, 0);
            U16_LE (B, 8);
            U16_LE (B, 8);
            U8 (B, 8);
            U8 (B, 8);
            U8 (B, 1);
            U8 (B, 0);
            U8 (B, 2);
            Text (B, "hi");
            U8 (B, 0);
         end if;
         if Ada.Strings.Unbounded.Length (Img.Comment) > 0 then
            U8 (B, 16#21#);
            U8 (B, 16#FE#);
            declare
               Data : Byte_Vectors.Vector;
            begin
               for C of Ada.Strings.Unbounded.To_String (Img.Comment) loop
                  Data.Append (Byte (Character'Pos (C)));
               end loop;
               Put_Sub_Blocks (B, Data);
            end;
         end if;
         if Img.Control then
            U8 (B, 16#21#);
            U8 (B, 16#F9#);
            U8 (B, 4);
            U8 (B, Img.Disposal * 4 + (if Img.Transparent then 1 else 0));
            U16_LE (B, Img.Delay_CS);
            U8 (B, Img.Transparent_Index);
            U8 (B, 0);
         end if;
         U8 (B, 16#2C#);
         U16_LE (B, Img.Left);
         U16_LE (B, Img.Top);
         U16_LE (B, Img.Width);
         U16_LE (B, Img.Height);
         U8 (B, (if Img.Local.Is_Empty then 0 else 16#80# + Table_Field (Natural (Img.Local.Length)))
                + (if Img.Interlaced then 16#40# else 0));
         Put_Table (B, Img.Local);
         Put_Image_Data
           (B, Img, Natural'Max (2, Natural (if Img.Local.Is_Empty then A.Global.Length else Img.Local.Length)));
      end loop;
      if A.Trailer then
         U8 (B, 16#3B#);
      end if;
      return To_Array (B);
   end Encode;

   function Compose (A : Animation) return Canvas_Vectors.Vector is
      Result : Canvas_Vectors.Vector;
      Pixels : constant Natural := A.Width * A.Height;
      Canvas : Byte_Vectors.Vector;
      Back   : array (1 .. 4) of Natural := [0, 0, 0, 0];
   begin
      if Natural (A.Global.Length) > A.Background then
         Back := [A.Global (A.Background).R, A.Global (A.Background).G, A.Global (A.Background).B, 255];
      end if;
      for P in 0 .. Pixels - 1 loop
         for K in 1 .. 4 loop
            Canvas.Append (Byte (Back (K)));
         end loop;
      end loop;
      for Img of A.Images loop
         declare
            Saved   : constant Byte_Vectors.Vector := Canvas;
            Palette : constant Colour_Vectors.Vector := (if Img.Local.Is_Empty then A.Global else Img.Local);
         begin
            for Y in 0 .. Img.Height - 1 loop
               for X in 0 .. Img.Width - 1 loop
                  declare
                     Index : constant Natural := Img.Pixels (Y * Img.Width + X);
                     CX    : constant Natural := Img.Left + X;
                     CY    : constant Natural := Img.Top + Y;
                     At_P  : constant Natural := (CY * A.Width + CX) * 4;
                  begin
                     if CX < A.Width and then CY < A.Height
                       and then not (Img.Transparent and then Index = Img.Transparent_Index)
                     then
                        Canvas (At_P) := Byte (Palette (Index).R);
                        Canvas (At_P + 1) := Byte (Palette (Index).G);
                        Canvas (At_P + 2) := Byte (Palette (Index).B);
                        Canvas (At_P + 3) := 255;
                     end if;
                  end;
               end loop;
            end loop;
            Result.Append (Canvas);
            if Img.Control and then Img.Disposal = 2 then
               for Y in Img.Top .. Natural'Min (A.Height, Img.Top + Img.Height) - 1 loop
                  for X in Img.Left .. Natural'Min (A.Width, Img.Left + Img.Width) - 1 loop
                     for K in 1 .. 4 loop
                        Canvas ((Y * A.Width + X) * 4 + K - 1) := Byte (Back (K));
                     end loop;
                  end loop;
               end loop;
            elsif Img.Control and then Img.Disposal = 3 then
               Canvas := Saved;
            end if;
         end;
      end loop;
      return Result;
   end Compose;

   function Ramp (Size : Positive; Seed : Natural := 0) return Colour_Vectors.Vector is
      Result : Colour_Vectors.Vector;
   begin
      for I in 0 .. Size - 1 loop
         Result.Append (RGB'(R => (I * 37 + Seed * 11) mod 256, G => (I * 91 + 64 + Seed * 7) mod 256,
                         B => (255 - I * 53 + Seed * 3) mod 256));
      end loop;
      return Result;
   end Ramp;

   function Index_Pattern (Width, Height, Colours : Positive; Seed : Natural := 0) return Index_Vectors.Vector is
      Result : Index_Vectors.Vector;
   begin
      for Y in 0 .. Height - 1 loop
         for X in 0 .. Width - 1 loop
            Result.Append ((X + 2 * Y + Seed * 3 + (X * Y) mod 3) mod Colours);
         end loop;
      end loop;
      return Result;
   end Index_Pattern;

end Videolib_Fixtures.GIF;
