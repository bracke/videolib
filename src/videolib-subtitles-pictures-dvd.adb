package body Videolib.Subtitles.Pictures.DVD is

   use type Byte;

   function Is_HD (Data : Byte_Array) return Boolean is (Number_At (Data, Data'First, 2) = 0);

   function Large_Number (Data : Byte_Array; Index : Byte_Offset) return Natural is
     (if Data (Index) >= 128 then Natural'Last
      else Number_At (Data, Index, 1) * 16#100_0000# + Number_At (Data, Index + 1, 3));

   function Unit_Size (Data : Byte_Array) return Natural is
     (if Is_HD (Data) then Large_Number (Data, Data'First + 2) else Number_At (Data, Data'First, 2));

   procedure Read_YCbCr (Data : Byte_Array; Item : in out Setup) is
   begin
      for I in Sixteen'Range loop
         declare
            At_Entry : constant Byte_Offset := Data'First + 4 * Byte_Offset (I);
         begin
            Item.Shades (I) := To_Colour (Data (At_Entry + 1), Data (At_Entry + 3), Data (At_Entry + 2), 255);
         end;
      end loop;
      Item.Known := True;
   end Read_YCbCr;

   procedure Read_Setup (Text : String; Item : in out Setup; Status : out Status_Code) is
      First : Positive := Text'First;
      Last  : Natural;

      procedure Read_Line (Line : String) is
         Next : Natural;

         procedure Read_Number (Base : Positive; Value : out Natural) is
            Digit : Natural;
            Any   : Boolean := False;
         begin
            Value := 0;
            while Next <= Line'Last loop
               Digit := (case Line (Next) is
                            when '0' .. '9' => Character'Pos (Line (Next)) - Character'Pos ('0'),
                            when 'a' .. 'f' => Character'Pos (Line (Next)) - Character'Pos ('a') + 10,
                            when 'A' .. 'F' => Character'Pos (Line (Next)) - Character'Pos ('A') + 10,
                            when others     => Base);
               exit when Digit >= Base;
               if Value > 16#FF_FFFF# then
                  Status := Malformed;
                  return;
               end if;
               Value := Value * Base + Digit;
               Any := True;
               Next := Next + 1;
            end loop;
            if not Any then
               Status := Malformed;
            end if;
         end Read_Number;

         function Starts (Word : String) return Boolean is
           (Line'Length > Word'Length and then Line (Line'First .. Line'First + Word'Length - 1) = Word);

         procedure Skip_Spaces is
         begin
            while Next <= Line'Last and then Line (Next) in ' ' | ',' | ASCII.HT loop
               Next := Next + 1;
            end loop;
         end Skip_Spaces;

         Value : Natural;
      begin
         if Starts ("size:") then
            Next := Line'First + 5;
            Skip_Spaces;
            Read_Number (10, Item.Wide);
            if Next > Line'Last or else Line (Next) not in 'x' | 'X' then
               Status := Malformed;
            else
               Next := Next + 1;
               Read_Number (10, Item.High);
            end if;
         elsif Starts ("palette:") then
            Next := Line'First + 8;
            for Shade of Item.Shades loop
               Skip_Spaces;
               Read_Number (16, Value);
               exit when Status /= Ok;
               Value := Value mod 16#100_0000#;
               Shade := (Byte (Value / 65_536), Byte (Value / 256 mod 256), Byte (Value mod 256), 255);
            end loop;
            Item.Known := Status = Ok;
         end if;
      end Read_Line;
   begin
      Status := Ok;
      while Status = Ok and then First <= Text'Last loop
         Last := First;
         while Last <= Text'Last and then Text (Last) not in ASCII.LF | ASCII.CR | ASCII.NUL loop
            Last := Last + 1;
         end loop;
         Read_Line (Text (First .. Last - 1));
         First := Last + 1;
      end loop;
   end Read_Setup;

   --  A change of colours in a part of the picture (command 7): rows, and from a column on, sixteen bits of colours
   --  and sixteen of contrast.
   type Change is record
      First_Row, Last_Row : Natural := 0;
      Column              : Natural := 0;
      Shades, Contrast    : Natural := 0;
   end record;

   package Change_Vectors is new Ada.Containers.Vectors (Positive, Change);

   --  Each change has four palette entries of its own.
   Max_Changes : constant := 63;

   type Four is array (Natural range 0 .. 3) of Natural;

   function Nibbles (Value : Natural) return Four is
     ([Value mod 16, Value / 16 mod 16, Value / 256 mod 16, Value / 4_096 mod 16]);

   type Byte_Table is array (Byte) of Byte;

   --  What the commands have set so far.
   type State is record
      Shades, Contrast         : Four := [others => 0];
      Left, Right, Top, Bottom : Natural := 0;
      Fields                   : Boolean := False;
      Even, Odd                : Natural := 0;
      Wide_Codes               : Boolean := False;
      Full_Shades              : Palette;
      Full_Contrast            : Byte_Table := [others => 0];
      Changes                  : Change_Vectors.Vector;
      Forced                   : Boolean := False;
      Shown                    : Boolean := False;
      Altered                  : Boolean := False;
   end record;

   --  The colours of four entries.
   procedure Set_Colours (Item : Setup; Shades, Contrast : Four; First : Natural; Result : in out Palette) is
      --  Without the disc's palette: the colours in use, in the order of the entries, are spread from dark to white.
      Used  : array (Natural range 0 .. 15) of Boolean := [others => False];
      Level : array (Natural range 0 .. 15) of Byte := [others => 0];
      Total : Natural := 0;
      Place : Natural := 0;
   begin
      if not Item.Known then
         for I in Four'Range loop
            if Contrast (I) > 0 and then not Used (Shades (I)) then
               Used (Shades (I)) := True;
               Total := Total + 1;
            end if;
         end loop;
         Used := [others => False];
         for I in Four'Range loop
            if Contrast (I) > 0 and then not Used (Shades (I)) then
               Used (Shades (I)) := True;
               Level (Shades (I)) := (if Total = 1 then 255 else Byte (255 * Place / (Total - 1)));
               Place := Place + 1;
            end if;
         end loop;
      end if;
      for I in Four'Range loop
         declare
            Shade : Colour := (if Item.Known then Item.Shades (Shades (I))
                               else (Level (Shades (I)), Level (Shades (I)), Level (Shades (I)), 0));
         begin
            Shade.Alpha := Byte (Contrast (I) * 17);
            Result (Byte (First + I)) := Shade;
         end;
      end loop;
   end Set_Colours;

   --  Decode the rows of one field.
   procedure Expand
     (Data    : Byte_Array;
      From    : Natural;
      Codes   : Boolean;
      Samples : in out Byte_Array;
      Wide    : Positive;
      High    : Positive;
      Row     : Natural;
      Good    : out Boolean)
   is
      Place  : Bit_Place := (Data'First + Byte_Offset (From), 0);
      Y      : Natural := Row;
      X, Run : Natural;
      Shade  : Natural;

      function Next (Count : Positive) return Natural is
         Value : Natural;
      begin
         Take (Data, Data'Last, Place, Count, Value, Good);
         return Value;
      end Next;
   begin
      Good := From in 1 .. Data'Length - 1;
      if not Good then
         return;
      end if;
      while Y < High loop
         X := 0;
         while X < Wide loop
            if Codes then
               declare
                  Is_Run : constant Boolean := Next (1) = 1;
               begin
                  Shade := (if Next (1) = 1 then Next (8) else Next (2));
                  if not Is_Run then
                     Run := 1;
                  elsif Next (1) = 0 then
                     Run := Next (3) + 2;
                  else
                     Run := Next (7);
                     Run := (if Run = 0 then Wide - X else Run + 9);
                  end if;
               end;
            else
               --  One to four groups of four bits, each more when the ones before are too small.
               Run := Next (4);
               for Least in 1 .. 3 loop
                  exit when Run >= 4 ** Least;
                  Run := Run * 16 + Next (4);
               end loop;
               Shade := Run mod 4;
               Run := (if Run < 4 then Wide - X else Run / 4);
            end if;
            if not Good or else Run > Wide - X then
               Good := False;
               return;
            end if;
            declare
               First : constant Byte_Offset :=
                 Samples'First + Byte_Offset (Y) * Byte_Offset (Wide) + Byte_Offset (X);
            begin
               Samples (First .. First + Byte_Offset (Run) - 1) := [others => Byte (Shade)];
            end;
            X := X + Run;
         end loop;
         --  Rows begin at whole bytes.
         Align (Place);
         Y := Y + 2;
      end loop;
   end Expand;

   --  Add what the state shows.
   procedure Show
     (B : in out Builder; Item : Setup; Data : Byte_Array; Now : State; Time : Tick; Status : in out Status_Code)
   is
      Wide    : constant Integer := Now.Right - Now.Left + 1;
      High    : constant Integer := Now.Bottom - Now.Top + 1;
      Samples : Samples_Access;
      Shades  : Palette;
      Part    : Placed_Bitmap := (Left => Now.Left, Top => Now.Top, Forced => Now.Forced, Image => <>);
      Good    : Boolean;
      Parts   : Placed_Vectors.Vector;
   begin
      if Wide < 1 or else High < 1 or else not Now.Fields then
         Damage (B, "subpicture without an area", Status);
         return;
      end if;
      Allocate (B, Wide, High, Samples, Status);
      if Status /= Ok then
         return;
      end if;
      Expand (Data, Now.Even, Now.Wide_Codes, Samples.all, Wide, High, 0, Good);
      if Good and then High > 1 then
         Expand (Data, Now.Odd, Now.Wide_Codes, Samples.all, Wide, High, 1, Good);
      end if;
      if not Good then
         Free (Samples);
         Damage (B, "damaged subpicture", Status);
         return;
      end if;
      if Now.Wide_Codes then
         for I in Byte loop
            Shades (I) := (Now.Full_Shades (I) with delta Alpha => 255 - Now.Full_Contrast (I));
         end loop;
      else
         Set_Colours (Item, Now.Shades, Now.Contrast, 0, Shades);
         for C in 1 .. Natural (Now.Changes.Length) loop
            declare
               Item_C : constant Change := Now.Changes (C);
            begin
               Set_Colours (Item, Nibbles (Item_C.Shades), Nibbles (Item_C.Contrast), 4 * C, Shades);
               for Y in Integer'Max (Item_C.First_Row - Now.Top, 0) .. Integer'Min (Item_C.Last_Row - Now.Top, High - 1)
               loop
                  for X in Integer'Max (Item_C.Column - Now.Left, 0) .. Wide - 1 loop
                     declare
                        Sample : Byte renames Samples (Byte_Offset (Y) * Byte_Offset (Wide) + Byte_Offset (X) + 1);
                     begin
                        Sample := Byte (4 * C) + Sample mod 4;
                     end;
                  end loop;
               end loop;
            end;
         end loop;
      end if;
      Pack (B, Samples.all, Wide, High, Shades, Part.Image, Status);
      Free (Samples);
      Parts.Append (Part);
      Add (B, (Start         => Time,
               Finish        => Tick'Last,
               Canvas_Width  => (if Item.Wide > 0 then Item.Wide else Integer'Max (720, Now.Right + 1)),
               Canvas_Height => (if Item.High > 0 then Item.High else Integer'Max (576, Now.Bottom + 1)),
               Parts         => Parts), Status);
   end Show;

   procedure Decode
     (B : in out Builder; Item : Setup; Data : Byte_Array; Time : Tick; Status : out Status_Code)
   is
      HD      : constant Boolean := Data'Length >= 6 and then Is_HD (Data);
      Width_Of_Offset : constant Byte_Offset := (if HD then 4 else 2);
      Now     : State;
      Block   : Natural;
      Next    : Natural;
      When_On : Tick;
      Steps   : Natural := 0;

      function Offset_At (Index : Byte_Offset) return Natural is
        (if HD then Large_Number (Data, Index) else Number_At (Data, Index, 2));

      --  Command 7: how colours change over the rows.
      procedure Read_Changes (First, Last : Byte_Offset) is
         I     : Byte_Offset := First;
         Count : Natural;
         Rows  : Change;
      begin
         Now.Changes.Clear;
         while Last - I >= 3 loop
            exit when Data (I) = 16#0F# and then Data (I + 1) = 16#FF# and then Data (I + 2) = 16#FF#
              and then Data (I + 3) = 16#FF#;
            Rows.First_Row := Number_At (Data, I, 2) mod 4_096;
            Count := Natural (Data (I + 2)) / 16;
            Rows.Last_Row := Number_At (Data, I + 2, 2) mod 4_096;
            I := I + 4;
            for K in 1 .. Count loop
               exit when Last - I < 5 or else Natural (Now.Changes.Length) >= Max_Changes;
               Rows.Column := Number_At (Data, I, 2);
               Rows.Shades := Number_At (Data, I + 2, 2);
               Rows.Contrast := Number_At (Data, I + 4, 2);
               Now.Changes.Append (Rows);
               I := I + 6;
            end loop;
         end loop;
      end Read_Changes;

      --  Run the commands of one block.
      procedure Run_Commands (First : Byte_Offset; Good : out Boolean) is
         I    : Byte_Offset := First;
         Code : Byte;

         --  Whether a command has Count bytes; they are passed over.
         function Have (Count : Byte_Offset) return Boolean is
         begin
            if Data'Last - I + 1 < Count then
               Good := False;
               return False;
            end if;
            I := I + Count;
            return True;
         end Have;
      begin
         Good := True;
         while Good loop
            if I > Data'Last then
               Good := False;
               return;
            end if;
            Code := Data (I);
            I := I + 1;
            case Code is
               when 0 | 1 =>
                  Now.Forced := Code = 0;
                  Now.Altered := True;
                  Now.Shown := True;
               when 2 =>
                  Now.Shown := False;
                  End_Last (B, When_On);
               when 3 =>
                  if Have (2) then
                     Now.Shades := Nibbles (Number_At (Data, I - 2, 2));
                     Now.Altered := True;
                  end if;
               when 4 =>
                  if Have (2) then
                     Now.Contrast := Nibbles (Number_At (Data, I - 2, 2));
                     Now.Altered := True;
                  end if;
               when 5 | 16#85# =>
                  if Have (6) then
                     Now.Left := Number_At (Data, I - 6, 2) / 16;
                     Now.Right := Number_At (Data, I - 5, 2) mod 4_096;
                     Now.Top := Number_At (Data, I - 3, 2) / 16;
                     Now.Bottom := Number_At (Data, I - 2, 2) mod 4_096;
                     Now.Wide_Codes := Code = 16#85#;
                     Now.Altered := True;
                  end if;
               when 6 =>
                  if Have (4) then
                     Now.Even := Number_At (Data, I - 4, 2);
                     Now.Odd := Number_At (Data, I - 2, 2);
                     Now.Fields := True;
                     Now.Altered := True;
                  end if;
               when 16#86# =>
                  if Have (8) then
                     Now.Even := Large_Number (Data, I - 8);
                     Now.Odd := Large_Number (Data, I - 4);
                     Now.Fields := True;
                     Now.Altered := True;
                  end if;
               when 7 =>
                  --  Its length counts the two bytes of the length.
                  if Have (2) then
                     declare
                        Size : constant Natural := Number_At (Data, I - 2, 2);
                     begin
                        if Size < 2 then
                           Good := False;
                        elsif Have (Byte_Offset (Size) - 2) then
                           Read_Changes (I - Byte_Offset (Size) + 2, I - 1);
                           Now.Altered := True;
                        end if;
                     end;
                  end if;
               when 16#83# =>
                  if Have (768) then
                     for K in Byte loop
                        declare
                           At_Entry : constant Byte_Offset := I - 768 + 3 * Byte_Offset (K);
                        begin
                           Now.Full_Shades (K) :=
                             To_Colour (Data (At_Entry), Data (At_Entry + 2), Data (At_Entry + 1), 255);
                        end;
                     end loop;
                     Now.Altered := True;
                  end if;
               when 16#84# =>
                  if Have (256) then
                     for K in Byte loop
                        Now.Full_Contrast (K) := Data (I - 256 + Byte_Offset (K));
                     end loop;
                     Now.Altered := True;
                  end if;
               when 16#FF# =>
                  return;
               when others =>
                  Good := False;
            end case;
         end loop;
      end Run_Commands;

      Good : Boolean;
   begin
      Status := Ok;
      if Data'Length < 6 or else (HD and then Data'Length < 10) then
         Damage (B, "short subpicture unit", Status);
         return;
      end if;
      Block := Offset_At (Data'First + (if HD then 6 else 2));
      loop
         --  The time in 1024/90000 s, the place of the next block (its own in the last), the commands.
         if Block >= Data'Length or else Byte_Offset (Block) > Data'Length - 3 - Width_Of_Offset then
            Damage (B, "commands outside the unit", Status);
            return;
         end if;
         declare
            At_Block : constant Byte_Offset := Data'First + Byte_Offset (Block);
         begin
            When_On := Time + Tick (Number_At (Data, At_Block, 2)) * 102_400_000 / 9;
            Next := Offset_At (At_Block + 2);
            Now.Altered := False;
            Run_Commands (At_Block + 2 + Width_Of_Offset, Good);
         end;
         if not Good then
            Damage (B, "bad command in a subpicture unit", Status);
            return;
         end if;
         if Now.Shown and then Now.Altered then
            Show (B, Item, Data, Now, When_On, Status);
         end if;
         Steps := Steps + 1;
         exit when Status /= Ok or else Next <= Block or else Steps = 1_000;
         Block := Next;
      end loop;
   end Decode;

end Videolib.Subtitles.Pictures.DVD;
