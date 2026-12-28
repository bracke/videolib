package body Videolib_Fixtures.Fonts is

   use type Interfaces.Unsigned_32;

   --  The characters in rows without gaps.
   type Range_Info is record
      First, Last : Natural;
   end record;
   Ranges : constant array (Positive range <>) of Range_Info :=
     [(16#20#, 16#7E#),      --  ASCII.
      (16#5D0#, 16#5EA#),    --  Hebrew.
      (16#627#, 16#628#),    --  Alef and beh,
      (16#644#, 16#645#),    --  lam and meem,
      (16#3001#, 16#3002#),  --  the Japanese comma and full stop,
      (16#3042#, 16#304F#),  --  Hiragana,
      (16#FE8D#, 16#FE92#),  --  the joined forms of alef and beh,
      (16#FEDD#, 16#FEE4#),  --  of lam and meem,
      (16#FEFB#, 16#FEFC#)]; --  and of lam with alef.

   function Is_There (Code : Natural) return Boolean is
     (for some R of Ranges => Code in R.First .. R.Last);

   function Advance (Code : Natural; Bold : Boolean := False) return Natural is
     (if not Is_There (Code) then 0
      elsif Code = 16#20# then 300
      elsif Code in 16#3001# .. 16#304F# then Em
      else 340 + 40 * (Code mod 7) + (if Bold then 60 else 0));

   --  A shape: a ring, an arch, or a block with one corner cut.
   procedure Add_Glyph (B : in out Builder; Code, Wide : Natural) is
      type Point is record
         X, Y : Integer;
         On   : Boolean := True;
      end record;
      type Point_List is array (Positive range <>) of Point;

      Left  : constant Integer := 60;
      Right : constant Integer := Wide - 60;
      Low   : constant Integer :=
        (if Code in Character'Pos ('g') | Character'Pos ('j') | Character'Pos ('p') | Character'Pos ('q')
              | Character'Pos ('y') | Character'Pos (',') | 16#FE8F# .. 16#FE92# then -180 else 0);
      High  : constant Integer :=
        (case Code is
            when Character'Pos ('.') | Character'Pos (',') | 16#3001# .. 16#3002# => 140,
            when Character'Pos ('a') .. Character'Pos ('z') =>
              (if Character'Val (Code) in 'b' | 'd' | 'f' | 'h' | 'k' | 'l' | 't' then 740 else 520),
            when 16#5D0# .. 16#645# | 16#3042# .. 16#FEFC# => 480 + 60 * (Code mod 5),
            when others => 700);

      procedure Put (Outer, Inner : Point_List) is
         X, Y : Integer := 0;

         procedure Put_X (List : Point_List) is
         begin
            for P of List loop
               B.U16_BE ((P.X - X) mod 65536);
               X := P.X;
            end loop;
         end Put_X;

         procedure Put_Y (List : Point_List) is
         begin
            for P of List loop
               B.U16_BE ((P.Y - Y) mod 65536);
               Y := P.Y;
            end loop;
         end Put_Y;
      begin
         B.U16_BE (if Inner'Length > 0 then 2 else 1);
         B.U16_BE (Left);
         B.U16_BE (Low mod 65536);
         B.U16_BE (Right);
         B.U16_BE (High);
         B.U16_BE (Outer'Length - 1);
         if Inner'Length > 0 then
            B.U16_BE (Outer'Length + Inner'Length - 1);
         end if;
         B.U16_BE (0);
         for P of Outer loop
            B.U8 (if P.On then 1 else 0);
         end loop;
         for P of Inner loop
            B.U8 (if P.On then 1 else 0);
         end loop;
         Put_X (Outer);
         Put_X (Inner);
         Put_Y (Outer);
         Put_Y (Inner);
      end Put;

      Middle_X : constant Integer := (Left + Right) / 2;
      Middle_Y : constant Integer := (Low + High) / 2;
      Thick    : constant := 110;
      Nothing  : constant Point_List (1 .. 0) := [];
   begin
      if Code = 16#20# then
         return;
      end if;
      case Code mod 3 is
         when 0 =>
            --  A ring of curves: the outside clockwise, the inside the other way.
            Put ([(Left, Middle_Y, True), (Left, High, False), (Middle_X, High, True), (Right, High, False),
                  (Right, Middle_Y, True), (Right, Low, False), (Middle_X, Low, True), (Left, Low, False)],
                 (if High - Low <= 3 * Thick or else Right - Left <= 3 * Thick then Nothing
                  else [(Left + Thick, Middle_Y, True), (Left + Thick, Low + Thick, False),
                        (Middle_X, Low + Thick, True), (Right - Thick, Low + Thick, False),
                        (Right - Thick, Middle_Y, True), (Right - Thick, High - Thick, False),
                        (Middle_X, High - Thick, True), (Left + Thick, High - Thick, False)]));
         when 1 =>
            --  An arch.
            Put ([(Left, Low, True), (Left, High, True), (Right, High, True), (Right, Low, True),
                  (Right - Thick, Low, True), (Right - Thick, High - Thick, True),
                  (Left + Thick, High - Thick, True), (Left + Thick, Low, True)], Nothing);
         when others =>
            Put ([(Left, Low, True), (Left, High, True), (Right - Thick, High, True),
                  (Right, High - Thick, True), (Right, Low, True)], Nothing);
      end case;
   end Add_Glyph;

   function Font (Bold : Boolean := False) return Byte_Array is

      type Table_Name is (OS_2, Cmap, Glyf, Head, Hhea, Hmtx, Loca, Maxp, Name, Post);
      Tables : array (Table_Name) of Builder;
      Tags   : constant array (Table_Name) of String (1 .. 4) :=
        ["OS/2", "cmap", "glyf", "head", "hhea", "hmtx", "loca", "maxp", "name", "post"];
      Count  : Positive := 1;  --  With the glyph for characters that are not there.
      Face   : constant String := (if Bold then "Bold" else "Regular");
      Result : Builder;

      procedure Add (Code, Wide : Natural) is
      begin
         Tables (Loca).U32_BE (Interfaces.Unsigned_32 (Tables (Glyf).Length));
         Add_Glyph (Tables (Glyf), Code, Wide);
         while Tables (Glyf).Length mod 4 /= 0 loop
            Tables (Glyf).U8 (0);
         end loop;
         Tables (Hmtx).U16_BE (Wide);
         Tables (Hmtx).U16_BE (if Code = 16#20# then 0 else 60);
      end Add;

      procedure Add_Names is
         type Entry_Info is record
            Id   : Natural;
            Text : access constant String;
         end record;
         N1 : aliased constant String := Family;
         N2 : aliased constant String := Face;
         N3 : aliased constant String := "videolib test " & Face;
         N4 : aliased constant String := Family & " " & Face;
         N5 : aliased constant String := "Version 1.0";
         N6 : aliased constant String := "VideolibShapes-" & Face;
         List  : constant array (Positive range <>) of Entry_Info :=
           [(1, N1'Access), (2, N2'Access), (3, N3'Access), (4, N4'Access), (5, N5'Access), (6, N6'Access)];
         Place : Natural := 0;
      begin
         Tables (Name).U16_BE (0);
         Tables (Name).U16_BE (List'Length);
         Tables (Name).U16_BE (6 + 12 * List'Length);
         for E of List loop
            Tables (Name).U16_BE (3);
            Tables (Name).U16_BE (1);
            Tables (Name).U16_BE (16#409#);
            Tables (Name).U16_BE (E.Id);
            Tables (Name).U16_BE (2 * E.Text'Length);
            Tables (Name).U16_BE (Place);
            Place := Place + 2 * E.Text'Length;
         end loop;
         for E of List loop
            for C of E.Text.all loop
               Tables (Name).U16_BE (Character'Pos (C));
            end loop;
         end loop;
      end Add_Names;

      function Sum (B : Builder) return Interfaces.Unsigned_32 is
         Total : Interfaces.Unsigned_32 := 0;
         Word  : Interfaces.Unsigned_32;
      begin
         for I in 0 .. (B.Length + 3) / 4 - 1 loop
            Word := 0;
            for J in 4 * I .. 4 * I + 3 loop
               Word := Word * 256 + (if J < B.Length then Interfaces.Unsigned_32 (Byte'(B.Data (J))) else 0);
            end loop;
            Total := Total + Word;
         end loop;
         return Total;
      end Sum;

      --  Sizes and places of subscripts and superscripts, and the thickness and height of the strike-out line.
      Script_Places : constant array (1 .. 10) of Natural := [650, 600, 0, 75, 650, 600, 0, 350, 50, 300];

      Segments : constant Positive := Ranges'Length + 1;
      Place    : Natural;
      Glyph    : Natural := 1;
   begin
      Add (Character'Pos ('A') + 1, 500);
      for R of Ranges loop
         for Code in R.First .. R.Last loop
            Add (Code, Advance (Code, Bold));
            Count := Count + 1;
         end loop;
      end loop;
      Tables (Loca).U32_BE (Interfaces.Unsigned_32 (Tables (Glyf).Length));

      --  One subtable for Windows and Unicode, format 4.
      Tables (Cmap).U16_BE (0);
      Tables (Cmap).U16_BE (1);
      Tables (Cmap).U16_BE (3);
      Tables (Cmap).U16_BE (1);
      Tables (Cmap).U32_BE (12);
      Tables (Cmap).U16_BE (4);
      Tables (Cmap).U16_BE (16 + 8 * Segments);
      Tables (Cmap).U16_BE (0);
      Tables (Cmap).U16_BE (2 * Segments);
      Tables (Cmap).U16_BE (16);
      Tables (Cmap).U16_BE (3);
      Tables (Cmap).U16_BE (2 * Segments - 16);
      for R of Ranges loop
         Tables (Cmap).U16_BE (R.Last);
      end loop;
      Tables (Cmap).U16_BE (16#FFFF#);
      Tables (Cmap).U16_BE (0);
      for R of Ranges loop
         Tables (Cmap).U16_BE (R.First);
      end loop;
      Tables (Cmap).U16_BE (16#FFFF#);
      for R of Ranges loop
         Tables (Cmap).U16_BE ((Glyph - R.First) mod 65536);
         Glyph := Glyph + R.Last - R.First + 1;
      end loop;
      Tables (Cmap).U16_BE (1);
      for I in 1 .. Segments loop
         Tables (Cmap).U16_BE (0);
      end loop;

      Tables (Head).U32_BE (16#1_0000#);
      Tables (Head).U32_BE (16#1_0000#);
      Tables (Head).U32_BE (0);
      Tables (Head).U32_BE (16#5F0F_3CF5#);
      Tables (Head).U16_BE (3);
      Tables (Head).U16_BE (Em);
      Tables (Head).U64_BE (0);
      Tables (Head).U64_BE (0);
      Tables (Head).U16_BE (0);
      Tables (Head).U16_BE ((-180) mod 65536);
      Tables (Head).U16_BE (940);
      Tables (Head).U16_BE (740);
      Tables (Head).U16_BE (if Bold then 1 else 0);
      Tables (Head).U16_BE (8);
      Tables (Head).U16_BE (2);
      Tables (Head).U16_BE (1);
      Tables (Head).U16_BE (0);

      Tables (Hhea).U32_BE (16#1_0000#);
      Tables (Hhea).U16_BE (800);
      Tables (Hhea).U16_BE ((-200) mod 65536);
      Tables (Hhea).U16_BE (0);
      Tables (Hhea).U16_BE (Em);
      Tables (Hhea).U16_BE (0);
      Tables (Hhea).U16_BE (0);
      Tables (Hhea).U16_BE (940);
      Tables (Hhea).U16_BE (1);
      for I in 1 .. 7 loop
         Tables (Hhea).U16_BE (0);
      end loop;
      Tables (Hhea).U16_BE (Count);

      Tables (Maxp).U32_BE (16#1_0000#);
      Tables (Maxp).U16_BE (Count);
      Tables (Maxp).U16_BE (16);
      Tables (Maxp).U16_BE (2);
      Tables (Maxp).U16_BE (0);
      Tables (Maxp).U16_BE (0);
      Tables (Maxp).U16_BE (1);
      for I in 1 .. 8 loop
         Tables (Maxp).U16_BE (0);
      end loop;

      Tables (OS_2).U16_BE (3);
      Tables (OS_2).U16_BE (500);
      Tables (OS_2).U16_BE (if Bold then 700 else 400);
      Tables (OS_2).U16_BE (5);
      Tables (OS_2).U16_BE (0);
      for Value of Script_Places loop
         Tables (OS_2).U16_BE (Value);
      end loop;
      Tables (OS_2).U16_BE (0);
      for I in 1 .. 10 loop
         Tables (OS_2).U8 (0);
      end loop;
      Tables (OS_2).U32_BE (16#8000_00AF#);
      Tables (OS_2).U32_BE (16#1002_2000#);
      Tables (OS_2).U32_BE (0);
      Tables (OS_2).U32_BE (0);
      Tables (OS_2).Text ("VLIB");
      Tables (OS_2).U16_BE (if Bold then 16#20# else 16#40#);
      Tables (OS_2).U16_BE (16#20#);
      Tables (OS_2).U16_BE (16#FEFC#);
      Tables (OS_2).U16_BE (800);
      Tables (OS_2).U16_BE ((-200) mod 65536);
      Tables (OS_2).U16_BE (0);
      Tables (OS_2).U16_BE (800);
      Tables (OS_2).U16_BE (200);
      Tables (OS_2).U32_BE (1);
      Tables (OS_2).U32_BE (0);
      Tables (OS_2).U16_BE (520);
      Tables (OS_2).U16_BE (700);
      Tables (OS_2).U16_BE (0);
      Tables (OS_2).U16_BE (16#20#);
      Tables (OS_2).U16_BE (1);

      Add_Names;

      Tables (Post).U32_BE (16#3_0000#);
      Tables (Post).U32_BE (0);
      Tables (Post).U16_BE ((-100) mod 65536);
      Tables (Post).U16_BE (50);
      for I in 1 .. 5 loop
         Tables (Post).U32_BE (0);
      end loop;

      Result.U32_BE (16#1_0000#);
      Result.U16_BE (Tables'Length);
      Result.U16_BE (128);
      Result.U16_BE (3);
      Result.U16_BE (Tables'Length * 16 - 128);
      Place := 12 + 16 * Tables'Length;
      for T in Tables'Range loop
         Result.Text (Tags (T));
         Result.U32_BE (Sum (Tables (T)));
         Result.U32_BE (Interfaces.Unsigned_32 (Place));
         Result.U32_BE (Interfaces.Unsigned_32 (Tables (T).Length));
         Place := Place + (Tables (T).Length + 3) / 4 * 4;
      end loop;
      for T of Tables loop
         Result.Append (T);
         while Result.Length mod 4 /= 0 loop
            Result.U8 (0);
         end loop;
      end loop;
      --  The sum of the whole file is a fixed number.
      Place := 12 + 16 * Tables'Length;
      for T in OS_2 .. Glyf loop
         Place := Place + (Tables (T).Length + 3) / 4 * 4;
      end loop;
      Result.Patch_U32_BE (Place + 8, 16#B1B0_AFBA# - Sum (Result));
      return Result.To_Array;
   end Font;

end Videolib_Fixtures.Fonts;
