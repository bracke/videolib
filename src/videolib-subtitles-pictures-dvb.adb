with Zlib;

package body Videolib.Subtitles.Pictures.DVB is

   use type Byte;

   use type Ada.Containers.Count_Type;
   use type Zlib.Status_Code;

   Sync : constant := 16#0F#;

   Page_Segment    : constant := 16#10#;
   Region_Segment  : constant := 16#11#;
   Table_Segment   : constant := 16#12#;
   Object_Segment  : constant := 16#13#;
   Display_Segment : constant := 16#14#;
   End_Segment     : constant := 16#80#;

   Max_Regions : constant := 256;
   Max_Shown   : constant := 1_024;

   ------------------------------------------------------------------------------------------------------------
   --  Default colours (clause 10)

   function Shade_Of (Blue, Green, Red, Alpha : Natural) return Colour is
     (Byte (Red), Byte (Green), Byte (Blue), Byte (Alpha));

   function Bit (Value : Natural; Number : Positive) return Natural is (Value / 2 ** (8 - Number) mod 2);

   --  Table 36, whose bits are counted from the high end; thirds and halves are rounded.
   function Default_256 (I : Natural) return Colour is
     (if I = 0 then (others => 0)
      elsif I < 8 then Shade_Of (255 * Bit (I, 6), 255 * Bit (I, 7), 255 * Bit (I, 8), 64)
      elsif Bit (I, 1) = 0 then
        Shade_Of (85 * Bit (I, 6) + 170 * Bit (I, 2), 85 * Bit (I, 7) + 170 * Bit (I, 3),
                  85 * Bit (I, 8) + 170 * Bit (I, 4), (if Bit (I, 5) = 1 then 127 else 255))
      elsif Bit (I, 5) = 0 then
        Shade_Of (43 * Bit (I, 6) + 85 * Bit (I, 2) + 127, 43 * Bit (I, 7) + 85 * Bit (I, 3) + 127,
                  43 * Bit (I, 8) + 85 * Bit (I, 4) + 127, 255)
      else
        Shade_Of (43 * Bit (I, 6) + 85 * Bit (I, 2), 43 * Bit (I, 7) + 85 * Bit (I, 3),
                  43 * Bit (I, 8) + 85 * Bit (I, 4), 255));

   --  Table 37.
   function Default_16 (I : Natural) return Colour is
     (if I = 0 then (others => 0)
      else Shade_Of ((if I >= 8 then 127 else 255) * (I / 4 mod 2), (if I >= 8 then 127 else 255) * (I / 2 mod 2),
                     (if I >= 8 then 127 else 255) * (I mod 2), 255));

   --  Table 38.
   function Default_4 (I : Natural) return Colour is
     (case I is
         when 1      => (255, 255, 255, 255),
         when 2      => (0, 0, 0, 255),
         when 3      => (127, 127, 127, 255),
         when others => (others => 0));

   Default_Tables : constant Table_Set :=
     [Two   => [for I in Byte => (if I < 4 then Default_4 (Natural (I)) else (others => 0))],
      Four  => [for I in Byte => (if I < 16 then Default_16 (Natural (I)) else (others => 0))],
      Eight => [for I in Byte => Default_256 (Natural (I))]];

   ------------------------------------------------------------------------------------------------------------

   procedure Forget (Item : in out Decoder) is
   begin
      for Position in Item.Regions.Iterate loop
         Free (Item.Regions.Reference (Position).Samples);
      end loop;
      Item.Regions.Clear;
      Item.Tables.Clear;
      Item.Places.Clear;
      Item.Held := 0;
   end Forget;

   procedure Start (Item : in out Decoder; Composition, Ancillary : Natural) is
   begin
      Forget (Item);
      Item.Composition := Composition;
      Item.Ancillary := Ancillary;
      Item.Started := False;
      Item.Paged := False;
   end Start;

   procedure Close (Item : in out Decoder) is
   begin
      Forget (Item);
   end Close;

   procedure Define_Display
     (Item : in out Decoder; B : in out Builder; Data : Byte_Array; Status : in out Status_Code) is
   begin
      if Data'Length < 5 or else (Data (Data'First) / 8 mod 2 = 1 and then Data'Length < 13) then
         Damage (B, "short display definition", Status);
         return;
      end if;
      Item.Wide := Number_At (Data, Data'First + 1, 2) + 1;
      Item.High := Number_At (Data, Data'First + 3, 2) + 1;
      Item.Offset_X := 0;
      Item.Offset_Y := 0;
      if Data (Data'First) / 8 mod 2 = 1 then
         Item.Offset_X := Number_At (Data, Data'First + 5, 2);
         Item.Offset_Y := Number_At (Data, Data'First + 9, 2);
      end if;
   end Define_Display;

   procedure Define_Page
     (Item : in out Decoder; B : in out Builder; Data : Byte_Array; Status : in out Status_Code)
   is
      Next : Byte_Offset := Data'First + 2;
   begin
      if Data'Length < 2 or else (Data'Length - 2) mod 6 /= 0 then
         Damage (B, "bad page composition", Status);
         return;
      end if;
      --  States 1 and 2 begin anew; before the first of them nothing is known.
      if Data (Data'First + 1) / 4 mod 4 in 1 | 2 then
         if Data (Data'First + 1) / 4 mod 4 = 2 or else not Item.Started then
            Forget (Item);
         end if;
         Item.Started := True;
      end if;
      Item.Time_Out := Natural (Data (Data'First));
      Item.Places.Clear;
      while Next <= Data'Last loop
         Item.Places.Append
           (Placed_Region'(Region => Natural (Data (Next)),
                           Left   => Number_At (Data, Next + 2, 2),
                           Top    => Number_At (Data, Next + 4, 2)));
         Next := Next + 6;
      end loop;
      Item.Paged := True;
   end Define_Page;

   procedure Define_Region
     (Item : in out Decoder; B : in out Builder; Data : Byte_Array; Status : in out Status_Code)
   is
      Next   : Byte_Offset := Data'First + 10;
      Id     : Natural;
      Values : Region;
      Fill   : Boolean;
      Ground : Natural;
   begin
      if Data'Length < 10 then
         Damage (B, "short region composition", Status);
         return;
      end if;
      Id := Natural (Data (Data'First));
      Fill := Data (Data'First + 1) / 8 mod 2 = 1;
      if Item.Regions.Contains (Id) then
         Values := Item.Regions (Id);
      elsif Item.Regions.Length >= Max_Regions then
         Damage (B, "too many regions", Status);
         return;
      end if;
      declare
         Wide  : constant Natural := Number_At (Data, Data'First + 2, 2);
         High  : constant Natural := Number_At (Data, Data'First + 4, 2);
         Depth : constant Natural := Natural (Data (Data'First + 6)) / 4 mod 8;
      begin
         if Wide = 0 or else High = 0 or else Wide > Item.Wide or else High > Item.High or else Depth not in 1 .. 3 then
            Damage (B, "bad region", Status);
            return;
         end if;
         Values.Depth := (case Depth is when 1 => Two, when 2 => Four, when others => Eight);
         if Values.Samples = null or else Values.Wide /= Wide or else Values.High /= High then
            if Item.Held + Byte_Count (Wide) * Byte_Count (High) > B.Bounds.Max_Session_Memory - B.Stored then
               Status := Over_Limit;
               return;
            end if;
            Item.Held := Item.Held + Byte_Count (Wide) * Byte_Count (High)
              - Byte_Count (Values.Wide) * Byte_Count (Values.High);
            if Item.Regions.Contains (Id) then
               Item.Regions.Reference (Id).Samples := null;
            end if;
            Allocate (B, Wide, High, Values.Samples, Status);
            if Status /= Ok then
               Free (Values.Samples);
               Item.Regions.Exclude (Id);
               return;
            end if;
            Values.Wide := Wide;
            Values.High := High;
         end if;
      end;
      Values.Table := Natural (Data (Data'First + 7));
      if Fill then
         Ground := (case Values.Depth is
                       when Eight => Natural (Data (Data'First + 8)),
                       when Four  => Natural (Data (Data'First + 9)) / 16,
                       when Two   => Natural (Data (Data'First + 9)) / 4 mod 4);
         Videolib.Internal.Work_Budget.Charge (B.Work, Natural_64 (Values.Samples'Length) / 16 + 1, Status);
         Values.Samples.all := [others => Byte (Ground)];
      end if;
      Values.Objects.Clear;
      while Data'Last - Next >= 5 loop
         --  Objects of the stream that are pictures; characters have two bytes more.
         if Data (Next + 2) / 16 = 0 and then Natural (Values.Objects.Length) < Max_Shown then
            Values.Objects.Append
              (Shown_Object'(Object => Number_At (Data, Next, 2),
                             Left   => Number_At (Data, Next + 2, 2) mod 4_096,
                             Top    => Number_At (Data, Next + 4, 2) mod 4_096));
         end if;
         Next := Next + (if Data (Next + 2) / 64 in 1 | 2 then 8 else 6);
      end loop;
      Item.Regions.Include (Id, Values);
   end Define_Region;

   procedure Define_Table
     (Item : in out Decoder; B : in out Builder; Data : Byte_Array; Status : in out Status_Code)
   is
      Next   : Byte_Offset := Data'First + 2;
      Id     : Natural;
      Tables : Table_Set := Default_Tables;
      Y, Cr, Cb, T : Byte;
   begin
      if Data'Length < 2 then
         Damage (B, "short colour table", Status);
         return;
      end if;
      Id := Natural (Data (Data'First));
      if Item.Tables.Contains (Id) then
         Tables := Item.Tables (Id);
      end if;
      while Data'Last - Next >= 3 loop
         declare
            Number : constant Byte := Data (Next);
            Flags  : constant Byte := Data (Next + 1);
            Shade  : Colour;
         begin
            if Flags mod 2 = 1 then
               if Data'Last - Next < 5 then
                  Damage (B, "short colour table", Status);
                  return;
               end if;
               Y := Data (Next + 2);
               Cr := Data (Next + 3);
               Cb := Data (Next + 4);
               T := Data (Next + 5);
               Next := Next + 6;
            else
               --  Six, four, four and two high bits.
               Y := Data (Next + 2) / 4 * 4;
               Cr := Data (Next + 2) mod 4 * 64 + Data (Next + 3) / 64 * 16;
               Cb := Data (Next + 3) / 4 mod 16 * 16;
               T := Data (Next + 3) mod 4 * 64;
               Next := Next + 4;
            end if;
            Shade := (if Y = 0 then (others => 0) else To_Colour (Y, Cb, Cr, 255 - T));
            if Flags >= 128 and then Number < 4 then
               Tables (Two) (Number) := Shade;
            end if;
            if Flags / 64 mod 2 = 1 and then Number < 16 then
               Tables (Four) (Number) := Shade;
            end if;
            if Flags / 32 mod 2 = 1 then
               Tables (Eight) (Number) := Shade;
            end if;
         end;
      end loop;
      Item.Tables.Include (Id, Tables);
   end Define_Table;

   type Map_4 is array (Natural range 0 .. 3) of Natural;
   type Map_16 is array (Natural range 0 .. 15) of Natural;

   --  Draw the pixel data of one field of an object into a region: rows Row, Row + 2 and so on.
   procedure Draw_Field
     (Data  : Byte_Array;
      R     : in out Region;
      Left  : Natural;
      Row   : Natural;
      Holes : Boolean;
      Good  : in out Boolean)
   is
      Place    : Bit_Place := (Data'First, 0);
      Y        : Natural := Row;
      X        : Natural := Left;
      Two_Four  : Map_4 := [0, 7, 8, 15];
      Two_Eight : Map_4 := [0, 16#77#, 16#88#, 16#FF#];
      Four_Eight : Map_16 := [for I in 0 .. 15 => I * 17];

      function Next (Count : Positive) return Natural is
         Value : Natural;
      begin
         Take (Data, Data'Last, Place, Count, Value, Good);
         return Value;
      end Next;

      --  Colour Value of a string of so many bits, Count times; what is outside the region is left out.
      procedure Put (Depth : Depth_Kind; Value, Count : Natural) is
         Shade : Natural := Value;
      begin
         if not (Holes and then Value = 1) and then Y < R.High and then X < R.Wide and then Count > 0 and then Good
         then
            case Depth is
               when Two =>
                  Shade := (case R.Depth is
                               when Two   => Value,
                               when Four  => Two_Four (Value),
                               when Eight => Two_Eight (Value));
               when Four =>
                  --  Clause 9: a region of less depth takes the high bits.
                  Shade := (case R.Depth is
                               when Two   => Value / 4,
                               when Four  => Value,
                               when Eight => Four_Eight (Value));
               when Eight =>
                  Shade := (case R.Depth is
                               when Two   => Value / 64,
                               when Four  => Value / 16,
                               when Eight => Value);
            end case;
            declare
               First : constant Byte_Offset := Byte_Offset (Y) * Byte_Offset (R.Wide) + Byte_Offset (X) + 1;
            begin
               R.Samples (First .. First + Byte_Offset (Natural'Min (Count, R.Wide - X)) - 1) :=
                 [others => Byte (Shade)];
            end;
         end if;
         X := X + Count;
         if X > 100_000 then
            Good := False;
         end if;
      end Put;

      procedure String_2 is
         Value, Count : Natural;
      begin
         while Good loop
            Value := Next (2);
            if Value > 0 then
               Put (Two, Value, 1);
            elsif Next (1) = 1 then
               Count := Next (3) + 3;
               Put (Two, Next (2), Count);
            elsif Next (1) = 1 then
               Put (Two, 0, 1);
            else
               case Next (2) is
                  when 0      => exit;
                  when 1      => Put (Two, 0, 2);
                  when 2      =>
                     Count := Next (4) + 12;
                     Put (Two, Next (2), Count);
                  when others =>
                     Count := Next (8) + 29;
                     Put (Two, Next (2), Count);
               end case;
            end if;
         end loop;
         Align (Place);
      end String_2;

      procedure String_4 is
         Value, Count : Natural;
      begin
         while Good loop
            Value := Next (4);
            if Value > 0 then
               Put (Four, Value, 1);
            elsif Next (1) = 0 then
               Count := Next (3);
               exit when Count = 0;
               Put (Four, 0, Count + 2);
            elsif Next (1) = 0 then
               Count := Next (2) + 4;
               Put (Four, Next (4), Count);
            else
               case Next (2) is
                  when 0      => Put (Four, 0, 1);
                  when 1      => Put (Four, 0, 2);
                  when 2      =>
                     Count := Next (4) + 9;
                     Put (Four, Next (4), Count);
                  when others =>
                     Count := Next (8) + 25;
                     Put (Four, Next (4), Count);
               end case;
            end if;
         end loop;
         Align (Place);
      end String_4;

      procedure String_8 is
         Value, Count : Natural;
      begin
         while Good loop
            Value := Next (8);
            if Value > 0 then
               Put (Eight, Value, 1);
            elsif X >= R.Wide and then Place.Index <= Data'Last and then Data (Place.Index) = 16#F0# then
               --  FFmpeg before version 7 ends a full row with one zero byte where the standard has two; read by
               --  the standard this would be a long run outside the region.
               exit;
            elsif Next (1) = 0 then
               Count := Next (7);
               exit when Count = 0;
               Put (Eight, 0, Count);
            else
               Count := Next (7);
               Put (Eight, Next (8), Count);
            end if;
         end loop;
      end String_8;
   begin
      while Good and then Place.Index <= Data'Last loop
         case Next (8) is
            when 16#10#  => String_2;
            when 16#11#  => String_4;
            when 16#12#  => String_8;
            when 16#20#  =>
               for Value of Two_Four loop
                  Value := Next (4);
               end loop;
            when 16#21#  =>
               for Value of Two_Eight loop
                  Value := Next (8);
               end loop;
            when 16#22#  =>
               for Value of Four_Eight loop
                  Value := Next (8);
               end loop;
            when 16#F0#  =>
               X := Left;
               Y := Y + 2;
            when others  =>
               Good := False;
         end case;
      end loop;
   end Draw_Field;

   --  The samples of a progressive object (clause 7.2.5.3): PNG rows of 8-bit samples in a zlib stream.
   procedure Unfilter
     (Coded : Byte_Array; Wide, High : Positive; Samples : in out Byte_Array; Good : out Boolean)
   is
      Input  : Zlib.Byte_Array (1 .. Coded'Length);
      Result : Zlib.Status_Code;
      Pitch  : constant Byte_Offset := Byte_Offset (Wide) + 1;
   begin
      for I in Input'Range loop
         Input (I) := Zlib.Byte (Coded (Coded'First + Byte_Offset (I) - 1));
      end loop;
      declare
         Rows : constant Zlib.Byte_Array :=
           Zlib.Inflate_Limited (Input, Zlib.Zlib_Header, High * (Wide + 1), Result);
      begin
         Good := Result = Zlib.Ok and then Rows'Length = High * (Wide + 1);
         if not Good then
            return;
         end if;
         for Row in 0 .. Byte_Offset (High) - 1 loop
            declare
               Kind : constant Byte := Byte (Rows (Rows'First + Natural (Row * Pitch)));
            begin
               if Kind > 4 then
                  Good := False;
                  return;
               end if;
               for X in 1 .. Byte_Offset (Wide) loop
                  declare
                     At_Sample : constant Byte_Offset := Samples'First + Row * Byte_Offset (Wide) + X - 1;
                     A : constant Integer := (if X > 1 then Integer (Samples (At_Sample - 1)) else 0);
                     U : constant Integer :=
                       (if Row > 0 then Integer (Samples (At_Sample - Byte_Offset (Wide))) else 0);
                     C : constant Integer :=
                       (if Row > 0 and then X > 1 then Integer (Samples (At_Sample - Byte_Offset (Wide) - 1)) else 0);
                     P : constant Integer := A + U - C;
                     Guess : constant Integer :=
                       (case Kind is
                           when 0      => 0,
                           when 1      => A,
                           when 2      => U,
                           when 3      => (A + U) / 2,
                           when others =>
                             (if abs (P - A) <= abs (P - U) and then abs (P - A) <= abs (P - C) then A
                              elsif abs (P - U) <= abs (P - C) then U else C));
                  begin
                     Samples (At_Sample) :=
                       Byte ((Integer (Rows (Rows'First + Natural (Row * Pitch + X))) + Guess) mod 256);
                  end;
               end loop;
            end;
         end loop;
      end;
   end Unfilter;

   procedure Draw_Object
     (Item : in out Decoder; B : in out Builder; Data : Byte_Array; Status : in out Status_Code)
   is
      Id     : Natural;
      Method : Byte;
      Holes  : Boolean;
      Good   : Boolean := True;
      Wide, High : Natural := 0;
      Upper, Lower : Byte_Offset := 0;
      Whole  : Samples_Access;
   begin
      if Data'Length < 3 then
         Damage (B, "short object", Status);
         return;
      end if;
      Id := Number_At (Data, Data'First, 2);
      Method := Data (Data'First + 2) / 4 mod 4;
      Holes := Data (Data'First + 2) / 2 mod 2 = 1;
      case Method is
         when 0 =>
            if Data'Length < 7 then
               Damage (B, "short object", Status);
               return;
            end if;
            Upper := Byte_Offset (Number_At (Data, Data'First + 3, 2));
            Lower := Byte_Offset (Number_At (Data, Data'First + 5, 2));
            if Upper + Lower > Data'Length - 7 then
               Damage (B, "bad object", Status);
               return;
            end if;
         when 2 =>
            if Data'Length < 9 or else Byte_Offset (Number_At (Data, Data'First + 7, 2)) > Data'Length - 9 then
               Damage (B, "short object", Status);
               return;
            end if;
            Wide := Number_At (Data, Data'First + 3, 2);
            High := Number_At (Data, Data'First + 5, 2);
            if Wide = 0 or else High = 0 then
               Damage (B, "object without a size", Status);
               return;
            end if;
            Allocate (B, Wide, High, Whole, Status);
            if Status /= Ok then
               return;
            end if;
            Unfilter (Data (Data'First + 9 .. Data'First + 8 + Byte_Offset (Number_At (Data, Data'First + 7, 2))),
                      Wide, High, Whole.all, Good);
            if not Good then
               Free (Whole);
               Damage (B, "damaged object", Status);
               return;
            end if;
         when others =>
            --  Characters of a table that is not in the stream.
            return;
      end case;
      for Position in Item.Regions.Iterate loop
         declare
            R : Region renames Item.Regions.Reference (Position);
         begin
            for Shown of R.Objects loop
               if Shown.Object = Id and then Good and then Status = Ok then
                  Videolib.Internal.Work_Budget.Charge
                    (B.Work, Natural_64 (Data'Length) + Natural_64 (Wide) * Natural_64 (High) / 16, Status);
                  exit when Status /= Ok;
                  if Method = 2 then
                     for Y in 0 .. Integer'Min (High, R.High - Shown.Top) - 1 loop
                        for X in 0 .. Integer'Min (Wide, R.Wide - Shown.Left) - 1 loop
                           declare
                              Value : constant Byte :=
                                Whole (Byte_Offset (Y) * Byte_Offset (Wide) + Byte_Offset (X) + 1);
                           begin
                              if not (Holes and then Value = 1) then
                                 R.Samples (Byte_Offset (Y + Shown.Top) * Byte_Offset (R.Wide)
                                            + Byte_Offset (X + Shown.Left) + 1) := Value;
                              end if;
                           end;
                        end loop;
                     end loop;
                  else
                     Draw_Field (Data (Data'First + 7 .. Data'First + 6 + Upper), R, Shown.Left, Shown.Top, Holes,
                                 Good);
                     if Lower > 0 then
                        Draw_Field (Data (Data'First + 7 + Upper .. Data'First + 6 + Upper + Lower), R, Shown.Left,
                                    Shown.Top + 1, Holes, Good);
                     elsif Good then
                        --  The upper field stands for both.
                        Draw_Field (Data (Data'First + 7 .. Data'First + 6 + Upper), R, Shown.Left, Shown.Top + 1,
                                    Holes, Good);
                     end if;
                  end if;
               end if;
            end loop;
         end;
      end loop;
      Free (Whole);
      if Status = Ok and then not Good then
         Damage (B, "damaged object", Status);
      end if;
   end Draw_Object;

   procedure Show (Item : in out Decoder; B : in out Builder; Time : Tick; Status : in out Status_Code) is
      New_Picture : Picture;
   begin
      if not Item.Paged then
         return;
      end if;
      Item.Paged := False;
      End_Last (B, Time);
      New_Picture :=
        (Start         => Time,
         Finish        => (if Item.Time_Out > 0 then Time + Tick (Item.Time_Out) * 1_000_000_000 else Time + 1),
         Canvas_Width  => Item.Wide,
         Canvas_Height => Item.High,
         Parts         => <>);
      for Place of Item.Places loop
         if Item.Regions.Contains (Place.Region) then
            declare
               R    : constant Region := Item.Regions (Place.Region);
               Part : Placed_Bitmap :=
                 (Left => Place.Left + Item.Offset_X, Top => Place.Top + Item.Offset_Y, others => <>);
            begin
               Pack (B, R.Samples.all, R.Wide, R.High,
                     (if Item.Tables.Contains (R.Table) then Item.Tables (R.Table) (R.Depth)
                      else Default_Tables (R.Depth)), Part.Image, Status);
               exit when Status /= Ok;
               New_Picture.Parts.Append (Part);
            end;
         end if;
      end loop;
      Add (B, New_Picture, Status);
   end Show;

   procedure Feed
     (Item : in out Decoder; B : in out Builder; Data : Byte_Array; Time : Tick; Status : out Status_Code)
   is
      Next : Byte_Offset := Data'First;
      Size : Byte_Offset;
      Page : Natural;
   begin
      Status := Ok;
      if Data'Length >= 2 and then Data (Next) = 16#20# and then Data (Next + 1) = 0 then
         Next := Next + 2;
      end if;
      while Status = Ok and then Data'Last - Next >= 5 and then Data (Next) = Sync loop
         Size := Byte_Offset (Number_At (Data, Next + 4, 2));
         if Data'Last - Next - 5 < Size then
            Damage (B, "cut segment", Status);
            exit;
         end if;
         Page := Number_At (Data, Next + 2, 2);
         if Page = Item.Composition or else Page = Item.Ancillary then
            declare
               Field : constant Byte_Array := Data (Next + 6 .. Next + 5 + Size);
            begin
               case Data (Next + 1) is
                  when Display_Segment => Define_Display (Item, B, Field, Status);
                  when Page_Segment    =>
                     if Page = Item.Composition then
                        Define_Page (Item, B, Field, Status);
                     end if;
                  when Region_Segment | Table_Segment | Object_Segment =>
                     if Item.Started then
                        case Data (Next + 1) is
                           when Region_Segment => Define_Region (Item, B, Field, Status);
                           when Table_Segment  => Define_Table (Item, B, Field, Status);
                           when others         => Draw_Object (Item, B, Field, Status);
                        end case;
                     end if;
                  when End_Segment => null;
                  when others      => null;
               end case;
            end;
         end if;
         Next := Next + 6 + Size;
      end loop;
      if Status = Ok and then Item.Started then
         Show (Item, B, Time, Status);
      end if;
   end Feed;

end Videolib.Subtitles.Pictures.DVB;
