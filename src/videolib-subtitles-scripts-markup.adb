with Ada.Strings.Fixed;
with Videolib.Subtitles.Scripts.Reading;
with Videolib.Subtitles.Scripts.Substation;

package body Videolib.Subtitles.Scripts.Markup is

   use Videolib.Subtitles.Scripts.Reading;
   use type Byte;

   ------------------------------------------------------------------------------------------------------------
   --  Looks

   procedure Emit (Look_Of : Simple_Look; Tokens : in out Token_Vectors.Vector) is
      Boxed : constant Boolean := Look_Of.Back.Alpha > 0;
      Edge  : constant Colour := (if Boxed then Look_Of.Back else Look_Of.Edge);

      procedure Flag (Kind : Tag_Token; Value : Boolean) is
      begin
         Tokens.Append (Tag (Kind, (if Value then 1.0 else 0.0)));
      end Flag;
   begin
      Flag (Tag_Bold, Look_Of.Bold);
      Flag (Tag_Italic, Look_Of.Italic);
      Flag (Tag_Underline, Look_Of.Underline);
      Flag (Tag_Strike, Look_Of.Strike);
      Flag (Tag_Box, Boxed);
      Tokens.Append (Tag (Tag_Border, (if Boxed then 0.0 else Look_Of.Edge_Width)));
      Tokens.Append (Tag (Tag_Size, Look_Of.Size));
      Tokens.Append (Tag (Tag_Colour_1, Look_Of.Fore));
      Tokens.Append (Tag (Tag_Alpha_1, Float (Look_Of.Fore.Alpha)));
      Tokens.Append (Tag (Tag_Colour_3, Edge));
      Tokens.Append (Tag (Tag_Alpha_3, Float (Edge.Alpha)));
      Tokens.Append (Token'(Kind => Tag_Font, Text => Look_Of.Font, others => <>));
   end Emit;

   procedure Prepare (B : in out Builder; Wide, High : Positive; Base : Simple_Look) is
      Item : Style := Substation.Plain_Style ("Default", Base.Size);
   begin
      B.Result.Wide := Wide;
      B.Result.High := High;
      Item.Shown.Border_X := Base.Edge_Width;
      Item.Shown.Border_Y := Base.Edge_Width;
      Item.Shown.Shadow_X := 0.0;
      Item.Shown.Shadow_Y := 0.0;
      if Length (Base.Font) > 0 then
         Item.Shown.Font := Base.Font;
      end if;
      B.Result.Styles.Clear;
      B.Result.Styles.Append (Item);
   end Prepare;

   procedure Append_Lines (Text : String; Tokens : in out Token_Vectors.Vector) is
      First : Positive := Text'First;
      Stop  : Natural;
   begin
      loop
         Stop := (if First > Text'Last then 0 else Ada.Strings.Fixed.Index (Text (First .. Text'Last), [ASCII.LF]));
         declare
            Line : constant String := Text (First .. (if Stop = 0 then Text'Last else Stop - 1));
         begin
            if Line'Length > 0 then
               Tokens.Append (Words_Of (Line));
            end if;
         end;
         exit when Stop = 0;
         Tokens.Append (Token'(Kind => Hard_Break, others => <>));
         First := Stop + 1;
      end loop;
   end Append_Lines;

   ------------------------------------------------------------------------------------------------------------
   --  Colours

   --  The named colours of CSS Color Level 4.
   Names : constant String :=
     " aliceblue=f0f8ff antiquewhite=faebd7 aqua=00ffff aquamarine=7fffd4 azure=f0ffff beige=f5f5dc bisque=ffe4c4 "
     & "black=000000 blanchedalmond=ffebcd blue=0000ff blueviolet=8a2be2 brown=a52a2a burlywood=deb887 "
     & "cadetblue=5f9ea0 chartreuse=7fff00 chocolate=d2691e coral=ff7f50 cornflowerblue=6495ed cornsilk=fff8dc "
     & "crimson=dc143c cyan=00ffff darkblue=00008b darkcyan=008b8b darkgoldenrod=b8860b darkgray=a9a9a9 "
     & "darkgreen=006400 darkgrey=a9a9a9 darkkhaki=bdb76b darkmagenta=8b008b darkolivegreen=556b2f "
     & "darkorange=ff8c00 darkorchid=9932cc darkred=8b0000 darksalmon=e9967a darkseagreen=8fbc8f "
     & "darkslateblue=483d8b darkslategray=2f4f4f darkslategrey=2f4f4f darkturquoise=00ced1 darkviolet=9400d3 "
     & "deeppink=ff1493 deepskyblue=00bfff dimgray=696969 dimgrey=696969 dodgerblue=1e90ff firebrick=b22222 "
     & "floralwhite=fffaf0 forestgreen=228b22 fuchsia=ff00ff gainsboro=dcdcdc ghostwhite=f8f8ff gold=ffd700 "
     & "goldenrod=daa520 gray=808080 green=008000 greenyellow=adff2f grey=808080 honeydew=f0fff0 hotpink=ff69b4 "
     & "indianred=cd5c5c indigo=4b0082 ivory=fffff0 khaki=f0e68c lavender=e6e6fa lavenderblush=fff0f5 "
     & "lawngreen=7cfc00 lemonchiffon=fffacd lightblue=add8e6 lightcoral=f08080 lightcyan=e0ffff "
     & "lightgoldenrodyellow=fafad2 lightgray=d3d3d3 lightgreen=90ee90 lightgrey=d3d3d3 lightpink=ffb6c1 "
     & "lightsalmon=ffa07a lightseagreen=20b2aa lightskyblue=87cefa lightslategray=778899 lightslategrey=778899 "
     & "lightsteelblue=b0c4de lightyellow=ffffe0 lime=00ff00 limegreen=32cd32 linen=faf0e6 magenta=ff00ff "
     & "maroon=800000 mediumaquamarine=66cdaa mediumblue=0000cd mediumorchid=ba55d3 mediumpurple=9370db "
     & "mediumseagreen=3cb371 mediumslateblue=7b68ee mediumspringgreen=00fa9a mediumturquoise=48d1cc "
     & "mediumvioletred=c71585 midnightblue=191970 mintcream=f5fffa mistyrose=ffe4e1 moccasin=ffe4b5 "
     & "navajowhite=ffdead navy=000080 oldlace=fdf5e6 olive=808000 olivedrab=6b8e23 orange=ffa500 "
     & "orangered=ff4500 orchid=da70d6 palegoldenrod=eee8aa palegreen=98fb98 paleturquoise=afeeee "
     & "palevioletred=db7093 papayawhip=ffefd5 peachpuff=ffdab9 peru=cd853f pink=ffc0cb plum=dda0dd "
     & "powderblue=b0e0e6 purple=800080 rebeccapurple=663399 red=ff0000 rosybrown=bc8f8f royalblue=4169e1 "
     & "saddlebrown=8b4513 salmon=fa8072 sandybrown=f4a460 seagreen=2e8b57 seashell=fff5ee sienna=a0522d "
     & "silver=c0c0c0 skyblue=87ceeb slateblue=6a5acd slategray=708090 slategrey=708090 snow=fffafa "
     & "springgreen=00ff7f steelblue=4682b4 tan=d2b48c teal=008080 thistle=d8bfd8 tomato=ff6347 "
     & "turquoise=40e0d0 violet=ee82ee wheat=f5deb3 white=ffffff whitesmoke=f5f5f5 yellow=ffff00 "
     & "yellowgreen=9acd32 ";

   procedure Read_Colour (Text : String; Value : in out Colour; Found : out Boolean) is
      Word : constant String := Lower (Trimmed (Text));

      function Digit (C : Character) return Integer is
        (case C is
            when '0' .. '9' => Character'Pos (C) - 48,
            when 'a' .. 'f' => Character'Pos (C) - 87,
            when others     => -1);

      procedure From_Digits (Hex : String) is
         Each   : constant Positive := (if Hex'Length in 3 .. 4 then 1 else 2);
         Parts  : array (1 .. 4) of Byte := [others => 255];
         Result : Natural;
      begin
         if Hex'Length not in 3 | 4 | 6 | 8 or else (for some C of Hex => Digit (C) < 0) then
            return;
         end if;
         for I in 1 .. Hex'Length / Each loop
            Result := Digit (Hex (Hex'First + (I - 1) * Each));
            Result := (if Each = 1 then 17 * Result else 16 * Result + Digit (Hex (Hex'First + 2 * I - 1)));
            Parts (I) := Byte (Result);
         end loop;
         Value := (Parts (1), Parts (2), Parts (3), Parts (4));
         Found := True;
      end From_Digits;
   begin
      Found := False;
      if Word = "" then
         return;
      elsif Word (Word'First) = '#' then
         From_Digits (Word (Word'First + 1 .. Word'Last));
      elsif Word = "transparent" then
         Value := (0, 0, 0, 0);
         Found := True;
      elsif Starts (Word, "rgb(") or else Starts (Word, "rgba(") then
         declare
            Next  : Positive := Ada.Strings.Fixed.Index (Word, "(") + 1;
            Part  : Float;
            Good  : Boolean;
            Parts : array (1 .. 4) of Float := [0.0, 0.0, 0.0, 255.0];
         begin
            for I in Parts'Range loop
               Get_Number (Word, Next, Part, Good);
               exit when not Good;
               Found := I >= 3;
               if Next <= Word'Last and then Word (Next) = '%' then
                  Part := Part * 2.55;
                  Next := Next + 1;
               elsif I = 4 and then Part <= 1.0 then
                  --  CSS counts opacity to 1, and TTML to 255.
                  Part := Part * 255.0;
               end if;
               Parts (I) := Float'Max (0.0, Float'Min (255.0, Part));
               while Next <= Word'Last and then Word (Next) in ' ' | ',' | '/' loop
                  Next := Next + 1;
               end loop;
            end loop;
            if Found then
               Value := (Byte (Parts (1)), Byte (Parts (2)), Byte (Parts (3)), Byte (Parts (4)));
            end if;
         end;
      elsif (for all C of Word => C in 'a' .. 'z') then
         declare
            Place : constant Natural := Ada.Strings.Fixed.Index (Names, " " & Word & "=");
         begin
            if Place > 0 then
               From_Digits (Names (Place + Word'Length + 2 .. Place + Word'Length + 7));
            end if;
         end;
      end if;
   end Read_Colour;

   ------------------------------------------------------------------------------------------------------------
   --  Style sheets and regions of WebVTT

   type Rule is record
      --  "", a tag's name, or a class with its dot.
      Selector     : Unbounded_String;
      Declarations : Unbounded_String;
   end record;

   package Rule_Vectors is new Ada.Containers.Vectors (Positive, Rule);

   type Region is record
      Name                 : Unbounded_String;
      Width                : Float := 100.0;
      Lines                : Float := 3.0;
      Anchor_X, Anchor_Y   : Float := 0.0;
      Place_X, Place_Y     : Float := 0.0;
   end record;

   package Region_Vectors is new Ada.Containers.Vectors (Positive, Region);

   Max_Rules : constant := 1_000;

   --  Apply declarations "name: value; name: value".
   procedure Apply (Declarations : String; Base_Size : Float; Shown : in out Simple_Look) is
      First : Positive := Declarations'First;
      Stop  : Natural;
      Colon : Natural;
      Good  : Boolean;
   begin
      while First <= Declarations'Last loop
         Stop := Ada.Strings.Fixed.Index (Declarations (First .. Declarations'Last), ";");
         Stop := (if Stop = 0 then Declarations'Last + 1 else Stop);
         Colon := Ada.Strings.Fixed.Index (Declarations (First .. Stop - 1), ":");
         if Colon > 0 then
            declare
               Name  : constant String := Lower (Trimmed (Declarations (First .. Colon - 1)));
               Value : constant String := Trimmed (Declarations (Colon + 1 .. Stop - 1));
               Word  : constant String := Lower (Value);
            begin
               if Name = "color" then
                  Read_Colour (Word, Shown.Fore, Good);
               elsif Name in "background-color" | "background" then
                  Read_Colour (Word, Shown.Back, Good);
               elsif Name = "font-weight" then
                  Shown.Bold := Word in "bold" | "bolder" or else Number (Word) >= 600.0;
               elsif Name = "font-style" then
                  Shown.Italic := Word in "italic" | "oblique";
               elsif Name in "text-decoration" | "text-decoration-line" then
                  Shown.Underline := Ada.Strings.Fixed.Index (Word, "underline") > 0;
                  Shown.Strike := Ada.Strings.Fixed.Index (Word, "line-through") > 0;
               elsif Name = "opacity" then
                  Shown.Fore.Alpha := Byte (255.0 * Float'Max (0.0, Float'Min (1.0, Number (Word, 1.0))));
               elsif Name = "visibility" and then Word = "hidden" then
                  Shown.Fore.Alpha := 0;
                  Shown.Back.Alpha := 0;
               elsif Name = "font-family" then
                  declare
                     Comma : constant Natural := Ada.Strings.Fixed.Index (Value, ",");
                     Font  : constant String := Trimmed (Value (Value'First .. (if Comma = 0 then Value'Last
                                                                                else Comma - 1)));
                  begin
                     Shown.Font := To_Unbounded_String
                       (if Font'Length > 2 and then Font (Font'First) in '"' | '''
                        then Font (Font'First + 1 .. Font'Last - 1) else Font);
                  end;
               elsif Name = "font-size" and then Number (Word) > 0.0 then
                  if Word (Word'Last) = '%' then
                     Shown.Size := Shown.Size * Number (Word) / 100.0;
                  elsif Word'Length > 2 and then Word (Word'Last - 1 .. Word'Last) = "em" then
                     Shown.Size := Number (Word) * (if Word'Length > 3 and then Word (Word'Last - 2) = 'r'
                                                    then Base_Size else Shown.Size);
                  end if;
                  Shown.Size := Float'Max (1.0, Float'Min (10.0 * Base_Size, Shown.Size));
               end if;
            end;
         end if;
         First := Stop + 1;
      end loop;
   end Apply;

   --  "::cue(selector) { declarations }", again and again.
   procedure Read_Sheet (Text : String; Rules : in out Rule_Vectors.Vector) is
      First : Positive := Text'First;
      Open, Close : Natural;
   begin
      loop
         exit when First > Text'Last or else Natural (Rules.Length) >= Max_Rules;
         Open := Ada.Strings.Fixed.Index (Text (First .. Text'Last), "{");
         exit when Open = 0;
         Close := Ada.Strings.Fixed.Index (Text (Open .. Text'Last), "}");
         Close := (if Close = 0 then Text'Last + 1 else Close);
         declare
            Selectors : constant String := Text (First .. Open - 1);
            From      : Positive := Selectors'First;
            Stop      : Natural;
         begin
            while From <= Selectors'Last loop
               Stop := Ada.Strings.Fixed.Index (Selectors (From .. Selectors'Last), ",");
               Stop := (if Stop = 0 then Selectors'Last + 1 else Stop);
               declare
                  One : constant String := Trimmed (Selectors (From .. Stop - 1));
               begin
                  if One = "::cue" then
                     Rules.Append (Rule'(Null_Unbounded_String, To_Unbounded_String (Text (Open + 1 .. Close - 1))));
                  elsif Starts (One, "::cue(") and then One (One'Last) = ')' then
                     Rules.Append (Rule'(To_Unbounded_String (Trimmed (One (One'First + 6 .. One'Last - 1))),
                                         To_Unbounded_String (Text (Open + 1 .. Close - 1))));
                  end if;
               end;
               From := Stop + 1;
            end loop;
         end;
         First := Close + 1;
      end loop;
   end Read_Sheet;

   --  "name:value" words of a region or a cue.
   procedure For_Settings (Text : String; Take : not null access procedure (Name, Value : String)) is
      First : Positive := Text'First;
      Stop  : Natural;
      Colon : Natural;
   begin
      while First <= Text'Last loop
         Stop := First;
         while Stop <= Text'Last and then Text (Stop) not in ' ' | ASCII.HT | ASCII.LF loop
            Stop := Stop + 1;
         end loop;
         Colon := Ada.Strings.Fixed.Index (Text (First .. Stop - 1), ":");
         if Colon > First and then Colon < Stop - 1 then
            Take (Text (First .. Colon - 1), Text (Colon + 1 .. Stop - 1));
         end if;
         First := Stop + 1;
      end loop;
   end For_Settings;

   function Second (Value : String) return Float is
      Comma : constant Natural := Ada.Strings.Fixed.Index (Value, ",");
   begin
      return (if Comma = 0 then 0.0 else Number (Value (Comma + 1 .. Value'Last)));
   end Second;

   procedure Read_Head (Text : String; Rules : in out Rule_Vectors.Vector; Regions : in out Region_Vectors.Vector) is
      Next  : Positive := Text'First;
      First : Positive;
      Last  : Natural;
      Block : Unbounded_String;

      type Block_Kind is (Sheet, Area, Other);
      Kind  : Block_Kind := Other;
      Fresh : Boolean := True;

      procedure Close_Block is
         Item : Region;

         procedure Take (Name, Value : String) is
         begin
            if Name = "id" then
               Item.Name := To_Unbounded_String (Value);
            elsif Name = "width" then
               Item.Width := Float'Max (0.0, Float'Min (100.0, Number (Value)));
            elsif Name = "lines" then
               Item.Lines := Float'Max (1.0, Float'Min (100.0, Number (Value)));
            elsif Name = "regionanchor" then
               Item.Anchor_X := Number (Value);
               Item.Anchor_Y := Second (Value);
            elsif Name = "viewportanchor" then
               Item.Place_X := Number (Value);
               Item.Place_Y := Second (Value);
            end if;
         end Take;
      begin
         case Kind is
            when Sheet => Read_Sheet (To_String (Block), Rules);
            when Area  =>
               Item := (Anchor_Y => 100.0, Place_Y => 100.0, others => <>);
               For_Settings (To_String (Block), Take'Access);
               if Natural (Regions.Length) < Max_Rules then
                  Regions.Append (Item);
               end if;
            when Other => null;
         end case;
         Kind := Other;
         Block := Null_Unbounded_String;
      end Close_Block;
   begin
      while Next <= Text'Last loop
         Next_Line (Text, Next, First, Last);
         if Last < First then
            Close_Block;
            Fresh := True;
         elsif Fresh then
            Kind := (if Trimmed (Text (First .. Last)) = "STYLE" then Sheet
                     elsif Trimmed (Text (First .. Last)) = "REGION" then Area else Other);
            Fresh := False;
         else
            Append (Block, Text (First .. Last) & ASCII.LF);
         end if;
      end loop;
      Close_Block;
   end Read_Head;

   ------------------------------------------------------------------------------------------------------------
   --  Tags

   type Open_Tag is record
      Name   : Unbounded_String;
      Before : Simple_Look;
   end record;

   package Tag_Vectors is new Ada.Containers.Vectors (Positive, Open_Tag);

   Max_Open_Tags : constant := 64;

   function Entity (Name : String) return String is
     (if Name = "amp" then "&" elsif Name = "lt" then "<" elsif Name = "gt" then ">"
      elsif Name = "nbsp" then Encoded (16#A0#) elsif Name = "lrm" then Encoded (16#200E#)
      elsif Name = "rlm" then Encoded (16#200F#) elsif Name = "quot" then """" elsif Name = "apos" then "'"
      elsif Name'Length in 2 .. 8 and then Name (Name'First) = '#' then
        (if Name (Name'First + 1) in 'x' | 'X'
         then (if Name'Length > 2
                 and then (for all C of Name (Name'First + 2 .. Name'Last) => C in '0' .. '9' | 'a' .. 'f' | 'A' .. 'F')
               then Encoded (Natural'Value ("16#" & Name (Name'First + 2 .. Name'Last) & "#")) else "")
         elsif (for all C of Name (Name'First + 1 .. Name'Last) => C in '0' .. '9')
         then Encoded (Natural'Value (Name (Name'First + 1 .. Name'Last))) else "")
      else "");

   --  The value of an attribute, or "".
   function Attribute (Text, Name : String) return String is
      Low   : constant String := Lower (Text);
      Place : Natural := Ada.Strings.Fixed.Index (Low, Name & "=");
      Stop  : Natural;
   begin
      if Place = 0 then
         return "";
      end if;
      Place := Text'First - 1 + Place + Name'Length + 1;
      if Place <= Text'Last and then Text (Place) in '"' | ''' then
         Stop := Ada.Strings.Fixed.Index (Text (Place + 1 .. Text'Last), [Text (Place)]);
         return Text (Place + 1 .. (if Stop = 0 then Text'Last else Stop - 1));
      end if;
      Stop := Place;
      while Stop <= Text'Last and then Text (Stop) not in ' ' | '>' loop
         Stop := Stop + 1;
      end loop;
      return Text (Place .. Stop - 1);
   end Attribute;

   procedure Read_Words
     (B      : Builder;
      Text   : String;
      Format : Text_Format;
      Base   : Simple_Look;
      Rules  : Rule_Vectors.Vector;
      Tokens : in out Token_Vectors.Vector)
   is
      Now   : Simple_Look := Base;
      Open  : Tag_Vectors.Vector;
      Words : Unbounded_String;
      I     : Positive := Text'First;
      Stop  : Natural;

      procedure Flush is
      begin
         if Length (Words) > 0 then
            if Format = SRT and then Index (Words, "{\") > 0 then
               --  Tags of SubStation Alpha are common in SRT too.
               declare
                  Next  : Positive := 1;
                  First : Positive;
                  Last  : Natural;
                  All_Of : constant String := To_String (Words);
               begin
                  while Next <= All_Of'Last loop
                     Next_Line (All_Of, Next, First, Last);
                     Substation.Read_Text (B, All_Of (First .. Last), Tokens);
                     if Next <= All_Of'Last + 1 then
                        Tokens.Append (Token'(Kind => Hard_Break, others => <>));
                     end if;
                  end loop;
               end;
            else
               Append_Lines (To_String (Words), Tokens);
            end if;
            Words := Null_Unbounded_String;
         end if;
      end Flush;

      procedure Apply_Rules (Selector : String) is
      begin
         for R of Rules loop
            if To_String (R.Selector) = Selector then
               Apply (To_String (R.Declarations), Base.Size, Now);
            end if;
         end loop;
      end Apply_Rules;

      procedure Open_Named (Inside : String) is
         Stop  : Positive := Inside'First;
         Good  : Boolean;
      begin
         while Stop <= Inside'Last and then Inside (Stop) not in '.' | ' ' | ASCII.HT | ASCII.LF loop
            Stop := Stop + 1;
         end loop;
         declare
            Name : constant String := Lower (Inside (Inside'First .. Stop - 1));
         begin
            if Name = "br" and then Format = SRT then
               Append (Words, ASCII.LF);
               return;
            elsif Natural (Open.Length) >= Max_Open_Tags then
               return;
            end if;
            Flush;
            Open.Append (Open_Tag'(To_Unbounded_String (Name), Now));
            if Name in "b" | "strong" then
               Now.Bold := True;
            elsif Name in "i" | "em" then
               Now.Italic := True;
            elsif Name = "u" then
               Now.Underline := True;
            elsif Name in "s" | "strike" | "del" then
               Now.Strike := Format = SRT;
            elsif Name = "rt" then
               Now.Size := Now.Size / 2.0;
            elsif Name = "font" and then Format = SRT then
               Read_Colour (Attribute (Inside, "color"), Now.Fore, Good);
               if not Good and then Attribute (Inside, "color") /= "" then
                  Read_Colour ("#" & Attribute (Inside, "color"), Now.Fore, Good);
               end if;
               if Attribute (Inside, "face") /= "" then
                  Now.Font := To_Unbounded_String (Attribute (Inside, "face"));
               end if;
               if Number (Attribute (Inside, "size")) in 1.0 .. 200.0 then
                  Now.Size := Number (Attribute (Inside, "size"));
               end if;
            end if;
            if Format = WebVTT then
               Apply_Rules (Name);
               --  Classes: the predefined colours, then the sheet.
               while Stop < Inside'Last and then Inside (Stop) = '.' loop
                  declare
                     First : constant Positive := Stop + 1;
                  begin
                     Stop := First;
                     while Stop <= Inside'Last and then Inside (Stop) not in '.' | ' ' | ASCII.HT | ASCII.LF loop
                        Stop := Stop + 1;
                     end loop;
                     declare
                        Class : constant String := Inside (First .. Stop - 1);

                        function Predefined (Word : String) return Boolean is
                          (Word in "white" | "lime" | "cyan" | "red" | "yellow" | "magenta" | "blue" | "black");
                     begin
                        if Predefined (Class) then
                           Read_Colour (Class, Now.Fore, Good);
                        elsif Class'Length > 3 and then Class (Class'First .. Class'First + 2) = "bg_"
                          and then Predefined (Class (Class'First + 3 .. Class'Last))
                        then
                           Read_Colour (Class (Class'First + 3 .. Class'Last), Now.Back, Good);
                        end if;
                        Apply_Rules ("." & Class);
                        Apply_Rules (Name & "." & Class);
                     end;
                  end;
               end loop;
            end if;
            Emit (Now, Tokens);
         end;
      end Open_Named;

      procedure Close_Named (Name : String) is
      begin
         for K in reverse 1 .. Natural (Open.Length) loop
            if To_String (Open (K).Name) = Name then
               Flush;
               Now := Open (K).Before;
               Open.Set_Length (Ada.Containers.Count_Type (K - 1));
               Emit (Now, Tokens);
               return;
            end if;
         end loop;
      end Close_Named;
   begin
      Emit (Now, Tokens);
      while I <= Text'Last loop
         if Text (I) = '<' and then I < Text'Last
           and then (Format = WebVTT or else Text (I + 1) in 'a' .. 'z' | 'A' .. 'Z' | '/')
         then
            Stop := Ada.Strings.Fixed.Index (Text (I .. Text'Last), ">");
            Stop := (if Stop = 0 then Text'Last + 1 else Stop);
            if Text (I + 1) = '/' then
               Close_Named (Lower (Trimmed (Text (I + 2 .. Stop - 1))));
            elsif Text (I + 1) in 'a' .. 'z' | 'A' .. 'Z' then
               Open_Named (Text (I + 1 .. Stop - 1));
            end if;
            I := Stop + 1;
         elsif Text (I) = '&' and then Format = WebVTT then
            Stop := Ada.Strings.Fixed.Index (Text (I .. Text'Last), ";");
            if Stop in I + 2 .. I + 12 and then Entity (Text (I + 1 .. Stop - 1)) /= "" then
               Append (Words, Entity (Text (I + 1 .. Stop - 1)));
               I := Stop + 1;
            else
               Append (Words, '&');
               I := I + 1;
            end if;
         else
            Append (Words, Text (I));
            I := I + 1;
         end if;
      end loop;
      Flush;
   end Read_Words;

   ------------------------------------------------------------------------------------------------------------
   --  Places

   Wide : constant := 1_280;
   High : constant := 720;
   --  A twentieth of the height for the letters, and what a font needs above and below them.
   Line_Height : constant := 42.0;

   type Side is (Before, Middle, After, Automatic);

   --  Place a cue as WebVTT's "Processing model" does (section 7.2).
   procedure Place (Settings : String; Regions : Region_Vectors.Vector; Item : in out Event) is
      Text_Side : Side := Middle;
      Vertical  : Side := Automatic;
      Position  : Float := -1.0;
      Position_Side : Side := Automatic;
      Line      : Float := 0.0;
      Has_Line, Is_Percent : Boolean := False;
      Line_Side : Side := Before;
      Size      : Float := 100.0;
      In_Region : Natural := 0;

      --  The part behind a comma, or "".
      function Behind (Value : String) return String is
         Comma : constant Natural := Ada.Strings.Fixed.Index (Value, ",");
      begin
         return (if Comma = 0 then "" else Value (Comma + 1 .. Value'Last));
      end Behind;

      procedure Take (Name, Value : String) is
      begin
         if Name = "region" then
            for I in 1 .. Natural (Regions.Length) loop
               if To_String (Regions (I).Name) = Value then
                  In_Region := I;
               end if;
            end loop;
         elsif Name = "vertical" then
            Vertical := (if Value = "rl" then After elsif Value = "lr" then Before else Automatic);
         elsif Name = "line" then
            Has_Line := True;
            Is_Percent := Ada.Strings.Fixed.Index (Value, "%") > 0;
            Line := Number (Value);
            Line_Side := (if Behind (Value) = "center" then Middle elsif Behind (Value) = "end" then After else Before);
         elsif Name = "position" then
            Position := Float'Max (0.0, Float'Min (100.0, Number (Value)));
            Position_Side := (if Behind (Value) = "line-left" then Before
                              elsif Behind (Value) = "center" then Middle
                              elsif Behind (Value) = "line-right" then After else Automatic);
         elsif Name = "size" then
            Size := Float'Max (0.0, Float'Min (100.0, Number (Value, 100.0)));
         elsif Name = "align" then
            Text_Side := (if Value in "start" | "left" then Before
                          elsif Value in "end" | "right" then After else Middle);
         end if;
      end Take;

      First, Space, Across, Along : Float;
      Row : Natural;
   begin
      For_Settings (Settings, Take'Access);
      if Position < 0.0 then
         Position := (case Text_Side is when Before => 0.0, when After => 100.0, when others => 50.0);
      end if;
      if Position_Side = Automatic then
         Position_Side := Text_Side;
      end if;
      Space := (case Position_Side is
                   when Before => 100.0 - Position,
                   when After  => Position,
                   when others => 2.0 * Float'Min (Position, 100.0 - Position));
      Size := Float'Min (Size, Space);
      First := (case Position_Side is
                   when Before => Position,
                   when After  => Position - Size,
                   when others => Position - Size / 2.0);
      if In_Region > 0 and then Vertical = Automatic then
         --  Cues of a region stand on its lower edge, the later below the earlier.
         declare
            R    : constant Region := Regions (In_Region);
            Left : constant Float := R.Place_X - R.Anchor_X * R.Width / 100.0;
            Top  : constant Float := R.Place_Y / 100.0 * Float (High) - R.Anchor_Y / 100.0 * R.Lines * Line_Height;
         begin
            Item.Left := Float (Wide) * (Left + First * R.Width / 100.0) / 100.0;
            Item.Right := Float (Wide) - Float (Wide) * (Left + (First + Size) * R.Width / 100.0) / 100.0;
            Item.Vertical := Float (High) - (Top + R.Lines * Line_Height);
            Item.Tokens.Append
              (Tag (Tag_Alignment, (case Text_Side is when Before => 1.0, when After => 3.0, when others => 2.0)));
         end;
         return;
      end if;
      declare
         Length_Of_Line : constant Float := (if Vertical = Automatic then Float (Wide) else Float (High));
         Depth          : constant Float := (if Vertical = Automatic then Float (High) else Float (Wide));
      begin
         Item.Left := First / 100.0 * Length_Of_Line;
         Item.Right := Float (Wide) - Item.Left - Size / 100.0 * Length_Of_Line;
         Item.Vertical := 0.0;
         Across := (case Text_Side is
                       when Before => First,
                       when After  => First + Size,
                       when others => First + Size / 2.0) / 100.0 * Length_Of_Line;
         if not Has_Line and then Vertical = Automatic then
            Item.Tokens.Append
              (Tag (Tag_Alignment, (case Text_Side is when Before => 1.0, when After => 3.0, when others => 2.0)));
            return;
         end if;
         if not Has_Line then
            Line := (if Vertical = After then 0.0 else -1.0);
         end if;
         if Is_Percent then
            Along := Line / 100.0 * Depth;
            Row := (case Line_Side is when Before => 2, when Middle => 1, when others => 0);
         elsif Line >= 0.0 then
            Along := Line * Line_Height;
            Row := 2;
         else
            Along := Depth + (Line + 1.0) * Line_Height;
            Row := 0;
         end if;
      end;
      Item.Tokens.Append
        (Tag (Tag_Alignment,
              Float (3 * Row + (case Text_Side is when Before => 1, when After => 3, when others => 2))));
      if Vertical = Automatic then
         Item.Tokens.Append (Tag (Tag_Position, Across, Along));
      else
         --  Lines run down; the first is at the right with "rl", and at the left with "lr".
         Item.Tokens.Append
           (Tag (Tag_Position, (if Vertical = After then Float (Wide) - Along else Along), Across));
         Item.Tokens.Append (Tag (Tag_Angle_Z, -90.0));
         if Vertical = Before then
            --  Turned text has its first line at the right; here the block's other edge is at the place.
            Item.Tokens.Replace_Element
              (Item.Tokens.Last_Index - 2,
               Tag (Tag_Alignment,
                    Float (3 * (2 - Row) + (case Text_Side is when Before => 1, when After => 3, when others => 2))));
         end if;
      end if;
   end Place;

   procedure Convert (B : in out Builder; Cues : Cue_Track; Format : Text_Format) is
      Base    : Simple_Look;
      Rules   : Rule_Vectors.Vector;
      Regions : Region_Vectors.Vector;
      Status  : Status_Code := Ok;
   begin
      if Format = WebVTT then
         Base := (Size => Line_Height, Back => (0, 0, 0, 204), Font => To_Unbounded_String ("sans-serif"),
                  others => <>);
         Read_Head (To_String (Cues.Head), Rules, Regions);
         Prepare (B, Wide, High, Base);
         for R of Rules loop
            if Length (R.Selector) = 0 then
               Apply (To_String (R.Declarations), Base.Size, Base);
            end if;
         end loop;
      else
         Base := (Size => 16.0, Edge_Width => 1.0, Font => To_Unbounded_String ("sans-serif"), others => <>);
         Prepare (B, 384, 288, Base);
         B.Result.Styles.Reference (1).Left := 10.0;
         B.Result.Styles.Reference (1).Right := 10.0;
         B.Result.Styles.Reference (1).Vertical := 10.0;
      end if;
      B.Result.Lang := Cues.Lang;
      B.Result.Diag := Cues.Diag;
      B.Result.Skip_Count := Cues.Skip_Count;
      for C of Cues.Cues loop
         declare
            Item : Event := (Start    => C.Start,
                             Finish   => C.Finish,
                             Left     => B.Result.Styles (1).Left,
                             Right    => B.Result.Styles (1).Right,
                             Vertical => B.Result.Styles (1).Vertical,
                             others   => <>);
            Own  : Simple_Look := Base;
         begin
            if Format = WebVTT then
               for R of Rules loop
                  if Length (C.Identifier) > 0 and then R.Selector = "#" & C.Identifier then
                     Apply (To_String (R.Declarations), Base.Size, Own);
                  end if;
               end loop;
               Place (To_String (C.Settings), Regions, Item);
            end if;
            Read_Words (B, To_String (C.Text), Format, Own, Rules, Item.Tokens);
            for T of Item.Tokens loop
               if T.Kind = Tag_Reset and then T.Values (1) = 0.0 then
                  T.Values (1) := 1.0;
               end if;
            end loop;
            if (for some T of Item.Tokens => T.Kind = Tag_Angle_Z) then
               --  Fonts for vertical text, in which wide characters stand upright.
               declare
                  Turned : Token_Vectors.Vector;
                  Upright : constant Token :=
                    (Kind => Tag_Font, Text => "@" & Own.Font, others => <>);
               begin
                  Turned.Append (Upright);
                  for T of Item.Tokens loop
                     Turned.Append (T);
                     if T.Kind = Tag_Reset then
                        Turned.Append (Upright);
                     elsif T.Kind = Tag_Font and then Length (T.Text) > 0 then
                        Turned.Reference (Turned.Last_Index).Text := "@" & T.Text;
                     end if;
                  end loop;
                  Item.Tokens := Turned;
               end;
            end if;
            Add (B, Item, Status);
         end;
      end loop;
   end Convert;

end Videolib.Subtitles.Scripts.Markup;
