package body Videolib.Subtitles.Pictures.Blu_Ray is

   use type Byte;
   use type Byte_Array;

   use type Ada.Containers.Count_Type;

   Palette_Segment      : constant := 16#14#;
   Object_Segment       : constant := 16#15#;
   Composition_Segment  : constant := 16#16#;
   Window_Segment       : constant := 16#17#;
   End_Segment          : constant := 16#80#;

   Max_Objects  : constant := 64;
   Max_Palettes : constant := 8;

   procedure Forget (Item : in out Decoder) is
   begin
      Item.Objects.Clear;
      Item.Palettes.Clear;
      Item.Held := 0;
   end Forget;

   --  Decode an object's runs into samples; Good only when they fill it exactly.
   procedure Expand (Item : Object; Samples : in out Byte_Array; Good : out Boolean) is
      Next : Natural := 0;
      Last : constant Natural := Natural (Item.Coded.Length);
      Row  : Natural := 0;
      Column : Natural := 0;

      function Value return Natural is
      begin
         if Next >= Last then
            Good := False;
            return 0;
         end if;
         return V : constant Natural := Natural (Byte'(Item.Coded (Next))) do
            Next := Next + 1;
         end return;
      end Value;
   begin
      Good := True;
      while Good and then Row < Item.High and then Next < Last loop
         declare
            Shade : Natural := Value;
            Run   : Natural := 1;
            Flags : Natural;
         begin
            if Shade = 0 then
               Flags := Value;
               Run := Flags mod 64;
               if Flags / 64 mod 2 = 1 then
                  Run := Run * 256 + Value;
               end if;
               if Flags >= 128 then
                  Shade := Value;
               end if;
            end if;
            if Good and then Run = 0 then
               --  The end of a row.
               Good := Column = Item.Wide;
               Row := Row + 1;
               Column := 0;
            elsif Good and then Run <= Item.Wide - Column then
               if Shade > 0 then
                  declare
                     First : constant Byte_Offset :=
                       Samples'First + Byte_Offset (Row) * Byte_Offset (Item.Wide) + Byte_Offset (Column);
                  begin
                     Samples (First .. First + Byte_Offset (Run) - 1) := [others => Byte (Shade)];
                  end;
               end if;
               Column := Column + Run;
            else
               Good := False;
            end if;
         end;
      end loop;
      --  Some writers leave out the last end of a row.
      Good := Good and then (Row = Item.High or else (Row = Item.High - 1 and then Column = Item.Wide));
   end Expand;

   procedure Show (Item : in out Decoder; B : in out Builder; Status : in out Status_Code) is
      New_Picture : Picture;
      Samples     : Samples_Access;
      Good        : Boolean;
   begin
      if not Item.Composed then
         return;
      end if;
      Item.Composed := False;
      End_Last (B, Item.Time);
      if Item.Places.Is_Empty then
         return;
      elsif not Item.Palettes.Contains (Item.Shades) then
         Damage (B, "missing palette", Status);
         return;
      end if;
      New_Picture := (Start => Item.Time, Finish => Tick'Last, Canvas_Width => Item.Wide, Canvas_Height => Item.High,
                      Parts => <>);
      for Place of Item.Places loop
         if not Item.Objects.Contains (Place.Object) or else Item.Objects (Place.Object).Missing > 0 then
            Damage (B, "missing object", Status);
         else
            declare
               O    : constant Object := Item.Objects (Place.Object);
               Part : Placed_Bitmap := (Left => Place.Left, Top => Place.Top, Forced => Place.Forced, Image => <>);
            begin
               Allocate (B, O.Wide, O.High, Samples, Status);
               exit when Status /= Ok;
               Expand (O, Samples.all, Good);
               if not Good then
                  Damage (B, "damaged object", Status);
               elsif not Place.Cropped then
                  Pack (B, Samples.all, O.Wide, O.High, Item.Palettes (Item.Shades), Part.Image, Status);
                  New_Picture.Parts.Append (Part);
               elsif Place.Crop_Wide = 0 or else Place.Crop_High = 0 or else Place.Crop_Left + Place.Crop_Wide > O.Wide
                 or else Place.Crop_Top + Place.Crop_High > O.High
               then
                  Damage (B, "crop outside its object", Status);
               else
                  declare
                     Wide : constant Byte_Offset := Byte_Offset (Place.Crop_Wide);
                     Cut  : Samples_Access;
                  begin
                     Allocate (B, Place.Crop_Wide, Place.Crop_High, Cut, Status);
                     if Status = Ok then
                        for Row in 0 .. Byte_Offset (Place.Crop_High) - 1 loop
                           declare
                              From : constant Byte_Offset :=
                                (Byte_Offset (Place.Crop_Top) + Row) * Byte_Offset (O.Wide)
                                + Byte_Offset (Place.Crop_Left) + 1;
                           begin
                              Cut (Row * Wide + 1 .. (Row + 1) * Wide) := Samples (From .. From + Wide - 1);
                           end;
                        end loop;
                        Pack (B, Cut.all, Place.Crop_Wide, Place.Crop_High, Item.Palettes (Item.Shades), Part.Image,
                              Status);
                        New_Picture.Parts.Append (Part);
                     end if;
                     Free (Cut);
                  end;
               end if;
            end;
         end if;
         exit when Status /= Ok;
      end loop;
      Free (Samples);
      Add (B, New_Picture, Status);
   end Show;

   procedure Compose (Item : in out Decoder; B : in out Builder; Data : Byte_Array; Status : in out Status_Code) is
      Next  : Byte_Offset := Data'First + 11;
      Count : Natural;
   begin
      if Data'Length < 11 then
         Damage (B, "short composition", Status);
         return;
      end if;
      Item.Wide := Number_At (Data, Data'First, 2);
      Item.High := Number_At (Data, Data'First + 2, 2);
      Item.Places.Clear;
      if Item.Wide = 0 or else Item.High = 0 then
         Damage (B, "composition without a size", Status);
         return;
      end if;
      --  Everything but an update of what is there starts with nothing defined.
      if Data (Data'First + 7) >= 64 then
         Forget (Item);
      end if;
      Item.Shades := Natural (Data (Data'First + 9));
      Count := Natural (Data (Data'First + 10));
      for I in 1 .. Count loop
         if Data'Last - Next < 7 then
            Damage (B, "short composition", Status);
            return;
         end if;
         declare
            Flags : constant Byte := Data (Next + 3);
            Place : Placement := (Object => Number_At (Data, Next, 2),
                                  Left   => Number_At (Data, Next + 4, 2),
                                  Top    => Number_At (Data, Next + 6, 2),
                                  Forced => Flags / 64 mod 2 = 1,
                                  others => <>);
         begin
            Next := Next + 8;
            if Flags >= 128 then
               if Data'Last - Next < 7 then
                  Damage (B, "short composition", Status);
                  return;
               end if;
               Place.Cropped := True;
               Place.Crop_Left := Number_At (Data, Next, 2);
               Place.Crop_Top := Number_At (Data, Next + 2, 2);
               Place.Crop_Wide := Number_At (Data, Next + 4, 2);
               Place.Crop_High := Number_At (Data, Next + 6, 2);
               Next := Next + 8;
            end if;
            if Natural (Item.Places.Length) < Max_Objects then
               Item.Places.Append (Place);
            end if;
         end;
      end loop;
      Item.Composed := True;
   end Compose;

   procedure Define_Object
     (Item : in out Decoder; B : in out Builder; Data : Byte_Array; Status : in out Status_Code)
   is
      Id    : Natural;
      First : Byte_Offset;
   begin
      if Data'Length < 4 then
         Damage (B, "short object", Status);
         return;
      end if;
      Id := Number_At (Data, Data'First, 2);
      if Data (Data'First + 3) >= 128 then
         --  The first piece: the size of the whole, with the four bytes of width and height, comes before them.
         if Data'Length < 11 or else Number_At (Data, Data'First + 4, 3) < 4
           or else (not Item.Objects.Contains (Id) and then Item.Objects.Length >= Max_Objects)
         then
            Damage (B, "bad object", Status);
            return;
         end if;
         declare
            New_Object : constant Object :=
              (Wide    => Number_At (Data, Data'First + 7, 2),
               High    => Number_At (Data, Data'First + 9, 2),
               Coded   => <>,
               Missing => Number_At (Data, Data'First + 4, 3) - 4);
         begin
            if New_Object.Wide = 0 or else New_Object.High = 0 or else Data'Length - 11 > New_Object.Missing then
               Item.Objects.Exclude (Id);
               Damage (B, "bad object", Status);
               return;
            end if;
            if Item.Objects.Contains (Id) then
               Item.Held := Item.Held - Byte_Count (Item.Objects (Id).Coded.Length);
            end if;
            Item.Objects.Include (Id, New_Object);
         end;
         First := Data'First + 11;
      else
         First := Data'First + 4;
         if not Item.Objects.Contains (Id) or else Byte_Count (Data'Last - First + 1)
           > Byte_Count (Item.Objects (Id).Missing)
         then
            Damage (B, "bad piece of an object", Status);
            return;
         end if;
      end if;
      Item.Held := Item.Held + Byte_Count (Data'Last - First + 1);
      if Item.Held > B.Bounds.Max_Session_Memory - B.Stored then
         Status := Over_Limit;
         return;
      end if;
      declare
         O : Object renames Item.Objects.Reference (Id);
      begin
         for I in First .. Data'Last loop
            O.Coded.Append (Data (I));
         end loop;
         O.Missing := O.Missing - Natural (Data'Last - First + 1);
      end;
   end Define_Object;

   procedure Define_Palette
     (Item : in out Decoder; B : in out Builder; Data : Byte_Array; Status : in out Status_Code)
   is
      Id     : Natural;
      Shades : Palette;
      Next   : Byte_Offset := Data'First + 2;
   begin
      if Data'Length < 2 or else (Data'Length - 2) mod 5 /= 0 then
         Damage (B, "bad palette", Status);
         return;
      end if;
      Id := Natural (Data (Data'First));
      if Item.Palettes.Contains (Id) then
         Shades := Item.Palettes (Id);
      elsif Item.Palettes.Length >= Max_Palettes then
         Damage (B, "too many palettes", Status);
         return;
      end if;
      while Next <= Data'Last loop
         --  Entry, Y, Cr, Cb, alpha; standard definition is in BT.601.
         Shades (Data (Next)) :=
           To_Colour (Data (Next + 1), Data (Next + 3), Data (Next + 2), Data (Next + 4), HD => Item.High > 576);
         Next := Next + 5;
      end loop;
      Item.Palettes.Include (Id, Shades);
   end Define_Palette;

   procedure Segment
     (Item : in out Decoder; B : in out Builder; Kind : Byte; Data : Byte_Array; Status : in out Status_Code) is
   begin
      case Kind is
         when Palette_Segment     => Define_Palette (Item, B, Data, Status);
         when Object_Segment      => Define_Object (Item, B, Data, Status);
         when Composition_Segment =>
            --  A set without its end is shown as far as it came.
            Show (Item, B, Status);
            if Status = Ok then
               Compose (Item, B, Data, Status);
            end if;
         when Window_Segment      => null;
         when End_Segment         => Show (Item, B, Status);
         when others              => Damage (B, "unknown segment" & Kind'Image, Status);
      end case;
   end Segment;

   procedure Feed
     (Item   : in out Decoder;
      B      : in out Builder;
      Data   : Byte_Array;
      Time   : Tick;
      Known  : Boolean;
      Status : out Status_Code)
   is
      --  What is left of the last packet, with this one.
      Whole : constant Byte_Array :=
        Bytes_Of (Item.Rest) & Data;
      Next  : Byte_Offset := Whole'First;
      Size  : Byte_Offset;
   begin
      Status := Ok;
      Item.Rest.Clear;
      while Status = Ok and then Whole'Last - Next >= 2 loop
         Size := Byte_Offset (Number_At (Whole, Next + 1, 2));
         exit when Whole'Last - Next - 2 < Size;
         if Whole (Next) = Composition_Segment and then Known then
            Show (Item, B, Status);
            Item.Time := Time;
            Item.Time_Known := True;
         end if;
         if Status = Ok and then Item.Time_Known then
            Segment (Item, B, Whole (Next), Whole (Next + 3 .. Next + 2 + Size), Status);
         end if;
         Next := Next + 3 + Size;
      end loop;
      for I in Next .. Whole'Last loop
         Item.Rest.Append (Whole (I));
      end loop;
   end Feed;

end Videolib.Subtitles.Pictures.Blu_Ray;
