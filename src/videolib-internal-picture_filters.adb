with Interfaces;
with Videolib.Pixel_Formats;

package body Videolib.Internal.Picture_Filters is

   use Filter_Rows;
   use Videolib.Pixel_Formats;
   use type Interfaces.Integer_32;
   use type Videolib.Filters.Deinterlace_Method;
   use type Videolib.Filters.Mirror_Axis;
   use type Videolib.Filters.Turn;

   function Info_Of (Item : Videolib.Frames.Frame) return Videolib.Frames.Frame_Info is
      Source : constant View := Open (Item);
   begin
      return Info : Videolib.Frames.Frame_Info := Videolib.Frames.Info (Item) do
         Info.Layout.Format := Format (Source);
         Info.Layout.Width := Width (Source, 1);
         Info.Layout.Height := Height (Source, 1);
      end return;
   end Info_Of;

   function Alike (Left, Right : Videolib.Frames.Frame) return Boolean is
      L : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Left);
      R : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Right);
   begin
      return L.Layout.Format = R.Layout.Format and then L.Layout.Bit_Depth = R.Layout.Bit_Depth
        and then L.Visible_Width = R.Visible_Width and then L.Visible_Height = R.Visible_Height;
   end Alike;

   function Size_Of (Item : View; Plane : Plane_Number) return Positive is
     (Width (Item, Plane) * Channels (Format (Item)));

   ---------------------------------------------------------------------------------------------------------------
   --  Fields.

   type Field_Maker is new Row_Maker with record
      Before, Item, After   : View;
      Has_Before, Has_After : Boolean := False;
      Kept                  : Natural range 0 .. 1 := 0;   --  the parity of the rows kept
      Method                : Videolib.Filters.Deinterlace_Method := Videolib.Filters.Adaptive;
      Threshold             : Sample := 4;
   end record;
   overriding procedure Make
     (Item : Field_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row);

   overriding procedure Make
     (Item : Field_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row)
   is
      subtype Line is Sample_Row (Target'Range);
      Rows  : constant Positive := Height (Item.Item, Plane);
      --  The rows around this one; at an edge the one inside stands for both.
      Above : constant Natural := (if Row > 0 then Row - 1 elsif Rows > 1 then 1 else 0);
      Below : constant Natural := (if Row < Rows - 1 then Row + 1 else Above);
      Here, Up, Down : Line;
   begin
      Load (Item.Item, Plane, Row, Here);
      if Item.Method = Videolib.Filters.Blend then
         Load (Item.Item, Plane, Above, Up);
         Load (Item.Item, Plane, Below, Down);
         for X in Line'Range loop
            Target (X) := (Up (X) + 2 * Here (X) + Down (X) + 2) / 4;
         end loop;
         return;
      elsif Row mod 2 = Item.Kept or else Rows = 1 then
         Target := Here;
         return;
      end if;
      Load (Item.Item, Plane, Above, Up);
      Load (Item.Item, Plane, Below, Down);
      if Item.Method = Videolib.Filters.One_Field then
         for X in Line'Range loop
            Target (X) := (Up (X) + Down (X) + 1) / 2;
         end loop;
         return;
      end if;

      declare
         Moved : Line := [others => 0];
         Step  : constant Positive := Channels (Format (Item.Item));

         --  Note how much these three rows differ from those of a neighbouring frame.
         procedure Compare (Other : View) is
            There, There_Up, There_Down : Line;
         begin
            Load (Other, Plane, Row, There);
            Load (Other, Plane, Above, There_Up);
            Load (Other, Plane, Below, There_Down);
            for X in Line'Range loop
               Moved (X) := Sample'Max
                 (Moved (X),
                  Sample'Max (abs (Here (X) - There (X)),
                              Sample'Max (abs (Up (X) - There_Up (X)), abs (Down (X) - There_Down (X)))));
            end loop;
         end Compare;

         --  The largest movement of a sample and the two beside it.
         function Around (X : Natural) return Sample is
           (Sample'Max (Moved (X),
                        Sample'Max (Moved (if X >= Line'First + Step then X - Step else X),
                                    Moved (if X <= Line'Last - Step then X + Step else X))));
      begin
         if Item.Has_Before then
            Compare (Item.Before);
         end if;
         if Item.Has_After then
            Compare (Item.After);
         end if;
         if not Item.Has_Before and then not Item.Has_After then
            --  Alone, a row that stands out from both beside it is taken for movement.
            for X in Line'Range loop
               Moved (X) := Sample'Max
                 (0, Sample'Max (Here (X) - Sample'Max (Up (X), Down (X)), Sample'Min (Up (X), Down (X)) - Here (X)));
            end loop;
         end if;
         for X in Line'Range loop
            Target (X) := (if Around (X) > Item.Threshold then (Up (X) + Down (X) + 1) / 2 else Here (X));
         end loop;
      end;
   end Make;

   procedure Deinterlace
     (Before, Item, After : Videolib.Frames.Frame;
      Upper               : Boolean;
      Method              : Videolib.Filters.Deinterlace_Method;
      Space               : in out Workspace;
      Result              : out Videolib.Frames.Frame;
      Status              : out Status_Code)
   is
      Info  : Videolib.Frames.Frame_Info := Info_Of (Item);
      Maker : Field_Maker;
   begin
      Info.Interlaced := False;
      Info.Top_First := True;
      Maker.Item := Open (Item);
      Maker.Kept := (if Upper then 0 else 1);
      Maker.Method := Method;
      Maker.Threshold := 2 ** (Info.Layout.Bit_Depth - 6);
      if not Videolib.Frames.Is_Null (Before) and then Alike (Before, Item) then
         Maker.Before := Open (Before);
         Maker.Has_Before := True;
      end if;
      if not Videolib.Frames.Is_Null (After) and then Alike (After, Item) then
         Maker.After := Open (After);
         Maker.Has_After := True;
      end if;
      Make_Frame (Maker, Info, 2, Space, Result, Status);
   end Deinterlace;

   type Weave_Maker is new Row_Maker with record
      Upper, Lower : View;
   end record;
   overriding procedure Make
     (Item : Weave_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row);
   overriding procedure Make
     (Item : Weave_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row) is
   begin
      Load ((if Row mod 2 = 0 then Item.Upper else Item.Lower), Plane, Row, Target);
   end Make;

   procedure Weave
     (Upper, Lower : Videolib.Frames.Frame;
      Space        : in out Workspace;
      Result       : out Videolib.Frames.Frame;
      Status       : out Status_Code)
   is
      Info  : Videolib.Frames.Frame_Info := Info_Of (Upper);
      Maker : constant Weave_Maker := (Open (Upper), Open (Lower));
   begin
      Info.Interlaced := False;
      Info.Top_First := True;
      Make_Frame (Maker, Info, 1, Space, Result, Status);
   end Weave;

   procedure Compare_Fields (Left, Right : Videolib.Frames.Frame; Upper, Lower : out Natural_64) is
      L     : constant View := Open (Left);
      R     : constant View := Open (Right);
      Size  : constant Positive := Size_Of (L, 1);
      Rows  : constant Positive := Height (L, 1);
      Unit  : constant Natural_64 := 2 ** (Videolib.Frames.Info (Left).Layout.Bit_Depth - 8);
      Sums  : array (0 .. 1) of Natural_64 := [others => 0];
      A, B  : Sample_Row (0 .. Size - 1);
   begin
      for Row in 0 .. Rows - 1 loop
         Load (L, 1, Row, A);
         Load (R, 1, Row, B);
         declare
            Sum : Sample := 0;   --  at most 8192 * 4 * 65535, which fits
         begin
            for X in A'Range loop
               Sum := Sum + abs (A (X) - B (X)) / 2;
            end loop;
            Sums (Row mod 2) := Sums (Row mod 2) + 2 * Natural_64 (Sum);
         end;
      end loop;
      Upper := Sums (0) * 256 / (Natural_64 (Size) * Natural_64 ((Rows + 1) / 2) * Unit);
      Lower := (if Rows = 1 then Upper else Sums (1) * 256 / (Natural_64 (Size) * Natural_64 (Rows / 2) * Unit));
   end Compare_Fields;

   ---------------------------------------------------------------------------------------------------------------
   --  Cropping.

   type Crop_Maker is new Row_Maker with record
      Source    : View;
      Left, Top : Natural := 0;
   end record;
   overriding procedure Make (Item : Crop_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row);
   overriding procedure Make (Item : Crop_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row) is
      Kind : constant Pixel_Format := Format (Item.Source);
      Part : constant Boolean := Is_Chroma (Kind, Plane);
      From : constant Natural := Item.Left / 2 ** (if Part then Chroma_Shift_X (Kind) else 0) * Channels (Kind);
      Line : Sample_Row (0 .. Size_Of (Item.Source, Plane) - 1);
   begin
      Load (Item.Source, Plane, Row + Item.Top / 2 ** (if Part then Chroma_Shift_Y (Kind) else 0), Line);
      Target := Line (From .. From + Target'Length - 1);
   end Make;

   procedure Crop
     (Item   : Videolib.Frames.Frame;
      Left, Top     : Natural;
      Width, Height : Positive;
      Space  : in out Workspace;
      Result : out Videolib.Frames.Frame;
      Status : out Status_Code)
   is
      Info : Videolib.Frames.Frame_Info := Info_Of (Item);
      Kind : constant Pixel_Format := Info.Layout.Format;
   begin
      if Left >= Info.Layout.Width or else Width > Info.Layout.Width - Left
        or else Top >= Info.Layout.Height or else Height > Info.Layout.Height - Top
        or else (Is_YCbCr (Kind) and then (Left mod 2 ** Chroma_Shift_X (Kind) /= 0
                                           or else Top mod 2 ** Chroma_Shift_Y (Kind) /= 0))
      then
         Result := Videolib.Frames.Null_Frame;
         Status := Invalid_Argument;
         return;
      end if;
      Info.Layout.Width := Width;
      Info.Layout.Height := Height;
      if Info.Interlaced and then Top mod 2 = 1 then
         Info.Top_First := not Info.Top_First;
      end if;
      Make_Frame (Crop_Maker'(Open (Item), Left, Top), Info, 1, Space, Result, Status);
   end Crop;

   ---------------------------------------------------------------------------------------------------------------
   --  Turning and mirroring.

   procedure Sitings (Location : Videolib.Colour.Chroma_Location; Across, Down : out Siting) is
      use Videolib.Colour;
   begin
      Across := (if Location in Center_Location | Top_Location | Bottom_Location then 1 else 0);
      Down := (case Location is
                  when Top_Left_Location | Top_Location => 0,
                  when Bottom_Left_Location | Bottom_Location => 2,
                  when others => 1);
   end Sitings;

   --  How an axis of the result reads an axis of the source: sample I is at quarter-sample position
   --  Start + Step * I, or Start - Step * I when Back.
   type Axis_Map is record
      Back  : Boolean := False;
      Start : Integer := 0;
      Step  : Positive := 4;
   end record;

   --  The map of a plane's axis with Size luma samples, subsampled by 2 ** Shift, sited at From in the source and
   --  To in the result.
   function Map_Of (Back : Boolean; Size : Positive; Shift : Natural; From, To : Siting) return Axis_Map is
     (if Shift = 0 then (Back, (if Back then 4 * (Size - 1) else 0), 4)
      elsif Back then (True, 2 * (Size - 1) - To - From, 4)
      else (False, To - From, 4));

   --  The map of an axis with a sample for every other one of luma to one with a sample for each.
   function Doubled (Back : Boolean; Size : Positive; From : Siting) return Axis_Map is
     (Back, (if Back then 2 * (Size - 1) else 0) - From, 2);

   type Turn_Maker is new Row_Maker with record
      Source       : View;
      Transposed   : Boolean := False;
      --  For luma and for chroma, how the columns and rows of the source are read. Transposed, the rows of the
      --  result run along the columns of the source.
      Luma_X, Luma_Y, Chroma_X, Chroma_Y : Axis_Map;
   end record;
   overriding procedure Make (Item : Turn_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row);
   overriding procedure Make (Item : Turn_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row) is
      Kind   : constant Pixel_Format := Format (Item.Source);
      Step   : constant Positive := Channels (Kind);
      Chroma : constant Boolean := Is_Chroma (Kind, Plane);
      Map_X  : constant Axis_Map := (if Chroma then Item.Chroma_X else Item.Luma_X);
      Map_Y  : constant Axis_Map := (if Chroma then Item.Chroma_Y else Item.Luma_Y);
      Wide   : constant Positive := Width (Item.Source, Plane);
      Count  : constant Positive := Target'Length / Step;

      function At_Quarter (Map : Axis_Map; Index : Natural) return Integer is
        (if Map.Back then Map.Start - Map.Step * Index else Map.Start + Map.Step * Index);
      function Whole (Quarters : Integer) return Integer is ((Quarters - Quarters mod 4) / 4);
      function Column (Index : Integer) return Natural is (Integer'Max (0, Integer'Min (Index, Wide - 1)));

      --  The value at a position of the source, interpolated between four samples.
      function Mixed (Upper, Lower : Sample_Row; X, Y : Integer; Channel : Natural) return Sample is
         Left  : constant Natural := Column (Whole (X)) * Step + Channel;
         Right : constant Natural := Column (Whole (X) + 1) * Step + Channel;
         WX    : constant Sample := Sample (X mod 4);
         WY    : constant Sample := Sample (Y mod 4);
      begin
         return ((Upper (Left) * (4 - WX) + Upper (Right) * WX) * (4 - WY)
                 + (Lower (Left) * (4 - WX) + Lower (Right) * WX) * WY + 8) / 16;
      end Mixed;

      Upper, Lower : Sample_Row (0 .. Wide * Step - 1);
   begin
      if Item.Transposed then
         for I in 0 .. Count - 1 loop
            declare
               X  : constant Integer := At_Quarter (Map_X, Row);
               Y  : constant Integer := At_Quarter (Map_Y, I);
               WX : constant Sample := Sample (X mod 4);
               WY : constant Sample := Sample (Y mod 4);

               --  Two samples of a source row, weighed.
               function Pair (Line, Channel : Integer) return Sample is
                 (Value (Item.Source, Plane, Line, Whole (X), Channel) * (4 - WX)
                  + (if WX = 0 then 0 else Value (Item.Source, Plane, Line, Whole (X) + 1, Channel) * WX));
            begin
               for C in 0 .. Step - 1 loop
                  Target (Target'First + I * Step + C) :=
                    (Pair (Whole (Y), C) * (4 - WY) + (if WY = 0 then 0 else Pair (Whole (Y) + 1, C) * WY) + 8) / 16;
               end loop;
            end;
         end loop;
      else
         declare
            Y : constant Integer := At_Quarter (Map_Y, Row);
         begin
            Load (Item.Source, Plane, Whole (Y), Upper);
            Load (Item.Source, Plane, Whole (Y) + 1, Lower);
            for I in 0 .. Count - 1 loop
               for C in 0 .. Step - 1 loop
                  Target (Target'First + I * Step + C) := Mixed (Upper, Lower, At_Quarter (Map_X, I), Y, C);
               end loop;
            end loop;
         end;
      end if;
   end Make;

   procedure Turn
     (Item          : Videolib.Frames.Frame;
      Transposed    : Boolean;
      Back_X, Back_Y : Boolean;   --  whether the columns and the rows of the source are read backwards
      Space         : in out Workspace;
      Result        : out Videolib.Frames.Frame;
      Status        : out Status_Code)
   is
      use Videolib.Colour;
      Info    : Videolib.Frames.Frame_Info := Info_Of (Item);
      Kind    : constant Pixel_Format := Info.Layout.Format;
      Wide    : constant Positive := Info.Layout.Width;
      High    : constant Positive := Info.Layout.Height;
      Shift_X : constant Natural := (if Is_YCbCr (Kind) then Chroma_Shift_X (Kind) else 0);
      Shift_Y : constant Natural := (if Is_YCbCr (Kind) then Chroma_Shift_Y (Kind) else 0);
      Across, Down, New_X, New_Y : Siting;

      --  Where samples lie after an axis is read backwards.
      function Turned (Place : Siting; Back : Boolean; Size : Positive) return Siting is
        (if not Back or else Place = 1 then Place
         elsif Size mod 2 = 0 then 2 - Place else Place);
   begin
      Sitings (Info.Colour.Location, Across, Down);
      New_X := Turned (Across, Back_X, Wide);
      New_Y := Turned (Down, Back_Y, High);
      --  No location is on the second column: such samples are interpolated to lie on the first.
      if Transposed then
         if New_Y = 2 then
            New_Y := 0;
         end if;
      elsif New_X = 2 then
         New_X := 0;
      end if;
      declare
         Maker : constant Turn_Maker :=
           (Source     => Open (Item),
            Transposed => Transposed,
            Luma_X     => Map_Of (Back_X, Wide, 0, 0, 0),
            Luma_Y     => Map_Of (Back_Y, High, 0, 0, 0),
            Chroma_X   => (if Transposed and then Shift_X /= Shift_Y and then Has_Alpha (Kind)
                           then Doubled (Back_X, Wide, Across) else Map_Of (Back_X, Wide, Shift_X, Across, New_X)),
            Chroma_Y   => Map_Of (Back_Y, High, Shift_Y, Down, New_Y));
         Column : constant Siting := (if Transposed then New_Y else New_X);
         Line   : constant Siting := (if Transposed then New_X else New_Y);
      begin
         if Shift_X + Shift_Y > 0 then
            Info.Colour.Location :=
              (if Column = 0 then (case Line is when 0 => Top_Left_Location, when 1 => Left_Location,
                                      when 2 => Bottom_Left_Location)
               else (case Line is when 0 => Top_Location, when 1 => Center_Location, when 2 => Bottom_Location));
         end if;
         if Transposed then
            Info.Layout.Width := High;
            Info.Layout.Height := Wide;
            Info.Sample_Aspect := (Info.Sample_Aspect.Denominator, Info.Sample_Aspect.Numerator);
            Info.Interlaced := False;
            Info.Top_First := True;
            if Shift_X /= Shift_Y then
               --  There is no 4:4:0 format with alpha: turned 4:2:2 with alpha gets chroma for every sample.
               Info.Layout.Format :=
                 (if Has_Alpha (Kind) then (if Is_Deep (Kind) then YUVA444_16 else YUVA444_8)
                  else YUV_Format (Shift_Y, Shift_X, Is_Deep (Kind)));
            end if;
         elsif Info.Interlaced and then Back_Y and then High mod 2 = 0 then
            Info.Top_First := not Info.Top_First;
         end if;
         Make_Frame (Maker, Info, 2, Space, Result, Status);
      end;
   end Turn;

   procedure Rotate
     (Item   : Videolib.Frames.Frame;
      By     : Videolib.Filters.Turn;
      Space  : in out Workspace;
      Result : out Videolib.Frames.Frame;
      Status : out Status_Code) is
   begin
      Turn (Item,
            Transposed => By /= Videolib.Filters.Half,
            Back_X     => By /= Videolib.Filters.Quarter,
            Back_Y     => By /= Videolib.Filters.Three_Quarters,
            Space      => Space, Result => Result, Status => Status);
   end Rotate;

   procedure Mirror
     (Item   : Videolib.Frames.Frame;
      Axis   : Videolib.Filters.Mirror_Axis;
      Space  : in out Workspace;
      Result : out Videolib.Frames.Frame;
      Status : out Status_Code) is
   begin
      Turn (Item,
            Transposed => False,
            Back_X     => Axis = Videolib.Filters.Left_Right,
            Back_Y     => Axis = Videolib.Filters.Top_Bottom,
            Space      => Space, Result => Result, Status => Status);
   end Mirror;

   ---------------------------------------------------------------------------------------------------------------
   --  Noise.

   type Noise_Maker is new Row_Maker with record
      Before, Item : View;
      Has_Before   : Boolean := False;
      Most         : Sample := 0;
   end record;
   overriding procedure Make (Item : Noise_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row);
   overriding procedure Make (Item : Noise_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row) is
      subtype Line is Sample_Row (Target'Range);
      Step       : constant Positive := Channels (Format (Item.Item));
      Here, Near : Line;
      Sum        : Line;
      Count      : Line := [others => 1];

      --  Add the samples of a row that differ little.
      procedure Gather (Source : View; From : Integer; Is_Own : Boolean) is
      begin
         Load (Source, Plane, From, Near);
         for Side in -1 .. 1 loop
            if not (Is_Own and then Side = 0) then
               for X in Natural'Max (Line'First, Line'First - Side * Step)
                 .. Natural'Min (Line'Last, Line'Last - Side * Step)
               loop
                  if abs (Near (X + Side * Step) - Here (X)) <= Item.Most then
                     Sum (X) := Sum (X) + Near (X + Side * Step);
                     Count (X) := Count (X) + 1;
                  end if;
               end loop;
            end if;
         end loop;
      end Gather;
   begin
      Load (Item.Item, Plane, Row, Here);
      Sum := Here;
      for Y in Integer'Max (0, Row - 1) .. Integer'Min (Height (Item.Item, Plane) - 1, Row + 1) loop
         Gather (Item.Item, Y, Y = Row);
         if Item.Has_Before then
            Gather (Item.Before, Y, False);
         end if;
      end loop;
      for X in Line'Range loop
         Target (X) := (2 * Sum (X) + Count (X)) / (2 * Count (X));
      end loop;
   end Make;

   procedure Denoise
     (Before, Item : Videolib.Frames.Frame;
      Strength     : Videolib.Filters.Share;
      Space        : in out Workspace;
      Result       : out Videolib.Frames.Frame;
      Status       : out Status_Code)
   is
      Info  : constant Videolib.Frames.Frame_Info := Info_Of (Item);
      Maker : Noise_Maker;
   begin
      Maker.Item := Open (Item);
      Maker.Most := Sample (Strength) * (2 ** Info.Layout.Bit_Depth - 1) / 256;
      if not Videolib.Frames.Is_Null (Before) and then Alike (Before, Item) then
         Maker.Before := Open (Before);
         Maker.Has_Before := True;
      end if;
      Make_Frame (Maker, Info, 6, Space, Result, Status);
   end Denoise;

end Videolib.Internal.Picture_Filters;
