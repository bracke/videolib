with Ada.Containers.Ordered_Sets;
with Ada.Numerics.Elementary_Functions;
with Textrender.Fonts;
with Videolib.Internal.Masks;
with Videolib.Internal.Text_Order;

separate (Videolib.Subtitles.Drawing)
procedure Draw_Script
  (Item    : in out Painter;
   Time    : Tick;
   Picture : in out Layer;
   Drawn   : out Boolean;
   Status  : in out Status_Code;
   Options : Drawing_Options)
is
   use Ada.Numerics.Elementary_Functions;
   use Ada.Strings.Unbounded;
   use Videolib.Subtitles.Scripts;
   use Videolib.Internal.Masks;
   use type Look;
   use type Colour;
   package Sets renames Videolib.Internal.Font_Sets;
   package Order renames Videolib.Internal.Text_Order;
   subtype Code_Point is Order.Code_Point;

   --  Picture pixels to a unit of the canvas; letters are scaled by Up_Y to both sides.
   Up_X : constant Float := Float (Picture.Width) / Float (Canvas_Width (Item.Script));
   Up_Y : constant Float := Float (Picture.Height) / Float (Canvas_Height (Item.Script));
   Text_Scale : constant Float :=
     (if Options.Text_Scale'Valid then Float'Max (0.1, Float'Min (10.0, Options.Text_Scale)) else 1.0);
   Letters : constant Float := Up_Y * Text_Scale;
   --  Pixels to one of the video.
   Up_Video : constant Float :=
     Float (Picture.Height)
     / Float (if Layout_Height (Item.Script) > 0 then Layout_Height (Item.Script)
              elsif Options.Video_Height > 0 then Options.Video_Height else Picture.Height);
   Borders : constant Float := (if Scaled_Borders (Item.Script) then Letters else Up_Video * Text_Scale);

   --  The largest height of a line, in pixels, so that nobody asks for letters a million pixels high.
   Tallest : constant Float := 20_000.0;

   --  What drawing has cost, in pixels and points visited.
   Work     : Long_Long_Integer := 0;
   Max_Work : constant Long_Long_Integer :=
     200_000_000 + 200 * Long_Long_Integer (Picture.Width) * Long_Long_Integer (Picture.Height);
   Exhausted : exception;

   procedure Spend (Units : Long_Long_Integer) is
   begin
      Work := Work + Units;
      if Work > Max_Work then
         Status := Over_Limit;
         raise Exhausted;
      elsif Videolib.Limits.Is_Cancelled (Options.Token) then
         Status := Cancelled;
         raise Exhausted;
      end if;
   end Spend;

   ------------------------------------------------------------------------------------------------------------
   --  Layout

   --  One thing on a line: a letter or a drawing. Lengths are pixels before any rotation.
   type Glyph is record
      Piece     : Positive := 1;
      Code      : Code_Point := 0;
      Face      : Sets.Face_Id := 0;
      Index     : Natural := 0;
      Advance   : Float := 0.0;
      X         : Float := 0.0;
      --  A mark is moved from where it would stand.
      DX, DY    : Float := 0.0;
      Is_Space  : Boolean := False;
      Upright   : Boolean := False;
      Up, Down  : Float := 0.0;
      Level     : Order.Level := 0;
      --  Whether a line may end before it.
      May_Break : Boolean := False;
   end record;

   package Glyph_Vectors is new Ada.Containers.Vectors (Positive, Glyph);

   type Text_Line is record
      First    : Positive := 1;
      Last     : Natural := 0;
      Wide     : Float := 0.0;
      Up, Down : Float := 0.0;
      --  From the block's top.
      Baseline : Float := 0.0;
      --  In a script from right to left.
      From_Right : Boolean := False;
   end record;

   package Line_Vectors is new Ada.Containers.Vectors (Positive, Text_Line);

   type Shape_Vectors is array (Positive range <>) of Outline;
   type Shapes_Access is access Shape_Vectors;
   procedure Free is new Ada.Unchecked_Deallocation (Shape_Vectors, Shapes_Access);

   type Layout is new Ada.Finalization.Limited_Controlled with record
      Glyphs     : Glyph_Vectors.Vector;
      Lines      : Line_Vectors.Vector;
      Wide, High : Float := 0.0;
      --  With a piece that is a drawing, its lines.
      Shapes     : Shapes_Access;
   end record;

   overriding procedure Finalize (L : in out Layout) is
   begin
      Free (L.Shapes);
   end Finalize;

   function Bold (L : Look) return Boolean is (L.Weight >= 600);

   function Letter_Size (L : Look) return Float is (Float'Max (0.0, Float'Min (Tallest, L.Size * Letters)));

   --  Pixels to a unit of a font for a line height.
   function Unit_Of (L : Look; Sizes : Sets.Measures) return Float is
     (Letter_Size (L) / Float (Sizes.Up + Sizes.Down));

   function Is_Vertical (L : Look) return Boolean is (Length (L.Font) > 0 and then Element (L.Font, 1) = '@');

   function Family (L : Look) return String is
     (if Is_Vertical (L) then Slice (L.Font, 2, Length (L.Font)) else To_String (L.Font));

   --  The lines of a drawing; Extent is its size.
   procedure Read_Shape (Text : String; Unit_X, Unit_Y, Shift : Float; Result : out Outline; Wide, High : out Float) is
      By      : Pen;
      Command : Character := 'm';
      Values  : array (1 .. 6) of Float := [others => 0.0];
      Count   : Natural := 0;
      I       : Positive := Text'First;
      Low, Top : Point;
      --  The last points, for b-splines.
      type Points is array (Positive range <>) of Point;
      Spline  : Points (1 .. 3) := [others => (0.0, 0.0)];
      First_3 : Points (1 .. 3) := [others => (0.0, 0.0)];
      Splined : Natural := 0;

      function At_Pair (Index : Positive) return Point is
        (Values (2 * Index - 1) * Unit_X, (Values (2 * Index) + Shift) * Unit_Y);

      --  One more control point of a b-spline.
      procedure Extend (P : Point) is
         function Mix (A, B, C : Point; U, V, W : Float) return Point is
           ((A.X * U + B.X * V + C.X * W) / 6.0, (A.Y * U + B.Y * V + C.Y * W) / 6.0);
      begin
         if Splined < 3 then
            Splined := Splined + 1;
            Spline (Splined) := P;
            First_3 (Splined) := P;
            if Splined = 3 then
               declare
                  Start : constant Point := Mix (Spline (1), Spline (2), Spline (3), 1.0, 4.0, 1.0);
               begin
                  if By.Open then
                     Draw_Line (Result, By, Start);
                  else
                     Move (Result, By, Start);
                  end if;
               end;
            end if;
         else
            Draw_Curve (Result, By,
                   Mix (Spline (2), Spline (3), P, 4.0, 2.0, 0.0),
                   Mix (Spline (2), Spline (3), P, 2.0, 4.0, 0.0),
                   Mix (Spline (2), Spline (3), P, 1.0, 4.0, 1.0));
            Spline := [Spline (2), Spline (3), P];
         end if;
      end Extend;

      --  The size is that of the points given, also of those that a curve does not reach.
      procedure Note (P : Point) is
      begin
         Low := (Float'Min (Low.X, P.X), Float'Min (Low.Y, P.Y));
         Top := (Float'Max (Top.X, P.X), Float'Max (Top.Y, P.Y));
      end Note;
   begin
      Result.Clear;
      Low := (Far, Far);
      Top := (-Far, -Far);
      By.Zoom := 1.0;
      while I <= Text'Last loop
         if Text (I) in 'a' .. 'z' then
            if Text (I) = 'c' and then Splined = 3 then
               for P of First_3 loop
                  Extend (P);
               end loop;
               Splined := 0;
            elsif Text (I) = 's' then
               --  The spline begins at the pen.
               Splined := 0;
               Extend (By.Now);
            elsif Text (I) in 'm' | 'n' | 'l' | 'b' then
               Splined := 0;
            end if;
            Command := Text (I);
            Count := 0;
            I := I + 1;
         elsif Text (I) in '0' .. '9' | '-' | '+' | '.' then
            declare
               Last  : Positive := I;
               Value : Float := 0.0;
            begin
               while Last < Text'Last and then Text (Last + 1) in '0' .. '9' | '.' loop
                  Last := Last + 1;
               end loop;
               declare
                  Part  : constant String := Text (I .. Last);
                  Tenth : Float := 0.0;
               begin
                  for C of Part loop
                     if C in '0' .. '9' then
                        if Tenth > 0.0 then
                           Value := Value + Tenth * Float (Character'Pos (C) - 48);
                           Tenth := Tenth / 10.0;
                        elsif Value < 1.0E7 then
                           Value := Value * 10.0 + Float (Character'Pos (C) - 48);
                        end if;
                     elsif C = '.' then
                        Tenth := 0.1;
                     end if;
                  end loop;
                  if Part (Part'First) = '-' then
                     Value := -Value;
                  end if;
               end;
               I := Last + 1;
               Count := Count + 1;
               Values (Count) := Value;
               if Count mod 2 = 0 then
                  Note (At_Pair (Count / 2));
               end if;
            end;
            case Command is
               when 'm' | 'n' =>
                  if Count = 2 then
                     if Command = 'm' or else not By.Open then
                        Move (Result, By, At_Pair (1));
                     else
                        Draw_Line (Result, By, At_Pair (1));
                     end if;
                     Count := 0;
                  end if;
               when 'l' =>
                  if Count = 2 then
                     Draw_Line (Result, By, At_Pair (1));
                     Count := 0;
                  end if;
               when 'b' =>
                  if Count = 6 then
                     Draw_Curve (Result, By, At_Pair (1), At_Pair (2), At_Pair (3));
                     Count := 0;
                  end if;
               when 's' | 'p' =>
                  if Count = 2 then
                     Extend (At_Pair (1));
                     Count := 0;
                  end if;
               when others =>
                  Count := 0;
            end case;
         else
            I := I + 1;
         end if;
      end loop;
      Close (Result, By);
      Wide := Float'Max (0.0, Top.X - Low.X);
      High := Float'Max (0.0, Top.Y - Low.Y);
   end Read_Shape;

   --  UTF-8 to code points; damage becomes one replacement character for each byte.
   function Codes_Of (Text : String) return Order.Code_Points is
      Result : Order.Code_Points (1 .. Text'Length);
      Count  : Natural := 0;
      I      : Positive := Text'First;

      function More (Offset : Positive) return Natural is
        (if I + Offset <= Text'Last and then Character'Pos (Text (I + Offset)) in 128 .. 191
         then Character'Pos (Text (I + Offset)) - 128 else Natural'Last);
   begin
      while I <= Text'Last loop
         declare
            Lead : constant Natural := Character'Pos (Text (I));
            Size : constant Natural :=
              (if Lead < 128 then 1 elsif Lead in 194 .. 223 then 2 elsif Lead in 224 .. 239 then 3
               elsif Lead in 240 .. 244 then 4 else 0);
            Code : Natural := (case Size is when 1 => Lead, when 2 => Lead - 192, when 3 => Lead - 224,
                                            when 4 => Lead - 240, when others => 16#FFFD#);
            Good : Boolean := Size > 0;
         begin
            for K in 1 .. Size - 1 loop
               Good := Good and then More (K) < 64;
               if Good then
                  Code := Code * 64 + More (K);
               end if;
            end loop;
            Good := Good and then Code <= 16#10FFFF#;
            Count := Count + 1;
            Result (Count) := (if Good then Code else 16#FFFD#);
            I := I + (if Good then Size else 1);
         end;
      end loop;
      return Result (1 .. Count);
   end Codes_Of;

   Missing : constant Code_Point := 16#FFFD#;

   --  The glyphs of a paragraph, which is the text between two line breaks.
   procedure Add_Paragraph (Shown : Shown_Event; L : in out Layout; First, Last : Natural) is
      Total : Natural := 0;
   begin
      for P in First .. Last loop
         Total := Total + (if Shown.Pieces (P).Kind = Shape then 1 else Length (Shown.Pieces (P).Text));
      end loop;
      if Total = 0 then
         return;
      end if;
      declare
         Codes  : Order.Code_Points (1 .. Total) := [others => 0];
         Owner  : Order.Places (1 .. Total) := [others => 1];
         Count  : Natural := 0;
      begin
         for P in First .. Last loop
            if Shown.Pieces (P).Kind = Shape then
               Count := Count + 1;
               --  The character that stands for an object.
               Codes (Count) := 16#FFFC#;
               Owner (Count) := P;
            else
               for C of Codes_Of (To_String (Shown.Pieces (P).Text)) loop
                  Count := Count + 1;
                  Codes (Count) := C;
                  Owner (Count) := P;
               end loop;
            end if;
         end loop;
         declare
            Text   : Order.Code_Points renames Codes (1 .. Count);
            Sides  : constant Order.Levels := Order.Levels_Of (Text, Shown.By_Letters);
            Forms  : constant Order.Code_Points := Order.Joined (Text);
            Before : Code_Point := 32;
            Base   : Natural := 0;
         begin
            for I in 1 .. Count loop
               declare
                  P    : constant Positive := Owner (I);
                  Shown_Piece : Piece renames Shown.Pieces.Constant_Reference (P);
                  S    : Look renames Shown_Piece.Style;
                  G    : Glyph := (Piece => P, Code => Forms (I), Level => Sides (I), others => <>);
                  Main : Sets.Face_Id;
                  Sizes : Sets.Measures;
                  Unit : Float;

                  procedure Measure (Font : Textrender.Fonts.Font) is
                     use type Textrender.Fonts.Glyph_Lookup_Result;
                     Info  : Textrender.Fonts.Glyph_Info;
                     Found : Boolean;
                     DX, DY : Integer;
                  begin
                     if Textrender.Fonts.Lookup_Glyph (Font, G.Code, Info) = Textrender.Fonts.Glyph_Not_Found then
                        Info.Glyph_Index := 0;
                     end if;
                     G.Index := Info.Glyph_Index;
                     G.Upright := Is_Vertical (S) and then Order.Is_Upright (Text (I));
                     if G.Upright then
                        G.Index := Textrender.Fonts.Vertical_Glyph (Font, G.Index);
                        G.Advance := Float (Sizes.Per_Em) * Unit * S.Scale_X;
                     else
                        G.Advance := Float (Textrender.Fonts.Advance_Width (Font, G.Index)) * Unit * S.Scale_X;
                     end if;
                     if Order.Is_Mark (Text (I)) and then Base > 0 and then L.Glyphs (Base).Face = G.Face then
                        Textrender.Fonts.Mark_Offset
                          (Font, L.Glyphs (Base).Index, G.Index, Textrender.Mark_To_Base, Found, DX, DY);
                        if Found then
                           --  From the base's origin, while a mark is drawn behind the base.
                           G.DX := Float (DX) * Unit * S.Scale_X
                             - (if G.Level mod 2 = 0 then L.Glyphs (Base).Advance else 0.0);
                           G.DY := Float (DY) * Unit * S.Scale_Y;
                           G.Advance := 0.0;
                        elsif G.Level mod 2 = 1 then
                           --  Marks without a table are made to stand on the letter before them.
                           G.DX := 0.0;
                           G.Advance := 0.0;
                        end if;
                     end if;
                  end Measure;
               begin
                  if Shown_Piece.Kind = Shape then
                     declare
                        Unit_X : constant Float := Letters / Float'Max (0.001, Shown_Piece.Shape_Scale) * S.Scale_X;
                        Unit_Y : constant Float := Letters / Float'Max (0.001, Shown_Piece.Shape_Scale) * S.Scale_Y;
                        Text   : constant String := To_String (Shown_Piece.Text);
                        High   : Float;
                     begin
                        Spend (Long_Long_Integer (Text'Length));
                        Read_Shape
                          (Text, Unit_X, Unit_Y, Shown_Piece.Shape_Shift * Shown_Piece.Shape_Scale,
                           L.Shapes (P), G.Advance, High);
                        G.Up := High;
                        G.Code := 16#FFFC#;
                        L.Glyphs.Append (G);
                        Base := 0;
                        Before := 16#FFFC#;
                     end;
                  elsif G.Code > 0 and then not Order.Is_Hidden (Text (I)) then
                     Main := Sets.Find
                       (Item.Fonts, Family (S), To_String (Options.Default_Font), Bold (S), S.Italic);
                     if G.Level mod 2 = 1 then
                        G.Code := Order.Mirrored (G.Code);
                     end if;
                     G.Is_Space := Text (I) in 32 | 9;
                     if Text (I) = 9 then
                        G.Code := 32;
                     end if;
                     G.Face := Sets.Find_For (Item.Fonts, Main, G.Code, Bold (S), S.Italic);
                     if G.Face = 0 and then G.Code /= Text (I) then
                        G.Code := Text (I);
                        G.Face := Sets.Find_For (Item.Fonts, Main, G.Code, Bold (S), S.Italic);
                     end if;
                     if G.Face = 0 and then not G.Is_Space then
                        if not Videolib.Diagnostics.Contains
                                 (Item.Diag, Videolib.Diagnostics.Subtitle_Missing_Font)
                        then
                           Videolib.Diagnostics.Add
                             (Item.Diag, Videolib.Diagnostics.Subtitle_Missing_Font, Videolib.Diagnostics.Warning,
                              "no font has the character" & Text (I)'Image);
                        end if;
                        G.Code := Missing;
                     end if;
                     if G.Face = 0 then
                        G.Face := Main;
                     end if;
                     if G.Face > 0 then
                        --  The line's height is that of the wanted font, and so is the size of the letters.
                        Sizes := Sets.Measures_Of (Item.Fonts, G.Face);
                        Unit := Unit_Of (S, Sizes);
                        Sets.Use_Font (Item.Fonts, G.Face, Measure'Access);
                        Sizes := Sets.Measures_Of (Item.Fonts, Main);
                        G.Up := Float (Sizes.Up) * Unit_Of (S, Sizes) * S.Scale_Y;
                        G.Down := Float (Sizes.Down) * Unit_Of (S, Sizes) * S.Scale_Y;
                     end if;
                     if G.Advance > 0.0 then
                        G.Advance := G.Advance + S.Spacing * Letters * S.Scale_X;
                     end if;
                     G.May_Break := not G.Is_Space
                       and then (Before in 32 | 9
                                 or else (Before in Character'Pos ('-') | 16#2010# | 16#2013# | 16#2014#
                                          and then L.Glyphs.Last_Index > 1 and then Text (I) > 64
                                          and then Shown.Wrap = No_Wrapping)
                                 or else Order.Breaks_Between (Before, Text (I)));
                     L.Glyphs.Append (G);
                     if not Order.Is_Mark (Text (I)) then
                        Base := L.Glyphs.Last_Index;
                        Before := Text (I);
                     end if;
                  elsif Text (I) = 16#200B# then
                     Before := 32;
                  end if;
               end;
            end loop;
         end;
      end;
   end Add_Paragraph;

   --  Make lines of the glyphs from First to the end, none wider than Limit when there is a break to be had.
   procedure Break_Lines (L : in out Layout; First : Positive; Limit : Float; Wrap : Wrapping) is
      From   : constant Positive := L.Lines.Last_Index + 1;
      Place  : Positive := First;
      Break_At : Natural := 0;
      Wide   : Float := 0.0;

      --  The width without spaces at the ends.
      function Width_Of (A : Positive; B : Natural) return Float is
         Low  : Positive := A;
         High : Natural := B;
         Sum  : Float := 0.0;
      begin
         while High >= Low and then L.Glyphs (High).Is_Space loop
            High := High - 1;
         end loop;
         while Low <= High and then L.Glyphs (Low).Is_Space loop
            Low := Low + 1;
         end loop;
         for I in Low .. High loop
            Sum := Sum + L.Glyphs (I).Advance;
         end loop;
         return Sum;
      end Width_Of;

      procedure End_Line (Last : Natural) is
      begin
         L.Lines.Append (Text_Line'(First => Place, Last => Last, others => <>));
         Place := Last + 1;
      end End_Line;
   begin
      if Wrap /= No_Wrapping then
         for I in First .. L.Glyphs.Last_Index loop
            if L.Glyphs (I).May_Break and then I > Place then
               Break_At := I;
            end if;
            Wide := Wide + L.Glyphs (I).Advance;
            if Wide > Limit and then not L.Glyphs (I).Is_Space and then Break_At > Place then
               End_Line (Break_At - 1);
               Break_At := 0;
               Wide := 0.0;
               for K in Place .. I loop
                  Wide := Wide + L.Glyphs (K).Advance;
                  if K > Place and then L.Glyphs (K).May_Break then
                     Break_At := K;
                  end if;
               end loop;
            end if;
         end loop;
      end if;
      End_Line (L.Glyphs.Last_Index);
      if Wrap in Balanced | Balanced_Below and then L.Lines.Last_Index > From then
         --  Words move down for as long as that makes two lines more alike. Each move is bounded by the words.
         Spend (Long_Long_Integer (L.Glyphs.Last_Index - First + 1));
         for Round in 1 .. 20 loop
            declare
               Changed : Boolean := False;
            begin
               for N in From .. L.Lines.Last_Index - 1 loop
                  loop
                     declare
                        A, B       : Text_Line;
                        Word       : Natural;
                        Now_A, Now_B, New_A, New_B : Float;
                     begin
                        A := L.Lines (N);
                        B := L.Lines (N + 1);
                        Word := A.Last;
                        while Word > A.First and then not L.Glyphs (Word).May_Break loop
                           Word := Word - 1;
                        end loop;
                        exit when Word <= A.First;
                        Now_A := Width_Of (A.First, A.Last);
                        Now_B := Width_Of (B.First, B.Last);
                        New_A := Width_Of (A.First, Word - 1);
                        New_B := Width_Of (Word, B.Last);
                        Spend (Long_Long_Integer (2 * (B.Last - A.First + 1)));
                        exit when New_B > Limit
                          or else (if Wrap = Balanced then abs (New_A - New_B) >= abs (Now_A - Now_B)
                                   else Now_B >= Now_A or else abs (New_A - New_B) >= 2.0 * abs (Now_A - Now_B));
                        L.Lines.Reference (N).Last := Word - 1;
                        L.Lines.Reference (N + 1).First := Word;
                        Changed := True;
                     end;
                  end loop;
               end loop;
               exit when not Changed;
            end;
         end loop;
      end if;
   end Break_Lines;

   --  Work out where everything of an event stands.
   procedure Lay_Out (Shown : Shown_Event; L : in out Layout; Turned : Boolean) is
      Side  : constant Float := (if Turned then Up_Y else Up_X);
      Limit : constant Float :=
        Float'Max (1.0, (Float (Canvas_Width (Item.Script)) - Shown.Left - Shown.Right) * Side);
      Wrap  : constant Wrapping := (if Shown.Moves = Banner then No_Wrapping else Shown.Wrap);
      First : Positive := 1;
      Start : Positive;
      Y     : Float := 0.0;

      --  The height of a line without text: half of what its font asks for.
      procedure Set_Empty (N : Positive; P : Natural) is
         S     : constant Look :=
           (if P in 1 .. Shown.Pieces.Last_Index then Shown.Pieces (P).Style else (others => <>));
         Sizes : constant Sets.Measures :=
           Sets.Measures_Of
             (Item.Fonts, Sets.Find (Item.Fonts, Family (S), To_String (Options.Default_Font), Bold (S), S.Italic));
      begin
         L.Lines.Reference (N).Up := 0.5 * Float (Sizes.Up) * Unit_Of (S, Sizes) * S.Scale_Y;
         L.Lines.Reference (N).Down := 0.5 * Float (Sizes.Down) * Unit_Of (S, Sizes) * S.Scale_Y;
      end Set_Empty;
   begin
      L.Shapes := new Shape_Vectors (1 .. Natural (Shown.Pieces.Length));
      for P in 1 .. Shown.Pieces.Last_Index + 1 loop
         if P > Shown.Pieces.Last_Index or else Shown.Pieces (P).Kind = Line_Break then
            Start := L.Glyphs.Last_Index + 1;
            Add_Paragraph (Shown, L, First, P - 1);
            Spend (Long_Long_Integer (1_000 + 100 * (L.Glyphs.Last_Index - Start + 1)));
            if L.Glyphs.Last_Index < Start then
               L.Lines.Append (Text_Line'(First => Start, Last => Start - 1, others => <>));
               Set_Empty (L.Lines.Last_Index, Integer'Min (P, Shown.Pieces.Last_Index));
            else
               Break_Lines (L, Start, Limit, Wrap);
            end if;
            First := P + 1;
         end if;
      end loop;
      for N in 1 .. L.Lines.Last_Index loop
         declare
            R : Text_Line renames L.Lines.Reference (N);
         begin
            for I in R.First .. R.Last loop
               R.Up := Float'Max (R.Up, L.Glyphs (I).Up);
               R.Down := Float'Max (R.Down, L.Glyphs (I).Down);
            end loop;
            while R.Last >= R.First and then L.Glyphs (R.Last).Is_Space loop
               R.Last := R.Last - 1;
            end loop;
            while R.First <= R.Last and then L.Glyphs (R.First).Is_Space loop
               R.First := R.First + 1;
            end loop;
            if R.Last >= R.First then
               declare
                  Sides : Order.Levels (R.First .. R.Last);
                  X     : Float := 0.0;
               begin
                  for I in Sides'Range loop
                     Sides (I) := L.Glyphs (I).Level;
                  end loop;
                  for I of Order.Order_Of (Sides) loop
                     L.Glyphs.Reference (I).X := X;
                     X := X + L.Glyphs (I).Advance;
                  end loop;
                  --  Marks from right to left stand on the letter they follow, which is at their right.
                  R.Wide := X;
               end;
            end if;
            R.Baseline := Y + R.Up;
            Y := Y + R.Up + R.Down;
            L.Wide := Float'Max (L.Wide, R.Wide);
         end;
      end loop;
      L.High := Y;
   end Lay_Out;

   ------------------------------------------------------------------------------------------------------------
   --  Places

   function Styled (Index : Positive; When_Shown : Tick) return Shown_Event is
      Pref : Text_Preferences renames Options.Text;
   begin
      return Shown : Shown_Event := Resolve (Item.Script, Index, When_Shown) do
         if Length (Pref.Family) > 0 or Pref.Recolour or Pref.Box then
            for Part of Shown.Pieces loop
               if Part.Kind = Words then
                  if Length (Pref.Family) > 0 then
                     Part.Style.Font := Pref.Family;
                  end if;
                  if Pref.Recolour then
                     Part.Style.Primary := Pref.Foreground;
                  end if;
                  if Pref.Box then
                     Part.Style.Box := True;
                     Part.Style.Outline := Pref.Background;
                  end if;
               end if;
            end loop;
         end if;
      end return;
   end Styled;

   function Turns (Shown : Shown_Event) return Boolean is
     (for some P of Shown.Pieces =>
        Is_Vertical (P.Style) and then abs (abs P.Style.Angle_Z - 90.0) < 0.1);

   --  The left and top of a block that stands at the margins.
   procedure Get_Margin_Place (Shown : Shown_Event; L : Layout; Left, Top : out Float) is
      Low  : constant Float := Shown.Left * Up_X;
      High : constant Float := Float (Picture.Width) - Shown.Right * Up_X;
   begin
      Left :=
        (case Shown.Alignment is
            when 1 | 4 | 7 => Low,
            when 2 | 5 | 8 => (Low + High - L.Wide) / 2.0,
            when others    => High - L.Wide);
      Top :=
        (case Shown.Alignment is
            when 1 .. 3 => Float (Picture.Height) - Shown.Vertical * Up_Y - L.High,
            when 4 .. 6 => (Float (Picture.Height) - L.High) / 2.0,
            when others => Shown.Vertical * Up_Y);
   end Get_Margin_Place;

   function Keeps_Clear (Shown : Shown_Event) return Boolean is
     (not Shown.Positioned and then Shown.Moves = No_Movement);

   package Index_Sets is new Ada.Containers.Ordered_Sets (Positive);

   --  Put an event clear of those that were there when it started, and them before it.
   procedure Place (Index : Positive) is
      Needed : Index_Sets.Set;
      To_Do  : Index_Vectors.Vector;

      --  Whether one was shown before another that starts later or stands behind it in the script.
      procedure Need (Which : Positive) is
      begin
         if not Item.Placed.Contains (Which) and then not Needed.Contains (Which)
           and then Natural (Needed.Length) < 500
         then
            Needed.Include (Which);
            To_Do.Append (Which);
         end if;
      end Need;
   begin
      Need (Index);
      while not To_Do.Is_Empty loop
         declare
            Next : constant Positive := To_Do.Last_Element;
         begin
            To_Do.Delete_Last;
            for Other of Active (Item.Script, Start (Item.Script, Next)) loop
               exit when Other >= Next;
               Need (Other);
            end loop;
            Spend (1_000);
         end;
      end loop;
      for Next of Needed loop
         declare
            Shown : constant Shown_Event := Styled (Next, Start (Item.Script, Next));
            L     : Layout;
            Own   : Rectangle;
            Moved : Boolean;
            Edge  : Float := 0.0;
         begin
            if Keeps_Clear (Shown) then
               Lay_Out (Shown, L, Turns (Shown));
               Get_Margin_Place (Shown, L, Own.Left, Own.Top);
               for P of Shown.Pieces loop
                  Edge := Float'Max (Edge, P.Style.Border_Y * Borders);
               end loop;
               Edge := Float'Min (Edge, 2_000.0);
               Own.Right := Own.Left + L.Wide;
               Own.Bottom := Own.Top + L.High + Edge;
               Own.Top := Own.Top - Edge;
               for Round in 1 .. 200 loop
                  Moved := False;
                  for Other of Active (Item.Script, Start (Item.Script, Next)) loop
                     exit when Other >= Next;
                     Spend (100);
                     if Item.Placed.Contains (Other)
                       and then Resolve (Item.Script, Other, Start (Item.Script, Next)).Layer = Shown.Layer
                     then
                        declare
                           R    : constant Rectangle := Item.Placed (Other);
                           High : constant Float := Own.Bottom - Own.Top;
                        begin
                           if R.Left < Own.Right and then Own.Left < R.Right and then R.Top < Own.Bottom - 0.01
                             and then Own.Top < R.Bottom - 0.01
                           then
                              Own.Top := (if Shown.Alignment in 1 .. 3 then R.Top - High else R.Bottom);
                              Own.Bottom := Own.Top + High;
                              Moved := True;
                           end if;
                        end;
                     end if;
                  end loop;
                  exit when not Moved;
               end loop;
            end if;
            --  An event that is not in the way of others has an empty place.
            Own.Edge := Edge;
            Item.Placed.Include (Next, Own);
         end;
      end loop;
   end Place;

   ------------------------------------------------------------------------------------------------------------
   --  Painting

   --  What is inside a clip.
   --  With Outside, Hole is the rectangle that stays free.
   type Window is limited record
      Left, Top, Right, Bottom : Integer := 0;
      Kind                     : Clipping := Everywhere;
      Has_Shape                : Boolean := False;
      Area                     : Mask;
      Hole                     : Rectangle;
   end record;

   function To_Pixel (Value : Float; Last : Natural) return Integer is
     (Integer (Float'Max (0.0, Float'Min (Float (Last), Value))));

   --  Lay a mask over the picture in one colour, or in two that meet at a column.
   procedure Paint
     (M : Mask; W : Window; Shown : Shown_Event; Shade : Colour; Opacity : Float; Shift_X, Shift_Y : Integer := 0;
      Later : Colour := (others => 0); Meets : Integer := Integer'Last; Without : access constant Mask := null)
   is
      X0 : constant Integer := Integer'Max (W.Left, M.Left + Shift_X);
      X1 : constant Integer := Integer'Min (W.Right, M.Left + M.Wide + Shift_X) - 1;
      Y0 : constant Integer := Integer'Max (W.Top, M.Top + Shift_Y);
      Y1 : constant Integer := Integer'Min (W.Bottom, M.Top + M.High + Shift_Y) - 1;
      Cover : Natural;
      Rate  : Natural;
      Tone  : Colour;

      --  The share left at a soft edge, of 255.
      function Edge_Rate (X, Y : Integer) return Natural is
         Reach : constant Float := Shown.Soft_Edge * (if Shown.Moves = Banner then Up_X else Up_Y);
         Near  : Float;
      begin
         if Reach <= 0.0 then
            return 255;
         end if;
         Near :=
           (if Shown.Moves = Banner then Float'Min (Float (X), Float (Picture.Width - 1 - X))
            else Float'Min (Float (Y - W.Top), Float (W.Bottom - 1 - Y)));
         return Natural (255.0 * Float'Max (0.0, Float'Min (1.0, Near / Reach)));
      end Edge_Rate;
   begin
      if M.Data = null then
         return;
      end if;
      for Y in Y0 .. Y1 loop
         for X in X0 .. X1 loop
            Cover := Natural (Value (M, X - Shift_X, Y - Shift_Y));
            if Cover > 0 then
               if Without /= null then
                  Cover := Integer'Max (0, Cover - Natural (Value (Without.all, X - Shift_X, Y - Shift_Y)));
               end if;
               if W.Has_Shape then
                  Rate := Natural (Value (W.Area, X, Y));
                  Cover := Cover * (if W.Kind = Outside then 255 - Rate else Rate) / 255;
               elsif W.Kind = Outside and then Float (X) >= W.Hole.Left and then Float (X) < W.Hole.Right
                 and then Float (Y) >= W.Hole.Top and then Float (Y) < W.Hole.Bottom
               then
                  Cover := 0;
               end if;
               if Shown.Moves /= No_Movement and then Cover > 0 then
                  Cover := Cover * Edge_Rate (X, Y) / 255;
               end if;
               if Cover > 0 then
                  Tone := (if X < Meets then Shade else Later);
                  Blend (Picture, X, Y, Tone.Red, Tone.Green, Tone.Blue,
                         Byte (Float (Cover) * Float (Tone.Alpha) * Opacity / 255.0));
               end if;
            end if;
         end loop;
      end loop;
   end Paint;

   --  Draw an event whose block has its left and top there, or stands at Anchor.
   procedure Draw_Event (Shown : Shown_Event; L : Layout; Left, Top : Float; Anchor : Point) is
      W      : Window;
      Origin : constant Point :=
        (if Shown.Has_Origin then (Shown.Origin_X * Up_X, Shown.Origin_Y * Up_Y) else Anchor);

      --  Glyphs beside one another on a line with one look.
      type Run is record
         Line       : Positive := 1;
         Piece      : Positive := 1;
         First_X    : Float := 0.0;
         Last_X     : Float := 0.0;
         Baseline   : Float := 0.0;
         Up, Down   : Float := 0.0;
         --  Their places in Members.
         From       : Positive := 1;
         To         : Natural := 0;
      end record;
      package Run_Vectors is new Ada.Containers.Vectors (Positive, Run);
      Runs    : Run_Vectors.Vector;
      Members : Index_Vectors.Vector;

            function Left_Of (R : Run) return Float is
        (Left
         + (case Shown.Alignment is
               when 1 | 4 | 7 => 0.0,
               when 2 | 5 | 8 => (L.Wide - L.Lines (R.Line).Wide) / 2.0,
               when others    => L.Wide - L.Lines (R.Line).Wide));

      function Is_Flat (S : Look) return Boolean is
        (S.Angle_X = 0.0 and then S.Angle_Y = 0.0 and then S.Angle_Z = 0.0 and then S.Shear_X = 0.0
         and then S.Shear_Y = 0.0);

      function Shift_Of (Value : Float) return Integer is
        (Integer (Float'Max (-10_000.0, Float'Min (10_000.0, Value * Borders))));

      --  Turn a shape as its look asks for.
      procedure Turn (Item : in out Outline; R : Run; S : Look) is
         Rad     : constant Float := Ada.Numerics.Pi / 180.0;
         Sin_X   : constant Float := Sin (S.Angle_X * Rad);
         Cos_X   : constant Float := Cos (S.Angle_X * Rad);
         Sin_Y   : constant Float := Sin (S.Angle_Y * Rad);
         Cos_Y   : constant Float := Cos (S.Angle_Y * Rad);
         Sin_Z   : constant Float := Sin (S.Angle_Z * Rad);
         Cos_Z   : constant Float := Cos (S.Angle_Z * Rad);
         --  How far the eye is.
         Eye     : constant Float := 312.5 * Up_Video;
         Shear_X : constant Float := S.Shear_X * S.Scale_X / Float'Max (0.001, S.Scale_Y);
         Shear_Y : constant Float := S.Shear_Y * S.Scale_Y / Float'Max (0.001, S.Scale_X);
         --  The first renderer of these scripts turned the text while it stood where its shadow goes, and only then
         --  moved it back. Scripts have been made to look right with that.
         Shade_X : constant Float := Float (Shift_Of (S.Shadow_X));
         Shade_Y : constant Float := Float (Shift_Of (S.Shadow_Y));
         X, Y, Z, T, Near : Float;
      begin
         if Is_Flat (S) then
            return;
         end if;
         Spend (Long_Long_Integer (Item.Length));
         for V of Item loop
            X := V.Place.X;
            Y := V.Place.Y;
            T := X + Shear_X * (Y - (R.Baseline - R.Up));
            Y := Y + Shear_Y * (X - R.First_X);
            X := T - Origin.X + Shade_X;
            Y := Y - Origin.Y + Shade_Y;
            --  In the plane, counterclockwise with Y downwards.
            T := X * Cos_Z + Y * Sin_Z;
            Y := Y * Cos_Z - X * Sin_Z;
            X := T;
            --  Around the horizontal axis; the top moves away.
            Z := -Y * Sin_X;
            Y := Y * Cos_X;
            --  Around the vertical one.
            T := X * Cos_Y - Z * Sin_Y;
            Z := X * Sin_Y + Z * Cos_Y;
            X := T;
            Near := Float'Max (Eye / 1_000.0, Eye + Z);
            V.Place := (Origin.X - Shade_X + X * Eye / Near, Origin.Y - Shade_Y + Y * Eye / Near);
         end loop;
      end Turn;

      --  The letters of a run, and its lines under and through them.
      procedure Get_Letters (R : Run; S : Look; Main, Bars : out Outline) is
         Bold_By : Float := 0.0;
         By      : Pen;
      begin
         Main.Clear;
         Bars.Clear;
         for M in R.From .. R.To loop
            declare
               G     : Glyph renames L.Glyphs.Constant_Reference (Members (M));
               Sizes : Sets.Measures;
               Unit  : Float;
               X     : constant Float := Left_Of (R) + G.X + G.DX;
               Y     : constant Float := R.Baseline - G.DY;
               Slant : Float := 0.0;
               Mine  : Outline;

               --  From font units to the picture.
               function At_Place (P : Textrender.Fonts.Outline_Point) return Point is
                  U : constant Float := Float (P.X) * Unit;
                  V : constant Float := Float (P.Y) * Unit;
               begin
                  if G.Upright then
                     return (X + (Float (Sizes.Per_Em) * 0.88 * Unit - V) * S.Scale_X,
                             Y - (U - Float (Sizes.Per_Em) * Unit / 2.0
                                  + (G.Up - G.Down) / 2.0 / Float'Max (0.001, S.Scale_Y)) * S.Scale_Y);
                  else
                     return (X + (U + Slant * V) * S.Scale_X, Y - V * S.Scale_Y);
                  end if;
               end At_Place;

               procedure Emit (Segment : Textrender.Fonts.Outline_Segment) is
               begin
                  case Segment.Kind is
                     when Textrender.Fonts.Move_To =>
                        Move (Mine, By, At_Place (Segment.To));
                     when Textrender.Fonts.Line_To =>
                        Draw_Line (Mine, By, At_Place (Segment.To));
                     when Textrender.Fonts.Quadratic_To =>
                        Draw_Curve (Mine, By, At_Place (Segment.Control_1), At_Place (Segment.To));
                     when Textrender.Fonts.Cubic_To =>
                        Draw_Curve (Mine, By, At_Place (Segment.Control_1), At_Place (Segment.Control_2),
                               At_Place (Segment.To));
                     when Textrender.Fonts.Close_Path =>
                        Close (Mine, By);
                  end case;
               exception
                  when Constraint_Error =>
                     --  Use_Font takes that for a damaged font, which this is not.
                     raise Program_Error;
               end Emit;

               procedure Trace (Font : Textrender.Fonts.Font) is
                  Budget  : Natural := 20_000;
                  Outcome : Textrender.Fonts.Outline_Status;
               begin
                  --  What a damaged font still gives is drawn.
                  Textrender.Fonts.Glyph_Outline (Font, G.Index, Budget, Emit'Access, Outcome);
                  Close (Mine, By);
               end Trace;
            begin
               if G.Code = 16#FFFC# then
                  Mine := L.Shapes (G.Piece);
                  for V of Mine loop
                     V.Place := (V.Place.X + X, V.Place.Y + R.Baseline - R.Up);
                  end loop;
                  End_Group (Mine);
                  Main.Append (Mine);
               elsif G.Face > 0 and then not G.Is_Space then
                  Sizes := Sets.Measures_Of (Item.Fonts, G.Face);
                  Unit := Unit_Of (S, Sizes);
                  if S.Italic and then not Sets.Is_Italic (Item.Fonts, G.Face) then
                     Slant := 0.21;
                  end if;
                  Sets.Use_Font (Item.Fonts, G.Face, Trace'Access);
                  if Bold (S) and then not Sets.Is_Bold (Item.Fonts, G.Face) then
                     Bold_By := Float (Sizes.Per_Em) * Unit / 48.0;
                     declare
                        Fat : Outline;
                     begin
                        Add_Stroke (Fat, Mine, Bold_By * S.Scale_X, Bold_By * S.Scale_Y);
                        --  Apart from the letters, which may be wound the other way.
                        End_Group (Fat);
                        Bars.Append (Fat);
                     end;
                  end if;
                  End_Group (Mine);
                  Main.Append (Mine);
               end if;
               Spend (200 + 4 * Long_Long_Integer (Mine.Length));
            end;
         end loop;
         if (S.Underline or else S.Strike) and then R.To >= R.From then
            declare
               Face  : constant Sets.Face_Id :=
                 Sets.Find (Item.Fonts, Family (S), To_String (Options.Default_Font), Bold (S), S.Italic);
               Sizes : constant Sets.Measures := Sets.Measures_Of (Item.Fonts, Face);
               Unit  : constant Float := Unit_Of (S, Sizes) * S.Scale_Y;

               procedure Add_Bar (Middle, Thickness : Integer) is
                  Half : constant Float := Float'Max (0.5, Float (abs Thickness) * Unit / 2.0);
                  Y    : constant Float := R.Baseline - Float (Middle) * Unit;
               begin
                  Add_Box (Bars, R.First_X, Y - Half, R.Last_X, Y + Half);
                  End_Group (Bars);
               end Add_Bar;
            begin
               if S.Underline then
                  Add_Bar (Sizes.Underline_At - Sizes.Underline_Thickness / 2, Sizes.Underline_Thickness);
               end if;
               if S.Strike then
                  Add_Bar (Sizes.Strike_At - Sizes.Strike_Thickness / 2, Sizes.Strike_Thickness);
               end if;
            end;
         end if;
      end Get_Letters;

      --  Fill shapes into one mask, with room to blur in.
      procedure Cover
        (Item             : in out Mask;
         Part_1           : Outline;
         Part_2, Part_3   : Outline := Vertex_Vectors.Empty_Vector;
         Reach            : Natural := 0;
         Shift_X, Shift_Y : Integer := 0)
      is
         Low, High : Point;
         X0, Y0    : Float := Far;
         X1, Y1    : Float := -Far;
         Found     : Boolean;
         Points    : Long_Long_Integer := 0;
         A, B, C, D : Integer;

         procedure Reckon (P : Outline) is
         begin
            Get_Extent (P, Low, High, Found);
            if Found then
               X0 := Float'Min (X0, Low.X);
               Y0 := Float'Min (Y0, Low.Y);
               X1 := Float'Max (X1, High.X);
               Y1 := Float'Max (Y1, High.Y);
               Points := Points + Long_Long_Integer (P.Length);
            end if;
         end Reckon;
      begin
         Free (Item);
         Reckon (Part_1);
         Reckon (Part_2);
         Reckon (Part_3);
         A := Integer'Max (W.Left - Shift_X - Reach, Integer (Float'Floor (X0)) - Reach);
         B := Integer'Max (W.Top - Shift_Y - Reach, Integer (Float'Floor (Y0)) - Reach);
         C := Integer'Min (W.Right - Shift_X + Reach, Integer (Float'Ceiling (X1)) + Reach);
         D := Integer'Min (W.Bottom - Shift_Y + Reach, Integer (Float'Ceiling (Y1)) + Reach);
         if A >= C or else B >= D then
            return;
         end if;
         Spend (10 * Points + Long_Long_Integer (C - A) * Long_Long_Integer (D - B)
                * (2 + Long_Long_Integer (Reach) / 2)
                + Effort (Part_1, B, D) + Effort (Part_2, B, D) + Effort (Part_3, B, D));
         Open (Item, A, B, C, D);
         Fill (Item, Part_1, A, B, C, D, Merge => True);
         Fill (Item, Part_2, A, B, C, D, Merge => True);
         Fill (Item, Part_3, A, B, C, D, Merge => True);
      end Cover;

      function Deviation (S : Look) return Float is
        (Float'Min (60.0, Float'Max (0.0, S.Blur * Up_Video * 0.8493)));
      function Softenings (S : Look) return Natural is (Natural'Min (S.Edge_Blur, 100));

      function Reach_Of (S : Look) return Natural is
        (Natural (Float'Ceiling (3.0 * Deviation (S))) + Softenings (S));

      procedure Smooth (Item : in out Mask; S : Look) is
      begin
         Blur (Item, Deviation (S));
         for I in 1 .. Softenings (S) loop
            Soften (Item);
         end loop;
      end Smooth;

      function Has_Border (S : Look) return Boolean is
        (not S.Box and then (S.Border_X > 0.0 or else S.Border_Y > 0.0));

      function Border_X (S : Look) return Float is (Float'Min (2_000.0, S.Border_X * Borders));
      function Border_Y (S : Look) return Float is (Float'Min (2_000.0, S.Border_Y * Borders));

      type Pass is (Shadows, Outlines, Fills);

      procedure Draw_Run (R : Run; What : Pass) is
         S       : Look renames Shown.Pieces.Constant_Reference (R.Piece).Style;
         Main    : Outline;
         Bars    : Outline;
         Border  : Outline;
         M       : Mask;
         Inner   : aliased Mask;
         Dx      : constant Integer := (if What = Shadows then Shift_Of (S.Shadow_X) else 0);
         Dy      : constant Integer := (if What = Shadows then Shift_Of (S.Shadow_Y) else 0);
      begin
         if What /= Fills and then S.Box then
            return;
         end if;
         case What is
            when Shadows =>
               if S.Back.Alpha = 0 or else (S.Shadow_X = 0.0 and then S.Shadow_Y = 0.0) then
                  return;
               end if;
            when Outlines =>
               if S.Outline.Alpha = 0 or else not Has_Border (S) or else S.Karaoke = No_Outline then
                  return;
               end if;
            when Fills =>
               if S.Primary.Alpha = 0 and then S.Secondary.Alpha = 0 then
                  return;
               end if;
         end case;
         Get_Letters (R, S, Main, Bars);
         if What /= Fills and then Has_Border (S) then
            Add_Stroke (Border, Main, Border_X (S), Border_Y (S));
            Add_Stroke (Border, Bars, Border_X (S), Border_Y (S));
         end if;
         Turn (Main, R, S);
         Turn (Bars, R, S);
         Turn (Border, R, S);
         if What = Fills then
            Cover (M, Main, Bars, Reach => (if Has_Border (S) then 0 else Reach_Of (S)));
            if not Has_Border (S) and then not S.Box then
               Smooth (M, S);
            end if;
            case S.Karaoke is
               when No_Karaoke =>
                  Paint (M, W, Shown, S.Primary, Shown.Opacity);
               when Unsung | No_Outline =>
                  Paint (M, W, Shown, S.Secondary, Shown.Opacity);
               when Sweeping =>
                  Paint (M, W, Shown, S.Primary, Shown.Opacity, Later => S.Secondary,
                         Meets => Integer (Float'Max (-Far, Float'Min
                           (Far, (if Is_Flat (S) then R.First_X + S.Sung_Part * (R.Last_X - R.First_X)
                                  else Float (M.Left) + S.Sung_Part * Float (M.Wide))))));
            end case;
         else
            Cover (M, Border, Main, Bars, Reach_Of (S), Dx, Dy);
            Smooth (M, S);
            if What = Shadows then
               Paint (M, W, Shown, S.Back, Shown.Opacity, Dx, Dy);
            elsif S.Primary.Alpha < 255 or else Shown.Opacity < 1.0 then
               --  The outline is not seen through the letters.
               Cover (Inner, Main, Bars);
               Paint (M, W, Shown, S.Outline, Shown.Opacity, Without => Inner'Access);
               Free (Inner);
            else
               Paint (M, W, Shown, S.Outline, Shown.Opacity);
            end if;
         end if;
         Free (M);
      end Draw_Run;

      --  The boxes behind text, those of one colour as one shape so that they do not show where they overlap.
      procedure Draw_Boxes (What : Pass) is
         Done : array (1 .. Runs.Last_Index) of Boolean := [others => False];
      begin
         for N in Done'Range loop
            declare
               S       : Look renames Shown.Pieces.Constant_Reference (Runs (N).Piece).Style;
               Shade   : constant Colour := (if What = Shadows then S.Back else S.Outline);
               Dx      : constant Integer := (if What = Shadows then Shift_Of (S.Shadow_X) else 0);
               Dy      : constant Integer := (if What = Shadows then Shift_Of (S.Shadow_Y) else 0);
               Boxes   : Outline;
               M       : Mask;
            begin
               if S.Box and then not Done (N) then
                  for K in N .. Runs.Last_Index loop
                     declare
                        R   : Run renames Runs.Constant_Reference (K);
                        T   : Look renames Shown.Pieces.Constant_Reference (R.Piece).Style;
                        One : Outline;
                     begin
                        if T.Box and then not Done (K) and then T.Outline = S.Outline and then T.Back = S.Back
                          and then T.Shadow_X = S.Shadow_X and then T.Shadow_Y = S.Shadow_Y
                          and then T.Blur = S.Blur and then T.Edge_Blur = S.Edge_Blur
                        then
                           Done (K) := True;
                           if R.Last_X > R.First_X then
                              Add_Box (One, R.First_X - Border_X (T), R.Baseline - R.Up - Border_Y (T),
                                       R.Last_X + Border_X (T), R.Baseline + R.Down + Border_Y (T));
                              Turn (One, R, T);
                              Boxes.Append (One);
                           end if;
                        end if;
                     end;
                  end loop;
                  if Shade.Alpha > 0 and then (What = Outlines or else Dx /= 0 or else Dy /= 0) then
                     Cover (M, Boxes, Reach => Reach_Of (S), Shift_X => Dx, Shift_Y => Dy);
                     Smooth (M, S);
                     Paint (M, W, Shown, Shade, Shown.Opacity, Dx, Dy);
                     Free (M);
                  end if;
               end if;
            end;
         end loop;
      end Draw_Boxes;

   begin
      W.Right := Picture.Width;
      W.Bottom := Picture.Height;
      W.Kind := Shown.Clip;
      if Shown.Moves in Scroll_Up | Scroll_Down and then Shown.Lower > Shown.Upper then
         W.Top := To_Pixel (Shown.Upper * Up_Y, Picture.Height);
         W.Bottom := To_Pixel (Shown.Lower * Up_Y, Picture.Height);
      end if;
      if Shown.Clip /= Everywhere then
         if Length (Shown.Clip_Shape) > 0 then
            declare
               Lines      : Outline;
               Wide, High : Float;
               Unit       : constant Float := 1.0 / Float'Max (0.001, Shown.Clip_Scale);
            begin
               Read_Shape
                 (To_String (Shown.Clip_Shape), Up_X * Unit, Up_Y * Unit, 0.0, Lines, Wide, High);
               Spend (10 * Long_Long_Integer (Lines.Length)
                      + 2 * Long_Long_Integer (Picture.Width) * Long_Long_Integer (Picture.Height));
               Fill (W.Area, Lines, 0, 0, Picture.Width, Picture.Height);
               W.Has_Shape := True;
            end;
         elsif Shown.Clip = Inside then
            W.Left := To_Pixel (Shown.Clip_Left * Up_X, Picture.Width);
            W.Top := Integer'Max (W.Top, To_Pixel (Shown.Clip_Top * Up_Y, Picture.Height));
            W.Right := To_Pixel (Shown.Clip_Right * Up_X, Picture.Width);
            W.Bottom := Integer'Min (W.Bottom, To_Pixel (Shown.Clip_Bottom * Up_Y, Picture.Height));
         else
            W.Hole := (Float (To_Pixel (Shown.Clip_Left * Up_X, Picture.Width)),
                       Float (To_Pixel (Shown.Clip_Top * Up_Y, Picture.Height)),
                       Float (To_Pixel (Shown.Clip_Right * Up_X, Picture.Width)),
                       Float (To_Pixel (Shown.Clip_Bottom * Up_Y, Picture.Height)),
                       Edge => 0.0);
         end if;
      end if;
      if W.Left >= W.Right or else W.Top >= W.Bottom then
         Free (W.Area);
         return;
      end if;
      for N in 1 .. L.Lines.Last_Index loop
         declare
            Of_Line : Text_Line renames L.Lines.Constant_Reference (N);
            Sides   : Order.Levels (Of_Line.First .. Of_Line.Last);
            R       : Run;
         begin
            for I in Sides'Range loop
               Sides (I) := L.Glyphs (I).Level;
            end loop;
            for I of Order.Order_Of (Sides) loop
               declare
                  G : Glyph renames L.Glyphs.Constant_Reference (I);
               begin
                  if R.To < R.From or else R.Piece /= G.Piece then
                     if R.To >= R.From then
                        Runs.Append (R);
                     end if;
                     R := (Line     => N,
                           Piece    => G.Piece,
                           Baseline => Top + Of_Line.Baseline,
                           From     => Members.Last_Index + 1,
                           To       => Members.Last_Index,
                           others   => <>);
                     R.First_X := Left_Of (R) + G.X;
                  end if;
                  Members.Append (I);
                  R.To := Members.Last_Index;
                  R.Last_X := Left_Of (R) + G.X + G.Advance;
                  R.Up := Float'Max (R.Up, G.Up);
                  R.Down := Float'Max (R.Down, G.Down);
               end;
            end loop;
            if R.To >= R.From then
               Runs.Append (R);
            end if;
         end;
      end loop;
      for What in Pass loop
         if What /= Fills then
            Draw_Boxes (What);
         end if;
         for R of Runs loop
            Draw_Run (R, What);
         end loop;
      end loop;
      Free (W.Area);
   end Draw_Event;

   ------------------------------------------------------------------------------------------------------------

   procedure Draw_At (Index : Positive) is
      Shown     : constant Shown_Event := Styled (Index, Time);
      L         : Layout;
      Left, Top : Float;
      Anchor    : Point;
      Own       : Rectangle;
   begin
      Lay_Out (Shown, L, Turns (Shown));
      Get_Margin_Place (Shown, L, Left, Top);
      if Shown.Moves = Banner then
         Left := (if Shown.To_Right then Shown.Travelled * Up_X - L.Wide
                  else Float (Picture.Width) - Shown.Travelled * Up_X);
      elsif Shown.Moves = Scroll_Up then
         Top := (if Shown.Lower > Shown.Upper then Shown.Lower * Up_Y else Float (Picture.Height))
           - Shown.Travelled * Up_Y;
      elsif Shown.Moves = Scroll_Down then
         Top := Shown.Upper * Up_Y + Shown.Travelled * Up_Y - L.High;
      elsif Shown.Positioned then
         Left := Shown.X * Up_X
           - (case Shown.Alignment is
                 when 1 | 4 | 7 => 0.0,
                 when 2 | 5 | 8 => L.Wide / 2.0,
                 when others    => L.Wide);
         Top := Shown.Y * Up_Y
           - (case Shown.Alignment is when 1 .. 3 => L.High, when 4 .. 6 => L.High / 2.0, when others => 0.0);
      else
         Place (Index);
         Own := Item.Placed (Index);
         --  A block that has grown or shrunk since it was placed keeps the edge it stands on.
         Top := (case Shown.Alignment is
                    when 1 .. 3 => Own.Bottom - Own.Edge - L.High,
                    when 4 .. 6 => (Own.Top + Own.Bottom - L.High) / 2.0,
                    when others => Own.Top + Own.Edge);
      end if;
      Anchor :=
        (Left + (case Shown.Alignment is
                    when 1 | 4 | 7 => 0.0,
                    when 2 | 5 | 8 => L.Wide / 2.0,
                    when others    => L.Wide),
         Top + (case Shown.Alignment is when 1 .. 3 => L.High, when 4 .. 6 => L.High / 2.0, when others => 0.0));
      Draw_Event (Shown, L, Left, Top, Anchor);
   end Draw_At;

   Shown  : constant Index_Vectors.Vector := Active (Item.Script, Time);
begin
   Drawn := False;
   if Shown.Is_Empty then
      return;
   end if;
   if Item.Wide /= Picture.Width or else Item.High /= Picture.Height or else Item.Scale /= Text_Scale
     or else Item.Ready_Way.Text /= Options.Text or else Item.Ready_Way.Default_Font /= Options.Default_Font
   then
      Item.Placed.Clear;
      Item.Wide := Picture.Width;
      Item.High := Picture.Height;
      Item.Scale := Text_Scale;
   end if;
   declare
      --  By layer, then in the script's order.
      type Entry_Of is record
         Layer : Integer;
         Index : Positive;
      end record;
      function "<" (A, B : Entry_Of) return Boolean is
        (if A.Layer /= B.Layer then A.Layer < B.Layer else A.Index < B.Index);
      package Entry_Sets is new Ada.Containers.Ordered_Sets (Entry_Of);
      Entries : Entry_Sets.Set;
   begin
      for I of Shown loop
         Spend (1_000);
         Entries.Include ((Resolve (Item.Script, I, Time).Layer, I));
      end loop;
      for E of Entries loop
         Draw_At (E.Index);
      end loop;
   end;
   Drawn := True;
exception
   when Exhausted =>
      Item.Placed.Clear;
      Drawn := False;
end Draw_Script;
