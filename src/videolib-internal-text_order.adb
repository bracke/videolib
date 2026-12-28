package body Videolib.Internal.Text_Order is

   function Is_Mark (Code : Code_Point) return Boolean is
     (Code in 16#0300# .. 16#036F# | 16#0483# .. 16#0489# | 16#0591# .. 16#05BD# | 16#05BF# | 16#05C1# .. 16#05C2#
        | 16#05C4# .. 16#05C5# | 16#05C7# | 16#0610# .. 16#061A# | 16#064B# .. 16#065F# | 16#0670#
        | 16#06D6# .. 16#06DC# | 16#06DF# .. 16#06E4# | 16#06E7# .. 16#06E8# | 16#06EA# .. 16#06ED# | 16#0711#
        | 16#0730# .. 16#074A# | 16#08D3# .. 16#08E1# | 16#08E3# .. 16#08FF# | 16#093C# | 16#0941# .. 16#0948#
        | 16#094D# | 16#0E31# | 16#0E34# .. 16#0E3A# | 16#0E47# .. 16#0E4E# | 16#0EB1# | 16#0EB4# .. 16#0EBC#
        | 16#0EC8# .. 16#0ECD# | 16#1AB0# .. 16#1AFF# | 16#1DC0# .. 16#1DFF# | 16#20D0# .. 16#20F0#
        | 16#302A# .. 16#302F# | 16#3099# .. 16#309A# | 16#FE20# .. 16#FE2F#);

   function Breaks_Between (Left, Right : Code_Point) return Boolean is
      --  Signs that do not begin a line, and those that do not end one.
      function Clings (Code : Code_Point) return Boolean is
        (Code in 16#3001# | 16#3002# | 16#3005# | 16#3009# | 16#300B# | 16#300D# | 16#300F# | 16#3011# | 16#3015#
           | 16#3017# | 16#3019# | 16#301B# | 16#301C# | 16#3041# | 16#3043# | 16#3045# | 16#3047# | 16#3049#
           | 16#3063# | 16#3083# | 16#3085# | 16#3087# | 16#30A1# | 16#30A3# | 16#30A5# | 16#30A7# | 16#30A9#
           | 16#30C3# | 16#30E3# | 16#30E5# | 16#30E7# | 16#30FB# | 16#30FC# | 16#FF01# | 16#FF09# | 16#FF0C#
           | 16#FF0E# | 16#FF1A# | 16#FF1B# | 16#FF1F# | 16#FF3D# | 16#FF5D#
           | Character'Pos (',') | Character'Pos ('.') | Character'Pos ('!') | Character'Pos ('?')
           | Character'Pos (')') | Character'Pos (']') | Character'Pos ('"') | 16#2019# | 16#201D# | 16#2026#);
      function Opens (Code : Code_Point) return Boolean is
        (Code in 16#3008# | 16#300A# | 16#300C# | 16#300E# | 16#3010# | 16#3014# | 16#3016# | 16#3018# | 16#301A#
           | 16#FF08# | 16#FF3B# | 16#FF5B# | Character'Pos ('(') | Character'Pos ('[') | Character'Pos ('"')
           | 16#2018# | 16#201C#);
      --  Korean is broken at its spaces.
      function Free (Code : Code_Point) return Boolean is
        (Is_Upright (Code) and then Code not in 16#1100# .. 16#11FF# | 16#3130# .. 16#318F# | 16#AC00# .. 16#D7FF#);
   begin
      return (Free (Left) or else Free (Right)) and then not Clings (Right) and then not Opens (Left)
        and then not Is_Mark (Right);
   end Breaks_Between;

   type Class is
     (Left_Letter, Right_Letter, Arabic_Letter, European_Digit, Arabic_Digit, Sign, Terminator, Common_Separator,
      Mark, Neutral);

   function Class_Of (Code : Code_Point) return Class is
     (if Is_Mark (Code) then Mark
      elsif Is_Hidden (Code) then
        (case Code is
            when 16#200E# => Left_Letter,
            when 16#200F# => Right_Letter,
            when 16#061C# => Arabic_Letter,
            when others   => Mark)
      else
        (case Code is
            when Character'Pos ('0') .. Character'Pos ('9') | 16#06F0# .. 16#06F9# | 16#FF10# .. 16#FF19# =>
              European_Digit,
            when 16#0660# .. 16#0669# | 16#066B# .. 16#066C# => Arabic_Digit,
            when Character'Pos ('+') | Character'Pos ('-') | 16#2212# => Sign,
            when Character'Pos ('#') .. Character'Pos ('%') | 16#A2# .. 16#A5# | 16#B0# .. 16#B1# | 16#066A#
               | 16#2030# .. 16#2034# | 16#20A0# .. 16#20CF# => Terminator,
            when Character'Pos (',') | Character'Pos ('.') | Character'Pos ('/') | Character'Pos (':') | 16#A0#
               | 16#060C# => Common_Separator,
            when 0 .. 16#22# | 16#26# .. 16#2A# | 16#3B# .. 16#40# | 16#5B# .. 16#60# | 16#7B# .. 16#7F#
               | 16#A1# | 16#A6# .. 16#A9# | 16#AB# .. 16#AF# | 16#B4# | 16#B6# .. 16#B8# | 16#BB# .. 16#BF# | 16#D7#
               | 16#F7# | 16#2010# .. 16#202F# | 16#2035# .. 16#206F# | 16#2190# .. 16#2211#
               | 16#2213# .. 16#2BFF# | 16#3000# .. 16#3004#
               | 16#3008# .. 16#3020# => Neutral,
            when 16#0590# .. 16#05FF# | 16#07C0# .. 16#085F# | 16#FB1D# .. 16#FB4F# | 16#10800# .. 16#10FFF# =>
              Right_Letter,
            when 16#0600# .. 16#060B# | 16#060D# .. 16#065F# | 16#066D# .. 16#06EF# | 16#06FA# .. 16#07BF#
               | 16#0860# .. 16#08FF#
               | 16#FB50# .. 16#FDFF# | 16#FE70# .. 16#FEFE# => Arabic_Letter,
            when others => Left_Letter));

   function Levels_Of (Text : Code_Points; By_Letters : Boolean := True) return Levels is
      Result : Levels (Text'Range) := [others => 0];
      Kinds  : array (Text'Range) of Class;
      Base   : Level := 0;
      Strong : Class;
      Mixed  : Boolean := False;
   begin
      for I in Text'Range loop
         Kinds (I) := Class_Of (Text (I));
         Mixed := Mixed or else Kinds (I) in Right_Letter | Arabic_Letter | Arabic_Digit;
      end loop;
      if not Mixed then
         return Result;
      end if;
      for K of Kinds loop
         exit when not By_Letters;
         if K in Left_Letter .. Arabic_Letter then
            Base := (if K = Left_Letter then 0 else 1);
            exit;
         end if;
      end loop;
      declare
         Around : constant Class := (if Base = 0 then Left_Letter else Right_Letter);
         Before : Class := Around;
      begin
         --  Marks go with their letters; digits behind Arabic letters are Arabic ones.
         Strong := Around;
         for K of Kinds loop
            if K = Mark then
               K := Before;
            end if;
            if K in Left_Letter .. Arabic_Letter then
               Strong := K;
            elsif K = European_Digit and then Strong = Arabic_Letter then
               K := Arabic_Digit;
            end if;
            Before := K;
         end loop;
         for K of Kinds loop
            if K = Arabic_Letter then
               K := Right_Letter;
            end if;
         end loop;
         --  A separator between digits, and terminators next to them, are part of the number.
         for I in Text'First + 1 .. Text'Last - 1 loop
            if Kinds (I) in Sign | Common_Separator and then Kinds (I - 1) = Kinds (I + 1)
              and then (Kinds (I - 1) = European_Digit
                        or else (Kinds (I) = Common_Separator and then Kinds (I - 1) = Arabic_Digit))
            then
               Kinds (I) := Kinds (I - 1);
            end if;
         end loop;
         for I in Text'First + 1 .. Text'Last loop
            if Kinds (I) = Terminator and then Kinds (I - 1) = European_Digit then
               Kinds (I) := European_Digit;
            end if;
         end loop;
         for I in reverse Text'First .. Text'Last - 1 loop
            if Kinds (I) = Terminator and then Kinds (I + 1) = European_Digit then
               Kinds (I) := European_Digit;
            end if;
         end loop;
         --  European digits in left-to-right text are part of it.
         Strong := Around;
         for K of Kinds loop
            if K in Left_Letter | Right_Letter then
               Strong := K;
            elsif K = European_Digit and then Strong = Left_Letter then
               K := Left_Letter;
            elsif K in Sign | Terminator | Common_Separator then
               K := Neutral;
            end if;
         end loop;
         --  Neutral characters go with both neighbours when these agree, else with the paragraph.
         declare
            Last : Class := Around;
            I, J : Positive := Text'First;
            Next : Class;
            function Side (K : Class) return Class is (if K = Left_Letter then Left_Letter else Right_Letter);
         begin
            while I <= Text'Last loop
               if Kinds (I) = Neutral then
                  J := I;
                  while J < Text'Last and then Kinds (J + 1) = Neutral loop
                     J := J + 1;
                  end loop;
                  Next := (if J = Text'Last then Around else Side (Kinds (J + 1)));
                  for K in I .. J loop
                     Kinds (K) := (if Last = Next then Last else Around);
                  end loop;
                  I := J + 1;
               else
                  Last := Side (Kinds (I));
                  I := I + 1;
               end if;
            end loop;
         end;
      end;
      for I in Text'Range loop
         Result (I) :=
           (case Kinds (I) is
               when Left_Letter                   => (if Base = 0 then 0 else 2),
               when Right_Letter                  => 1,
               when European_Digit | Arabic_Digit => 2,
               when others                        => Base);
      end loop;
      return Result;
   end Levels_Of;

   function Order_Of (Line : Levels) return Places is
      Result : Places (1 .. Line'Length);
      I, J   : Positive;

      procedure Turn (From, To : Positive) is
         A : Positive := From;
         B : Positive := To;
         T : Positive;
      begin
         while A < B loop
            T := Result (A);
            Result (A) := Result (B);
            Result (B) := T;
            A := A + 1;
            B := B - 1;
         end loop;
      end Turn;
   begin
      for K in Result'Range loop
         Result (K) := Line'First + K - 1;
      end loop;
      for At_Level in reverse 1 .. Level'Last loop
         I := 1;
         while I <= Result'Last loop
            if Line (Line'First + I - 1) >= At_Level then
               J := I;
               while J < Result'Last and then Line (Line'First + J) >= At_Level loop
                  J := J + 1;
               end loop;
               Turn (I, J);
               I := J + 1;
            else
               I := I + 1;
            end if;
         end loop;
      end loop;
      return Result;
   end Order_Of;

   function Mirrored (Code : Code_Point) return Code_Point is
     (case Code is
         when Character'Pos ('(') => Character'Pos (')'),
         when Character'Pos (')') => Character'Pos ('('),
         when Character'Pos ('<') => Character'Pos ('>'),
         when Character'Pos ('>') => Character'Pos ('<'),
         when Character'Pos ('[') => Character'Pos (']'),
         when Character'Pos (']') => Character'Pos ('['),
         when Character'Pos ('{') => Character'Pos ('}'),
         when Character'Pos ('}') => Character'Pos ('{'),
         when 16#AB#   => 16#BB#,
         when 16#BB#   => 16#AB#,
         when 16#2039# => 16#203A#,
         when 16#203A# => 16#2039#,
         when others   => Code);

   --  A letter and where its forms begin: alone, at the end, at the beginning and in the middle.
   type Letter is record
      Code  : Code_Point;
      Forms : Code_Point;
      Count : Positive range 1 .. 4;
   end record;
   type Letters is array (Positive range <>) of Letter;

   Arabic : constant Letters :=
      [(16#0621#, 16#FE80#, 1), (16#0622#, 16#FE81#, 2), (16#0623#, 16#FE83#, 2), (16#0624#, 16#FE85#, 2),
       (16#0625#, 16#FE87#, 2), (16#0626#, 16#FE89#, 4), (16#0627#, 16#FE8D#, 2), (16#0628#, 16#FE8F#, 4),
       (16#0629#, 16#FE93#, 2), (16#062A#, 16#FE95#, 4), (16#062B#, 16#FE99#, 4), (16#062C#, 16#FE9D#, 4),
       (16#062D#, 16#FEA1#, 4), (16#062E#, 16#FEA5#, 4), (16#062F#, 16#FEA9#, 2), (16#0630#, 16#FEAB#, 2),
       (16#0631#, 16#FEAD#, 2), (16#0632#, 16#FEAF#, 2), (16#0633#, 16#FEB1#, 4), (16#0634#, 16#FEB5#, 4),
       (16#0635#, 16#FEB9#, 4), (16#0636#, 16#FEBD#, 4), (16#0637#, 16#FEC1#, 4), (16#0638#, 16#FEC5#, 4),
       (16#0639#, 16#FEC9#, 4), (16#063A#, 16#FECD#, 4), (16#0641#, 16#FED1#, 4), (16#0642#, 16#FED5#, 4),
       (16#0643#, 16#FED9#, 4), (16#0644#, 16#FEDD#, 4), (16#0645#, 16#FEE1#, 4), (16#0646#, 16#FEE5#, 4),
       (16#0647#, 16#FEE9#, 4), (16#0648#, 16#FEED#, 2), (16#0649#, 16#FEEF#, 2), (16#064A#, 16#FEF1#, 4),
       (16#0671#, 16#FB50#, 2), (16#0677#, 16#FBDD#, 1), (16#0679#, 16#FB66#, 4), (16#067A#, 16#FB5E#, 4),
       (16#067B#, 16#FB52#, 4), (16#067E#, 16#FB56#, 4), (16#067F#, 16#FB62#, 4), (16#0680#, 16#FB5A#, 4),
       (16#0683#, 16#FB76#, 4), (16#0684#, 16#FB72#, 4), (16#0686#, 16#FB7A#, 4), (16#0687#, 16#FB7E#, 4),
       (16#0688#, 16#FB88#, 2), (16#068C#, 16#FB84#, 2), (16#068D#, 16#FB82#, 2), (16#068E#, 16#FB86#, 2),
       (16#0691#, 16#FB8C#, 2), (16#0698#, 16#FB8A#, 2), (16#06A4#, 16#FB6A#, 4), (16#06A6#, 16#FB6E#, 4),
       (16#06A9#, 16#FB8E#, 4), (16#06AD#, 16#FBD3#, 4), (16#06AF#, 16#FB92#, 4), (16#06B1#, 16#FB9A#, 4),
       (16#06B3#, 16#FB96#, 4), (16#06BA#, 16#FB9E#, 2), (16#06BB#, 16#FBA0#, 4), (16#06BE#, 16#FBAA#, 4),
       (16#06C0#, 16#FBA4#, 2), (16#06C1#, 16#FBA6#, 4), (16#06C5#, 16#FBE0#, 2), (16#06C6#, 16#FBD9#, 2),
       (16#06C7#, 16#FBD7#, 2), (16#06C8#, 16#FBDB#, 2), (16#06C9#, 16#FBE2#, 2), (16#06CB#, 16#FBDE#, 2),
       (16#06CC#, 16#FBFC#, 4), (16#06D0#, 16#FBE4#, 4), (16#06D2#, 16#FBAE#, 2), (16#06D3#, 16#FBB0#, 2)];

   function Find (Code : Code_Point) return Natural is
      Low  : Positive := Arabic'First;
      High : Natural := Arabic'Last;
      Mid  : Positive;
   begin
      while Low <= High loop
         Mid := (Low + High) / 2;
         if Arabic (Mid).Code = Code then
            return Mid;
         elsif Arabic (Mid).Code < Code then
            Low := Mid + 1;
         else
            High := Mid - 1;
         end if;
      end loop;
      return 0;
   end Find;

   Lam            : constant Code_Point := 16#0644#;
   Stretch        : constant Code_Point := 16#0640#;
   Joiner         : constant Code_Point := 16#200D#;
   Non_Joiner     : constant Code_Point := 16#200C#;

   function Joined (Text : Code_Points) return Code_Points is
      Result : Code_Points := Text;
      --  Whether the letter before reaches out to the next.
      Before : Boolean := False;

      function Next_Letter (After : Positive) return Natural is
      begin
         for I in After + 1 .. Text'Last loop
            if not Is_Mark (Text (I)) then
               return I;
            end if;
         end loop;
         return 0;
      end Next_Letter;

      --  Whether a letter joins one before it, and one behind it.
      function Takes (Code : Code_Point) return Boolean is
        (Code in Stretch | Joiner or else (Find (Code) > 0 and then Arabic (Find (Code)).Count > 1));
      function Gives (Code : Code_Point) return Boolean is
        (Code in Stretch | Joiner or else (Find (Code) > 0 and then Arabic (Find (Code)).Count = 4));

      I : Positive := Text'First;
      N : Natural;
      K : Natural;
      Behind : Boolean;
   begin
      while I <= Text'Last loop
         if not Is_Mark (Text (I)) then
            K := Find (Text (I));
            N := Next_Letter (I);
            if Text (I) = Lam and then N > 0 and then Text (N) in 16#0622# | 16#0623# | 16#0625# | 16#0627# then
               Result (I) :=
                 (case Text (N) is
                     when 16#0622# => 16#FEF5#,
                     when 16#0623# => 16#FEF7#,
                     when 16#0625# => 16#FEF9#,
                     when others   => 16#FEFB#) + (if Before then 1 else 0);
               Result (N) := 0;
               Before := False;
               I := N;
            elsif K > 0 then
               Behind := Gives (Text (I)) and then N > 0 and then Text (N) /= Non_Joiner and then Takes (Text (N));
               Result (I) := Arabic (K).Forms
                 + (if Before and then Behind then 3
                    elsif Behind then 2
                    elsif Before and then Arabic (K).Count > 1 then 1
                    else 0);
               Before := Gives (Text (I));
            else
               Before := Gives (Text (I));
            end if;
         end if;
         I := I + 1;
      end loop;
      return Result;
   end Joined;

end Videolib.Internal.Text_Order;
