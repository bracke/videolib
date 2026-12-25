package body Videolib.Testing.JSON is

   Bad_Text : exception;

   procedure Parse (Text : String; Doc : out Document; Valid : out Boolean) is
      P : Natural := Text'First;

      procedure Skip is
      begin
         while P <= Text'Last and then Text (P) in ' ' | ASCII.HT | ASCII.LF | ASCII.CR loop
            P := P + 1;
         end loop;
      end Skip;

      procedure Expect (C : Character) is
      begin
         Skip;
         if P > Text'Last or else Text (P) /= C then
            raise Bad_Text;
         end if;
         P := P + 1;
      end Expect;

      function UTF8 (Code : Natural) return String is
      begin
         if Code < 16#80# then
            return [Character'Val (Code)];
         elsif Code < 16#800# then
            return [Character'Val (16#C0# + Code / 64), Character'Val (16#80# + Code mod 64)];
         else
            return [Character'Val (16#E0# + Code / 4096), Character'Val (16#80# + (Code / 64) mod 64),
                    Character'Val (16#80# + Code mod 64)];
         end if;
      end UTF8;

      function Read_String return Unbounded_String is
         Result : Unbounded_String;
      begin
         Expect ('"');
         loop
            if P > Text'Last then
               raise Bad_Text;
            end if;
            declare
               C : constant Character := Text (P);
            begin
               P := P + 1;
               exit when C = '"';
               if C = '\' then
                  if P > Text'Last then
                     raise Bad_Text;
                  end if;
                  case Text (P) is
                     when '"' | '\' | '/' => Append (Result, Text (P));
                     when 'b' => Append (Result, ASCII.BS);
                     when 'f' => Append (Result, ASCII.FF);
                     when 'n' => Append (Result, ASCII.LF);
                     when 'r' => Append (Result, ASCII.CR);
                     when 't' => Append (Result, ASCII.HT);
                     when 'u' =>
                        if P + 4 > Text'Last then
                           raise Bad_Text;
                        end if;
                        Append (Result, UTF8 (Natural'Value ("16#" & Text (P + 1 .. P + 4) & "#")));
                        P := P + 4;
                     when others => raise Bad_Text;
                  end case;
                  P := P + 1;
               elsif Character'Pos (C) < 32 then
                  raise Bad_Text;
               else
                  Append (Result, C);
               end if;
            end;
         end loop;
         return Result;
      end Read_String;

      function Value return Value_Id;

      function Add (N : Node) return Value_Id is
      begin
         Doc.Nodes.Append (N);
         return Value_Id (Doc.Nodes.Length);
      end Add;

      function Value return Value_Id is
         N : Node;
      begin
         Skip;
         if P > Text'Last then
            raise Bad_Text;
         end if;
         case Text (P) is
            when '{' =>
               P := P + 1;
               N.Kind := Object_Value;
               Skip;
               if P <= Text'Last and then Text (P) = '}' then
                  P := P + 1;
               else
                  loop
                     declare
                        Name  : constant Unbounded_String := Read_String;
                        Child : Value_Id;
                     begin
                        Expect (':');
                        Child := Value;
                        Doc.Nodes (Positive (Child)).Key := Name;
                        N.Children.Append (Child);
                     end;
                     Skip;
                     exit when P <= Text'Last and then Text (P) = '}';
                     Expect (',');
                  end loop;
                  P := P + 1;
               end if;
            when '[' =>
               P := P + 1;
               N.Kind := Array_Value;
               Skip;
               if P <= Text'Last and then Text (P) = ']' then
                  P := P + 1;
               else
                  loop
                     N.Children.Append (Value);
                     Skip;
                     exit when P <= Text'Last and then Text (P) = ']';
                     Expect (',');
                  end loop;
                  P := P + 1;
               end if;
            when '"' =>
               N.Kind := String_Value;
               N.Text := Read_String;
            when others =>
               declare
                  First : constant Natural := P;
               begin
                  while P <= Text'Last and then Text (P) not in ',' | '}' | ']' | ' ' | ASCII.LF | ASCII.CR | ASCII.HT
                  loop
                     P := P + 1;
                  end loop;
                  N.Text := To_Unbounded_String (Text (First .. P - 1));
                  if N.Text = "true" or else N.Text = "false" then
                     N.Kind := Boolean_Value;
                  elsif N.Text = "null" then
                     N.Kind := Null_Value;
                  elsif Length (N.Text) > 0 and then Element (N.Text, 1) in '-' | '0' .. '9' then
                     N.Kind := Number_Value;
                  else
                     raise Bad_Text;
                  end if;
               end;
         end case;
         return Add (N);
      end Value;
   begin
      Doc.Nodes.Clear;
      Doc.Top := No_Value;
      Doc.Top := Value;
      Skip;
      Valid := P > Text'Last;
   exception
      when Bad_Text | Constraint_Error =>
         Valid := False;
   end Parse;

   function Root (Doc : Document) return Value_Id is (Doc.Top);

   function Kind (Doc : Document; V : Value_Id) return Value_Kind is (Doc.Nodes (Positive (V)).Kind);

   function Text (Doc : Document; V : Value_Id) return String is (To_String (Doc.Nodes (Positive (V)).Text));

   function Count (Doc : Document; V : Value_Id) return Natural is
     (Natural (Doc.Nodes (Positive (V)).Children.Length));

   function Item (Doc : Document; V : Value_Id; I : Positive) return Value_Id is
     (Doc.Nodes (Positive (V)).Children (I));

   function Key (Doc : Document; V : Value_Id; I : Positive) return String is
     (To_String (Doc.Nodes (Positive (Item (Doc, V, I))).Key));

   function Member (Doc : Document; V : Value_Id; Name : String) return Value_Id is
   begin
      if Kind (Doc, V) /= Object_Value then
         return No_Value;
      end if;
      for I in 1 .. Count (Doc, V) loop
         if Key (Doc, V, I) = Name then
            return Item (Doc, V, I);
         end if;
      end loop;
      return No_Value;
   end Member;

end Videolib.Testing.JSON;
