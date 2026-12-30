with Ada.Characters.Latin_1;
with Ada.Containers;
with Ada.Strings.Fixed;
with Ada.Characters.Handling;

package body Videolib.Internal.Network.Markup is

   use Ada.Strings.Fixed;
   use type Ada.Containers.Count_Type;

   package L1 renames Ada.Characters.Latin_1;

   function Is_Space (C : Character) return Boolean is (C in ' ' | L1.HT | L1.LF | L1.CR);

   function Is_Name (C : Character) return Boolean is
     (C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' | '.' | ':' or else Character'Pos (C) >= 128);

   --  Text with its references replaced.
   procedure Decode (Raw : String; Result : out Unbounded_String; Good : out Boolean) is
      Next : Positive := Raw'First;
      Mark : Natural;
      Stop : Natural;

      procedure Add_Code (Code : Natural) is
         function Byte (Value : Natural) return Character is (Character'Val (Value));
      begin
         case Code is
            when 9 | 10 | 13 | 32 .. 127 =>
               Append (Result, Byte (Code));
            when 128 .. 16#7FF# =>
               Append (Result, Byte (16#C0# + Code / 64) & Byte (16#80# + Code mod 64));
            when 16#800# .. 16#D7FF# | 16#E000# .. 16#FFFD# =>
               Append (Result, Byte (16#E0# + Code / 4_096) & Byte (16#80# + Code / 64 mod 64)
                       & Byte (16#80# + Code mod 64));
            when 16#1_0000# .. 16#10_FFFF# =>
               Append (Result, Byte (16#F0# + Code / 262_144) & Byte (16#80# + Code / 4_096 mod 64)
                       & Byte (16#80# + Code / 64 mod 64) & Byte (16#80# + Code mod 64));
            when others =>
               Good := False;
         end case;
      end Add_Code;

      procedure Add_Number (Digit_Text : String; Base : Positive) is
         Code  : Natural := 0;
         Digit : Natural;
      begin
         Good := Digit_Text'Length in 1 .. 8;
         if Good then
            for C of Digit_Text loop
               case C is
                  when '0' .. '9' => Digit := Character'Pos (C) - Character'Pos ('0');
                  when 'a' .. 'f' => Digit := Character'Pos (C) - Character'Pos ('a') + 10;
                  when 'A' .. 'F' => Digit := Character'Pos (C) - Character'Pos ('A') + 10;
                  when others     => Digit := 16;
               end case;
               Good := Digit < Base and then Code <= 16#10_FFFF#;
               exit when not Good;
               Code := Code * Base + Digit;
            end loop;
         end if;
         if Good then
            Add_Code (Code);
         end if;
      end Add_Number;
   begin
      Result := Null_Unbounded_String;
      Good := True;
      while Next <= Raw'Last loop
         Mark := Index (Raw (Next .. Raw'Last), "&");
         if Mark = 0 then
            Append (Result, Raw (Next .. Raw'Last));
            return;
         end if;
         Append (Result, Raw (Next .. Mark - 1));
         Stop := Index (Raw (Mark .. Raw'Last), ";");
         Good := Stop > Mark + 1;
         exit when not Good;
         declare
            Word : constant String := Raw (Mark + 1 .. Stop - 1);
         begin
            if Word = "amp" then
               Append (Result, '&');
            elsif Word = "lt" then
               Append (Result, '<');
            elsif Word = "gt" then
               Append (Result, '>');
            elsif Word = "quot" then
               Append (Result, '"');
            elsif Word = "apos" then
               Append (Result, ''');
            elsif Word'Length > 2 and then Word (Word'First .. Word'First + 1) = "#x" then
               Add_Number (Word (Word'First + 2 .. Word'Last), 16);
            elsif Word (Word'First) = '#' then
               Add_Number (Word (Word'First + 1 .. Word'Last), 10);
            else
               Good := False;
            end if;
         end;
         exit when not Good;
         Next := Stop + 1;
      end loop;
   end Decode;

   --  Whether Text goes on with Word at Place.
   function At_Word (Text : String; Place : Positive; Word : String) return Boolean is
     (Place <= Text'Last and then Text'Last - Place >= Word'Length - 1
      and then Text (Place .. Place + Word'Length - 1) = Word);

   procedure Parse (Text : String; Item : out Document; Status : out Videolib.Status_Code) is
      type Open_Element is record
         Node : Natural := 0;
         --  Its last child so far.
         Last : Natural := 0;
      end record;
      Stack : array (1 .. Max_Depth) of Open_Element;
      Depth : Natural := 0;
      Next  : Positive := Text'First;
      Stop  : Natural;
      Good  : Boolean;

      function Without_Prefix (Name : String) return String is
        (Name (Index (Name, ":") + (if Index (Name, ":") = 0 then Name'First else 1) .. Name'Last));

      procedure Skip_Space is
      begin
         while Next <= Text'Last and then Is_Space (Text (Next)) loop
            Next := Next + 1;
         end loop;
      end Skip_Space;

      --  Go behind the next Word.
      procedure Skip_Past (Word : String) is
      begin
         Stop := Index (Text (Next .. Text'Last), Word);
         if Stop = 0 then
            Status := Malformed;
         else
            Next := Stop + Word'Length;
         end if;
      end Skip_Past;

      procedure Add_Text (Raw : String; Plain : Boolean) is
         Words : Unbounded_String;
         Blank : constant Boolean := (for all C of Raw => Is_Space (C));
      begin
         if Blank then
            return;
         elsif Depth = 0 then
            Status := Malformed;
            return;
         end if;
         if Plain then
            Words := To_Unbounded_String (Raw);
         else
            Decode (Raw, Words, Good);
            if not Good then
               Status := Malformed;
               return;
            end if;
         end if;
         Append (Item.Elements (Stack (Depth).Node).Text, Words);
      end Add_Text;

      procedure Read_Name (First, Last : out Natural) is
      begin
         First := Next;
         while Next <= Text'Last and then Is_Name (Text (Next)) loop
            Next := Next + 1;
         end loop;
         Last := Next - 1;
         if Last < First then
            Status := Malformed;
         end if;
      end Read_Name;

      procedure Read_Element is
         First, Last : Natural;
         One         : Element;
         Mine        : Attribute;
         Quote       : Character;
         Node        : Positive;
      begin
         Read_Name (First, Last);
         if Status /= Ok then
            return;
         elsif Depth = 0 and then not Item.Elements.Is_Empty then
            Status := Malformed;
            return;
         elsif Item.Elements.Length >= Max_Elements then
            Status := Over_Limit;
            return;
         end if;
         One.Name := To_Unbounded_String (Without_Prefix (Text (First .. Last)));
         One.First := Item.Attributes.Last_Index + 1;
         loop
            Skip_Space;
            if Next > Text'Last then
               Status := Malformed;
               return;
            end if;
            exit when Text (Next) in '>' | '/';
            Read_Name (First, Last);
            Skip_Space;
            if Status /= Ok or else Next >= Text'Last or else Text (Next) /= '=' then
               Status := Malformed;
               return;
            end if;
            Next := Next + 1;
            Skip_Space;
            if Next >= Text'Last or else Text (Next) not in '"' | ''' then
               Status := Malformed;
               return;
            end if;
            Quote := Text (Next);
            Stop := Index (Text (Next + 1 .. Text'Last), [Quote]);
            if Stop = 0 or else Index (Text (Next + 1 .. Stop - 1), "<") > 0 then
               Status := Malformed;
               return;
            end if;
            Mine.Name := To_Unbounded_String (Text (First .. Last));
            Decode (Text (Next + 1 .. Stop - 1), Mine.Value, Good);
            if not Good
              or else (for some K in One.First .. Item.Attributes.Last_Index =>
                         Item.Attributes.Element (K).Name = Mine.Name)
            then
               Status := Malformed;
               return;
            elsif One.Count = Max_Attributes then
               Status := Over_Limit;
               return;
            end if;
            Item.Attributes.Append (Mine);
            One.Count := One.Count + 1;
            Next := Stop + 1;
         end loop;
         Item.Elements.Append (One);
         Node := Item.Elements.Last_Index;
         if Depth > 0 then
            if Stack (Depth).Last = 0 then
               Item.Elements (Stack (Depth).Node).Child := Node;
            else
               Item.Elements (Stack (Depth).Last).Sibling := Node;
            end if;
            Stack (Depth).Last := Node;
         end if;
         if Text (Next) = '/' then
            if Next = Text'Last or else Text (Next + 1) /= '>' then
               Status := Malformed;
               return;
            end if;
            Next := Next + 2;
         else
            Next := Next + 1;
            if Depth = Max_Depth then
               Status := Over_Limit;
               return;
            end if;
            Depth := Depth + 1;
            Stack (Depth) := (Node => Node, Last => 0);
         end if;
      end Read_Element;

      procedure Read_End is
         First, Last : Natural;
      begin
         Read_Name (First, Last);
         Skip_Space;
         if Status /= Ok or else Depth = 0 or else Next > Text'Last or else Text (Next) /= '>'
           or else To_String (Item.Elements (Stack (Depth).Node).Name) /= Without_Prefix (Text (First .. Last))
         then
            Status := Malformed;
            return;
         end if;
         Next := Next + 1;
         Depth := Depth - 1;
      end Read_End;
   begin
      Item := (others => <>);
      Status := Ok;
      if At_Word (Text, Next, Character'Val (16#EF#) & Character'Val (16#BB#) & Character'Val (16#BF#)) then
         Next := Next + 3;
      end if;
      Skip_Space;
      if Next > Text'Last or else Text (Next) /= '<' then
         Status := Unknown_Format;
         return;
      end if;
      if At_Word (Text, Next, "<?xml") then
         Stop := Index (Text (Next .. Text'Last), "?>");
         if Stop > 0 then
            declare
               Head : constant String := Ada.Characters.Handling.To_Lower (Text (Next .. Stop - 1));
            begin
               if Index (Head, "encoding") > 0 and then Index (Head, "utf-8") = 0
                 and then Index (Head, "us-ascii") = 0
               then
                  Status := Unsupported_Feature;
                  return;
               end if;
            end;
         end if;
      end if;
      while Next <= Text'Last and then Status = Ok loop
         if Text (Next) /= '<' then
            Stop := Index (Text (Next .. Text'Last), "<");
            Stop := (if Stop = 0 then Text'Last + 1 else Stop);
            Add_Text (Text (Next .. Stop - 1), Plain => False);
            Next := Stop;
         elsif At_Word (Text, Next, "<!--") then
            Next := Next + 4;
            Skip_Past ("-->");
         elsif At_Word (Text, Next, "<![CDATA[") then
            Next := Next + 9;
            Stop := Index (Text (Next .. Text'Last), "]]>");
            if Stop = 0 then
               Status := Malformed;
            else
               Add_Text (Text (Next .. Stop - 1), Plain => True);
               Next := Stop + 3;
            end if;
         elsif At_Word (Text, Next, "<!") then
            Status := Unsupported_Feature;
         elsif At_Word (Text, Next, "<?") then
            Skip_Past ("?>");
         elsif At_Word (Text, Next, "</") then
            Next := Next + 2;
            Read_End;
         else
            Next := Next + 1;
            Read_Element;
         end if;
      end loop;
      if Status = Ok and then (Depth > 0 or else Item.Elements.Is_Empty) then
         Status := Malformed;
      end if;
      if Status /= Ok then
         Item := (others => <>);
      end if;
   end Parse;

   function Name (Item : Document; Node : Positive) return String is (To_String (Item.Elements (Node).Name));

   function Text (Item : Document; Node : Positive) return String is
     (Trim (To_String (Item.Elements (Node).Text), Ada.Strings.Both));

   --  The place of an attribute, 0 without it.
   function Place (Item : Document; Node : Positive; Attribute : String) return Natural is
      E : Element renames Item.Elements (Node);
   begin
      for K in E.First .. E.First + E.Count - 1 loop
         if To_String (Item.Attributes (K).Name) = Attribute then
            return K;
         end if;
      end loop;
      return 0;
   end Place;

   function Has (Item : Document; Node : Positive; Attribute : String) return Boolean is
     (Place (Item, Node, Attribute) > 0);

   function Value (Item : Document; Node : Positive; Attribute : String; Default : String := "") return String is
      K : constant Natural := Place (Item, Node, Attribute);
   begin
      return (if K = 0 then Default else To_String (Item.Attributes (K).Value));
   end Value;

   function Find (Item : Document; From : Natural; Name : String) return Natural is
      Node : Natural := From;
   begin
      while Node /= 0 and then To_String (Item.Elements (Node).Name) /= Name loop
         Node := Item.Elements (Node).Sibling;
      end loop;
      return Node;
   end Find;

   function Child (Item : Document; Node : Positive; Name : String) return Natural is
     (Find (Item, Item.Elements (Node).Child, Name));

   function Next (Item : Document; Node : Positive; Name : String) return Natural is
     (Find (Item, Item.Elements (Node).Sibling, Name));

end Videolib.Internal.Network.Markup;
