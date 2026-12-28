with Videolib.Subtitles.Scripts.Reading;

package body Videolib.Subtitles.Scripts.Captions is

   use type Byte;
   use type Byte_Offset;
   use type Byte_Array;

   --  The canvas: a row is 16 high, a column 10 wide, and the safe title area 80 percent of each direction.
   Row_Height   : constant := 16.0;
   Column_Width : constant := 10.0;
   Canvas_High  : constant := 300;
   Safe_Top     : constant := 30.0;

   No_Break_Space : constant := 16#A0#;

   ------------------------------------------------------------------------------------------------------------
   --  Showing

   --  Where a grid is on the canvas, and how its text is set.
   type Placing is record
      Left, Top : Float := 0.0;
      Rows      : Positive := 15;
      Columns   : Positive := 32;
      Justify   : Natural := 0;
      Layer     : Integer := 0;
   end record;

   function Family (Font : Natural) return String is
     (case Font is
         when 0 | 1  => "monospace",
         when 2      => "serif",
         when 3      => "monospace",
         when 5      => "cursive",
         when others => "sans-serif");

   procedure Say (Shown : Pen; Tokens : in out Token_Vectors.Vector) is
      Boxed : constant Boolean := Shown.Back.Alpha > 0;
      Edged : constant Boolean := not Boxed and then Shown.Edge_Type in 1 .. 5;

      procedure Flag (Kind : Tag_Token; Value : Boolean) is
      begin
         Tokens.Append (Tag (Kind, (if Value then 1.0 else 0.0)));
      end Flag;

      Ground : constant Colour := (if Boxed then Shown.Back else Shown.Edge);
   begin
      Flag (Tag_Italic, Shown.Italic);
      Flag (Tag_Underline, Shown.Underline);
      Flag (Tag_Box, Boxed);
      Tokens.Append
        (Token'(Kind => Tag_Font, Text => To_Unbounded_String (Family (Shown.Font)), others => <>));
      Tokens.Append
        (Tag (Tag_Size, Row_Height * (case Shown.Size is when 0 => 0.75, when 2 => 1.25, when others => 1.0)));
      Tokens.Append (Tag (Tag_Colour_1, Shown.Fore));
      Tokens.Append (Tag (Tag_Alpha_1, Float (Shown.Fore.Alpha)));
      Tokens.Append (Tag (Tag_Colour_3, Ground));
      Tokens.Append (Tag (Tag_Alpha_3, Float (Ground.Alpha)));
      Tokens.Append (Tag (Tag_Colour_4, Shown.Edge));
      Tokens.Append (Tag (Tag_Border, (if Edged and then Shown.Edge_Type = 3 then 1.0 else 0.0)));
      --  Raised and dropped edges are a shadow to one side.
      Tokens.Append
        (Tag (Tag_Shadow_X,
              (if not Edged then 0.0
               else (case Shown.Edge_Type is when 1 | 5 => 1.0, when 2 | 4 => -1.0, when others => 0.0))));
      Tokens.Append
        (Tag (Tag_Shadow_Y,
              (if not Edged then 0.0
               else (case Shown.Edge_Type is when 1 | 4 | 5 => 1.0, when 2 => -1.0, when others => 0.0))));
   end Say;

   --  Add an event, or let one of those before that is the same go on.
   procedure Add_Or_Extend (B : in out Builder; Item : Event; Status : in out Status_Code) is
      use type Token_Vectors.Vector;
      Last : constant Natural := Natural (B.Result.Events.Length);
   begin
      for I in reverse Natural'Max (1, Last - 31) .. Last loop
         declare
            Before : Event renames B.Result.Events.Reference (I);
         begin
            if Before.Finish = Item.Start and then Before.Layer = Item.Layer and then Before.Tokens = Item.Tokens then
               Before.Finish := Item.Finish;
               return;
            end if;
         end;
      end loop;
      Add (B, Item, Status);
   end Add_Or_Extend;

   --  Add an event for each group of rows that follow each other.
   procedure Show
     (B : in out Builder; Cells : Grid; Place : Placing; Start, Finish : Tick; Status : in out Status_Code)
   is
      Last_Column : constant Column_Index := Place.Columns - 1;

      function Used (Row : Natural) return Boolean is
        (Row < Place.Rows and then (for some C in 0 .. Last_Column => Cells (Row, C).Code /= 0));

      function First_Of (Row : Row_Index) return Column_Index is
      begin
         return Result : Column_Index := 0 do
            while Result < Last_Column and then Cells (Row, Result).Code = 0 loop
               Result := Result + 1;
            end loop;
         end return;
      end First_Of;

      function Last_Of (Row : Row_Index) return Column_Index is
      begin
         return Result : Column_Index := Last_Column do
            while Result > 0 and then Cells (Row, Result).Code = 0 loop
               Result := Result - 1;
            end loop;
         end return;
      end Last_Of;

      procedure Put_Row (Row : Row_Index; Left : Column_Index; Tokens : in out Token_Vectors.Vector) is
         --  An empty cell takes its place and shows nothing.
         Nothing : constant Pen := (Back => (0, 0, 0, 0), others => <>);
         Now     : Pen;
         Known   : Boolean := False;
         Words   : Unbounded_String;

         procedure Flush is
         begin
            if Length (Words) > 0 then
               Tokens.Append (Token'(Kind => Text_Token, Text => Words, others => <>));
               Words := Null_Unbounded_String;
            end if;
         end Flush;
      begin
         for C in (if Place.Justify = 0 then Left else First_Of (Row)) .. Last_Of (Row) loop
            declare
               Item  : constant Cell := Cells (Row, C);
               Shown : constant Pen := (if Item.Code = 0 then Nothing else Item.Shown);
            begin
               if not Known or else Shown /= Now then
                  Flush;
                  Say (Shown, Tokens);
                  Now := Shown;
                  Known := True;
               end if;
               --  Spaces keep their width at the ends of a line too.
               Append
                 (Words,
                  Reading.Encoded
                    (if Item.Code not in 0 | 32 then Item.Code
                     elsif (for some D in Cells'First (2) .. C - 1 => Cells (Row, D).Code not in 0 | 32)
                       and then (for some D in C + 1 .. Last_Of (Row) => Cells (Row, D).Code not in 0 | 32)
                     then 32
                     else No_Break_Space));
            end;
         end loop;
         Flush;
      end Put_Row;

      Row : Natural := 0;
   begin
      while Status = Ok and then Row < Place.Rows loop
         if Used (Row) then
            declare
               First : constant Row_Index := Row;
               Left  : Column_Index := Column_Index'Last;
               Item  : Event := (Start => Start, Finish => Finish, Layer => Place.Layer, others => <>);
               Wide  : constant Float := Float (Place.Columns) * Column_Width;
            begin
               while Used (Row) loop
                  Left := Natural'Min (Left, First_Of (Row));
                  Row := Row + 1;
               end loop;
               Item.Tokens.Append
                 (Tag (Tag_Alignment, (case Place.Justify is when 1 => 9.0, when 2 => 8.0, when others => 7.0)));
               Item.Tokens.Append
                 (Tag (Tag_Position,
                       Place.Left + (case Place.Justify is
                                        when 1      => Wide,
                                        when 2      => Wide / 2.0,
                                        when others => Float (Left) * Column_Width),
                       Place.Top + Float (First) * Row_Height));
               for R in First .. Row - 1 loop
                  if R > First then
                     Item.Tokens.Append (Token'(Kind => Hard_Break, others => <>));
                  end if;
                  Put_Row (R, Left, Item.Tokens);
               end loop;
               Add_Or_Extend (B, Item, Status);
            end;
         else
            Row := Row + 1;
         end if;
      end loop;
   end Show;

   function Safe_Left (Columns : Positive; B : Builder) return Float is
     ((Float (B.Result.Wide) - Float (Columns) * Column_Width) / 2.0);

   procedure Show_Window
     (B : in out Builder; D : Decoder; Item : Window; Start, Finish : Tick; Status : in out Status_Code)
   is
      Wide  : constant Float := Float (Item.Columns) * Column_Width;
      High  : constant Float := Float (Item.Rows) * Row_Height;
      Area  : constant Float := (if D.Wide then 42.0 else 32.0) * Column_Width;
      --  The grid has five positions for a column and for a row.
      X     : constant Float :=
        (if Item.Relative then Float (Natural'Min (99, Item.Anchor_X)) / 100.0 * Area
         else Float (Item.Anchor_X) * Column_Width / 5.0);
      Y     : constant Float :=
        (if Item.Relative then Float (Natural'Min (99, Item.Anchor_Y)) / 100.0 * 15.0 * Row_Height
         else Float (Item.Anchor_Y) * Row_Height / 5.0);
      Place : constant Placing :=
        (Left    => (Float (B.Result.Wide) - Area) / 2.0 + X - Float (Item.Anchor mod 3) / 2.0 * Wide,
         Top     => Safe_Top + Y - Float (Natural'Min (2, Item.Anchor / 3)) / 2.0 * High,
         Rows    => Item.Rows,
         Columns => Item.Columns,
         Justify => (if Item.Print_Direction in 0 .. 1 and then Item.Justify < 3 then Item.Justify else 0),
         Layer   => 2 * (7 - Item.Priority) + 1);

      function Image (Number : Float) return String is (Reading.Trimmed (Integer'Image (Integer (Number))));

      Ground : Event := (Start => Start, Finish => Finish, Layer => Place.Layer - 1, others => <>);
   begin
      if Item.Fill.Alpha > 0
        and then (for some R in 0 .. Item.Rows - 1 =>
                    (for some C in 0 .. Item.Columns - 1 => Item.Cells (R, C).Code /= 0))
      then
         Ground.Tokens.Append (Tag (Tag_Alignment, 7.0));
         Ground.Tokens.Append (Tag (Tag_Position, Place.Left, Place.Top));
         Ground.Tokens.Append (Tag (Tag_Border, 0.0));
         Ground.Tokens.Append (Tag (Tag_Colour_1, Item.Fill));
         Ground.Tokens.Append (Tag (Tag_Alpha_1, Float (Item.Fill.Alpha)));
         Ground.Tokens.Append (Tag (Tag_Drawing, 1.0));
         Ground.Tokens.Append
           (Words_Of ("m 0 0 l " & Image (Wide) & " 0 " & Image (Wide) & " " & Image (High) & " 0 " & Image (High)));
         Add_Or_Extend (B, Ground, Status);
      end if;
      Show (B, Item.Cells, Place, Start, Finish, Status);
   end Show_Window;

   --  What is shown is about to change: add what has been shown until now.
   procedure Touch (B : in out Builder; D : in out Decoder; Status : in out Status_Code) is
   begin
      if D.Since /= Tick'First and then D.Clock > D.Since and then Status = Ok then
         if D.Service <= 4 then
            Show (B, D.Line.Shown, (Left => Safe_Left (32, B), Top => Safe_Top, others => <>), D.Since, D.Clock,
                  Status);
         else
            for W of D.Windows loop
               if W.Defined and then W.Visible then
                  Show_Window (B, D, W, D.Since, D.Clock, Status);
               end if;
            end loop;
         end if;
      end if;
      D.Since := Tick'Max (D.Since, D.Clock);
   end Touch;

   ------------------------------------------------------------------------------------------------------------
   --  CEA-608

   type Code_Table is array (Natural range <>) of Natural;

   --  11 30 to 11 3F.
   Special : constant Code_Table (16#30# .. 16#3F#) :=
     [16#AE#, 16#B0#, 16#BD#, 16#BF#, 16#2122#, 16#A2#, 16#A3#, 16#266A#, 16#E0#, 16#A0#, 16#E8#, 16#E2#, 16#EA#,
      16#EE#, 16#F4#, 16#FB#];

   --  12 20 to 12 3F.
   Extended_1 : constant Code_Table (16#20# .. 16#3F#) :=
     [16#C1#, 16#C9#, 16#D3#, 16#DA#, 16#DC#, 16#FC#, 16#2018#, 16#A1#, 16#2A#, 16#2019#, 16#2014#, 16#A9#,
      16#2120#, 16#2022#, 16#201C#, 16#201D#, 16#C0#, 16#C2#, 16#C7#, 16#C8#, 16#CA#, 16#CB#, 16#EB#, 16#CE#, 16#CF#,
      16#EF#, 16#D4#, 16#D9#, 16#F9#, 16#DB#, 16#AB#, 16#BB#];

   --  13 20 to 13 3F.
   Extended_2 : constant Code_Table (16#20# .. 16#3F#) :=
     [16#C3#, 16#E3#, 16#CD#, 16#CC#, 16#EC#, 16#D2#, 16#F2#, 16#D5#, 16#F5#, 16#7B#, 16#7D#, 16#5C#, 16#5E#, 16#5F#,
      16#7C#, 16#7E#, 16#C4#, 16#E4#, 16#D6#, 16#F6#, 16#DF#, 16#A5#, 16#A4#, 16#2502#, 16#C5#, 16#E5#, 16#D8#,
      16#F8#, 16#250C#, 16#2510#, 16#2514#, 16#2518#];

   function Basic (Code : Natural) return Natural is
     (case Code is
         when 16#27# => 16#2019#, when 16#2A# => 16#E1#, when 16#5C# => 16#E9#, when 16#5E# => 16#ED#,
         when 16#5F# => 16#F3#, when 16#60# => 16#FA#, when 16#7B# => 16#E7#, when 16#7C# => 16#F7#,
         when 16#7D# => 16#D1#, when 16#7E# => 16#F1#, when 16#7F# => 16#2588#, when others => Code);

   --  White, green, blue, cyan, red, yellow, magenta and black.
   function Line_Colour (Index : Natural) return Colour is
     (case Index is
         when 0 => (255, 255, 255, 255), when 1 => (0, 255, 0, 255), when 2 => (0, 0, 255, 255),
         when 3 => (0, 255, 255, 255), when 4 => (255, 0, 0, 255), when 5 => (255, 255, 0, 255),
         when 6 => (255, 0, 255, 255), when others => (0, 0, 0, 255));

   --  The row of a preamble address code, from its first byte's lower bits and a bit of the second.
   Rows_Of_Codes : constant array (Natural range 0 .. 15) of Row_Index :=
     [10, 10, 0, 1, 2, 3, 11, 12, 13, 14, 4, 5, 6, 7, 8, 9];

   Empty_Cell : constant Cell := (others => <>);

   procedure Clear_Row (Cells : in out Grid; Row : Row_Index) is
   begin
      for C in Column_Index loop
         Cells (Row, C) := Empty_Cell;
      end loop;
   end Clear_Row;

   procedure Clear (Cells : in out Grid) is
   begin
      for R in Row_Index loop
         Clear_Row (Cells, R);
      end loop;
   end Clear;

   procedure Copy_Row (Cells : in out Grid; From, To : Row_Index) is
   begin
      for C in Column_Index loop
         Cells (To, C) := Cells (From, C);
      end loop;
   end Copy_Row;

   procedure Take_Line
     (B             : in out Builder;
      D             : in out Decoder;
      First, Second : Natural;
      Status        : in out Status_Code)
   is
      L : Line_Decoder renames D.Line;

      procedure Set_Cell (Row : Row_Index; Column : Column_Index; Item : Cell) is
      begin
         if L.Mode = Pop_On then
            L.Hidden (Row, Column) := Item;
         else
            Touch (B, D, Status);
            L.Shown (Row, Column) := Item;
         end if;
      end Set_Cell;

      procedure Put (Code : Natural) is
      begin
         if L.Mode in Pop_On | Roll_Up | Paint_On then
            Set_Cell (L.Row, L.Column, (Code, L.Now));
            L.Column := Natural'Min (31, L.Column + 1);
         end if;
      end Put;

      procedure Back_Up is
      begin
         if L.Mode in Pop_On | Roll_Up | Paint_On and then L.Column > 0 then
            L.Column := L.Column - 1;
            Set_Cell (L.Row, L.Column, Empty_Cell);
         end if;
      end Back_Up;

      procedure Roll_Mode (Depth : Positive) is
      begin
         if L.Mode /= Roll_Up then
            Touch (B, D, Status);
            Clear (L.Shown);
            Clear (L.Hidden);
            L.Row := 14;
            L.Column := 0;
         end if;
         L.Mode := Roll_Up;
         L.Depth := Depth;
         L.Now := (others => <>);
         --  Rows above a smaller window go.
         Touch (B, D, Status);
         for R in 0 .. L.Row - Depth loop
            Clear_Row (L.Shown, R);
         end loop;
      end Roll_Mode;

      procedure Address is
         Row    : constant Row_Index := Rows_Of_Codes (First mod 8 * 2 + Second / 32 mod 2);
         Bits   : constant Natural := Second mod 32 / 2;
         Moved  : Grid;
      begin
         if L.Mode not in Pop_On | Roll_Up | Paint_On then
            return;
         elsif L.Mode = Roll_Up and then Row /= L.Row then
            --  The window moves with its base row.
            Touch (B, D, Status);
            for K in 0 .. L.Depth - 1 loop
               exit when K > Row or else K > L.Row;
               for C in Column_Index loop
                  Moved (Row - K, C) := L.Shown (L.Row - K, C);
               end loop;
            end loop;
            L.Shown := Moved;
         end if;
         L.Row := Row;
         L.Now := (Underline => Second mod 2 = 1, others => <>);
         L.Column := (if Bits >= 8 then 4 * (Bits - 8) else 0);
         if Bits = 7 then
            L.Now.Italic := True;
         elsif Bits < 7 then
            L.Now.Fore := Line_Colour (Bits);
         end if;
      end Address;

      procedure Command is
      begin
         case Second is
            when 16#20# => L.Mode := Pop_On;
            when 16#21# => Back_Up;
            when 16#24# =>
               if L.Mode in Pop_On | Roll_Up | Paint_On then
                  for C in L.Column .. 31 loop
                     Set_Cell (L.Row, C, Empty_Cell);
                  end loop;
               end if;
            when 16#25# .. 16#27# => Roll_Mode (Second - 16#23#);
            when 16#29# => L.Mode := Paint_On;
            when 16#2A# .. 16#2B# => L.Mode := Text_Mode;
            when 16#2C# =>
               Touch (B, D, Status);
               Clear (L.Shown);
            when 16#2D# =>
               if L.Mode = Roll_Up then
                  Touch (B, D, Status);
                  for R in Natural'Max (0, L.Row - L.Depth + 1) .. L.Row - 1 loop
                     Copy_Row (L.Shown, R + 1, R);
                  end loop;
                  Clear_Row (L.Shown, L.Row);
                  L.Column := 0;
                  L.Now := (others => <>);
               end if;
            when 16#2E# => Clear (L.Hidden);
            when 16#2F# =>
               Touch (B, D, Status);
               L.Mode := Pop_On;
               declare
                  Before : constant Grid := L.Shown;
               begin
                  L.Shown := L.Hidden;
                  L.Hidden := Before;
               end;
               L.Column := 0;
               L.Now := (others => <>);
            when others => null;
         end case;
      end Command;

      Code : Natural;
      --  The first byte on data channel 1.
      Lead : Natural;
   begin
      if First in 16#10# .. 16#1F# then
         Code := First * 256 + Second;
         if Second < 16#20# then
            return;
         elsif Code = L.Last_Code then
            L.Last_Code := 0;
            return;
         end if;
         L.Last_Code := Code;
         L.Channel := (if First >= 16#18# then 2 else 1);
         if L.Channel /= (D.Service - 1) mod 2 + 1 then
            return;
         end if;
         Lead := First mod 8 + 16;
         if Second >= 16#40# then
            Address;
         elsif Lead in 16#14# | 16#15# and then Second in 16#20# .. 16#2F# then
            Command;
         elsif Lead = 16#17# and then Second in 16#21# .. 16#23# then
            L.Column := Natural'Min (31, L.Column + Second - 16#20#);
         elsif Lead = 16#17# and then Second in 16#2D# .. 16#2F# then
            Back_Up;
            if Second = 16#2D# then
               L.Now.Back := (0, 0, 0, 0);
            else
               L.Now.Fore := (0, 0, 0, 255);
               L.Now.Underline := Second = 16#2F#;
            end if;
            Put (32);
         elsif Lead = 16#10# and then Second in 16#20# .. 16#2F# then
            Back_Up;
            L.Now.Back := (Line_Colour (Second mod 16 / 2) with delta
                             Alpha => (if Second mod 2 = 1 then 128 else 255));
            Put (32);
         elsif Lead = 16#11# and then Second in 16#20# .. 16#2F# then
            --  A mid-row code is a space, and what follows looks as it says.
            if Second < 16#2E# then
               L.Now.Fore := Line_Colour (Second mod 16 / 2);
            end if;
            L.Now.Italic := Second >= 16#2E#;
            L.Now.Underline := False;
            Put (32);
            L.Now.Underline := Second mod 2 = 1;
         elsif Lead = 16#11# and then Second in Special'Range then
            Put (Special (Second));
         elsif Lead in 16#12# .. 16#13# and then Second in Extended_1'Range then
            --  It takes the place of the character sent before for decoders without these.
            Back_Up;
            Put (if Lead = 16#12# then Extended_1 (Second) else Extended_2 (Second));
         end if;
      elsif First >= 16#20# then
         L.Last_Code := 0;
         if L.Channel = (D.Service - 1) mod 2 + 1 then
            Put (Basic (First));
            if Second >= 16#20# then
               Put (Basic (Second));
            end if;
         end if;
      elsif First = 0 and then Second >= 16#20# then
         L.Last_Code := 0;
         if L.Channel = (D.Service - 1) mod 2 + 1 then
            Put (Basic (Second));
         end if;
      end if;
   end Take_Line;

   function Odd (Value : Byte) return Boolean is
      Rest  : Byte := Value;
      Count : Natural := 0;
   begin
      while Rest > 0 loop
         Count := Count + Natural (Rest mod 2);
         Rest := Rest / 2;
      end loop;
      return Count mod 2 = 1;
   end Odd;

   ------------------------------------------------------------------------------------------------------------
   --  CEA-708

   --  Two bits for each of red, green and blue, and an opacity: solid, flashing, translucent, transparent.
   function Pen_Colour (Bits : Byte; Opacity : Byte) return Colour is
     (Red   => Bits / 16 mod 4 * 85,
      Green => Bits / 4 mod 4 * 85,
      Blue  => Bits mod 4 * 85,
      Alpha => (case Opacity is when 0 | 1 => 255, when 2 => 128, when others => 0));

   function Predefined_Pen (Style : Natural) return Pen is
     (case Style is
         when 2      => (Font => 1, others => <>),
         when 3      => (Font => 2, others => <>),
         when 4      => (Font => 3, others => <>),
         when 5      => (Font => 4, others => <>),
         when 6      => (Font => 3, Edge_Type => 3, Back => (0, 0, 0, 0), others => <>),
         when 7      => (Font => 4, Edge_Type => 3, Back => (0, 0, 0, 0), others => <>),
         when others => (others => <>));

   procedure Set_Predefined (W : in out Window; Style : Natural) is
   begin
      W.Justify := (if Style in 3 | 6 then 2 else 0);
      W.Print_Direction := (if Style = 7 then 2 else 0);
      W.Scroll_Direction := (if Style = 7 then 1 else 3);
      W.Fill := (0, 0, 0, (if Style in 2 | 5 then 0 else 255));
   end Set_Predefined;

   --  The characters 20 to 7F behind the code EXT1.
   function Extended (Code : Natural) return Natural is
     (case Code is
         when 16#20# => 32, when 16#21# => No_Break_Space, when 16#25# => 16#2026#, when 16#2A# => 16#160#,
         when 16#2C# => 16#152#, when 16#30# => 16#2588#, when 16#31# => 16#2018#, when 16#32# => 16#2019#,
         when 16#33# => 16#201C#, when 16#34# => 16#201D#, when 16#35# => 16#2022#, when 16#39# => 16#2122#,
         when 16#3A# => 16#161#, when 16#3C# => 16#153#, when 16#3D# => 16#2120#, when 16#3F# => 16#178#,
         when 16#76# => 16#215B#, when 16#77# => 16#215C#, when 16#78# => 16#215D#, when 16#79# => 16#215E#,
         when 16#7A# => 16#2502#, when 16#7B# => 16#2510#, when 16#7C# => 16#2514#, when 16#7D# => 16#2500#,
         when 16#7E# => 16#2518#, when 16#7F# => 16#250C#, when others => 16#5F#);

   procedure To_Start (W : in out Window) is
   begin
      case W.Print_Direction is
         when 0 => W.Column := 0;
         when 1 => W.Column := W.Columns - 1;
         when 2 => W.Row := 0;
         when 3 => W.Row := W.Rows - 1;
      end case;
   end To_Start;

   procedure To_Origin (W : in out Window) is
   begin
      W.Row := (if W.Scroll_Direction = 2 or else W.Print_Direction = 3 then W.Rows - 1 else 0);
      W.Column := (if W.Scroll_Direction = 1 and then W.Print_Direction >= 2 then W.Columns - 1 else 0);
      if W.Scroll_Direction in 2 .. 3 and then W.Print_Direction < 2 then
         W.Row := 0;
      end if;
      To_Start (W);
   end To_Origin;

   --  Go to the next line, and move the lines when there is none.
   procedure New_Line (W : in out Window) is
   begin
      if W.Print_Direction in 0 .. 1 then
         if W.Scroll_Direction = 2 then
            if W.Row > 0 then
               W.Row := W.Row - 1;
            else
               for R in reverse 1 .. W.Rows - 1 loop
                  Copy_Row (W.Cells, R - 1, R);
               end loop;
               Clear_Row (W.Cells, 0);
            end if;
         elsif W.Row < W.Rows - 1 then
            W.Row := W.Row + 1;
         else
            for R in 0 .. W.Rows - 2 loop
               Copy_Row (W.Cells, R + 1, R);
            end loop;
            Clear_Row (W.Cells, W.Rows - 1);
         end if;
      elsif W.Scroll_Direction = 0 then
         --  Columns, the next at the left.
         if W.Column > 0 then
            W.Column := W.Column - 1;
         else
            for R in Row_Index loop
               for C in reverse 1 .. W.Columns - 1 loop
                  W.Cells (R, C) := W.Cells (R, C - 1);
               end loop;
               W.Cells (R, 0) := Empty_Cell;
            end loop;
         end if;
      elsif W.Column < W.Columns - 1 then
         W.Column := W.Column + 1;
      else
         for R in Row_Index loop
            for C in 0 .. W.Columns - 2 loop
               W.Cells (R, C) := W.Cells (R, C + 1);
            end loop;
            W.Cells (R, W.Columns - 1) := Empty_Cell;
         end loop;
      end if;
      To_Start (W);
   end New_Line;

   --  How many bytes a code takes, or 0 when more must come first to tell.
   function Size_Of (Data : Byte_Array) return Byte_Offset is
      F : constant Byte_Offset := Data'First;
   begin
      case Data (F) is
         when 16#10# =>
            if Data'Length < 2 then
               return 0;
            end if;
            case Data (F + 1) is
               when 0 .. 7             => return 2;
               when 8 .. 16#0F#        => return 3;
               when 16#10# .. 16#17#   => return 4;
               when 16#18# .. 16#1F#   => return 5;
               when 16#80# .. 16#87#   => return 6;
               when 16#88# .. 16#8F#   => return 7;
               when 16#90# .. 16#9F#   =>
                  return (if Data'Length < 3 then 0 else 3 + Byte_Offset (Data (F + 2) mod 64));
               when others             => return 2;
            end case;
         when 16#11# .. 16#17#         => return 2;
         when 16#18# .. 16#1F#         => return 3;
         when 16#88# .. 16#8D# | 16#92# => return (if Data (F) = 16#92# then 3 else 2);
         when 16#90#                   => return 3;
         when 16#91#                   => return 4;
         when 16#97#                   => return 5;
         when 16#98# .. 16#9F#         => return 7;
         when others                   => return 1;
      end case;
   end Size_Of;

   procedure Do_Code (B : in out Builder; D : in out Decoder; Data : Byte_Array; Status : in out Status_Code) is
      F : constant Byte_Offset := Data'First;
      W : Window renames D.Windows (D.Current);

      function Has (Bits : Byte; Index : Natural) return Boolean is (Bits / 2 ** Index mod 2 = 1);

      procedure Change is
      begin
         if W.Visible then
            Touch (B, D, Status);
         end if;
      end Change;

      procedure Put (Code : Natural) is
      begin
         if not W.Defined then
            return;
         end if;
         Change;
         W.Cells (W.Row, W.Column) := (Code, W.Now);
         case W.Print_Direction is
            when 0 => W.Column := Natural'Min (W.Columns - 1, W.Column + 1);
            when 1 => W.Column := Natural'Max (1, W.Column) - 1;
            when 2 => W.Row := Natural'Min (W.Rows - 1, W.Row + 1);
            when 3 => W.Row := Natural'Max (1, W.Row) - 1;
         end case;
      end Put;

      --  8 windows, a bit for each.
      procedure For_Windows (Code : Byte) is
      begin
         for I in D.Windows'Range loop
            if Has (Data (F + 1), I) and then D.Windows (I).Defined then
               if D.Windows (I).Visible or else Code in 16#89# | 16#8B# then
                  Touch (B, D, Status);
               end if;
               case Code is
                  when 16#88# =>
                     Clear (D.Windows (I).Cells);
                     To_Origin (D.Windows (I));
                  when 16#89# => D.Windows (I).Visible := True;
                  when 16#8A# => D.Windows (I).Visible := False;
                  when 16#8B# => D.Windows (I).Visible := not D.Windows (I).Visible;
                  when others => D.Windows (I) := (others => <>);
               end case;
            end if;
         end loop;
      end For_Windows;

      procedure Define (Index : Natural) is
         N   : Window renames D.Windows (Index);
         P1  : constant Byte := Data (F + 1);
         Style, Pen_Style : Natural;
         Fresh : constant Boolean := not N.Defined;
      begin
         if N.Visible or else Has (P1, 5) then
            Touch (B, D, Status);
         end if;
         D.Current := Index;
         N.Priority := Natural (P1 mod 8);
         N.Visible := Has (P1, 5);
         N.Relative := Has (Data (F + 2), 7);
         N.Anchor_Y := Natural (Data (F + 2) mod 128);
         N.Anchor_X := Natural (Data (F + 3));
         N.Anchor := Natural (Data (F + 4) / 16);
         N.Rows := Natural (Data (F + 4) mod 16) + 1;
         N.Columns := Natural (Data (F + 5) mod 64) + 1;
         Style := Natural (Data (F + 6) / 8 mod 8);
         Pen_Style := Natural (Data (F + 6) mod 8);
         if Fresh then
            N.Defined := True;
            Clear (N.Cells);
         end if;
         if Style > 0 or else Fresh then
            Set_Predefined (N, Natural'Max (1, Style));
         end if;
         if Pen_Style > 0 or else Fresh then
            N.Now := Predefined_Pen (Natural'Max (1, Pen_Style));
         end if;
         if Fresh then
            To_Origin (N);
         end if;
         N.Row := Natural'Min (N.Row, N.Rows - 1);
         N.Column := Natural'Min (N.Column, N.Columns - 1);
      end Define;
   begin
      case Data (F) is
         when 16#08# =>
            if W.Defined then
               Change;
               case W.Print_Direction is
                  when 0 => W.Column := Natural'Max (1, W.Column) - 1;
                  when 1 => W.Column := Natural'Min (W.Columns - 1, W.Column + 1);
                  when 2 => W.Row := Natural'Max (1, W.Row) - 1;
                  when 3 => W.Row := Natural'Min (W.Rows - 1, W.Row + 1);
               end case;
               W.Cells (W.Row, W.Column) := Empty_Cell;
            end if;
         when 16#0C# =>
            Change;
            Clear (W.Cells);
            To_Origin (W);
         when 16#0D# =>
            Change;
            New_Line (W);
         when 16#0E# =>
            Change;
            if W.Print_Direction in 0 .. 1 then
               Clear_Row (W.Cells, W.Row);
            else
               for R in Row_Index loop
                  W.Cells (R, W.Column) := Empty_Cell;
               end loop;
            end if;
            To_Start (W);
         when 16#10# =>
            if Data (F + 1) in 16#20# .. 16#7F# then
               Put (Extended (Natural (Data (F + 1))));
            elsif Data (F + 1) >= 16#A0# then
               Put (16#5F#);
            end if;
         when 16#18# => Put (Natural (Data (F + 1)) * 256 + Natural (Data (F + 2)));
         when 16#20# .. 16#7E# => Put (Natural (Data (F)));
         when 16#7F# => Put (16#266A#);
         when 16#A0# .. 16#FF# => Put (Natural (Data (F)));
         when 16#80# .. 16#87# =>
            if D.Windows (Natural (Data (F) mod 8)).Defined then
               D.Current := Natural (Data (F) mod 8);
            end if;
         when 16#88# .. 16#8C# => For_Windows (Data (F));
         when 16#8D# =>
            --  A pause, in tenths of a second: what follows is done later.
            if D.Clock < Tick'Last / 2 then
               D.Clock := D.Clock + 100_000_000 * Tick (Data (F + 1));
            end if;
         when 16#8F# =>
            Touch (B, D, Status);
            for N of D.Windows loop
               N := (others => <>);
            end loop;
            D.Current := 0;
         when 16#90# =>
            W.Now.Size := Natural (Data (F + 1) mod 4);
            W.Now.Italic := Has (Data (F + 2), 7);
            W.Now.Underline := Has (Data (F + 2), 6);
            W.Now.Edge_Type := Natural (Data (F + 2) / 8 mod 8);
            W.Now.Font := Natural (Data (F + 2) mod 8);
         when 16#91# =>
            W.Now.Fore := Pen_Colour (Data (F + 1), Data (F + 1) / 64);
            W.Now.Back := Pen_Colour (Data (F + 2), Data (F + 2) / 64);
            W.Now.Edge := Pen_Colour (Data (F + 3), 0);
         when 16#92# =>
            W.Row := Natural'Min (W.Rows - 1, Natural (Data (F + 1) mod 16));
            W.Column := Natural'Min (W.Columns - 1, Natural (Data (F + 2) mod 64));
         when 16#97# =>
            Change;
            W.Fill := Pen_Colour (Data (F + 1), Data (F + 1) / 64);
            W.Print_Direction := Natural (Data (F + 3) / 16 mod 4);
            W.Scroll_Direction := Natural (Data (F + 3) / 4 mod 4);
            W.Justify := Natural (Data (F + 3) mod 4);
         when 16#98# .. 16#9F# => Define (Natural (Data (F) mod 8));
         when others => null;
      end case;
   end Do_Code;

   --  The bytes of a service: codes may be cut anywhere.
   procedure Take_Service (B : in out Builder; D : in out Decoder; Data : Byte_Array; Status : in out Status_Code) is
      Next : Byte_Offset := 1;
      Size : Byte_Offset;
   begin
      for V of Data loop
         --  A reset and the end of a pause do not wait.
         if D.Waiting = D.Pending'Last then
            D.Waiting := 0;
         end if;
         D.Waiting := D.Waiting + 1;
         D.Pending (D.Waiting) := V;
      end loop;
      while Next <= D.Waiting and then Status = Ok loop
         Size := Size_Of (D.Pending (Next .. D.Waiting));
         exit when Size = 0 or else Size > D.Waiting - Next + 1;
         Do_Code (B, D, D.Pending (Next .. Next + Size - 1), Status);
         Next := Next + Size;
      end loop;
      if Next > 1 then
         D.Pending (1 .. D.Waiting - Next + 1) := D.Pending (Next .. D.Waiting);
         D.Waiting := D.Waiting - Next + 1;
      end if;
   end Take_Service;

   procedure Take_Packet (B : in out Builder; D : in out Decoder; Status : in out Status_Code) is
      Next   : Byte_Offset := 2;
      Number : Natural;
      Size   : Byte_Offset;
   begin
      while Next <= D.Packet_Size and then Status = Ok loop
         Number := Natural (D.Packet (Next) / 32);
         Size := Byte_Offset (D.Packet (Next) mod 32);
         Next := Next + 1;
         exit when Number = 0;
         if Number = 7 and then Size > 0 then
            exit when Next > D.Packet_Size;
            Number := Natural (D.Packet (Next) mod 64);
            Next := Next + 1;
         end if;
         exit when Size > D.Packet_Size - Next + 1;
         if Number = D.Service - 4 then
            Take_Service (B, D, D.Packet (Next .. Next + Size - 1), Status);
         end if;
         Next := Next + Size;
      end loop;
      D.Packet_Size := 0;
      D.Packet_Have := 0;
   end Take_Packet;

   ------------------------------------------------------------------------------------------------------------

   procedure Start (B : in out Builder; D : in out Decoder; Service : Positive; Wide : Boolean) is
      Item : Style;
   begin
      D.Service := Service;
      D.Wide := Wide;
      B.Result.Wide := (if Wide then 533 else 400);
      B.Result.High := Canvas_High;
      B.Result.Wrap := No_Wrapping;
      Item.Name := To_Unbounded_String ("Default");
      Item.Shown.Font := To_Unbounded_String ("monospace");
      Item.Shown.Size := Row_Height;
      B.Result.Styles.Clear;
      B.Result.Styles.Append (Item);
   end Start;

   procedure Take
     (B             : in out Builder;
      D             : in out Decoder;
      Time          : Tick;
      Kind          : Pair_Type;
      First, Second : Byte;
      Status        : in out Status_Code)
   is
   begin
      --  Later times pass a pause of CEA-708 only when it is over.
      D.Clock := Tick'Max (D.Clock, Time);
      if D.Since = Tick'First then
         D.Since := D.Clock;
      end if;
      if Kind in Field_1 .. Field_2 then
         if D.Service in 1 .. 4 and then (D.Service > 2) = (Kind = Field_2) then
            if not Odd (Second) then
               --  A damaged character is shown as a block, and a damaged control code ignored.
               if First mod 128 not in 16#10# .. 16#1F# then
                  Take_Line (B, D, (if Odd (First) then Natural (First mod 128) else 16#7F#), 16#7F#, Status);
               end if;
            elsif Odd (First) then
               Take_Line (B, D, Natural (First mod 128), Natural (Second mod 128), Status);
            elsif First mod 128 >= 16#20# then
               Take_Line (B, D, 16#7F#, Natural (Second mod 128), Status);
            end if;
         end if;
      elsif D.Service > 4 then
         if Kind = Packet_Start then
            D.Packet_Have := 0;
            D.Packet_Size := (if First mod 64 = 0 then 128 else 2 * Byte_Offset (First mod 64));
         end if;
         if D.Packet_Size > 0 then
            D.Packet (D.Packet_Have + 1) := First;
            D.Packet (D.Packet_Have + 2) := Second;
            D.Packet_Have := D.Packet_Have + 2;
            if D.Packet_Have >= D.Packet_Size then
               Take_Packet (B, D, Status);
            end if;
         end if;
      end if;
   end Take;

   procedure Close (B : in out Builder; D : in out Decoder; Time : Tick; Status : in out Status_Code) is
   begin
      D.Clock := Tick'Max (D.Clock, Time);
      Touch (B, D, Status);
   end Close;

   ------------------------------------------------------------------------------------------------------------
   --  Scenarist files

   procedure Parse_SCC (B : in out Builder; Text : String; Status : in out Status_Code) is
      D     : Decoder;
      Next  : Positive := Text'First;
      First : Positive;
      Last  : Natural;
      --  Frames of 1001/30000 seconds.
      Frame : Tick := 0;
      Seen  : Boolean := False;

      function Time_Of (Number : Tick) return Tick is (Number * 1_001_000_000 / 30);

      function Digit (C : Character) return Integer is
        (case C is
            when '0' .. '9' => Character'Pos (C) - 48,
            when 'a' .. 'f' => Character'Pos (C) - 87,
            when 'A' .. 'F' => Character'Pos (C) - 55,
            when others     => -1);

      --  "HH:MM:SS:FF", with ";" before the frames for a drop-frame code.
      procedure Read_Code (Word : String; Good : out Boolean) is
         Parts : array (0 .. 3) of Tick := [others => 0];
         W     : constant String (1 .. Word'Length) := Word;
         Minutes, Value : Tick;
      begin
         Good := W'Length = 11
           and then (for all I in W'Range =>
                       (if I mod 3 = 0 then W (I) in ':' | ';' | '.' | ',' else W (I) in '0' .. '9'));
         if Good then
            for I in Parts'Range loop
               Parts (I) := Tick (Digit (W (3 * I + 1)) * 10 + Digit (W (3 * I + 2)));
            end loop;
            Minutes := Parts (0) * 60 + Parts (1);
            Value := (Minutes * 60 + Parts (2)) * 30 + Parts (3);
            if W (9) /= ':' then
               Value := Value - 2 * (Minutes - Minutes / 10);
            end if;
            Frame := Tick'Max (Frame, Value);
         end if;
      end Read_Code;

      procedure Read_Words (Line : String) is
         I : Positive := Line'First;
      begin
         while I <= Line'Last and then Status = Ok loop
            if Line (I) in ' ' | ASCII.HT then
               I := I + 1;
            elsif I + 3 <= Line'Last and then (for all K in I .. I + 3 => Digit (Line (K)) >= 0) then
               Take (B, D, Time_Of (Frame), Field_1, Byte (Digit (Line (I)) * 16 + Digit (Line (I + 1))),
                     Byte (Digit (Line (I + 2)) * 16 + Digit (Line (I + 3))), Status);
               Frame := Frame + 1;
               I := I + 4;
            else
               Damage (B, "not a pair of bytes", Status);
               return;
            end if;
         end loop;
      end Read_Words;
   begin
      Start (B, D, 1, Wide => False);
      Reading.Next_Line (Text, Next, First, Last);
      if not Reading.Starts (Reading.Trimmed (Text (First .. Last)), "Scenarist_SCC") then
         Videolib.Diagnostics.Add
           (B.Result.Diag, Videolib.Diagnostics.Subtitle_Bad_Cue, Detail => "line 1: no Scenarist_SCC signature");
         Status := Malformed;
         return;
      end if;
      while Next <= Text'Last and then Status = Ok loop
         Reading.Next_Line (Text, Next, First, Last);
         B.Number := B.Number + 1;
         declare
            Line : constant String := Reading.Trimmed (Text (First .. Last));
            Good : Boolean := False;
         begin
            if Line'Length >= 11 then
               Read_Code (Line (Line'First .. Line'First + 10), Good);
            end if;
            if Good then
               Seen := True;
               Read_Words (Line (Line'First + 11 .. Line'Last));
            elsif Line'Length = 0 then
               null;
            elsif Seen then
               --  More of the line before.
               Read_Words (Line);
            else
               Damage (B, "no time code", Status);
            end if;
         end;
      end loop;
      Close (B, D, Time_Of (Frame), Status);
   end Parse_SCC;

   ------------------------------------------------------------------------------------------------------------
   --  Captions in video

   --  Triplets of cc_data: five marker bits, whether it is valid, and the type.
   procedure Read_Triplets
     (Data : Byte_Array; Count : Byte_Offset; Give : not null access procedure (Kind : Pair_Type; First, Second : Byte))
   is
      F : Byte_Offset;
   begin
      for I in 0 .. Byte_Offset'Min (Count, Data'Length / 3) - 1 loop
         F := Data'First + 3 * I;
         if Data (F) / 4 mod 2 = 1 then
            Give (Data (F) mod 4, Data (F + 1), Data (F + 2));
         end if;
      end loop;
   end Read_Triplets;

   --  ATSC A/53 user data from its identifier "GA94".
   procedure Read_ATSC
     (Data : Byte_Array; Give : not null access procedure (Kind : Pair_Type; First, Second : Byte))
   is
      F : constant Byte_Offset := Data'First;
   begin
      if Data'Length >= 7 and then Data (F .. F + 4) = [16#47#, 16#41#, 16#39#, 16#34#, 3]
        and then Data (F + 5) / 64 mod 2 = 1
      then
         Read_Triplets (Data (F + 7 .. Data'Last), Byte_Offset (Data (F + 5) mod 32), Give);
      end if;
   end Read_ATSC;

   --  Captions of DVDs: "CC", 1, F8, a count of fields, and for each FF or FE with two bytes.
   procedure Read_Disc
     (Data : Byte_Array; Give : not null access procedure (Kind : Pair_Type; First, Second : Byte))
   is
      Next : Byte_Offset := Data'First + 5;
   begin
      while Next + 2 <= Data'Last and then Data (Next) in 16#FE# .. 16#FF# loop
         Give ((if Data (Next) = 16#FF# then Field_1 else Field_2), Data (Next + 1), Data (Next + 2));
         Next := Next + 3;
      end loop;
   end Read_Disc;

   --  SCTE 20: bits in the order of line 21, the first of each byte the lowest.
   procedure Read_Cable
     (Data : Byte_Array; Give : not null access procedure (Kind : Pair_Type; First, Second : Byte))
   is
      Next  : Natural := 8;
      Total : constant Natural := Natural (Data'Length) * 8;

      function Bit return Byte is
      begin
         return Value : Byte := 0 do
            if Next < Total then
               Value := Data (Data'First + Byte_Offset (Next / 8)) / 2 ** (7 - Next mod 8) mod 2;
            end if;
            Next := Next + 1;
         end return;
      end Bit;

      function Bits (Count : Positive) return Natural is
      begin
         return Value : Natural := 0 do
            for I in 1 .. Count loop
               Value := Value * 2 + Natural (Bit);
            end loop;
         end return;
      end Bits;

      function Turned return Byte is
      begin
         return Value : Byte := 0 do
            for I in 0 .. 7 loop
               Value := Value + Bit * 2 ** I;
            end loop;
         end return;
      end Turned;

      Count : Natural;
   begin
      if Data'Length < 3 or else Data (Data'First) /= 3 or else Data (Data'First + 1) mod 2 = 0 then
         return;
      end if;
      Next := 16;
      Count := Bits (5);
      for I in 1 .. Count loop
         exit when Next + 26 > Total;
         Next := Next + 2;
         declare
            Field  : constant Natural := Bits (2);
            Offset : constant Natural := Bits (5);
            First  : constant Byte := Turned;
            Second : constant Byte := Turned;
         begin
            pragma Unreferenced (Offset);
            Next := Next + 1;
            --  0 is forbidden; 1 and 3 are the first field, and its repetition.
            if Field in 1 .. 3 then
               Give ((if Field = 2 then Field_2 else Field_1), First, Second);
            end if;
         end;
      end loop;
   end Read_Cable;

   --  A caption distribution packet (SMPTE 334-2).
   procedure Read_Distribution
     (Data : Byte_Array; Give : not null access procedure (Kind : Pair_Type; First, Second : Byte))
   is
      Next : Byte_Offset := Data'First + 7;
   begin
      if Data'Length < 9 or else Data (Data'First) /= 16#96# or else Data (Data'First + 1) /= 16#69# then
         return;
      end if;
      if Data (Next) = 16#71# then
         Next := Next + 5;
      end if;
      if Next + 1 <= Data'Last and then Data (Next) = 16#72# then
         Read_Triplets (Data (Next + 2 .. Data'Last), Byte_Offset (Data (Next + 1) mod 32), Give);
      end if;
   end Read_Distribution;

   procedure Read_MPEG
     (Data : Byte_Array; Give : not null access procedure (Kind : Pair_Type; First, Second : Byte))
   is
      I    : Byte_Offset := Data'First;
      Stop : Byte_Offset;
   begin
      while I + 7 <= Data'Last loop
         if Data (I) = 0 and then Data (I + 1) = 0 and then Data (I + 2) = 1 then
            --  Behind the first slice of a picture may come its second field.
            if Data (I + 3) = 16#B2# then
               Stop := I + 4;
               while Stop + 2 <= Data'Last
                 and then not (Data (Stop) = 0 and then Data (Stop + 1) = 0 and then Data (Stop + 2) <= 1)
               loop
                  Stop := Stop + 1;
               end loop;
               Stop := (if Stop + 2 > Data'Last then Data'Last else Stop - 1);
               if Data (I + 4 .. I + 7) = [16#43#, 16#43#, 1, 16#F8#] then
                  Read_Disc (Data (I + 4 .. Stop), Give);
               elsif Data (I + 4) = 3 then
                  Read_Cable (Data (I + 4 .. Stop), Give);
               else
                  Read_ATSC (Data (I + 4 .. Stop), Give);
               end if;
               I := Stop;
            end if;
            I := I + 1;
         else
            I := I + 1;
         end if;
      end loop;
   end Read_MPEG;

   --  The messages of an SEI unit of H.264.
   procedure Read_Messages
     (Unit : Byte_Array; Give : not null access procedure (Kind : Pair_Type; First, Second : Byte))
   is
      Data  : Byte_Array (1 .. Unit'Length);
      Last  : Byte_Offset := 0;
      Zeros : Natural := 0;
      Next  : Byte_Offset := 1;
      Kind, Size : Byte_Offset;

      procedure Get (Value : out Byte_Offset) is
      begin
         Value := 0;
         while Next <= Last loop
            Value := Value + Byte_Offset (Data (Next));
            Next := Next + 1;
            exit when Data (Next - 1) /= 255;
         end loop;
      end Get;
   begin
      for V of Unit loop
         if Zeros >= 2 and then V = 3 then
            Zeros := 0;
         else
            Last := Last + 1;
            Data (Last) := V;
            Zeros := (if V = 0 then Zeros + 1 else 0);
         end if;
      end loop;
      while Next + 1 < Last loop
         Get (Kind);
         Get (Size);
         exit when Size > Last - Next + 1;
         --  Registered user data of the United States, from ATSC.
         if Kind = 4 and then Size >= 10 and then Data (Next .. Next + 2) = [16#B5#, 0, 16#31#] then
            Read_ATSC (Data (Next + 3 .. Next + Size - 1), Give);
         end if;
         Next := Next + Size;
      end loop;
   end Read_Messages;

   procedure Read_AVC
     (Setup, Data : Byte_Array; Give : not null access procedure (Kind : Pair_Type; First, Second : Byte))
   is
      Width : constant Byte_Offset :=
        (if Setup'Length >= 7 and then Setup (Setup'First) = 1 then Byte_Offset (Setup (Setup'First + 4) mod 4) + 1
         else 0);
      I     : Byte_Offset := Data'First;
      Size  : Byte_Offset;
      Stop  : Byte_Offset;
   begin
      if Width > 0 then
         while I + Width <= Data'Last loop
            Size := 0;
            for K in 0 .. Width - 1 loop
               Size := Size * 256 + Byte_Offset (Data (I + K));
            end loop;
            I := I + Width;
            exit when Size > Data'Last - I + 1;
            if Size > 1 and then Data (I) mod 32 = 6 then
               Read_Messages (Data (I + 1 .. I + Size - 1), Give);
            end if;
            I := I + Size;
         end loop;
      else
         while I + 4 <= Data'Last loop
            if Data (I) = 0 and then Data (I + 1) = 0 and then Data (I + 2) = 1 then
               if Data (I + 3) mod 32 = 6 then
                  Stop := I + 4;
                  while Stop + 2 <= Data'Last
                    and then not (Data (Stop) = 0 and then Data (Stop + 1) = 0 and then Data (Stop + 2) <= 1)
                  loop
                     Stop := Stop + 1;
                  end loop;
                  Stop := (if Stop + 2 > Data'Last then Data'Last else Stop - 1);
                  Read_Messages (Data (I + 4 .. Stop), Give);
                  I := Stop;
               elsif Data (I + 3) mod 32 in 1 .. 5 then
                  --  The picture itself; all messages are before it.
                  exit;
               end if;
            end if;
            I := I + 1;
         end loop;
      end if;
   end Read_AVC;

   --  A sample of a QuickTime caption track: atoms with pairs of a field, or with a distribution packet.
   procedure Read_Atoms
     (Data : Byte_Array; Give : not null access procedure (Kind : Pair_Type; First, Second : Byte))
   is
      I    : Byte_Offset := Data'First;
      Size : Byte_Offset;
      Next : Byte_Offset;
   begin
      while I + 7 <= Data'Last loop
         Size := Byte_Offset (Data (I + 1)) * 65_536 + Byte_Offset (Data (I + 2)) * 256 + Byte_Offset (Data (I + 3));
         exit when Data (I) /= 0 or else Size < 8 or else Size > Data'Last - I + 1;
         declare
            Name : constant String := [for K in 1 .. 4 => Character'Val (Data (I + 3 + Byte_Offset (K)))];
         begin
            if Name in "cdat" | "cdt2" then
               Next := I + 8;
               while Next + 1 <= I + Size - 1 loop
                  Give ((if Name = "cdat" then Field_1 else Field_2), Data (Next), Data (Next + 1));
                  Next := Next + 2;
               end loop;
            elsif Name = "ccdp" then
               Read_Distribution (Data (I + 8 .. I + Size - 1), Give);
            end if;
         end;
         I := I + Size;
      end loop;
   end Read_Atoms;

   procedure Find_Pairs
     (Codec : Codec_Id;
      Setup : Byte_Array;
      Data  : Byte_Array;
      Give  : not null access procedure (Kind : Pair_Type; First, Second : Byte))
   is
   begin
      case Codec is
         when MPEG1_Video | MPEG2_Video => Read_MPEG (Data, Give);
         when AVC                       => Read_AVC (Setup, Data, Give);
         when Closed_Captions           => Read_Atoms (Data, Give);
         when others                    => null;
      end case;
   end Find_Pairs;

end Videolib.Subtitles.Scripts.Captions;
