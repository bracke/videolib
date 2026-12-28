with Videolib.Subtitles.Scripts.Markup;
with Videolib.Subtitles.Scripts.Reading;

package body Videolib.Subtitles.Scripts.MP4_Text is

   use type Byte;
   use type Byte_Offset;

   function Number_At (Data : Byte_Array; Index : Byte_Offset; Count : Positive) return Natural is
      Result : Natural := 0;
   begin
      for I in Index .. Index + Byte_Offset (Count) - 1 loop
         Result := Result * 256 + Natural (Data (I));
      end loop;
      return Result;
   end Number_At;

   function Signed_At (Data : Byte_Array; Index : Byte_Offset) return Integer is
      Value : constant Natural := Number_At (Data, Index, 2);
   begin
      return (if Value >= 32_768 then Value - 65_536 else Value);
   end Signed_At;

   function Colour_At (Data : Byte_Array; Index : Byte_Offset) return Colour is
     (Data (Index), Data (Index + 1), Data (Index + 2), Data (Index + 3));

   --  A colour of three 16-bit parts.
   function Deep_Colour_At (Data : Byte_Array; Index : Byte_Offset) return Colour is
     (Data (Index), Data (Index + 2), Data (Index + 4), 255);

   function Box_At (Data : Byte_Array; Index : Byte_Offset) return Box is
     (Signed_At (Data, Index), Signed_At (Data, Index + 2), Signed_At (Data, Index + 4), Signed_At (Data, Index + 6));

   function Side (Value : Integer) return Justification is
     (case Value is when 0 => First, when 1 => Centre, when others => Last);

   function Text_At (Data : Byte_Array) return Unbounded_String is
     (To_Unbounded_String (Reading.To_UTF_8 (Data)));

   procedure Set_Font (Item : in out Description; Id : Natural; Name : Unbounded_String) is
   begin
      if Id < 1_024 then
         while Natural (Item.Fonts.Length) <= Id loop
            Item.Fonts.Append (Null_Unbounded_String);
         end loop;
         Item.Fonts.Replace_Element (Id, Name);
      end if;
   end Set_Font;

   procedure Read_Description
     (B : in out Builder; Data : Byte_Array; QuickTime : Boolean; Item : in out Description)
   is
      F    : constant Byte_Offset := Data'First;
      Next : Byte_Offset;
      Base : Markup.Simple_Look;
   begin
      if QuickTime then
         if Data'Length >= 43 then
            --  Flags, justification, background, box, 8 reserved, font, face, 3 reserved, colour, font name.
            Item.Across := Side (Signed_At (Data, F + 6));
            Item.Down := Last;
            Item.Back := (Deep_Colour_At (Data, F + 8) with delta
                            Alpha => (if Number_At (Data, F + 2, 2) / 16#4000# mod 2 = 1 then 0 else 255));
            Item.Area := Box_At (Data, F + 14);
            Item.Bold := Number_At (Data, F + 32, 2) mod 2 = 1;
            Item.Italic := Number_At (Data, F + 32, 2) / 2 mod 2 = 1;
            Item.Underline := Number_At (Data, F + 32, 2) / 4 mod 2 = 1;
            Item.Fore := Deep_Colour_At (Data, F + 37);
         end if;
      elsif Data'Length >= 30 then
         Item.Across := Side (Integer (Data (F + 4)));
         Item.Down := Side (Integer (Data (F + 5)));
         Item.Back := Colour_At (Data, F + 6);
         Item.Area := Box_At (Data, F + 10);
         --  The style record: two characters, the font, the face, the size and the colour.
         Item.Font := Number_At (Data, F + 22, 2);
         Item.Bold := Data (F + 24) mod 2 = 1;
         Item.Italic := Data (F + 24) / 2 mod 2 = 1;
         Item.Underline := Data (F + 24) / 4 mod 2 = 1;
         Item.Size := (if Data (F + 25) = 0 then 18.0 else Float (Data (F + 25)));
         Item.Fore := Colour_At (Data, F + 26);
         Next := F + 30;
         while Data'Last - Next >= 9 loop
            declare
               Size : constant Natural := Number_At (Data, Next + 1, 3);
               Stop : constant Byte_Offset := Next + Byte_Offset (Size) - 1;
               I    : Byte_Offset := Next + 10;
            begin
               exit when Data (Next) /= 0 or else Size < 8 or else Stop > Data'Last;
               if Reading.To_UTF_8 (Data (Next + 4 .. Next + 7)) = "ftab" then
                  while Stop - I >= 2 and then Stop - I - 2 >= Byte_Offset (Data (I + 2)) loop
                     Set_Font (Item, Number_At (Data, I, 2),
                               Text_At (Data (I + 3 .. I + 2 + Byte_Offset (Data (I + 2)))));
                     I := I + 3 + Byte_Offset (Data (I + 2));
                  end loop;
               end if;
               Next := Stop + 1;
            end;
         end loop;
      end if;
      if Item.Area.Right <= Item.Area.Left or else Item.Area.Bottom <= Item.Area.Top then
         Item.Area := (0, 0, Item.High, Item.Wide);
      end if;
      Base := (Size => Item.Size, Font => To_Unbounded_String ("sans-serif"), others => <>);
      Markup.Prepare (B, B.Result.Wide, B.Result.High, Base);
      B.Result.Wrap := Full_Lines;
   end Read_Description;

   Max_Runs : constant := 4_096;

   --  The style, highlight or karaoke of characters First .. Last - 1.
   type Run_Kind is (Styling, Highlight, Singing);

   type Run is record
      Kind        : Run_Kind := Styling;
      First, Last : Natural := 0;
      Font        : Natural := 0;
      Face        : Byte := 0;
      Size        : Float := 0.0;
      Fore        : Colour;
      --  In milliseconds.
      Begun, Ended : Float := 0.0;
   end record;

   package Run_Vectors is new Ada.Containers.Vectors (Positive, Run);

   procedure Add_Sample
     (B : in out Builder; Item : Description; Data : Byte_Array; Start, Finish : Tick; Status : in out Status_Code)
   is
      Size    : Byte_Offset;
      Next    : Byte_Offset;
      Runs    : Run_Vectors.Vector;
      Lit     : Colour := (0, 0, 0, 255);
      Has_Lit : Boolean := False;
      Area    : Box := Item.Area;
      Wraps_Known, Wraps : Boolean := False;
      Result  : Event := (Start => Start, Finish => Finish, others => <>);

      procedure Append (Value : Run) is
      begin
         if Natural (Runs.Length) < Max_Runs and then Value.Last > Value.First then
            Runs.Append (Value);
         end if;
      end Append;

      --  A box behind the text; First .. Last is its content.
      procedure Read_Box (Kind : String; First, Last : Byte_Offset) is
         Have : constant Byte_Offset := Last - First + 1;
      begin
         if Kind = "styl" and then Have >= 2 then
            for K in 0 .. Byte_Offset (Number_At (Data, First, 2)) - 1 loop
               exit when First + 2 + 12 * K + 11 > Last;
               declare
                  At_Entry : constant Byte_Offset := First + 2 + 12 * K;
               begin
                  Append ((Kind   => Styling,
                           First  => Number_At (Data, At_Entry, 2),
                           Last   => Number_At (Data, At_Entry + 2, 2),
                           Font   => Number_At (Data, At_Entry + 4, 2),
                           Face   => Data (At_Entry + 6),
                           Size   => Float (Data (At_Entry + 7)),
                           Fore   => Colour_At (Data, At_Entry + 8),
                           others => <>));
               end;
            end loop;
         elsif Kind = "hlit" and then Have >= 4 then
            Append ((Kind => Highlight, First => Number_At (Data, First, 2), Last => Number_At (Data, First + 2, 2),
                     others => <>));
         elsif Kind = "hclr" and then Have >= 4 then
            Lit := Colour_At (Data, First);
            Has_Lit := True;
         elsif Kind = "krok" and then Have >= 6 then
            declare
               Before : Float := Float (Number_At (Data, First + 1, 3));
            begin
               for K in 0 .. Byte_Offset (Number_At (Data, First + 4, 2)) - 1 loop
                  exit when First + 6 + 8 * K + 7 > Last;
                  declare
                     At_Entry : constant Byte_Offset := First + 6 + 8 * K;
                     Ended    : constant Float := Float (Number_At (Data, At_Entry + 1, 3));
                  begin
                     Append ((Kind   => Singing,
                              First  => Number_At (Data, At_Entry + 4, 2),
                              Last   => Number_At (Data, At_Entry + 6, 2),
                              Begun  => Before,
                              Ended  => Ended,
                              others => <>));
                     Before := Ended;
                  end;
               end loop;
            end;
         elsif Kind = "tbox" and then Have >= 8 then
            Area := Box_At (Data, First);
         elsif Kind = "twrp" and then Have >= 1 then
            Wraps_Known := True;
            Wraps := Data (First) = 1;
         end if;
      end Read_Box;

      procedure Make_Tokens (Text : String) is
         Character_Number : Natural := 0;
         First : Positive := Text'First;
         I     : Positive := Text'First;
         Known : Boolean := False;

         --  What applies to a character: the last style, highlight and syllable over it.
         type Choice is record
            Style, Light, Song : Natural := 0;
         end record;
         Now, Before : Choice;

         function Choose (Number : Natural) return Choice is
            Result : Choice;
         begin
            for K in 1 .. Natural (Runs.Length) loop
               if Number in Runs (K).First .. Runs (K).Last - 1 then
                  case Runs (K).Kind is
                     when Styling   => Result.Style := K;
                     when Highlight => Result.Light := K;
                     when Singing   => Result.Song := K;
                  end case;
               end if;
            end loop;
            return Result;
         end Choose;

         procedure Say (Item_Of : Choice) is
            Font  : Natural := Item.Font;
            Shown : Markup.Simple_Look :=
              (Bold => Item.Bold, Italic => Item.Italic, Underline => Item.Underline, Fore => Item.Fore,
               Back => Item.Back, Size => Item.Size, others => <>);
         begin
            if Item_Of.Style > 0 then
               declare
                  R : constant Run := Runs (Item_Of.Style);
               begin
                  Font := R.Font;
                  Shown.Bold := R.Face mod 2 = 1;
                  Shown.Italic := R.Face / 2 mod 2 = 1;
                  Shown.Underline := R.Face / 4 mod 2 = 1;
                  Shown.Size := (if R.Size > 0.0 then R.Size else Item.Size);
                  Shown.Fore := R.Fore;
               end;
            end if;
            if Item_Of.Light > 0 then
               --  In the highlight colour, or else reversed.
               Shown.Back := (if Has_Lit then Lit else Shown.Fore);
               if not Has_Lit then
                  Shown.Fore := (Item.Back with delta Alpha => 255);
               end if;
            end if;
            if Font <= Item.Fonts.Last_Index and then Length (Item.Fonts (Font)) > 0 then
               Shown.Font := Item.Fonts (Font);
            end if;
            if Item_Of.Song > 0 then
               --  Sung text is in the highlight colour.
               Result.Tokens.Append (Tag (Tag_Colour_2, Shown.Fore));
               Result.Tokens.Append (Tag (Tag_Alpha_2, Float (Shown.Fore.Alpha)));
               Shown.Fore := (if Has_Lit then Lit else (255, 255, 0, 255));
               Markup.Emit (Shown, Result.Tokens);
               Result.Tokens.Append (Tag (Tag_Karaoke_At, Runs (Item_Of.Song).Begun));
               Result.Tokens.Append
                 (Tag (Tag_Karaoke_Sweep, Float'Max (0.0, Runs (Item_Of.Song).Ended - Runs (Item_Of.Song).Begun)));
            else
               if Known and then Before.Song > 0 then
                  --  What follows is not sung.
                  Result.Tokens.Append (Tag (Tag_Karaoke_At, 0.0));
                  Result.Tokens.Append (Tag (Tag_Karaoke, 0.0));
               end if;
               Markup.Emit (Shown, Result.Tokens);
            end if;
         end Say;
      begin
         while I <= Text'Last loop
            if Character'Pos (Text (I)) not in 16#80# .. 16#BF# then
               --  A character begins here.
               Now := Choose (Character_Number);
               if not Known or else Now /= Before then
                  if I > First then
                     Markup.Append_Lines (Text (First .. I - 1), Result.Tokens);
                  end if;
                  First := I;
                  Say (Now);
                  Known := True;
                  Before := Now;
               end if;
               Character_Number := Character_Number + 1;
            end if;
            I := I + 1;
         end loop;
         if First <= Text'Last then
            Markup.Append_Lines (Text (First .. Text'Last), Result.Tokens);
         end if;
      end Make_Tokens;
   begin
      B.Number := B.Number + 1;
      if Data'Length < 2 then
         Damage (B, "short sample", Status);
         return;
      end if;
      Size := Byte_Offset (Number_At (Data, Data'First, 2));
      if Size > Data'Length - 2 then
         Damage (B, "text longer than its sample", Status);
         return;
      elsif Size = 0 then
         --  Nothing is shown.
         return;
      end if;
      Next := Data'First + 2 + Size;
      while Data'Last - Next >= 7 loop
         declare
            Length_Of : constant Natural := Number_At (Data, Next + 1, 3);
         begin
            exit when Data (Next) /= 0 or else Length_Of < 8 or else Byte_Offset (Length_Of) > Data'Last - Next + 1;
            Read_Box (Reading.To_UTF_8 (Data (Next + 4 .. Next + 7)), Next + 8, Next + Byte_Offset (Length_Of) - 1);
            Next := Next + Byte_Offset (Length_Of);
         end;
      end loop;
      if Area.Right <= Area.Left or else Area.Bottom <= Area.Top then
         Area := (0, 0, Item.High, Item.Wide);
      end if;
      declare
         Left  : constant Float := Float (Area.Left + Item.Shift_X);
         Right : constant Float := Float (Area.Right + Item.Shift_X);
         Top   : constant Float := Float (Area.Top + Item.Shift_Y);
         Low   : constant Float := Float (Area.Bottom + Item.Shift_Y);
         Raw   : constant String := Reading.To_UTF_8 (Data (Data'First + 2 .. Data'First + 1 + Size));
         Text  : String := Raw;
      begin
         for I in Text'Range loop
            if Text (I) = ASCII.CR then
               Text (I) := ASCII.LF;
            end if;
         end loop;
         Result.Left := Left;
         Result.Right := Float (B.Result.Wide) - Right;
         Result.Tokens.Append
           (Tag (Tag_Alignment,
                 Float (1 + Justification'Pos (Item.Across) + 3 * (2 - Justification'Pos (Item.Down)))));
         Result.Tokens.Append
           (Tag (Tag_Position,
                 (case Item.Across is when First => Left, when Centre => (Left + Right) / 2.0, when Last => Right),
                 (case Item.Down is when First => Top, when Centre => (Top + Low) / 2.0, when Last => Low)));
         if Wraps_Known and then not Wraps then
            Result.Tokens.Append (Tag (Tag_Wrap, Float (Wrapping'Pos (No_Wrapping))));
         end if;
         Make_Tokens (Text);
         Add (B, Result, Status);
      end;
   end Add_Sample;

end Videolib.Subtitles.Scripts.MP4_Text;
