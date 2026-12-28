with Ada.Strings.Fixed;
with Videolib.Subtitles.Scripts.Reading;

package body Videolib.Subtitles.Scripts.Substation is

   use Videolib.Subtitles.Scripts.Reading;
   use type Byte;

   package Diag renames Videolib.Diagnostics;

   Max_Styles : constant := 10_000;

   function Plain_Style (Name : String; Size : Float) return Style is
     (Name      => To_Unbounded_String (Name),
      Shown     => (Font     => To_Unbounded_String ("sans-serif"),
                    Size     => Size,
                    Border_X => Size / 18.0,
                    Border_Y => Size / 18.0,
                    others   => <>),
      Alignment => 2,
      By_Letters => False,
      Left      => Size / 2.0,
      Right     => Size / 2.0,
      Vertical  => Size / 2.0);

   --  "&HAABBGGRR&", "0x…" or a decimal number.
   function Colour_Bits (Text : String) return Long_Long_Integer is
      I     : Positive := Text'First;
      Base  : Long_Long_Integer := 10;
      Value : Long_Long_Integer := 0;
      Minus : Boolean := False;
      Digit : Long_Long_Integer;
   begin
      while I <= Text'Last and then Text (I) in ' ' | '&' | ASCII.HT loop
         I := I + 1;
      end loop;
      if I <= Text'Last and then Text (I) in 'H' | 'h' then
         Base := 16;
         I := I + 1;
      elsif I < Text'Last and then Text (I) = '0' and then Text (I + 1) in 'x' | 'X' then
         Base := 16;
         I := I + 2;
      elsif I <= Text'Last and then Text (I) = '-' then
         Minus := True;
         I := I + 1;
      end if;
      while I <= Text'Last loop
         Digit := (case Text (I) is
                      when '0' .. '9' => Character'Pos (Text (I)) - 48,
                      when 'a' .. 'f' => Character'Pos (Text (I)) - 87,
                      when 'A' .. 'F' => Character'Pos (Text (I)) - 55,
                      when others     => 16);
         exit when Digit >= Base;
         Value := (Value * Base + Digit) mod 2 ** 40;
         I := I + 1;
      end loop;
      return (if Minus then (-Value) mod 2 ** 32 else Value mod 2 ** 32);
   end Colour_Bits;

   function To_Colour (Text : String) return Colour is
      Bits : constant Long_Long_Integer := Colour_Bits (Text);
   begin
      return (Red   => Byte (Bits mod 256),
              Green => Byte (Bits / 2 ** 8 mod 256),
              Blue  => Byte (Bits / 2 ** 16 mod 256),
              Alpha => 255 - Byte (Bits / 2 ** 24 mod 256));
   end To_Colour;

   --  SSA's alignments: 1 to 3 below, 5 to 7 above and 9 to 11 in the middle.
   function From_Old (Value : Integer) return Keypad is
     (case Value is
         when 1 .. 3  => Value,
         when 5 .. 7  => Value + 2,
         when 9 .. 11 => Value - 5,
         when others  => 2);

   function Find_Style (B : Builder; Name : String) return Natural is
      Wanted : constant String :=
        (if Name'Length > 0 and then Name (Name'First) = '*' then Name (Name'First + 1 .. Name'Last) else Name);
   begin
      for I in reverse 1 .. Natural (B.Result.Styles.Length) loop
         if To_String (B.Result.Styles (I).Name) = Wanted then
            return I;
         end if;
      end loop;
      return 0;
   end Find_Style;

   --  The style of an event: the one named, or Default, or the first.
   function Style_Of (B : Builder; Name : String) return Positive is
      Found : Natural := Find_Style (B, Name);
   begin
      if Found = 0 then
         Found := Find_Style (B, "Default");
      end if;
      return Natural'Max (1, Found);
   end Style_Of;

   ------------------------------------------------------------------------------------------------------------
   --  Override tags

   procedure Read_Tags (B : Builder; Text : String; Tokens : in out Token_Vectors.Vector; Nested : Boolean);

   --  One tag: its name with what follows it, and what is in its parentheses.
   procedure Read_Tag
     (B : Builder; Name : String; Inside : String; Tokens : in out Token_Vectors.Vector; Nested : Boolean)
   is
      --  Behind the name; both are the same but for tags with one argument.
      function After (Count : Natural) return String is
        (Trimmed (Name (Name'First + Count .. Name'Last) & Inside));

      procedure Put (Kind : Tag_Token; Count : Natural; Factor : Float := 1.0) is
         Value : constant String := After (Count);
         Next  : Positive := Value'First;
         V     : Float;
         Found : Boolean;
      begin
         Get_Number (Value, Next, V, Found);
         Tokens.Append (if Found then Tag (Kind, V * Factor) else Tag (Kind));
      end Put;

      procedure Put_Colour (Kind : Tag_Token; Count : Natural) is
         Value : constant String := After (Count);
      begin
         Tokens.Append (if Value = "" then Tag (Kind) else Tag (Kind, To_Colour (Value)));
      end Put_Colour;

      procedure Put_Alpha (Kind : Tag_Token; Count : Natural) is
         Value : constant String := After (Count);
      begin
         Tokens.Append
           (if Value = "" then Tag (Kind) else Tag (Kind, Float (255 - Colour_Bits (Value) mod 256)));
      end Put_Alpha;

      --  The arguments in the parentheses.
      Values : Arguments := [others => 0.0];
      Count  : Natural := 0;
      --  Where an argument after the first ones begins.
      Places : array (1 .. 8) of Positive := [others => Inside'Last + 1];

      procedure Split is
         Deep : Natural := 0;
      begin
         Count := (if Trimmed (Inside) = "" then 0 else 1);
         Places (1) := Inside'First;
         for I in Inside'Range loop
            case Inside (I) is
               when '(' => Deep := Deep + 1;
               when ')' => Deep := Natural'Max (Deep, 1) - 1;
               when '\' => exit;
               when ',' =>
                  if Deep = 0 and then Count < 8 then
                     Count := Count + 1;
                     Places (Count) := I + 1;
                  end if;
               when others => null;
            end case;
         end loop;
         for I in 1 .. Natural'Min (Count, 7) loop
            Values (I) := Number (Inside (Places (I) .. Inside'Last));
         end loop;
      end Split;

      function Is_Named (Word : String) return Boolean is
        (Name'Length >= Word'Length and then Name (Name'First .. Name'First + Word'Length - 1) = Word);

      procedure Put_Animation is
         First : Positive;
         Head  : Token := Tag (Tag_Animate);
      begin
         Split;
         if Count = 0 then
            return;
         end if;
         --  The last argument is the tags; before it are two times, or the power, or all three.
         Head.Values := [0.0, 0.0, 1.0, others => 0.0];
         case Count is
            when 1      => null;
            when 2      => Head.Values (3) := Values (1);
            when others =>
               Head.Values (1) := Values (1);
               Head.Values (2) := Values (2);
               if Count >= 4 then
                  Head.Values (3) := Values (3);
               end if;
         end case;
         Head.Given := 4;
         Tokens.Append (Head);
         First := Tokens.Last_Index;
         Read_Tags (B, Inside (Places (Count) .. Inside'Last), Tokens, Nested => True);
         Tokens.Reference (First).Values (4) := Float (Tokens.Last_Index - First);
      end Put_Animation;

      procedure Put_Clip (Inverted : Boolean) is
      begin
         Split;
         if Count = 4 then
            Tokens.Append
              (Token'(Kind   => Tag_Clip,
                      Given  => 5,
                      Values => [Values (1), Values (2), Values (3), Values (4), (if Inverted then 1.0 else 0.0),
                                 others => 0.0],
                      others => <>));
         elsif Count in 1 .. 2 and then not Nested then
            Tokens.Append
              (Token'(Kind   => Tag_Clip_Shape,
                      Given  => 2,
                      Values => [(if Count = 2 and then Values (1) in 1.0 .. 20.0
                                  then 2.0 ** (Integer (Values (1)) - 1) else 1.0),
                                 (if Inverted then 1.0 else 0.0), others => 0.0],
                      Text   => To_Unbounded_String (Inside (Places (Count) .. Inside'Last))));
         end if;
      end Put_Clip;

      Value : Float;
   begin
      if Is_Named ("xbord") then
         Put (Tag_Border_X, 5);
      elsif Is_Named ("ybord") then
         Put (Tag_Border_Y, 5);
      elsif Is_Named ("bord") then
         Put (Tag_Border, 4);
      elsif Is_Named ("xshad") then
         Put (Tag_Shadow_X, 5);
      elsif Is_Named ("yshad") then
         Put (Tag_Shadow_Y, 5);
      elsif Is_Named ("shad") then
         Put (Tag_Shadow, 4);
      elsif Is_Named ("blur") then
         Put (Tag_Blur, 4);
      elsif Is_Named ("be") then
         Put (Tag_Edge_Blur, 2);
      elsif Is_Named ("fscx") then
         Put (Tag_Scale_X, 4, 0.01);
      elsif Is_Named ("fscy") then
         Put (Tag_Scale_Y, 4, 0.01);
      elsif Is_Named ("fsc") then
         Tokens.Append (Tag (Tag_Scale_Reset));
      elsif Is_Named ("fsp") then
         Put (Tag_Spacing, 3);
      elsif Is_Named ("fs") then
         Put ((if After (2) /= "" and then After (2) (After (2)'First) in '+' | '-' then Tag_Size_Step else Tag_Size),
              2);
      elsif Is_Named ("frx") then
         Put (Tag_Angle_X, 3);
      elsif Is_Named ("fry") then
         Put (Tag_Angle_Y, 3);
      elsif Is_Named ("frz") then
         Put (Tag_Angle_Z, 3);
      elsif Is_Named ("fr") then
         Put (Tag_Angle_Z, 2);
      elsif Is_Named ("fax") then
         Put (Tag_Shear_X, 3);
      elsif Is_Named ("fay") then
         Put (Tag_Shear_Y, 3);
      elsif Is_Named ("fad") then
         Split;
         if Count = 2 then
            Tokens.Append
              (Token'(Kind   => Tag_Fade,
                      Given  => 7,
                      Values => [0.0, 1.0, 0.0, 0.0, Values (1), -Float'Max (0.001, Values (2)), 0.0],
                      others => <>));
         elsif Count >= 7 then
            Tokens.Append
              (Token'(Kind   => Tag_Fade,
                      Given  => 7,
                      Values => [1.0 - Values (1) / 255.0, 1.0 - Values (2) / 255.0, 1.0 - Values (3) / 255.0,
                                 Values (4), Values (5), Float'Max (0.0, Values (6)), Values (7)],
                      others => <>));
         end if;
      elsif Is_Named ("fn") then
         declare
            Font : constant String := After (2);
         begin
            Tokens.Append
              (Token'(Kind   => Tag_Font,
                      Text   => (if Font = "0" then Null_Unbounded_String else To_Unbounded_String (Font)),
                      others => <>));
         end;
      elsif Is_Named ("fe") then
         --  The code page of a font of old; the text is Unicode here.
         null;
      elsif Is_Named ("iclip") then
         Put_Clip (True);
      elsif Is_Named ("clip") then
         Put_Clip (False);
      elsif Is_Named ("alpha") then
         Put_Alpha (Tag_Alpha_All, 5);
      elsif Is_Named ("1c") then
         Put_Colour (Tag_Colour_1, 2);
      elsif Is_Named ("2c") then
         Put_Colour (Tag_Colour_2, 2);
      elsif Is_Named ("3c") then
         Put_Colour (Tag_Colour_3, 2);
      elsif Is_Named ("4c") then
         Put_Colour (Tag_Colour_4, 2);
      elsif Is_Named ("1a") then
         Put_Alpha (Tag_Alpha_1, 2);
      elsif Is_Named ("2a") then
         Put_Alpha (Tag_Alpha_2, 2);
      elsif Is_Named ("3a") then
         Put_Alpha (Tag_Alpha_3, 2);
      elsif Is_Named ("4a") then
         Put_Alpha (Tag_Alpha_4, 2);
      elsif Is_Named ("c") then
         Put_Colour (Tag_Colour_1, 1);
      elsif Is_Named ("an") then
         Value := Number (After (2));
         Tokens.Append
           (if Value in 1.0 .. 9.0 then Tag (Tag_Alignment, Float'Truncation (Value)) else Tag (Tag_Alignment));
      elsif Is_Named ("a") then
         Value := Number (After (1));
         Tokens.Append
           (if Value in 1.0 .. 11.0 then Tag (Tag_Alignment, Float (From_Old (Integer (Float'Truncation (Value)))))
            else Tag (Tag_Alignment));
      elsif Is_Named ("kf") then
         Put (Tag_Karaoke_Sweep, 2, 10.0);
      elsif Is_Named ("ko") then
         Put (Tag_Karaoke_Outline, 2, 10.0);
      elsif Is_Named ("kt") then
         Put (Tag_Karaoke_At, 2, 10.0);
      elsif Is_Named ("K") then
         Put (Tag_Karaoke_Sweep, 1, 10.0);
      elsif Is_Named ("k") then
         Put (Tag_Karaoke, 1, 10.0);
      elsif Is_Named ("q") then
         Value := Number (After (1), -1.0);
         Tokens.Append (if Value in 0.0 .. 3.0 then Tag (Tag_Wrap, Float'Truncation (Value)) else Tag (Tag_Wrap));
      elsif Is_Named ("pos") then
         Split;
         if Count = 2 then
            Tokens.Append (Tag (Tag_Position, Values (1), Values (2)));
         end if;
      elsif Is_Named ("pbo") then
         Tokens.Append (Tag (Tag_Baseline, Number (After (3))));
      elsif Is_Named ("p") then
         Value := Number (After (1));
         Tokens.Append
           (Tag (Tag_Drawing, (if Value >= 1.0 then 2.0 ** (Integer (Float'Min (20.0, Value)) - 1) else 0.0)));
      elsif Is_Named ("move") then
         Split;
         if Count in 4 | 6 then
            if Values (5) > Values (6) then
               Values (5 .. 6) := [Values (6), Values (5)];
            end if;
            Tokens.Append (Token'(Kind => Tag_Move, Given => 6, Values => Values, others => <>));
         end if;
      elsif Is_Named ("org") then
         Split;
         if Count = 2 then
            Tokens.Append (Tag (Tag_Origin, Values (1), Values (2)));
         end if;
      elsif Is_Named ("r") then
         declare
            Wanted : constant String := After (1);
            Found  : constant Natural := (if Wanted = "" then 0 else Find_Style (B, Wanted));
         begin
            --  Without a name, or with one that is not there, 0 stands for the style of the event.
            Tokens.Append (Tag (Tag_Reset, Float (Found)));
         end;
      elsif Is_Named ("t") then
         if not Nested then
            Put_Animation;
         end if;
      elsif Is_Named ("b") then
         Put (Tag_Bold, 1);
      elsif Is_Named ("i") then
         Put (Tag_Italic, 1);
      elsif Is_Named ("u") then
         Put (Tag_Underline, 1);
      elsif Is_Named ("s") then
         Put (Tag_Strike, 1);
      end if;
   end Read_Tag;

   --  The tags of an override block.
   procedure Read_Tags (B : Builder; Text : String; Tokens : in out Token_Vectors.Vector; Nested : Boolean) is
      I, Stop, Open, Deep : Natural;
   begin
      I := Ada.Strings.Fixed.Index (Text, "\");
      while I in Text'First .. Text'Last - 1 loop
         --  A name runs to the next tag or its parentheses, and those to the one that closes them.
         Stop := I + 1;
         while Stop <= Text'Last and then Text (Stop) not in '\' | '(' loop
            Stop := Stop + 1;
         end loop;
         if Stop <= Text'Last and then Text (Stop) = '(' then
            Open := Stop;
            Deep := 1;
            Stop := Stop + 1;
            while Stop <= Text'Last and then Deep > 0 loop
               Deep := Deep + (if Text (Stop) = '(' then 1 else 0);
               Deep := Deep - (if Text (Stop) = ')' then 1 else 0);
               Stop := Stop + 1;
            end loop;
            Read_Tag (B, Trimmed (Text (I + 1 .. Open - 1)), Text (Open + 1 .. Stop - (if Deep = 0 then 2 else 1)),
                      Tokens, Nested);
         else
            Read_Tag (B, Trimmed (Text (I + 1 .. Stop - 1)), "", Tokens, Nested);
         end if;
         I := (if Stop <= Text'Last then Ada.Strings.Fixed.Index (Text (Stop .. Text'Last), "\") else 0);
      end loop;
   end Read_Tags;

   procedure Read_Text (B : Builder; Text : String; Tokens : in out Token_Vectors.Vector) is
      Words : Unbounded_String;
      I     : Positive := Text'First;
      Stop  : Natural;

      procedure Flush is
      begin
         if Length (Words) > 0 then
            Tokens.Append (Token'(Kind => Text_Token, Text => Words, others => <>));
            Words := Null_Unbounded_String;
         end if;
      end Flush;
   begin
      while I <= Text'Last loop
         Stop := (if Text (I) = '{' then Ada.Strings.Fixed.Index (Text (I .. Text'Last), "}") else 0);
         if Stop > 0 then
            Flush;
            Read_Tags (B, Text (I + 1 .. Stop - 1), Tokens, Nested => False);
            I := Stop + 1;
         elsif Text (I) = '\' and then I < Text'Last and then Text (I + 1) in 'N' | 'n' | 'h' then
            if Text (I + 1) = 'h' then
               Append (Words, Encoded (16#A0#));
            else
               Flush;
               Tokens.Append (Token'(Kind => (if Text (I + 1) = 'N' then Hard_Break else Soft_Break), others => <>));
            end if;
            I := I + 2;
         elsif Text (I) = '\' and then I < Text'Last and then Text (I + 1) in '{' | '}' then
            Append (Words, Text (I + 1));
            I := I + 2;
         else
            Append (Words, (if Text (I) = ASCII.HT then ' ' else Text (I)));
            I := I + 1;
         end if;
      end loop;
      Flush;
   end Read_Text;

   ------------------------------------------------------------------------------------------------------------
   --  Lines

   function Fields_Of (Text : String) return Name_Vectors.Vector is
      First : Positive := Text'First;
      Stop  : Natural;
   begin
      return Result : Name_Vectors.Vector do
         while First <= Text'Last and then Natural (Result.Length) < 100 loop
            Stop := Ada.Strings.Fixed.Index (Text (First .. Text'Last), ",");
            Stop := (if Stop = 0 then Text'Last + 1 else Stop);
            Result.Append (To_Unbounded_String (Lower (Trimmed (Text (First .. Stop - 1)))));
            First := Stop + 1;
         end loop;
      end return;
   end Fields_Of;

   --  Go over the fields of a line; the last takes the rest.
   procedure For_Fields
     (Text   : String;
      Fields : Name_Vectors.Vector;
      Take   : not null access procedure (Name, Value : String))
   is
      First : Positive := Text'First;
      Stop  : Natural;
   begin
      for I in 1 .. Natural (Fields.Length) loop
         exit when First > Text'Last + 1;
         Stop := (if I = Natural (Fields.Length) or else First > Text'Last then 0
                  else Ada.Strings.Fixed.Index (Text (First .. Text'Last), ","));
         Stop := (if Stop = 0 then Text'Last + 1 else Stop);
         Take (To_String (Fields (I)), Text (First .. Stop - 1));
         First := Stop + 1;
      end loop;
   end For_Fields;

   procedure Read_Style (B : in out Builder; Form : Layout; Text : String; Status : in out Status_Code) is
      Item : Style := (By_Letters => False, others => <>);

      procedure Take (Name, Value : String) is
         V : constant Float := Number (Value);
      begin
         if Name = "name" then
            Item.Name := To_Unbounded_String
              (if Trimmed (Value)'Length > 0 and then Trimmed (Value) (Trimmed (Value)'First) = '*'
               then Trimmed (Value) (Trimmed (Value)'First + 1 .. Trimmed (Value)'Last) else Trimmed (Value));
         elsif Name = "fontname" then
            Item.Shown.Font := To_Unbounded_String (Trimmed (Value));
         elsif Name = "fontsize" then
            Item.Shown.Size := (if V > 0.0 then V else 18.0);
         elsif Name = "primarycolour" then
            Item.Shown.Primary := To_Colour (Value);
         elsif Name = "secondarycolour" then
            Item.Shown.Secondary := To_Colour (Value);
         elsif Name in "outlinecolour" | "tertiarycolour" then
            Item.Shown.Outline := To_Colour (Value);
         elsif Name = "backcolour" then
            Item.Shown.Back := To_Colour (Value);
         elsif Name = "bold" then
            Item.Shown.Weight := (if V = 0.0 then 400 elsif V in -1.0 .. 1.0 then 700
                                  else Natural (Float'Max (100.0, Float'Min (1_000.0, V))));
         elsif Name = "italic" then
            Item.Shown.Italic := V /= 0.0;
         elsif Name = "underline" then
            Item.Shown.Underline := V /= 0.0;
         elsif Name = "strikeout" then
            Item.Shown.Strike := V /= 0.0;
         elsif Name = "scalex" then
            Item.Shown.Scale_X := Float'Max (0.0, V / 100.0);
         elsif Name = "scaley" then
            Item.Shown.Scale_Y := Float'Max (0.0, V / 100.0);
         elsif Name = "spacing" then
            Item.Shown.Spacing := V;
         elsif Name = "angle" then
            Item.Shown.Angle_Z := V;
         elsif Name = "borderstyle" then
            Item.Shown.Box := V in 3.0 .. 4.0;
         elsif Name = "outline" then
            Item.Shown.Border_X := Float'Max (0.0, V);
            Item.Shown.Border_Y := Float'Max (0.0, V);
         elsif Name = "shadow" then
            Item.Shown.Shadow_X := Float'Max (0.0, V);
            Item.Shown.Shadow_Y := Float'Max (0.0, V);
         elsif Name = "alignment" then
            Item.Alignment := (if Form.Old then From_Old (Integer (V))
                               elsif V in 1.0 .. 9.0 then Integer (Float'Truncation (V)) else 2);
         elsif Name = "marginl" then
            Item.Left := V;
         elsif Name = "marginr" then
            Item.Right := V;
         elsif Name = "marginv" then
            Item.Vertical := V;
         elsif Name = "encoding" then
            Item.By_Letters := V = -1.0;
         end if;
      end Take;
   begin
      For_Fields (Text, Form.Fields, Take'Access);
      if Form.Old then
         --  SSA has one colour for the outline and the shadow.
         Item.Shown.Outline := Item.Shown.Back;
      end if;
      if Natural (B.Result.Styles.Length) >= Max_Styles then
         Diag.Add (B.Result.Diag, Diag.Generic_Limit, Detail => "too many styles");
         Status := Over_Limit;
      else
         B.Result.Styles.Append (Item);
      end if;
   end Read_Style;

   --  "Banner;delay;direction;edge" and "Scroll up;y1;y2;delay;edge".
   procedure Read_Effect (Text : String; Item : in out Event) is
      Values : array (1 .. 4) of Float := [others => 0.0];
      First  : Natural := Ada.Strings.Fixed.Index (Text, ";");
      Stop   : Natural;
   begin
      for V of Values loop
         exit when First = 0 or else First >= Text'Last;
         Stop := Ada.Strings.Fixed.Index (Text (First + 1 .. Text'Last), ";");
         V := Number (Text (First + 1 .. (if Stop = 0 then Text'Last else Stop - 1)));
         First := Stop;
      end loop;
      if Starts (Text, "banner") then
         Item.Moves := Banner;
         Item.Delay_Of_Step := Float'Max (1.0, Values (1));
         Item.To_Right := Values (2) /= 0.0;
         Item.Soft_Edge := Float'Max (0.0, Values (3));
      elsif Starts (Text, "scroll up") or else Starts (Text, "scroll down") then
         Item.Moves := (if Starts (Text, "scroll up") then Scroll_Up else Scroll_Down);
         Item.Upper := Float'Min (Values (1), Values (2));
         Item.Lower := Float'Max (Values (1), Values (2));
         Item.Delay_Of_Step := Float'Max (1.0, Values (3));
         Item.Soft_Edge := Float'Max (0.0, Values (4));
      end if;
   end Read_Effect;

   --  Add an event. With Timed its times come from the line.
   procedure Read_Event
     (B      : in out Builder;
      Fields : Name_Vectors.Vector;
      Text   : String;
      Item   : in out Event;
      Timed  : Boolean;
      Status : in out Status_Code)
   is
      Good, Fine : Boolean := True;
      Words      : Unbounded_String;

      procedure Take (Name, Value : String) is
      begin
         if Name = "layer" then
            Item.Layer := Integer (Number (Value));
         elsif Name = "start" and then Timed then
            Get_Time (Trimmed (Value), Item.Start, Fine);
            Good := Good and then Fine;
         elsif Name = "end" and then Timed then
            Get_Time (Trimmed (Value), Item.Finish, Fine);
            Good := Good and then Fine;
         elsif Name = "style" then
            Item.Style := Style_Of (B, Trimmed (Value));
         elsif Name = "marginl" then
            Item.Left := Number (Value);
         elsif Name = "marginr" then
            Item.Right := Number (Value);
         elsif Name = "marginv" then
            Item.Vertical := Number (Value);
         elsif Name = "effect" then
            Read_Effect (Trimmed (Value), Item);
         elsif Name = "text" then
            Words := To_Unbounded_String (Value);
         end if;
      end Take;
   begin
      For_Fields (Text, Fields, Take'Access);
      if not Good then
         Damage (B, "bad time", Status);
         return;
      end if;
      Item.Left := (if Item.Left = 0.0 then B.Result.Styles (Item.Style).Left else Item.Left);
      Item.Right := (if Item.Right = 0.0 then B.Result.Styles (Item.Style).Right else Item.Right);
      Item.Vertical := (if Item.Vertical = 0.0 then B.Result.Styles (Item.Style).Vertical else Item.Vertical);
      if Byte_Count (Length (Words)) > B.Bounds.Max_Cue_Bytes then
         Diag.Add (B.Result.Diag, Diag.Generic_Limit, Detail => "an event longer than Max_Cue_Bytes");
         Status := Over_Limit;
         return;
      end if;
      Read_Text (B, To_String (Words), Item.Tokens);
      for T of Item.Tokens loop
         if T.Kind = Tag_Reset and then T.Values (1) = 0.0 then
            T.Values (1) := Float (Item.Style);
         end if;
      end loop;
      Add (B, Item, Status);
   end Read_Event;

   --  Lines of three bytes in four characters, each 33 above its six bits.
   procedure Add_Font_Line (B : in out Builder; Line : String; Status : in out Status_Code) is
      Bits, Count : Natural := 0;
      Held : Byte_Count := 0;
   begin
      for F of B.Result.Fonts loop
         Held := Held + Byte_Count (F.Length);
      end loop;
      if Held > B.Bounds.Max_Font_Bytes then
         Diag.Add (B.Result.Diag, Diag.Generic_Limit, Detail => "fonts beyond Max_Font_Bytes");
         Status := Over_Limit;
         return;
      end if;
      declare
         Data : Videolib.Tracks.Byte_Vectors.Vector renames B.Result.Fonts.Reference (B.Result.Fonts.Last_Index);
      begin
         for C of Line loop
            exit when C not in '!' .. '`';
            Bits := Bits * 64 + Character'Pos (C) - 33;
            Count := Count + 6;
            if Count >= 8 then
               Count := Count - 8;
               Data.Append (Byte (Bits / 2 ** Count));
               Bits := Bits mod 2 ** Count;
            end if;
         end loop;
      end;
   end Add_Font_Line;

   type Section_Kind is (Information, Styles, Events, Fonts, Other_Section);

   Style_Fields : constant String :=
     "Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, "
     & "StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, "
     & "MarginV, Encoding";
   Old_Style_Fields : constant String :=
     "Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, TertiaryColour, BackColour, Bold, Italic, "
     & "BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, AlphaLevel, Encoding";
   Event_Fields : constant String := "Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text";

   procedure Parse_Lines
     (B : in out Builder; Text : String; Event_Form : out Layout; Any : out Boolean; Status : in out Status_Code)
   is
      Section    : Section_Kind := Other_Section;
      Style_Form : Layout;
      Next       : Positive := Text'First;
      First      : Positive;
      Last       : Natural;
      Wide, High : Float := 0.0;

      procedure Read_Line (Line : String) is
         Colon : constant Natural := Ada.Strings.Fixed.Index (Line, ":");
         Key   : constant String := (if Colon = 0 then "" else Lower (Trimmed (Line (Line'First .. Colon - 1))));
         Value : constant String := (if Colon = 0 then "" else Line (Colon + 1 .. Line'Last));
         Item  : Event;
      begin
         case Section is
            when Information =>
               if Key = "playresx" then
                  Wide := Number (Value);
               elsif Key = "playresy" then
                  High := Number (Value);
               elsif Key = "wrapstyle" then
                  B.Result.Wrap := (if Number (Value) in 0.0 .. 3.0
                                    then Wrapping'Val (Natural (Float'Truncation (Number (Value)))) else Balanced);
               elsif Key = "layoutresy" then
                  B.Result.Layout_High := Natural (Float'Max (0.0, Float'Min (65_535.0, Number (Value))));
               elsif Key = "scaledborderandshadow" then
                  B.Result.Scaled := Lower (Trimmed (Value)) in "yes" | "1";
               end if;
            when Styles =>
               if Key = "format" then
                  Style_Form.Fields := Fields_Of (Value);
               elsif Key = "style" then
                  Read_Style (B, Style_Form, Value, Status);
               end if;
            when Events =>
               if Key = "format" then
                  Event_Form.Fields := Fields_Of (Value);
               elsif Key = "dialogue" then
                  B.Number := B.Number + 1;
                  if B.Result.Styles.Is_Empty then
                     B.Result.Styles.Append (Plain_Style ("Default", 18.0));
                  end if;
                  Read_Event (B, Event_Form.Fields,
                              (if Value'Length > 0 and then Value (Value'First) = ' '
                               then Value (Value'First + 1 .. Value'Last) else Value), Item, True, Status);
               end if;
            when Fonts =>
               if Key = "fontname" then
                  if Natural (B.Result.Fonts.Length) >= Max_Fonts then
                     Diag.Add (B.Result.Diag, Diag.Generic_Limit, Detail => "too many fonts");
                     Status := Over_Limit;
                  else
                     B.Result.Fonts.Append (Videolib.Tracks.Byte_Vectors.Empty_Vector);
                  end if;
               elsif not B.Result.Fonts.Is_Empty then
                  Add_Font_Line (B, Trimmed (Line), Status);
               end if;
            when Other_Section =>
               null;
         end case;
      end Read_Line;
   begin
      Any := False;
      --  A script that does not say so has outlines in pixels of the video.
      B.Result.Scaled := False;
      Event_Form := (Old => False, Fields => Fields_Of (Event_Fields));
      Style_Form.Fields := Fields_Of (Style_Fields);
      while Status = Ok and then Next <= Text'Last loop
         Next_Line (Text, Next, First, Last);
         declare
            Line : constant String := Text (First .. Last);
            Head : constant String := Lower (Trimmed (Line));
         begin
            if Head = "" or else Head (Head'First) in ';' | ASCII.NUL
              or else (Head'Length > 1 and then Head (Head'First) = '!' and then Head (Head'First + 1) = ':')
            then
               null;
            elsif Head (Head'First) = '[' and then Section /= Fonts then
               Any := Any or else Head in "[script info]" | "[events]" | "[v4 styles]" | "[v4+ styles]";
               Section := (if Head = "[script info]" then Information
                           elsif Head in "[v4 styles]" | "[v4+ styles]" | "[v4 styles+]" then Styles
                           elsif Head = "[events]" then Events
                           elsif Head = "[fonts]" then Fonts
                           else Other_Section);
               if Head = "[v4 styles]" then
                  Style_Form := (Old => True, Fields => Fields_Of (Old_Style_Fields));
                  Event_Form.Old := True;
               end if;
            elsif Head in "[events]" | "[graphics]" | "[script info]" | "[v4 styles]" | "[v4+ styles]" then
               --  These end the fonts, whose own lines may begin with a bracket too.
               Section := (if Head = "[events]" then Events elsif Head = "[graphics]" then Other_Section
                           elsif Head = "[script info]" then Information else Styles);
               if Head = "[v4 styles]" then
                  Style_Form := (Old => True, Fields => Fields_Of (Old_Style_Fields));
                  Event_Form.Old := True;
               end if;
            else
               Read_Line (Line);
            end if;
         end;
      end loop;
      if Wide in 1.0 .. 65_535.0 and then High in 1.0 .. 65_535.0 then
         null;
      elsif Wide in 1.0 .. 65_535.0 then
         High := (if Wide = 1_280.0 then 1_024.0 else Float'Max (1.0, Wide * 3.0 / 4.0));
      elsif High in 1.0 .. 65_535.0 then
         Wide := (if High = 1_024.0 then 1_280.0 else High * 4.0 / 3.0);
      else
         Wide := 384.0;
         High := 288.0;
      end if;
      B.Result.Wide := Positive (Wide);
      B.Result.High := Positive (High);
      if B.Result.Styles.Is_Empty then
         B.Result.Styles.Append (Plain_Style ("Default", 18.0));
      end if;
   end Parse_Lines;

   procedure Parse_File (B : in out Builder; Data : Byte_Array; Status : in out Status_Code) is
      Form : Layout;
      Any  : Boolean;
   begin
      Parse_Lines (B, To_UTF_8 (Data), Form, Any, Status);
      if Status = Ok and then not Any then
         Diag.Add (B.Result.Diag, Diag.Subtitle_Bad_Cue, Detail => "not a SubStation Alpha script");
         Status := Malformed;
      end if;
   end Parse_File;

   procedure Parse_Header (B : in out Builder; Text : String; Form : out Layout; Status : in out Status_Code) is
      Any : Boolean;
   begin
      Parse_Lines (B, Text, Form, Any, Status);
      --  What a block has: a number, and the fields without the times; SSA's Marked is where the layer is.
      Form.Fields := Fields_Of ("ReadOrder, " & (if Form.Old then "Marked" else "Layer")
                                & ", Style, Name, MarginL, MarginR, MarginV, Effect, Text");
   end Parse_Header;

   procedure Add_Block
     (B : in out Builder; Form : Layout; Text : String; Start, Finish : Tick; Status : in out Status_Code)
   is
      Item : Event := (Start => Start, Finish => Finish, others => <>);
   begin
      B.Number := B.Number + 1;
      Read_Event (B, Form.Fields, Text, Item, False, Status);
   end Add_Block;

end Videolib.Subtitles.Scripts.Substation;
