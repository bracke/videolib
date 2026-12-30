with Ada.Command_Line;
with Ada.Containers.Indefinite_Vectors;
with Ada.Direct_IO;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Interfaces;
with Shader_Assembler;

--  @summary
--  Writes the shaders that convert and scale pictures on the graphics card.
--  @description
--  make_shaders FILE writes the Ada package that holds the programs in SPIR-V, and make_shaders --check FILE tells
--  whether the file is what it would write. All programs compute in whole numbers, step by step as the renderer on
--  the processor does, so that both give the same pictures.
procedure Make_Shaders is
   use Shader_Assembler;
   use Ada.Strings.Unbounded;
   use type Interfaces.Unsigned_32;

   package Name_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, String);

   Names : Name_Vectors.Vector;     --  of the words of the settings, in their order

   --  The index of a word of the settings, by its name.
   function Index_Of (Name : String) return Natural is
   begin
      for K in 1 .. Names.Last_Index loop
         if Names (K) = Name then
            return K - 1;
         end if;
      end loop;
      Names.Append (Name);
      return Names.Last_Index - 1;
   end Index_Of;

   function Setting (P : in out Program; Name : String) return Value is
      Index : constant Value := Number (P, Index_Of (Name));
   begin
      return Load (P, 0, Index);
   end Setting;

   ----------------------------------------------------------------------------------------------------------
   --  Convert: samples to RGBA, turned as the picture is shown.
   --  Buffers: settings, samples, tables, target.
   ----------------------------------------------------------------------------------------------------------

   procedure Write_Convert (P : in out Program) is
      One    : Value;
      Zero   : Value;

      --  The sample at a byte of the source.
      function Sample (Place : Value) return Value is
         Word  : constant Value := Load (P, 1, Down (P, Place, Number (P, 2)));
         Shift : constant Value := Up (P, Both (P, Place, Number (P, 3)), Number (P, 3));
         Raw   : constant Value := Both (P, Down_Bits (P, Word, Shift), Setting (P, "Sample_Mask"));
      begin
         return Down (P, Raw, Setting (P, "Sample_Shift"));
      end Sample;

      --  Where chroma of one axis is read for a position of luma.
      type Tap is record
         First, Second, Weight : Value;     --  of the second in quarters
      end record;

      function Tap_For (Position : Value; Axis : String) return Tap is
         Odd   : constant Value := Equal (P, Both (P, Position, One), One);
         Base  : constant Value := Down (P, Position, Setting (P, Axis & "_Shift"));
         Step  : constant Value := Choose (P, Odd, Setting (P, Axis & "_Odd_Step"), Setting (P, Axis & "_Even_Step"));
         From  : constant Value := Add (P, Base, Step);
         Last  : constant Value := Setting (P, Axis & "_Last");
      begin
         return
           (First  => Most (P, Zero, From),
            Second => Least (P, Last, Add (P, From, One)),
            Weight => Choose (P, Odd, Setting (P, Axis & "_Odd_Weight"), Setting (P, Axis & "_Even_Weight")));
      end Tap_For;

      function Chroma (H, V : Tap; Offset : Value) return Value is
         function At_Place (X, Y : Value) return Value is
           (Sample
              (Add (P, Offset, Add (P, Multiply (P, Y, Setting (P, "Chroma_Stride")),
                                    Multiply (P, X, Setting (P, "Chroma_Step"))))));

         function Mixed (Y : Value) return Value is
           (Add (P, Multiply (P, Subtract (P, Number (P, 4), H.Weight), At_Place (H.First, Y)),
                 Multiply (P, H.Weight, At_Place (H.Second, Y))));

         Upper : constant Value := Mixed (V.First);
         Lower : constant Value := Mixed (V.Second);
         Sum   : constant Value :=
           Add (P, Multiply (P, Subtract (P, Number (P, 4), V.Weight), Upper), Multiply (P, V.Weight, Lower));
      begin
         return Down (P, Add (P, Sum, Number (P, 8)), Number (P, 4));
      end Chroma;

      --  A gain at light: the index is the upper part of the light in the form of IEEE 754 single precision.
      function Gain_At (Table : Value; Light : Value) return Value is
         L      : constant Value := Short (P, Long_Most (P, Long_Number (P, 1), Light));
         High   : constant Value := Highest_Bit (P, L);
         Small  : constant Value := Less (P, High, Number (P, 24));
         Up_By  : constant Value := Most (P, Zero, Subtract (P, Number (P, 23), High));
         Off    : constant Value := Most (P, Zero, Subtract (P, High, Number (P, 23)));
         --  Rounded to the nearest, a tie to the even one.
         Cut    : constant Value := Down (P, L, Off);
         Rest   : constant Value := Subtract (P, L, Up (P, Cut, Off));
         Middle : constant Value := Down (P, Up (P, One, Off), One);
         Above  : constant Value := Less (P, Middle, Rest);
         Tie    : constant Value := Equal (P, Rest, Middle);
         Rise   : constant Value := Choose (P, Above, One, Choose (P, Tie, Both (P, Cut, One), Zero));
         Digits_24 : constant Value := Choose (P, Small, Up (P, L, Up_By), Add (P, Cut, Rise));
         Bits   : constant Value :=
           Add (P, Up (P, High, Number (P, 23)), Subtract (P, Digits_24, Number (P, 2 ** 23)));
         First  : constant Value := Add (P, Table, Down (P, Bits, Number (P, 16)));
         Part   : constant Value := Both (P, Bits, Number (P, 65_535));
         A      : constant Value := Long (P, Load (P, 2, First));
         B      : constant Value := Long (P, Load (P, 2, Add (P, First, One)));
      begin
         return Long_Add (P, A, Long_Quotient (P, Long_Multiply (P, Long_Subtract (P, A => B, B => A), Long (P, Part)),
                                               Long_Number (P, 65_536)));
      end Gain_At;

      function Weighted (Prefix : String; A, B, C : Value) return Value is
        (Long_Add (P, Long_Add (P, Long_Multiply (P, Long (P, Setting (P, Prefix & "_1")), A),
                                Long_Multiply (P, Long (P, Setting (P, Prefix & "_2")), B)),
                   Long_Multiply (P, Long (P, Setting (P, Prefix & "_3")), C)));

      Pixel : Variable;
   begin
      Start (P, 4);
      One := Number (P, 1);
      Zero := Number (P, 0);
      Pixel := Declare_Variable (P);
      Begin_If (P, Less (P, Column (P), Setting (P, "Width")));
      Begin_If (P, Less (P, Row (P), Setting (P, "Height")));
      declare
         X    : constant Value := Add (P, Column (P), Setting (P, "Left"));
         Y    : constant Value := Add (P, Row (P), Setting (P, "Top"));
         H    : constant Tap := Tap_For (X, "Across");
         V    : constant Tap := Tap_For (Y, "Down");
         Luma : constant Value :=
           Subtract (P, Sample (Add (P, Setting (P, "Luma_Offset"),
                                     Add (P, Multiply (P, Y, Setting (P, "Luma_Stride")),
                                          Multiply (P, X, Setting (P, "Luma_Step"))))), Setting (P, "Luma_Zero"));
         Cb   : constant Value := Subtract (P, Chroma (H, V, Setting (P, "Cb_Offset")), Setting (P, "Chroma_Zero"));
         Cr   : constant Value := Subtract (P, Chroma (H, V, Setting (P, "Cr_Offset")), Setting (P, "Chroma_Zero"));
         LY   : constant Value := Long (P, Luma);
         LB   : constant Value := Long (P, Cb);
         LR   : constant Value := Long (P, Cr);

         function Code (Prefix : String) return Value is
            Sum : constant Value := Long_Add (P, Weighted (Prefix, LY, LB, LR), Long_Number (P, 32_768));
         begin
            return Short (P, Long_Least (P, Long (P, Setting (P, "Peak")),
                                         Long_Most (P, Long_Number (P, 0), Long_Down (P, Sum, 16))));
         end Code;

         R    : constant Value := Code ("Red");
         G    : constant Value := Code ("Green");
         B    : constant Value := Code ("Blue");
         Mapped : constant Value := Setting (P, "Tone_Curve");

         function Packed (R, G, B : Value) return Value is
           (Either (P, Either (P, R, Up (P, G, Number (P, 8))),
                    Either (P, Up (P, B, Number (P, 16)), Number (P, -16_777_216))));
      begin
         Set (P, Pixel, Packed (R, G, B));
         Begin_If (P, Less (P, Zero, Mapped));
         declare
            function Light (Item : Value) return Value is
              (Long (P, Load (P, 2, Add (P, Setting (P, "Light_Table"), Item))));

            IR   : constant Value := Light (R);
            IG   : constant Value := Light (G);
            IB   : constant Value := Light (B);
            --  2 for HLG, which has a gain of its own.
            Is_HLG : constant Value := Equal (P, Mapped, Number (P, 2));
            Scene  : constant Value :=
              Gain_At (Setting (P, "Scene_Gains"),
                       Long_Quotient (P, Weighted ("Scene", IR, IG, IB), Long_Number (P, 10_000)));

            function Converted (Prefix : String) return Value is
               Sum  : constant Value :=
                 Long_Down (P, Long_Most (P, Long_Number (P, 0), Weighted (Prefix, IR, IG, IB)), 14);
            begin
               return Choose (P, Is_HLG, Long_Down (P, Long_Multiply (P, Sum, Scene), 16), Sum);
            end Converted;

            NR   : constant Value := Converted ("To_Red");
            NG   : constant Value := Converted ("To_Green");
            NB   : constant Value := Converted ("To_Blue");
            Gain : constant Value :=
              Gain_At (Setting (P, "Picture_Gains"), Long_Most (P, NR, Long_Most (P, NG, NB)));

            function Shown (Item : Value) return Value is
               Scaled : constant Value :=
                 Long_Down (P, Long_Add (P, Long_Multiply (P, Item, Gain), Long_Number (P, 2 ** 19)), 20);
               Index  : constant Value := Short (P, Long_Least (P, Long_Number (P, 65_535), Scaled));
               Word   : constant Value :=
                 Load (P, 2, Add (P, Setting (P, "Output_Table"), Down (P, Index, Number (P, 2))));
            begin
               return Both (P, Down_Bits (P, Word, Up (P, Both (P, Index, Number (P, 3)), Number (P, 3))),
                            Number (P, 255));
            end Shown;
         begin
            Set (P, Pixel, Packed (Shown (NR), Shown (NG), Shown (NB)));
         end;
         End_If (P);
         Store (P, 3,
                Add (P, Setting (P, "Target_First"),
                     Add (P, Multiply (P, Column (P), Setting (P, "Target_Across")),
                          Multiply (P, Row (P), Setting (P, "Target_Down")))), Get (P, Pixel));
      end;
      End_If (P);
      End_If (P);
   end Write_Convert;

   ----------------------------------------------------------------------------------------------------------
   --  Scaling: each result is a sum of neighbours along one axis. Weights are 2 ** 14ths that add up to one.
   --  For every position the table holds its first neighbour, how many there are, and where their weights are.
   ----------------------------------------------------------------------------------------------------------

   --  Buffers: settings, pixels, weights, sums of three words a pixel.
   procedure Write_Across (P : in out Program) is
      One, Zero, Three : Value;
      Sums : array (0 .. 2) of Variable;
   begin
      Start (P, 4);
      One := Number (P, 1);
      Zero := Number (P, 0);
      Three := Number (P, 3);
      for V of Sums loop
         V := Declare_Variable (P);
      end loop;
      Begin_If (P, Less (P, Column (P), Setting (P, "Scaled_Width")));
      Begin_If (P, Less (P, Row (P), Setting (P, "Turned_Height")));
      declare
         Item    : constant Value := Add (P, Setting (P, "Column_Spans"), Multiply (P, Column (P), Three));
         First   : constant Value := Load (P, 2, Item);
         Count   : constant Value := Load (P, 2, Add (P, Item, One));
         Weights : constant Value := Load (P, 2, Add (P, Item, Number (P, 2)));
         Start_Of_Row : constant Value := Add (P, Multiply (P, Row (P), Setting (P, "Turned_Width")), First);
         K       : Value;
         To      : Value;
      begin
         for V of Sums loop
            Set (P, V, Zero);
         end loop;
         Begin_Loop (P, Count, K);
         declare
            Weight : constant Value := Load (P, 2, Add (P, Weights, K));
            Word   : constant Value := Load (P, 1, Add (P, Start_Of_Row, K));
         begin
            for C in Sums'Range loop
               declare
                  Part : constant Value := Both (P, Down_Bits (P, Word, Number (P, 8 * C)), Number (P, 255));
                  Sum  : constant Value := Get (P, Sums (C));
               begin
                  Set (P, Sums (C), Add (P, Sum, Multiply (P, Weight, Part)));
               end;
            end loop;
         end;
         End_Loop (P);
         To := Multiply (P, Add (P, Multiply (P, Row (P), Setting (P, "Scaled_Width")), Column (P)), Three);
         for C in Sums'Range loop
            Store (P, 3, Add (P, To, Number (P, C)), Get (P, Sums (C)));
         end loop;
      end;
      End_If (P);
      End_If (P);
   end Write_Across;

   --  Buffers: settings, sums, weights, target.
   procedure Write_Down (P : in out Program) is
      One, Three : Value;
      Sums : array (0 .. 2) of Variable;
   begin
      Start (P, 4);
      One := Number (P, 1);
      Three := Number (P, 3);
      for V of Sums loop
         V := Declare_Variable (P, Is_Long => True);
      end loop;
      Begin_If (P, Less (P, Column (P), Setting (P, "Scaled_Width")));
      Begin_If (P, Less (P, Row (P), Setting (P, "Scaled_Height")));
      declare
         Item    : constant Value := Add (P, Setting (P, "Row_Spans"), Multiply (P, Row (P), Three));
         First   : constant Value := Load (P, 2, Item);
         Count   : constant Value := Load (P, 2, Add (P, Item, One));
         Weights : constant Value := Load (P, 2, Add (P, Item, Number (P, 2)));
         K       : Value;
      begin
         for V of Sums loop
            Set (P, V, Long_Number (P, 2 ** 27));
         end loop;
         Begin_Loop (P, Count, K);
         declare
            Weight : constant Value := Long (P, Load (P, 2, Add (P, Weights, K)));
            From   : constant Value :=
              Multiply (P, Add (P, Multiply (P, Add (P, First, K), Setting (P, "Scaled_Width")), Column (P)), Three);
         begin
            for C in Sums'Range loop
               declare
                  Part : constant Value := Long (P, Load (P, 1, Add (P, From, Number (P, C))));
                  Sum  : constant Value := Get (P, Sums (C));
               begin
                  Set (P, Sums (C), Long_Add (P, Sum, Long_Multiply (P, Weight, Part)));
               end;
            end loop;
         end;
         End_Loop (P);
         declare
            function Code (C : Natural) return Value is
              (Short (P, Long_Least (P, Long_Number (P, 255),
                                     Long_Most (P, Long_Number (P, 0), Long_Down (P, Get (P, Sums (C)), 28)))));

            R : constant Value := Code (0);
            G : constant Value := Up (P, Code (1), Number (P, 8));
            B : constant Value := Up (P, Code (2), Number (P, 16));
         begin
            Store (P, 3, Add (P, Multiply (P, Row (P), Setting (P, "Scaled_Width")), Column (P)),
                   Either (P, Either (P, R, G), Either (P, B, Number (P, -16_777_216))));
         end;
      end;
      End_If (P);
      End_If (P);
   end Write_Down;

   ----------------------------------------------------------------------------------------------------------
   --  The Ada package.
   ----------------------------------------------------------------------------------------------------------

   Text    : Unbounded_String;
   Newline : constant Character := Character'Val (10);

   procedure Line (Item : String) is
   begin
      Append (Text, Item & Newline);
   end Line;

   function Hexadecimal (Item : Interfaces.Unsigned_32) return String is
      Marks  : constant String := "0123456789ABCDEF";
      Result : String (1 .. 8);
      Rest   : Interfaces.Unsigned_32 := Item;
   begin
      for C of reverse Result loop
         C := Marks (Natural (Rest mod 16) + 1);
         Rest := Rest / 16;
      end loop;
      return "16#" & Result (1 .. 4) & "_" & Result (5 .. 8) & "#";
   end Hexadecimal;

   function Image (Item : Natural) return String is (Ada.Strings.Fixed.Trim (Item'Image, Ada.Strings.Both));

   procedure Add_Program (Name : String; Comment : String; Words : Word_Vectors.Vector) is
      Row : Unbounded_String;
   begin
      Line ("");
      Line ("   --  " & Comment);
      Line ("   " & Name & " : aliased constant Word_Array :=");
      for K in 1 .. Words.Last_Index loop
         if K mod 7 = 1 then
            Row := To_Unbounded_String (if K = 1 then "     [" else "      ");
         end if;
         Append (Row, Hexadecimal (Words (K)) & (if K = Words.Last_Index then "];" else ","));
         if K mod 7 = 0 or else K = Words.Last_Index then
            Line (To_String (Row));
         else
            Append (Row, " ");
         end if;
      end loop;
   end Add_Program;

   package Characters_IO is new Ada.Direct_IO (Character);

   function Contents (Path : String) return String is
      File : Characters_IO.File_Type;
      Size : constant Natural := Natural (Ada.Directories.Size (Path));
   begin
      return Result : String (1 .. Size) do
         Characters_IO.Open (File, Characters_IO.In_File, Path);
         for C of Result loop
            Characters_IO.Read (File, C);
         end loop;
         Characters_IO.Close (File);
      end return;
   end Contents;

   Convert, Across, Down : Program;
   Convert_Words, Across_Words, Down_Words : Word_Vectors.Vector;
   Checking : constant Boolean :=
     Ada.Command_Line.Argument_Count = 2 and then Ada.Command_Line.Argument (1) = "--check";
begin
   if Ada.Command_Line.Argument_Count /= (if Checking then 2 else 1) then
      Ada.Text_IO.Put_Line ("usage: make_shaders [--check] FILE");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   Write_Convert (Convert);
   Finish (Convert, Convert_Words);
   Write_Across (Across);
   Finish (Across, Across_Words);
   Write_Down (Down);
   Finish (Down, Down_Words);

   Line ("with Interfaces;");
   Line ("");
   Line ("--  @summary");
   Line ("--  The programs that convert and scale pictures on the graphics card.");
   Line ("--  @description");
   Line ("--  Written by tools/src/make_shaders.adb, which explains them: change that and run it again. They are");
   Line ("--  compute shaders in SPIR-V 1.3 that need whole numbers of 64 bits. Buffer 0 of each has the settings.");
   Line ("package Videolib.Internal.Vulkan.Shaders is");
   Line ("");
   Line ("   type Word_Array is array (Positive range <>) of aliased Interfaces.Unsigned_32;");
   Line ("");
   Line ("   --  The words of the settings.");
   Line ("   type Setting is");
   for K in 1 .. Names.Last_Index loop
      Line ((if K = 1 then "     (" else "      ") & Names (K) & (if K = Names.Last_Index then ");" else ","));
   end loop;
   Add_Program ("Convert", "Samples to RGBA. Buffers: settings, samples, tables, pixels.", Convert_Words);
   Add_Program ("Across", "Scale rows. Buffers: settings, pixels, weights, sums.", Across_Words);
   Add_Program ("Down", "Scale columns. Buffers: settings, sums, weights, pixels.", Down_Words);
   Line ("");
   Line ("end Videolib.Internal.Vulkan.Shaders;");

   if Checking then
      if Contents (Ada.Command_Line.Argument (2)) = To_String (Text) then
         Ada.Text_IO.Put_Line ("make_shaders: the file is up to date (" & Image (Length (Text)) & " bytes)");
      else
         Ada.Text_IO.Put_Line ("make_shaders: the file is not what the generator writes");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      end if;
      return;
   end if;
   declare
      File : Characters_IO.File_Type;
   begin
      Characters_IO.Create (File, Characters_IO.Out_File, Ada.Command_Line.Argument (1));
      for K in 1 .. Length (Text) loop
         Characters_IO.Write (File, Element (Text, K));
      end loop;
      Characters_IO.Close (File);
   end;
end Make_Shaders;
