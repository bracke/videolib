with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Containers.Ordered_Sets;
with Ada.Strings.Fixed;
with Videolib.Subtitles.Scripts.Markup;
with Videolib.Subtitles.Scripts.Reading;

package body Videolib.Subtitles.Scripts.Timed_XML is

   use Videolib.Subtitles.Scripts.Reading;
   use type Byte;

   --  The height of a line of a common font for letters of size 1.
   Line_Factor : constant := 1.16;

   ------------------------------------------------------------------------------------------------------------
   --  The document as a tree

   package Value_Maps is new Ada.Containers.Indefinite_Ordered_Maps (String, String);
   package Node_Lists is new Ada.Containers.Vectors (Positive, Positive);

   --  An element, or text when Name is empty.
   type Node is record
      Name     : Unbounded_String;
      Text     : Unbounded_String;
      Values   : Value_Maps.Map;
      Children : Node_Lists.Vector;
   end record;

   package Node_Vectors is new Ada.Containers.Vectors (Positive, Node);

   Max_Depth  : constant := 64;
   Max_Values : constant := 256;

   --  The most named styles that are worked out for a document; hours of subtitles need some hundred thousands.
   Max_Styling : constant := 1_000_000;

   --  The part behind a prefix.
   function Local (Name : String) return String is
     (Name (Ada.Strings.Fixed.Index (Name, ":", Ada.Strings.Backward) + 1 .. Name'Last))
     with Pre => Name'First = 1;

   function Local_Name (Name : String) return String is
      Text : constant String (1 .. Name'Length) := Name;
   begin
      return Local (Text);
   end Local_Name;

   --  Text with its character references read. A document cannot define any of its own here.
   function Decoded (Text : String) return String is
      Result : Unbounded_String;
      I      : Positive := Text'First;
      Stop   : Natural;
   begin
      while I <= Text'Last loop
         Stop := (if Text (I) = '&'
                  then Ada.Strings.Fixed.Index (Text (I .. Natural'Min (Text'Last, I + 10)), ";") else 0);
         if Stop in I + 2 .. I + 10 then
            declare
               Name : constant String := Text (I + 1 .. Stop - 1);
            begin
               Append (Result,
                       (if Name = "amp" then "&" elsif Name = "lt" then "<" elsif Name = "gt" then ">"
                        elsif Name = "quot" then """" elsif Name = "apos" then "'"
                        elsif Name'Length > 2 and then Name (Name'First .. Name'First + 1) in "#x" | "#X"
                          and then (for all C of Name (Name'First + 2 .. Name'Last) =>
                                      C in '0' .. '9' | 'a' .. 'f' | 'A' .. 'F')
                        then Encoded (Natural'Value ("16#" & Name (Name'First + 2 .. Name'Last) & "#"))
                        elsif Name'Length > 1 and then Name (Name'First) = '#'
                          and then (for all C of Name (Name'First + 1 .. Name'Last) => C in '0' .. '9')
                        then Encoded (Natural'Value (Name (Name'First + 1 .. Name'Last)))
                        else ""));
            end;
            I := Stop + 1;
         else
            Append (Result, Text (I));
            I := I + 1;
         end if;
      end loop;
      return To_String (Result);
   end Decoded;

   procedure Read_Tree (Text : String; Nodes : out Node_Vectors.Vector; Good : out Boolean) is
      Open : Node_Lists.Vector;
      I    : Positive := Text'First;
      Stop : Natural;

      procedure Add (Item : Node) is
      begin
         Nodes.Append (Item);
         if not Open.Is_Empty then
            Nodes.Reference (Open.Last_Element).Children.Append (Nodes.Last_Index);
         end if;
      end Add;

      --  The end of a tag that begins at From, whose values may have a ">".
      function End_Of_Tag (From : Positive) return Natural is
         Quote : Character := ' ';
      begin
         for K in From .. Text'Last loop
            if Quote /= ' ' then
               Quote := (if Text (K) = Quote then ' ' else Quote);
            elsif Text (K) in '"' | ''' then
               Quote := Text (K);
            elsif Text (K) = '>' then
               return K;
            end if;
         end loop;
         return 0;
      end End_Of_Tag;

      procedure Read_Element (Inside : String) is
         Item  : Node;
         K     : Positive := Inside'First;
         First : Positive;
         Quote : Natural;
         Empty : constant Boolean := Inside (Inside'Last) = '/';

         function Is_Space (C : Character) return Boolean is (C in ' ' | ASCII.HT | ASCII.LF | ASCII.CR);
      begin
         while K <= Inside'Last and then not Is_Space (Inside (K)) and then Inside (K) /= '/' loop
            K := K + 1;
         end loop;
         Item.Name := To_Unbounded_String (Local_Name (Inside (Inside'First .. K - 1)));
         loop
            while K <= Inside'Last and then Is_Space (Inside (K)) loop
               K := K + 1;
            end loop;
            First := K;
            while K <= Inside'Last and then Inside (K) /= '=' and then not Is_Space (Inside (K)) loop
               K := K + 1;
            end loop;
            exit when K >= Inside'Last or else Inside (K) /= '=' or else Inside (K + 1) not in '"' | ''';
            Quote := (if K + 2 > Inside'Last then 0
                      else Ada.Strings.Fixed.Index (Inside (K + 2 .. Inside'Last), [Inside (K + 1)]));
            exit when Quote = 0;
            if Natural (Item.Values.Length) < Max_Values and then Local_Name (Inside (First .. K - 1)) /= "" then
               Item.Values.Include (Local_Name (Inside (First .. K - 1)), Decoded (Inside (K + 2 .. Quote - 1)));
            end if;
            K := Quote + 1;
         end loop;
         Add (Item);
         if not Empty then
            Open.Append (Nodes.Last_Index);
         end if;
      end Read_Element;
   begin
      Good := False;
      Nodes.Clear;
      while I <= Text'Last loop
         if Text (I) /= '<' then
            Stop := Ada.Strings.Fixed.Index (Text (I .. Text'Last), "<");
            Stop := (if Stop = 0 then Text'Last + 1 else Stop);
            if not Open.Is_Empty then
               Add ((Text => To_Unbounded_String (Decoded (Text (I .. Stop - 1))), others => <>));
            end if;
            I := Stop;
         elsif Starts (Text (I .. Text'Last), "<!--") then
            Stop := Ada.Strings.Fixed.Index (Text (I .. Text'Last), "-->");
            exit when Stop = 0;
            I := Stop + 3;
         elsif Starts (Text (I .. Text'Last), "<![CDATA[") then
            Stop := Ada.Strings.Fixed.Index (Text (I .. Text'Last), "]]>");
            exit when Stop = 0;
            if not Open.Is_Empty then
               Add ((Text => To_Unbounded_String (Text (I + 9 .. Stop - 1)), others => <>));
            end if;
            I := Stop + 3;
         else
            Stop := End_Of_Tag (I);
            exit when Stop <= I + 1;
            if Text (I + 1) in '?' | '!' then
               null;
            elsif Text (I + 1) = '/' then
               exit when Open.Is_Empty;
               Open.Delete_Last;
               if Open.Is_Empty then
                  Good := True;
                  exit;
               end if;
            else
               exit when Natural (Open.Length) >= Max_Depth;
               Read_Element (Text (I + 1 .. Stop - 1));
               if Open.Is_Empty then
                  Good := True;
                  exit;
               end if;
            end if;
            I := Stop + 1;
         end if;
      end loop;
      Good := Good and then not Nodes.Is_Empty and then To_String (Nodes (1).Name) = "tt";
   end Read_Tree;

   function Value (Item : Node; Name : String) return String is
     (if Item.Values.Contains (Name) then Item.Values (Name) else "");

   ------------------------------------------------------------------------------------------------------------

   package Index_Maps is new Ada.Containers.Indefinite_Ordered_Maps (String, Positive);
   package Tick_Sets is new Ada.Containers.Ordered_Sets (Tick);

   --  Styles worked out for an element.
   type Computed is record
      --  Inherited.
      Letters       : Markup.Simple_Look;
      Align         : Unbounded_String := To_Unbounded_String ("start");
      Leftward      : Boolean := False;
      Hidden        : Boolean := False;
      No_Wrap       : Boolean := False;
      --  The element's own.
      Ground        : Colour := (0, 0, 0, 0);
      Opacity       : Float := 1.0;
      Shown         : Boolean := True;
      Down          : Unbounded_String := To_Unbounded_String ("before");
      Left, Top     : Float := 0.0;
      Wide, High    : Float := 0.0;
      Always        : Boolean := True;
      Small         : Boolean := False;
   end record;

   --  A paragraph: its element, those around it, and its time.
   type Paragraph is record
      Item          : Positive := 1;
      Path          : Node_Lists.Vector;
      Region        : Natural := 0;
      Start, Finish : Tick := 0;
      Sequence      : Positive := 1;
   end record;

   function Sooner (Left, Right : Paragraph) return Boolean is
     (Left.Start < Right.Start or else (Left.Start = Right.Start and then Left.Sequence < Right.Sequence));

   package Paragraph_Vectors is new Ada.Containers.Vectors (Positive, Paragraph);
   package Paragraph_Sorting is new Paragraph_Vectors.Generic_Sorting (Sooner);

   procedure Parse_Document
     (B : in out Builder; Text : String; From, To : Tick; Status : in out Status_Code)
   is
      Nodes      : Node_Vectors.Vector;
      Good       : Boolean;
      Styles     : Index_Maps.Map;
      Regions    : Index_Maps.Map;
      Paragraphs : Paragraph_Vectors.Vector;
      --  Times in the document at which something changes.
      Changes    : Tick_Sets.Set;
      Rate       : Float := 30.0;
      Tick_Rate  : Float := 1.0;
      Columns    : Float := 32.0;
      Rows       : Float := 15.0;
      Body_Node  : Natural := 0;
      --  The named styles worked out so far.
      Styling    : Natural_64 := 0;

      ---------------------------------------------------------------------------------------------------------
      --  Times

      --  "12:34:56.7", "12:34:56:12", or a number with h, m, s, ms, f or t.
      procedure Read_Time (Text : String; Result : out Tick; Known : out Boolean) is
         Word   : constant String := Trimmed (Text);
         Next   : Positive := Word'First;
         Number : Float;
         Colons : constant Natural := Ada.Strings.Fixed.Count (Word, ":");
         Last   : constant Natural := Ada.Strings.Fixed.Index (Word, ":", Ada.Strings.Backward);
      begin
         Result := 0;
         Known := False;
         if Word = "" then
            return;
         elsif Colons = 2 then
            Get_Time (Word, Result, Known);
         elsif Colons = 3 then
            Get_Time (Word (Word'First .. Last - 1), Result, Known);
            Result := Result + Tick (1.0E9 * Float'Min (Reading.Number (Word (Last + 1 .. Word'Last)) / Rate, 10.0));
         else
            declare
               --  Whole numbers of ticks can be larger than a Float holds exactly.
               Whole : Tick := 0;
               Unit  : Long_Float;
               Part  : Float := 0.0;
            begin
               while Next <= Word'Last and then Word (Next) in '0' .. '9' and then Whole < 2 ** 56 loop
                  Whole := Whole * 10 + Tick (Character'Pos (Word (Next)) - 48);
                  Next := Next + 1;
               end loop;
               if Next = Word'First then
                  return;
               end if;
               if Next <= Word'Last and then Word (Next) = '.' then
                  Get_Number (Word, Next, Number, Known);
                  Part := (if Known then Number else 0.0);
               end if;
               declare
                  Metric : constant String := Word (Next .. Word'Last);
               begin
                  Unit := (if Metric = "h" then 3.6E12 elsif Metric = "m" then 6.0E10 elsif Metric = "s" then 1.0E9
                           elsif Metric = "ms" then 1.0E6 elsif Metric = "f" then 1.0E9 / Long_Float (Rate)
                           elsif Metric = "t" then 1.0E9 / Long_Float (Tick_Rate) else 0.0);
               end;
               Known := Unit > 0.0 and then Long_Float (Whole) * Unit < 1.0E18;
               if Known then
                  Result := Tick ((Long_Float (Whole) + Long_Float (Part)) * Unit);
               end if;
            end;
         end if;
      end Read_Time;

      --  The time of an element inside First .. Last. Previous is where the one before it ended.
      procedure Get_Span
        (Item : Node; In_Sequence : Boolean; First, Last, Previous : Tick; Start, Finish : out Tick)
      is
         Base  : constant Tick := (if In_Sequence then Previous else First);
         T     : Tick;
         Known : Boolean;

         --  Elements inside each other can add up to more than there is.
         function Later (Time, Length : Tick) return Tick is
           (if Time > 0 and then Length > Tick'Last - Time then Tick'Last else Time + Length);
      begin
         Read_Time (Value (Item, "begin"), T, Known);
         Start := Tick'Min (Last, (if Known then Later (Base, T) else Base));
         Finish := Last;
         Read_Time (Value (Item, "end"), T, Known);
         if Known then
            Finish := Tick'Min (Finish, Later (Base, T));
         end if;
         Read_Time (Value (Item, "dur"), T, Known);
         if Known then
            Finish := Tick'Min (Finish, Later (Start, T));
         end if;
         Finish := Tick'Max (Start, Finish);
      end Get_Span;

      ---------------------------------------------------------------------------------------------------------
      --  Styles

      --  A length: px, %, c, em, rh, rw. Whole is what 100 % is, and Cell the size of a cell in this direction.
      function To_Length (Text : String; Whole, Cell, Em : Float) return Float is
         Next   : Positive := Text'First;
         Number : Float;
         Known  : Boolean;
      begin
         Get_Number (Text, Next, Number, Known);
         if not Known then
            return 0.0;
         end if;
         declare
            Unit : constant String := Trimmed (Text (Next .. Text'Last));
         begin
            return (if Unit = "%" then Number / 100.0 * Whole elsif Unit = "c" then Number * Cell
                    elsif Unit = "em" then Number * Em
                    elsif Unit in "rh" | "vh" then Number / 100.0 * Float (B.Result.High)
                    elsif Unit in "rw" | "vw" then Number / 100.0 * Float (B.Result.Wide)
                    else Number);
         end;
      end To_Length;

      --  A word of a value, counted from 1; "" for one that is not there.
      function Word_Of (Text : String; Number : Positive) return String is
         First : Positive := Text'First;
         Stop  : Natural;
         Left  : Natural := Number;
      begin
         loop
            while First <= Text'Last and then Text (First) in ' ' | ASCII.LF | ASCII.HT | ASCII.CR loop
               First := First + 1;
            end loop;
            exit when First > Text'Last;
            Stop := First;
            while Stop <= Text'Last and then Text (Stop) not in ' ' | ASCII.LF | ASCII.HT | ASCII.CR loop
               Stop := Stop + 1;
            end loop;
            Left := Left - 1;
            if Left = 0 then
               return Text (First .. Stop - 1);
            end if;
            First := Stop;
         end loop;
         return "";
      end Word_Of;

      function Canvas_X return Float is (Float (B.Result.Wide));
      function Canvas_Y return Float is (Float (B.Result.High));

      procedure Set_Style (Item : Node; Now : in out Computed; Parent_Size : Float) is
         Found : Boolean;
         Name  : Unbounded_String;

         function Given (Key : String) return Boolean is
         begin
            Name := To_Unbounded_String (Trimmed (Value (Item, Key)));
            return Length (Name) > 0 and then Name /= "inherit";
         end Given;

         function Word return String is (To_String (Name));
      begin
         if Given ("color") then
            Markup.Read_Colour (Word, Now.Letters.Fore, Found);
         end if;
         if Given ("backgroundColor") then
            Markup.Read_Colour (Word, Now.Ground, Found);
         end if;
         if Given ("fontFamily") then
            declare
               Comma : constant Natural := Ada.Strings.Fixed.Index (Word, ",");
               Font  : constant String := Trimmed (Word (1 .. (if Comma = 0 then Word'Last else Comma - 1)));
            begin
               Now.Letters.Font := To_Unbounded_String
                 (if Font in "default" | "sansSerif" | "proportionalSansSerif" then "sans-serif"
                  elsif Font in "monospaceSansSerif" | "monospace" | "monospaceSerif" then "monospace"
                  elsif Font in "serif" | "proportionalSerif" then "serif"
                  elsif Font'Length > 2 and then Font (Font'First) in '"' | '''
                  then Font (Font'First + 1 .. Font'Last - 1) else Font);
            end;
         end if;
         if Given ("fontSize") then
            declare
               --  With two lengths the second is the height.
               One   : constant String := (if Word_Of (Word, 2) = "" then Word_Of (Word, 1) else Word_Of (Word, 2));
               Size  : constant Float := To_Length (One, Parent_Size, Canvas_Y / Rows, Parent_Size);
            begin
               if Size > 0.0 then
                  Now.Letters.Size := Float'Min (Size, Canvas_Y);
               end if;
            end;
         end if;
         if Given ("fontStyle") then
            Now.Letters.Italic := Word in "italic" | "oblique";
         end if;
         if Given ("fontWeight") then
            Now.Letters.Bold := Word = "bold";
         end if;
         if Given ("textDecoration") then
            for I in 1 .. 4 loop
               declare
                  One : constant String := Word_Of (Word, I);
               begin
                  if One = "none" then
                     Now.Letters.Underline := False;
                     Now.Letters.Strike := False;
                  elsif One in "underline" | "noUnderline" then
                     Now.Letters.Underline := One = "underline";
                  elsif One in "lineThrough" | "noLineThrough" then
                     Now.Letters.Strike := One = "lineThrough";
                  end if;
               end;
            end loop;
         end if;
         if Given ("textOutline") then
            declare
               First : constant String := Word_Of (Word, 1);
               Shade : Colour := Now.Letters.Fore;
            begin
               Markup.Read_Colour (First, Shade, Found);
               Now.Letters.Edge := Shade;
               Now.Letters.Edge_Width :=
                 (if First = "none" then 0.0
                  else To_Length ((if Found then Word_Of (Word, 2) else First), Now.Letters.Size, Canvas_Y / Rows,
                                  Now.Letters.Size));
            end;
         end if;
         if Given ("textAlign") then
            Now.Align := Name;
         end if;
         if Given ("direction") then
            Now.Leftward := Word = "rtl";
         end if;
         if Given ("visibility") then
            Now.Hidden := Word = "hidden";
         end if;
         if Given ("wrapOption") then
            Now.No_Wrap := Word = "noWrap";
         end if;
         if Given ("opacity") then
            Now.Opacity := Float'Max (0.0, Float'Min (1.0, Number (Word, 1.0)));
         end if;
         if Given ("display") then
            Now.Shown := Word /= "none";
         end if;
         if Given ("displayAlign") then
            Now.Down := Name;
         end if;
         if Given ("showBackground") then
            Now.Always := Word /= "whenActive";
         end if;
         if Given ("ruby") then
            Now.Small := Word in "text" | "textContainer";
         end if;
         if Given ("extent") and then Word_Of (Word, 2) /= "" then
            Now.Wide := To_Length (Word_Of (Word, 1), Canvas_X, Canvas_X / Columns, 0.0);
            Now.High := To_Length (Word_Of (Word, 2), Canvas_Y, Canvas_Y / Rows, 0.0);
         end if;
         if Given ("origin") and then Word_Of (Word, 2) /= "" then
            Now.Left := To_Length (Word_Of (Word, 1), Canvas_X, Canvas_X / Columns, 0.0);
            Now.Top := To_Length (Word_Of (Word, 2), Canvas_Y, Canvas_Y / Rows, 0.0);
         end if;
         if Given ("position") then
            --  As background-position of CSS: a share of what the area leaves free, or an edge.
            declare
               function Along (One : String; Free, Whole, Cell : Float) return Float is
                 (if One in "left" | "top" then 0.0 elsif One in "right" | "bottom" then Free
                  elsif One in "center" | "" then Free / 2.0
                  elsif One (One'Last) = '%' then Number (One) / 100.0 * Free
                  else To_Length (One, Whole, Cell, 0.0));

               Swapped : constant Boolean := Word_Of (Word, 1) in "top" | "bottom";
            begin
               Now.Left := Along (Word_Of (Word, (if Swapped then 2 else 1)), Canvas_X - Now.Wide, Canvas_X,
                                  Canvas_X / Columns);
               Now.Top := Along (Word_Of (Word, (if Swapped then 1 else 2)), Canvas_Y - Now.High, Canvas_Y,
                                 Canvas_Y / Rows);
            end;
         end if;
      end Set_Style;

      --  The styles that an element names, each with those it names itself. Styles can name each other, and themselves,
      --  so often that this would not end: a document that needs too many is refused.
      procedure Set_Named (Item : Node; Now : in out Computed; Parent_Size : Float; Depth : Natural) is
      begin
         if Status /= Ok or else Depth >= 8 or else not Item.Values.Contains ("style") then
            return;
         end if;
         declare
            Names : constant String := Value (Item, "style");
            I     : Positive := 1;
         begin
            while Status = Ok and then I <= 64 and then Word_Of (Names, I) /= "" loop
               --  Long lists take longer to look through.
               Styling := Styling + 1 + Names'Length / 128;
               if Styling > Max_Styling then
                  Status := Over_Limit;
                  return;
               end if;
               if Styles.Contains (Word_Of (Names, I)) then
                  Set_Named (Nodes (Styles (Word_Of (Names, I))), Now, Parent_Size, Depth + 1);
                  Set_Style (Nodes (Styles (Word_Of (Names, I))), Now, Parent_Size);
               end if;
               I := I + 1;
            end loop;
         end;
      end Set_Named;

      --  An element's styles at a time; Around are those of the one around it, and First .. Last its time.
      function Styled_At (Index : Positive; Around : Computed; First, Last, Time : Tick) return Computed is
         Item : constant Node := Nodes (Index);
         Now  : Computed := Around;
         Start, Finish : Tick;
      begin
         Now.Ground := (0, 0, 0, 0);
         Now.Opacity := 1.0;
         Now.Shown := True;
         Now.Small := False;
         Set_Named (Item, Now, Around.Letters.Size, 0);
         for C of Item.Children loop
            if To_String (Nodes (C).Name) = "style" then
               Set_Named (Nodes (C), Now, Around.Letters.Size, 0);
               Set_Style (Nodes (C), Now, Around.Letters.Size);
            end if;
         end loop;
         Set_Style (Item, Now, Around.Letters.Size);
         for C of Item.Children loop
            if To_String (Nodes (C).Name) = "set" then
               Get_Span (Nodes (C), False, First, Last, First, Start, Finish);
               if Time >= Start and then Time < Finish then
                  Set_Style (Nodes (C), Now, Around.Letters.Size);
               end if;
            end if;
         end loop;
         if Now.Small then
            Now.Letters.Size := Around.Letters.Size / 2.0;
         end if;
         --  What is behind an element is behind the text in it; its opacity is that of all in it.
         if Now.Ground.Alpha > 0 then
            Now.Letters.Back := Now.Ground;
         end if;
         if Now.Opacity < 1.0 then
            Now.Letters.Fore.Alpha := Byte (Float (Now.Letters.Fore.Alpha) * Now.Opacity);
            Now.Letters.Back.Alpha := Byte (Float (Now.Letters.Back.Alpha) * Now.Opacity);
            Now.Letters.Edge.Alpha := Byte (Float (Now.Letters.Edge.Alpha) * Now.Opacity);
         end if;
         return Now;
      end Styled_At;

      ---------------------------------------------------------------------------------------------------------
      --  Finding what there is

      procedure Find_Definitions (Index : Positive) is
         Item : constant Node := Nodes (Index);
         Name : constant String := To_String (Item.Name);
      begin
         if Name = "style" and then Value (Item, "id") /= "" then
            Styles.Include (Value (Item, "id"), Index);
         elsif Name = "region" and then Value (Item, "id") /= "" then
            Regions.Include (Value (Item, "id"), Index);
         elsif Name = "body" then
            Body_Node := Index;
            return;
         end if;
         for C of Item.Children loop
            Find_Definitions (C);
         end loop;
      end Find_Definitions;

      --  Note when something in a paragraph changes.
      procedure Note_Changes (Index : Positive; First, Last : Tick) is
         Item     : constant Node := Nodes (Index);
         Previous : Tick := First;
         Start, Finish : Tick;
      begin
         for C of Item.Children loop
            if To_String (Nodes (C).Name) in "span" | "set" | "br" then
               Get_Span (Nodes (C), Value (Item, "timeContainer") = "seq", First, Last, Previous, Start, Finish);
               Changes.Include (Start);
               Changes.Include (Finish);
               if To_String (Nodes (C).Name) = "span" then
                  Note_Changes (C, Start, Finish);
               end if;
               Previous := Finish;
            end if;
         end loop;
      end Note_Changes;

      procedure Find_Paragraphs (Index : Positive; Path : Node_Lists.Vector; Region : Natural; First, Last : Tick) is
         Item     : constant Node := Nodes (Index);
         Within   : Node_Lists.Vector := Path;
         Own      : Natural := Region;
         Previous : Tick := First;
         Start, Finish : Tick;
      begin
         if Regions.Contains (Value (Item, "region")) then
            Own := Regions (Value (Item, "region"));
         end if;
         if To_String (Item.Name) = "p" then
            if Own = 0 then
               --  Some programs name the region at the text inside.
               for C of Item.Children loop
                  if Regions.Contains (Value (Nodes (C), "region")) then
                     Own := Regions (Value (Nodes (C), "region"));
                     exit;
                  end if;
               end loop;
            end if;
            if Last > First then
               Paragraphs.Append
                 (Paragraph'(Item => Index, Path => Path, Region => Own, Start => First, Finish => Last,
                             Sequence => Natural (Paragraphs.Length) + 1));
               Changes.Include (First);
               Changes.Include (Last);
               Note_Changes (Index, First, Last);
            end if;
            return;
         end if;
         Within.Append (Index);
         for C of Item.Children loop
            if To_String (Nodes (C).Name) in "div" | "p" then
               Get_Span (Nodes (C), Value (Item, "timeContainer") = "seq", First, Last, Previous, Start, Finish);
               Find_Paragraphs (C, Within, Own, Start, Finish);
               Previous := Finish;
            end if;
         end loop;
      end Find_Paragraphs;

      ---------------------------------------------------------------------------------------------------------
      --  Text

      --  Put the text of an element, white space made one space where it is not to be kept.
      procedure Put_Content
        (Index       : Positive;
         Now         : Computed;
         First, Last : Tick;
         Time        : Tick;
         Keep        : Boolean;
         At_Start    : in out Boolean;
         Tokens      : in out Token_Vectors.Vector)
      is
         Item     : constant Node := Nodes (Index);
         Own_Keep : constant Boolean :=
           (if Value (Item, "space") = "preserve" then True elsif Value (Item, "space") = "default" then False
            else Keep);
         Previous : Tick := First;
         Start, Finish : Tick;

         procedure Put (Text : String) is
            Result : Unbounded_String;
            Shown  : Markup.Simple_Look := Now.Letters;
         begin
            for C of Text loop
               if Own_Keep then
                  Append (Result, C);
                  At_Start := C = ASCII.LF;
               elsif C in ' ' | ASCII.HT | ASCII.LF | ASCII.CR then
                  if not At_Start then
                     Append (Result, ' ');
                     At_Start := True;
                  end if;
               else
                  Append (Result, C);
                  At_Start := False;
               end if;
            end loop;
            if Length (Result) > 0 then
               Shown.Size := Shown.Size * Line_Factor;
               if Now.Hidden then
                  Shown.Fore.Alpha := 0;
                  Shown.Back.Alpha := 0;
                  Shown.Edge.Alpha := 0;
               end if;
               Markup.Emit (Shown, Tokens);
               Markup.Append_Lines (To_String (Result), Tokens);
            end if;
         end Put;
      begin
         if not Now.Shown then
            return;
         end if;
         for C of Item.Children loop
            declare
               Name : constant String := To_String (Nodes (C).Name);
            begin
               if Name = "" then
                  Put (To_String (Nodes (C).Text));
               elsif Name = "br" then
                  Tokens.Append (Token'(Kind => Hard_Break, others => <>));
                  At_Start := True;
               elsif Name = "span" then
                  Get_Span (Nodes (C), Value (Item, "timeContainer") = "seq", First, Last, Previous, Start, Finish);
                  if Time >= Start and then Time < Finish and then Value (Nodes (C), "ruby") /= "delimiter" then
                     Put_Content (C, Styled_At (C, Now, Start, Finish, Time), Start, Finish, Time, Own_Keep, At_Start,
                                  Tokens);
                  end if;
                  Previous := Finish;
               end if;
            end;
         end loop;
      end Put_Content;

      --  An event for the paragraphs of one region with one alignment.
      type Area is record
         Region : Natural := 0;
         Across : Positive := 1;
         Place  : Computed;
         Item   : Event;
      end record;

      package Area_Vectors is new Ada.Containers.Vectors (Positive, Area);

      Initial : Computed;

      procedure Show (Current : Paragraph_Vectors.Vector; Start, Finish : Tick) is
         Areas : Area_Vectors.Vector;
      begin
         for P of Current loop
            declare
               Place  : Computed := Initial;
               Now    : Computed;
               Tokens : Token_Vectors.Vector;
               Before : Boolean := True;
               Across : Positive;
               Index  : Natural := 0;
            begin
               if P.Region > 0 then
                  Place := Styled_At (P.Region, Initial, 0, Tick'Last, Start);
               end if;
               Now := Place;
               Now.Letters.Back := (0, 0, 0, 0);
               for A of P.Path loop
                  Now := Styled_At (A, Now, 0, Tick'Last, Start);
                  exit when not Now.Shown;
               end loop;
               if Now.Shown and then Place.Shown then
                  Now := Styled_At (P.Item, Now, P.Start, P.Finish, Start);
                  Put_Content (P.Item, Now, P.Start, P.Finish, Start,
                               Value (Nodes (1), "space") = "preserve"
                               or else (for some A of P.Path => Value (Nodes (A), "space") = "preserve"),
                               Before, Tokens);
               end if;
               if (for some T of Tokens => T.Kind = Text_Token) then
                  Across := (if Now.Align = "center" then 2
                             elsif Now.Align = "left" or else (Now.Align = "start" and then not Now.Leftward)
                               or else (Now.Align = "end" and then Now.Leftward) then 1
                             elsif Now.Align = "right" or else Now.Align = "end" or else Now.Align = "start" then 3
                             else 1);
                  for I in 1 .. Natural (Areas.Length) loop
                     if Areas (I).Region = P.Region and then Areas (I).Across = Across then
                        Index := I;
                     end if;
                  end loop;
                  if Index = 0 then
                     Areas.Append
                       (Area'(Region => P.Region, Across => Across, Place => Place,
                              Item   => (Start => Start, Finish => Finish, others => <>)));
                     Index := Areas.Last_Index;
                     declare
                        A      : Area renames Areas.Reference (Index);
                        Row    : constant Natural :=
                          (if Place.Down = "after" then 0
                           elsif Place.Down = "center" or else Place.Down = "justify" then 1 else 2);
                        Width  : constant Float := (if Place.Wide > 0.0 then Place.Wide else Canvas_X - Place.Left);
                        Height : constant Float := (if Place.High > 0.0 then Place.High else Canvas_Y - Place.Top);
                     begin
                        A.Item.Left := Place.Left;
                        A.Item.Right := Canvas_X - Place.Left - Width;
                        A.Item.Tokens.Append (Tag (Tag_Alignment, Float (Across + 3 * Row)));
                        A.Item.Tokens.Append
                          (Tag (Tag_Position,
                                Place.Left + (case Across is when 1 => 0.0, when 2 => Width / 2.0,
                                                             when others => Width),
                                Place.Top + (case Row is when 2 => 0.0, when 1 => Height / 2.0,
                                                         when others => Height)));
                        if Now.No_Wrap then
                           A.Item.Tokens.Append (Tag (Tag_Wrap, Float (Wrapping'Pos (No_Wrapping))));
                        end if;
                        A.Item.Layer := 1;
                        if Place.Ground.Alpha > 0 then
                           --  The region itself.
                           declare
                              Ground : Event := (Start => Start, Finish => Finish, others => <>);

                              function Image (Number : Float) return String is
                                (Trimmed (Integer'Image (Integer (Number))));
                           begin
                              Ground.Tokens.Append (Tag (Tag_Alignment, 7.0));
                              Ground.Tokens.Append (Tag (Tag_Position, Place.Left, Place.Top));
                              Ground.Tokens.Append (Tag (Tag_Border, 0.0));
                              Ground.Tokens.Append (Tag (Tag_Colour_1, Place.Ground));
                              Ground.Tokens.Append (Tag (Tag_Alpha_1, Float (Place.Ground.Alpha)));
                              Ground.Tokens.Append (Tag (Tag_Drawing, 1.0));
                              Ground.Tokens.Append
                                (Words_Of ("m 0 0 l " & Image (Width) & " 0 " & Image (Width) & " " & Image (Height)
                                           & " 0 " & Image (Height)));
                              Add (B, Ground, Status);
                           end;
                        end if;
                     end;
                  else
                     Areas.Reference (Index).Item.Tokens.Append (Token'(Kind => Hard_Break, others => <>));
                  end if;
                  for T of Tokens loop
                     Areas.Reference (Index).Item.Tokens.Append (T);
                  end loop;
               end if;
            end;
         end loop;
         for A of Areas loop
            Add (B, A.Item, Status);
         end loop;
      end Show;

      procedure Read_Head_Values is
         Root   : constant Node := Nodes (1);
         Extent : constant String := Value (Root, "extent");
      begin
         if B.Result.Styles.Is_Empty then
            declare
               Wide : constant Float := Number (Word_Of (Extent, 1));
               High : constant Float := Number (Word_Of (Extent, 2));
               Sized : constant Boolean := Wide in 1.0 .. 65_535.0 and then High in 1.0 .. 65_535.0
                 and then Ada.Strings.Fixed.Index (Extent, "px") > 0;
            begin
               Markup.Prepare (B, (if Sized then Positive (Wide) else 1_280), (if Sized then Positive (High) else 720),
                               (Font => To_Unbounded_String ("sans-serif"), others => <>));
            end;
            B.Result.Lang := To_Unbounded_String (Value (Root, "lang"));
         end if;
         Rate := Float'Max (1.0, Number (Value (Root, "frameRate"), 30.0));
         declare
            Factor : constant String := Value (Root, "frameRateMultiplier");
            Above  : constant Float := Number (Word_Of (Factor, 1), 1.0);
            Below  : constant Float := Number (Word_Of (Factor, 2), 1.0);
         begin
            if Above > 0.0 and then Below > 0.0 then
               Rate := Rate * Above / Below;
            end if;
         end;
         Tick_Rate := Number (Value (Root, "tickRate"));
         if Tick_Rate <= 0.0 then
            Tick_Rate := (if Value (Root, "frameRate") = "" then 1.0
                          else Rate * Float'Max (1.0, Number (Value (Root, "subFrameRate"), 1.0)));
         elsif Value (Root, "tickRate")'Length > 6 then
            --  The common 10000000.
            Tick_Rate := Float (Natural'Value (Trimmed (Value (Root, "tickRate"))));
         end if;
         Columns := Float'Max (1.0, Number (Word_Of (Value (Root, "cellResolution"), 1), 32.0));
         Rows := Float'Max (1.0, Number (Word_Of (Value (Root, "cellResolution"), 2), 15.0));
         Initial.Letters := (Size => Canvas_Y / Rows, Font => To_Unbounded_String ("sans-serif"), others => <>);
      end Read_Head_Values;

      Start, Finish : Tick;
      Current       : Paragraph_Vectors.Vector;
      Next          : Positive := 1;
   begin
      B.Number := B.Number + 1;
      Read_Tree (Text, Nodes, Good);
      if not Good then
         Damage (B, "not a TTML document", Status);
         --  A file that is none is refused whatever the policy.
         if From = 0 and then To = Tick'Last then
            Status := Malformed;
         end if;
         return;
      end if;
      if Value (Nodes (1), "tickRate")'Length > 9
        or else (for some C of Value (Nodes (1), "tickRate") => C not in '0' .. '9')
      then
         Nodes.Reference (1).Values.Exclude ("tickRate");
      end if;
      Read_Head_Values;
      Find_Definitions (1);
      if Regions.Is_Empty then
         --  Without any layout the text goes where subtitles are, as players have it.
         Initial.Down := To_Unbounded_String ("after");
         Initial.Align := To_Unbounded_String ("center");
         Initial.Left := 0.1 * Canvas_X;
         Initial.Top := 0.1 * Canvas_Y;
         Initial.Wide := 0.8 * Canvas_X;
         Initial.High := 0.8 * Canvas_Y;
      end if;
      if Body_Node = 0 then
         return;
      end if;
      Get_Span (Nodes (Body_Node), False, 0, To, 0, Start, Finish);
      Find_Paragraphs (Body_Node, Node_Lists.Empty_Vector, 0, Start, Finish);
      if Natural (Paragraphs.Length) > B.Bounds.Max_Cues then
         Status := Over_Limit;
         return;
      end if;
      Paragraph_Sorting.Sort (Paragraphs);
      --  Between two changes everything stays as it is.
      declare
         Begun : Tick := From;
         Known : Boolean := False;
      begin
         for T of Changes loop
            if Known and then Status = Ok and then Tick'Min (T, To) > Tick'Max (Begun, From) then
               while Next <= Natural (Paragraphs.Length) and then Paragraphs (Next).Start <= Begun loop
                  Current.Append (Paragraphs (Next));
                  Next := Next + 1;
               end loop;
               for I in reverse 1 .. Natural (Current.Length) loop
                  if Current (I).Finish <= Begun then
                     Current.Delete (I);
                  end if;
               end loop;
               if Natural (Current.Length) > 1_000 then
                  Status := Over_Limit;
               elsif not Current.Is_Empty then
                  Show (Current, Tick'Max (Begun, From), Tick'Min (T, To));
               end if;
            end if;
            Begun := T;
            Known := True;
         end loop;
      end;
   end Parse_Document;

end Videolib.Subtitles.Scripts.Timed_XML;
