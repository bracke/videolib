package body Videolib.Internal.Codecs.AVC.Resampling is

   use type AVC_Layers.Transform_Kind;

   --  Rounding towards minus infinity, as an arithmetic shift does.
   function Shifted (Value : Integer_64; By : Natural) return Integer is
      Unit : constant Integer_64 := 2 ** By;
   begin
      return Integer ((Value - Value mod Unit) / Unit);
   end Shifted;

   function Log_2 (Size : Positive) return Natural is
   begin
      for L in 0 .. 30 loop
         if 2 ** L >= Size then
            return L;
         end if;
      end loop;
      return 31;
   end Log_2;

   ---------------------------------------------------------------------------------------------------------------
   --  Positions.

   function Map_Of
     (Own : AVC_Decoder; Below : View_Access; Place : Layer_Placement; Cropped : Boolean) return Layer_Map
   is
      Low        : AVC_Decoder renames Below.all;
      Double     : constant Positive := (if Own.Active.Frames_Only then 1 else 2);
      Top        : constant Integer := Place.Top * Double;
      Bottom     : constant Integer := Place.Bottom * Double;
      Own_Field  : constant Positive := (if Own.Header.Field then 2 else 1);
      Low_Field  : constant Positive := (if Low.Header.Field then 2 else 1);
      Shares     : constant Boolean := Low.Active.Frames_Only and then Own.Active.Frames_Only;
      Ref_W      : constant Positive := Low.Active.Width_MBs * 16;
      Ref_H      : constant Positive := Low.Active.Height_MBs * 16;
      Scaled_W   : constant Integer := Own.Active.Width_MBs * 16 - Place.Left - Place.Right;
      Scaled_H   : constant Integer := Own.Active.Height_MBs * 16 - Top - Bottom;
      --  c) of F.7.4.3.4: a frame below fields counts as one of them.
      Need_H     : constant Positive :=
        (if Low.Active.Frames_Only and then not Own.Active.Frames_Only then 2 * Ref_H else Ref_H);
      Result     : Layer_Map;

      function Shift_Of (Size : Positive) return Natural is
        (if Own.Active.Level <= 30 then 16 else 31 - Log_2 (Size));

      function Scale (Reference, Scaled : Positive; Shift : Natural) return Integer_64 is
        ((Integer_64 (Reference) * 2 ** Shift + Integer_64 (Scaled / 2)) / Integer_64 (Scaled));

      function Added (Reference, Scaled : Positive; Phase : Integer; Shift, Less : Natural) return Integer_64 is
        ((Integer_64 (Reference) * Integer_64 (2 + Phase) * 2 ** (Shift - Less) + Integer_64 (Scaled / 2))
         / Integer_64 (Scaled) + 2 ** (Shift - 5));
   begin
      Result.Below := Below;
      if Scaled_W < Ref_W or else Scaled_H < Need_H then
         return Result;
      end if;
      Result.Valid := True;
      Result.Top := Top;
      Result.Left := Place.Left;
      Result.Scaled_Width := Scaled_W;
      Result.Scaled_Height := Scaled_H;
      Result.Cropped := Cropped;
      Result.Same :=
        not Cropped and then Scaled_W = Ref_W and then Scaled_H = Ref_H and then Place.Left mod 16 = 0
        and then Top mod (16 * (if Own.Header.Field or else Own.Header.Adaptive then 2 else 1)) = 0
        and then Own.Header.Field = Low.Header.Field and then Own.Header.Adaptive = Low.Header.Adaptive
        and then Place.Phase_X = Place.Below_Phase_X and then Place.Phase_Y = Place.Below_Phase_Y;
      Result.Restricted :=
        Result.Same
        or else (Scaled_W in Ref_W | 2 * Ref_W
                 and then Scaled_H * Low_Field in Ref_H * Own_Field | 2 * Ref_H * Own_Field
                 and then Place.Left mod 16 = 0
                 and then Top mod (16 * Own_Field) = 0
                 and then not Own.Header.Adaptive and then not Low.Header.Adaptive
                 and then Own.Header.Field = Low.Header.Field);
      Result.Mixes := not Result.Restricted and then not Own.Header.Adaptive and then not Low.Header.Adaptive;

      --  F-1 to F-10, for whole macroblocks.
      Result.Blocks_X.Shift := Shift_Of (Ref_W);
      Result.Blocks_X.Scale := Scale (Ref_W, Scaled_W, Result.Blocks_X.Shift);
      Result.Blocks_X.Offset := Place.Left;
      Result.Blocks_Y.Shift := Shift_Of (Ref_H / Low_Field);
      Result.Blocks_Y.Scale := Scale (Ref_H / Low_Field, Scaled_H / Own_Field, Result.Blocks_Y.Shift);
      Result.Blocks_Y.Offset := Top / Own_Field;

      --  F.6.3.
      for Chroma in Boolean loop
         declare
            Size    : constant Positive := (if Chroma then 2 else 1);
            Width   : constant Positive := Ref_W / Size;
            Height  : constant Positive := Ref_H / Size;
            Wide    : constant Positive := Scaled_W / Size;
            High    : constant Positive :=
              (Scaled_H / Size) / (if Low.Active.Frames_Only and then not Own.Active.Frames_Only then 2 else 1);
            Phase   : constant Integer := (if Chroma then Place.Phase_Y - 1 else 0);
            Low_Phase : constant Integer := (if Chroma then Place.Below_Phase_Y - 1 else 0);
            Shift   : Natural := Shift_Of (Width);
            Own_Y, Low_Y : Integer;
         begin
            Result.Columns (Chroma) :=
              (Shift  => Shift,
               Scale  => Scale (Width, Wide, Shift),
               Offset => Place.Left / Size,
               Add    => Added (Width, Wide, (if Chroma then Place.Phase_X - 1 else 0), Shift, 2),
               Less   => 4 * (2 + (if Chroma then Place.Below_Phase_X - 1 else 0)));
            Shift := Shift_Of (Height);
            for Lower in Boolean loop
               Own_Y := Phase;
               Low_Y := Low_Phase;
               if not Shares then
                  if Low.Active.Frames_Only then
                     Own_Y := Phase + 4 * Boolean'Pos (Lower) + 3 - Size;
                     Low_Y := 2 * Low_Phase + 2;
                  else
                     Own_Y := Phase + 4 * Boolean'Pos (Lower);
                     Low_Y := Low_Phase + 4 * Boolean'Pos (Lower);
                  end if;
               end if;
               Result.Lines (Chroma, Lower) :=
                 (Shift  => Shift,
                  Scale  => Scale (Height, High, Shift),
                  Offset => Top / (if Shares then Size else 2 * Size),
                  Add    => Added (Height, High, Own_Y, Shift, (if Shares then 2 else 3)),
                  Less   => (if Shares then 4 else 2) * (2 + Low_Y));
            end loop;
         end;
      end loop;
      return Result;
   end Map_Of;

   --  Sixteenths of a sample of the layer below (F-61 and F-62).
   function Sixteenths (Map : Axis_Map; Position : Integer) return Integer is
     (Shifted (Integer_64 (Position - Map.Offset) * Map.Scale + Map.Add, Map.Shift - 4) - Map.Less);

   --  The upper left luma sample of a macroblock (6.4.1), in the lines of its frame or field.
   function Left_Of (Codec : AVC_Decoder; Address : Natural) return Natural is
     ((Address mod Codec.Active.Width_MBs) * 16);
   function Top_Of (Codec : AVC_Decoder; Address : Natural; Field : Boolean) return Natural is
      Row : constant Natural := Address / Codec.Active.Width_MBs;
   begin
      return
        (if Codec.Header.Field then (Row / 2) * 16
         elsif Codec.Header.Adaptive and then Field then (Row / 2) * 32 + Row mod 2
         else Row * 16);
   end Top_Of;

   function Is_Intra (Kind : Layer_Mode) return Boolean is (Kind /= Inter);

   --  The macroblock of the layer below at a luma sample of a macroblock, and the sample in that (F.6.1).
   procedure Find_Below
     (Codec   : AVC_Decoder;
      Address : Natural;
      Field   : Boolean;
      X, Y    : Natural;
      Place   : out Natural;
      In_X    : out Natural;
      In_Y    : out Natural)
   is
      Map    : Layer_Map renames Codec.Layer.Map;
      Low    : AVC_Decoder renames Map.Below.all;
      Width  : constant Positive := Low.Active.Width_MBs;
      Height : constant Positive := Low.Active.Height_MBs * 16 / (if Low.Header.Field then 2 else 1);
      At_X   : constant Integer := Left_Of (Codec, Address) + X;
      At_Y   : constant Integer :=
        Top_Of (Codec, Address, Field) + Y * (if Field and then not Codec.Header.Field then 2 else 1);

      function Along (Axis : Axis_Map; Position : Integer; Size : Positive) return Natural is
        (Integer'Max
           (0, Integer'Min
                 (Size - 1,
                  Shifted (Integer_64 (Position - Axis.Offset) * Axis.Scale + 2 ** (Axis.Shift - 1), Axis.Shift))));

      Ref_X  : constant Natural := Along (Map.Blocks_X, At_X, Width * 16);
      Ref_Y  : constant Natural := Along (Map.Blocks_Y, At_Y, Height);
      Column : constant Natural := Ref_X / 16;
   begin
      In_X := Ref_X mod 16;
      In_Y := Ref_Y mod 16;
      if Low.Header.Field then
         Place := (2 * (Ref_Y / 16) + Boolean'Pos (Low.Header.Bottom)) * Width + Column;
         return;
      end if;
      Place := (Ref_Y / 16) * Width + Column;
      if Codec.Header.Adaptive or else Low.Header.Adaptive then
         declare
            Upper     : constant Natural := (Ref_Y / 32) * 2 * Width + Column;
            Low_Field : constant Boolean := Low.Layer.Macroblocks (Place).Field;
         begin
            if Low_Field and then not Field then
               Place := (if Is_Intra (Low.Layer.Macroblocks (Upper).Kind) then Upper + Width else Upper);
               In_Y := 8 * ((Ref_Y / 16) mod 2) + 4 * ((Ref_Y mod 16) / 8);
            elsif Low_Field and then Field then
               Place := Upper + ((Address / Codec.Active.Width_MBs) mod 2) * Width;
               In_Y := (Ref_Y mod 32) / 2;
            end if;
         end;
      end if;
   end Find_Below;

   function Intra_Below (Codec : AVC_Decoder; Address : Natural; Field : Boolean) return Sample_Mask is
      Result     : Sample_Mask;
      Place      : Natural;
      In_X, In_Y : Natural;
   begin
      for Y in Result'Range (1) loop
         for X in Result'Range (2) loop
            Find_Below (Codec, Address, Field, X, Y, Place, In_X, In_Y);
            Result (Y, X) := Is_Intra (Codec.Layer.Map.Below.Layer.Macroblocks (Place).Kind);
         end loop;
      end loop;
      return Result;
   end Intra_Below;

   ---------------------------------------------------------------------------------------------------------------
   --  Motion.

   procedure Take_Motion
     (Codec   : AVC_Decoder;
      Address : Natural;
      Field   : Boolean;
      Double  : Boolean;
      Lists   : Reference_Lists;
      Result  : out Motion)
   is
      Map     : Layer_Map renames Codec.Layer.Map;
      Low     : AVC_Decoder renames Map.Below.all;
      Motions : Motion_Array renames Low.Pool (Low.Current).Motions (0).all;
      Own_Field : constant Boolean := Field or else Codec.Header.Field;

      --  A block of the layer below, or none.
      type Block_Below is record
         Place : Integer := -1;
         Block : Block_Index := 0;
      end record;
      type Block_Table is array (Natural range 0 .. 3, Natural range 0 .. 3) of Block_Below;   --  by column and row
      Parts : Block_Table;

      type Vector is record
         X, Y : Integer := 0;
      end record;
      type Vector_Table is array (Natural range 0 .. 3, Natural range 0 .. 3) of Vector;
      type Index_Table is array (Natural range 0 .. 3, Natural range 0 .. 3) of Integer;
      type Vector_Tables is array (List_Id) of Vector_Table;
      Vectors : Vector_Tables;
      Last    : constant List_Id := Boolean'Pos (Double);

      function There (X, Y : Natural) return Boolean is (Parts (X, Y).Place >= 0);

      --  Replace blocks without motion by others next to them (F-212 to F-217).
      procedure Fill_Gaps is
         Done : array (Natural range 0 .. 1, Natural range 0 .. 1) of Boolean;
         Old  : Block_Table;
      begin
         for Q in 0 .. 3 loop
            declare
               X_0 : constant Natural := 2 * (Q mod 2);
               Y_0 : constant Natural := 2 * (Q / 2);
            begin
               Done := [others => [others => False]];
               for B in 0 .. 3 loop
                  declare
                     X : constant Natural := B mod 2;
                     Y : constant Natural := B / 2;
                  begin
                     if not There (X_0 + X, Y_0 + Y) then
                        Done (X, Y) := True;
                        if not Done (1 - X, Y) and then There (X_0 + 1 - X, Y_0 + Y) then
                           Parts (X_0 + X, Y_0 + Y) := Parts (X_0 + 1 - X, Y_0 + Y);
                        elsif not Done (X, 1 - Y) and then There (X_0 + X, Y_0 + 1 - Y) then
                           Parts (X_0 + X, Y_0 + Y) := Parts (X_0 + X, Y_0 + 1 - Y);
                        elsif not Done (1 - X, 1 - Y) and then There (X_0 + 1 - X, Y_0 + 1 - Y) then
                           Parts (X_0 + X, Y_0 + Y) := Parts (X_0 + 1 - X, Y_0 + 1 - Y);
                        end if;
                     end if;
                  end;
               end loop;
            end;
         end loop;
         Done := [others => [others => False]];
         for Q in 0 .. 3 loop
            declare
               X : constant Natural := Q mod 2;
               Y : constant Natural := Q / 2;
            begin
               if not There (2 * X, 2 * Y) then
                  Done (X, Y) := True;
                  Old := Parts;
                  for B in 0 .. 3 loop
                     declare
                        S : constant Natural := B mod 2;
                        T : constant Natural := B / 2;
                     begin
                        if not Done (1 - X, Y) and then Old (2 - X, 2 * Y).Place >= 0 then
                           Parts (2 * X + S, 2 * Y + T) := Old (2 - X, 2 * Y + T);
                        elsif not Done (X, 1 - Y) and then Old (2 * X, 2 - Y).Place >= 0 then
                           Parts (2 * X + S, 2 * Y + T) := Old (2 * X + S, 2 - Y);
                        elsif not Done (1 - X, 1 - Y) and then Old (2 - X, 2 - Y).Place >= 0 then
                           Parts (2 * X + S, 2 * Y + T) := Old (2 - X, 2 - Y);
                        end if;
                     end;
                  end loop;
               end if;
            end;
         end loop;
      end Fill_Gaps;

      --  Scale a vector for the block at X, Y (F-225 to F-245).
      function Scaled (Source : Motion_Vector; From_Field : Boolean; List : List_Id; Reference, X, Y : Integer)
        return Vector
      is
         Ref_W  : constant Integer_64 := Integer_64 (Low.Active.Width_MBs * 16);
         Ref_H  : constant Integer_64 := Integer_64 (Low.Active.Height_MBs * 16);
         Wide   : constant Integer_64 := Integer_64 (Map.Scaled_Width);
         High   : constant Integer_64 := Integer_64 (Map.Scaled_Height);
         O_X, O_Y, S_X, S_Y : Integer := 0;
         V_X    : Integer;
         V_Y    : Integer := Integer (Source.Y) * (if From_Field then 2 else 1);
         Factor : constant Positive := (if Codec.Active.Frames_Only then 1 else 2);
      begin
         if Map.Cropped then
            declare
               Index : constant Natural := Integer'Min (31, (if Field and then Codec.Header.Adaptive
                                                             then Reference / 2 else Reference));
               Other : constant Slot_Count := Lists (List, Index).Index;
            begin
               if Other /= No_Picture then
                  O_X := Map.Left - Codec.Pool (Other).Placement.Left;
                  O_Y := Map.Top - Codec.Pool (Other).Placement.Top * Factor;
                  S_X := Integer (Codec.Active.Width_MBs) * 16 - Map.Left - Map.Scaled_Width
                         - Codec.Pool (Other).Placement.Right + O_X;
                  S_Y := Integer (Codec.Active.Height_MBs) * 16 - Map.Top - Map.Scaled_Height
                         - Codec.Pool (Other).Placement.Bottom * Factor + O_Y;
               end if;
            end;
         end if;
         V_X :=
           Shifted (Integer_64 (Source.X) * (((Wide + Integer_64 (S_X)) * 65_536 + Ref_W / 2) / Ref_W) + 32_768, 16);
         V_Y := Shifted (Integer_64 (V_Y) * (((High + Integer_64 (S_Y)) * 65_536 + Ref_H / 2) / Ref_H) + 32_768, 16);
         if Map.Cropped then
            declare
               At_X : constant Integer := Left_Of (Codec, Address) + 4 * X + 1;
               At_Y : constant Integer :=
                 (Top_Of (Codec, Address, Field)
                  + (4 * Y + 1) * (if Field and then not Codec.Header.Field then 2 else 1))
                 * (if Codec.Header.Field then 2 else 1);
            begin
               V_X := V_X - 4 * O_X
                 + Shifted (Integer_64 (At_X - Map.Left)
                            * ((Integer_64 (4 * S_X) * 65_536 + Wide / 2) / Wide) + 32_768, 16);
               V_Y := V_Y - 4 * O_Y
                 + Shifted (Integer_64 (At_Y - Map.Top)
                            * ((Integer_64 (4 * S_Y) * 65_536 + High / 2) / High) + 32_768, 16);
            end;
         end if;
         return (V_X, V_Y / (if Own_Field then 2 else 1));
      end Scaled;

      function Near (A, B : Vector) return Boolean is (abs (A.X - B.X) + abs (A.Y - B.Y) <= 1);

      --  Join blocks of a quarter whose vectors hardly differ (F-253 to F-263).
      procedure Join (X, Y : Natural) is
         function All_Near (X_A, Y_A, X_B, Y_B : Natural) return Boolean is
           (for all L in 0 .. Last => Near (Vectors (L) (X + X_A, Y + Y_A), Vectors (L) (X + X_B, Y + Y_B)));

         procedure Average (L : List_Id; X_A, Y_A, X_B, Y_B : Natural) is
            A : constant Vector := Vectors (L) (X + X_A, Y + Y_A);
            B : constant Vector := Vectors (L) (X + X_B, Y + Y_B);
            M : constant Vector :=
              (Shifted (Integer_64 (A.X + B.X + 1), 1), Shifted (Integer_64 (A.Y + B.Y + 1), 1));
         begin
            Vectors (L) (X + X_A, Y + Y_A) := M;
            Vectors (L) (X + X_B, Y + Y_B) := M;
         end Average;
      begin
         if All_Near (0, 0, 1, 0) and then All_Near (0, 0, 0, 1) and then All_Near (0, 0, 1, 1) then
            for L in 0 .. Last loop
               declare
                  Sum : Vector;
               begin
                  for B in 0 .. 3 loop
                     Sum.X := Sum.X + Vectors (L) (X + B mod 2, Y + B / 2).X;
                     Sum.Y := Sum.Y + Vectors (L) (X + B mod 2, Y + B / 2).Y;
                  end loop;
                  Sum := (Shifted (Integer_64 (Sum.X + 2), 2), Shifted (Integer_64 (Sum.Y + 2), 2));
                  for B in 0 .. 3 loop
                     Vectors (L) (X + B mod 2, Y + B / 2) := Sum;
                  end loop;
               end;
            end loop;
         elsif All_Near (0, 0, 1, 0) and then All_Near (0, 1, 1, 1) then
            for L in 0 .. Last loop
               Average (L, 0, 0, 1, 0);
               Average (L, 0, 1, 1, 1);
            end loop;
         elsif All_Near (0, 0, 0, 1) and then All_Near (1, 0, 1, 1) then
            for L in 0 .. Last loop
               Average (L, 0, 0, 0, 1);
               Average (L, 1, 0, 1, 1);
            end loop;
         end if;
      end Join;

      function Lesser (A, B : Integer) return Integer is
        (if A >= 0 and then B >= 0 then Integer'Min (A, B) else Integer'Max (A, B));

      function Bounded (Value : Integer) return Integer_16 is
        (Integer_16 (Integer'Max (-32_768, Integer'Min (32_767, Value))));
   begin
      Result := (Field => Field, others => <>);
      for Y in 0 .. 3 loop
         for X in 0 .. 3 loop
            declare
               Place, In_X, In_Y : Natural;
            begin
               Find_Below (Codec, Address, Field, 4 * X + 1, 4 * Y + 1, Place, In_X, In_Y);
               if not Is_Intra (Low.Layer.Macroblocks (Place).Kind) then
                  Parts (X, Y) := (Place, (In_Y / 4) * 4 + In_X / 4);
                  Result.Intra := False;
               end if;
            end;
         end loop;
      end loop;
      if Result.Intra then
         return;
      end if;
      if not Map.Restricted then
         Fill_Gaps;
      end if;

      for List in 0 .. Last loop
         declare
            Table      : Vector_Table renames Vectors (List);
            References : Index_Table := [others => [others => -1]];
            Chosen     : Integer;
         begin
            for Y in 0 .. 3 loop
               for X in 0 .. 3 loop
                  if There (X, Y) then
                     declare
                        Part : Block_Below renames Parts (X, Y);
                        M    : Motion renames Motions (Part.Place);
                        Own  : constant Integer :=
                          Integer (M.References (List, (Part.Block / 8) * 2 + (Part.Block mod 4) / 2));
                        --  In field pictures all macroblocks are field macroblocks.
                        From : constant Boolean := Low.Header.Field or else Low.Layer.Macroblocks (Part.Place).Field;
                     begin
                        if Own >= 0 then
                           References (X, Y) :=
                             Own * (if Own_Field and then not Codec.Header.Field then 2 else 1)
                             / (if From and then not Low.Header.Field then 2 else 1);
                           Table (X, Y) := Scaled (M.Vectors (List, Part.Block), From, List, References (X, Y), X, Y);
                        end if;
                     end;
                  end if;
               end loop;
            end loop;
            for Q in Quarter_Index loop
               declare
                  X_0 : constant Natural := 2 * (Q mod 2);
                  Y_0 : constant Natural := 2 * (Q / 2);
               begin
                  Chosen := References (X_0, Y_0);
                  if not Map.Restricted then
                     for B in 0 .. 3 loop
                        Chosen := Lesser (Chosen, References (X_0 + B mod 2, Y_0 + B / 2));
                     end loop;
                     for B in 0 .. 3 loop
                        declare
                           X : constant Natural := X_0 + B mod 2;
                           Y : constant Natural := Y_0 + B / 2;
                           --  The other column and row of the quarter.
                           U : constant Natural := X_0 + 1 - B mod 2;
                           V : constant Natural := Y_0 + 1 - B / 2;
                        begin
                           if References (X, Y) /= Chosen then
                              Table (X, Y) :=
                                (if References (U, Y) = Chosen then Table (U, Y)
                                 elsif References (X, V) = Chosen then Table (X, V)
                                 else Table (U, V));
                           end if;
                        end;
                     end loop;
                     if Double and then Codec.Active.Direct_8x8 then
                        declare
                           Corner : constant Vector := Table (3 * (Q mod 2), 3 * (Q / 2));
                        begin
                           for B in 0 .. 3 loop
                              Table (X_0 + B mod 2, Y_0 + B / 2) := Corner;
                           end loop;
                        end;
                     end if;
                  end if;
                  Result.References (List, Q) := Integer_8 (Integer'Min (Chosen, Reference_Index'Last));
               end;
            end loop;
         end;
      end loop;
      if not Map.Restricted then
         for Q in 0 .. 3 loop
            Join (2 * (Q mod 2), 2 * (Q / 2));
         end loop;
      end if;
      for List in 0 .. Last loop
         for B in Block_Index loop
            Result.Vectors (List, B) :=
              (Bounded (Vectors (List) (B mod 4, B / 4).X), Bounded (Vectors (List) (B mod 4, B / 4).Y));
         end loop;
      end loop;
   end Take_Motion;

   ---------------------------------------------------------------------------------------------------------------
   --  What intra samples and residuals share.

   --  Lines and columns of a prediction, with up to two lines more at each end.
   subtype Row_Index is Integer range -2 .. 17;
   type Prediction is array (Row_Index, Natural range 0 .. 15) of Integer;

   --  Which lines of the macroblock a prediction is for, in the numbers that Sixteenths takes.
   type Manner is
     (Straight,
      --  Of a bottom field between the lines of a frame.
      Between_Lines,
      --  Of a frame, each second line from a field of the layer below, the others between them.
      From_Field,
      --  Of a frame, from both fields.
      From_Both);

   function Manner_Of (Codec : AVC_Decoder; Address : Natural; Field : Boolean) return Manner is
      Low     : AVC_Decoder renames Codec.Layer.Map.Below.all;
      Is_Field : constant Boolean := Field or else Codec.Header.Field;
   begin
      return
        (if Low.Active.Frames_Only and then Is_Field
           and then (if Codec.Header.Field then Codec.Header.Bottom
                     else (Address / Codec.Active.Width_MBs) mod 2 = 1)
         then Between_Lines
         elsif (Low.Active.Frames_Only and then Codec.Active.Frames_Only) or else Is_Field then Straight
         elsif not Low.Active.Frames_Only and then not Low.Header.Field and then not Codec.Active.Frames_Only
         then From_Both
         else From_Field);
   end Manner_Of;

   --  botFieldFlag.
   function Is_Lower (Codec : AVC_Decoder; Address : Natural; Field : Boolean) return Boolean is
      Low : AVC_Decoder renames Codec.Layer.Map.Below.all;
   begin
      return
        (if Low.Active.Frames_Only then False
         elsif Codec.Header.Field then Codec.Header.Bottom
         elsif Low.Header.Field then Low.Header.Bottom
         else Field and then (Address / Codec.Active.Width_MBs) mod 2 = 1);
   end Is_Lower;

   --  Where lines and columns of a macroblock lie in the layer below.
   type Position_List is array (Integer range -2 .. 17) of Integer;
   type Positions is record
      X, Y : Position_List := [others => 0];
   end record;

   --  Of a plane whose macroblocks have Side lines: columns 0 .. Side - 1, and lines First .. Last, of which line Y is
   --  number Y * Step + Shift of the macroblock.
   function Positions_Of
     (Codec : AVC_Decoder; Address : Natural; Field, Lower : Boolean; Side : Positive; First, Last : Integer;
      Step : Positive; Shift : Natural) return Positions
   is
      Chroma : constant Boolean := Side = 8;
      Map    : Layer_Map renames Codec.Layer.Map;
      Halves : constant Boolean := not (Map.Below.Active.Frames_Only and then Codec.Active.Frames_Only);
      Left   : constant Natural := Left_Of (Codec, Address) / (16 / Side);
      Is_Field : constant Boolean := Field or else Codec.Header.Field;
      Top    : constant Natural :=
        Top_Of (Codec, Address, Field) / (16 / Side) / (if Field and then not Codec.Header.Field then 2 else 1);
      Result : Positions;
      Line   : Integer;
   begin
      for X in 0 .. Side - 1 loop
         Result.X (X) := Sixteenths (Map.Columns (Chroma), Left + X);
      end loop;
      for Y in First .. Last loop
         Line := Top + Y * Step + Shift;
         if Halves and then not Is_Field then
            Line := (Line - Line mod 2) / 2;
         end if;
         Result.Y (Y) := Sixteenths (Map.Lines (Chroma, Lower), Line);
      end loop;
      return Result;
   end Positions_Of;

   function Whole_Of (Value : Integer) return Integer is ((Value - Value mod 16) / 16);

   --  A line of the layer below as a line of its frame. Lines are counted in a field where that is meant.
   function Frame_Line (Low : AVC_Decoder; Line : Integer; Side : Positive; Lower : Boolean) return Natural is
      Height : constant Positive := Low.Active.Height_MBs * Side;
   begin
      if Low.Active.Frames_Only then
         return Integer'Max (0, Integer'Min (Height - 1, Line));
      else
         return 2 * Integer'Max (0, Integer'Min (Height / 2 - 1, Line))
           + Boolean'Pos (if Low.Header.Field then Low.Header.Bottom else Lower);
      end if;
   end Frame_Line;

   --  The macroblock of the layer below that has a line of its frame, and the line in that.
   procedure Locate_Line
     (Low : AVC_Decoder; Line, Column : Natural; Side : Positive; Place : out Natural; Inside : out Natural)
   is
      Width : constant Positive := Low.Active.Width_MBs;
   begin
      if Low.Header.Field then
         Place := (2 * ((Line / 2) / Side) + Line mod 2) * Width + Column;
         Inside := (Line / 2) mod Side;
      else
         Place := (Line / Side) * Width + Column;
         Inside := Line mod Side;
         if Low.Header.Adaptive and then Low.Layer.Macroblocks (Place).Field then
            Place := (2 * (Line / (2 * Side)) + Line mod 2) * Width + Column;
            Inside := (Line mod (2 * Side)) / 2;
         end if;
      end if;
   end Locate_Line;

   --  The first sample of a macroblock in the lines of its picture, and the way from a line to the next.
   function Start_Of
     (Codec : AVC_Decoder; Address : Natural; Field : Boolean; Side, Stride : Positive) return Natural
   is
      Row : constant Natural := Address / Codec.Active.Width_MBs;
   begin
      return
        (if Codec.Header.Field or else Field then ((Row / 2) * 2 * Side + Row mod 2) * Stride else Row * Side * Stride)
        + (Address mod Codec.Active.Width_MBs) * Side;
   end Start_Of;

   ---------------------------------------------------------------------------------------------------------------
   --  Intra samples.

   type Filter_Taps is array (Natural range 0 .. 15, Natural range 0 .. 3) of Integer;
   Taps : constant Filter_Taps :=
     [[0, 32, 0, 0], [-1, 32, 2, -1], [-2, 31, 4, -1], [-3, 30, 6, -1], [-3, 28, 8, -1], [-4, 26, 11, -1],
      [-4, 24, 14, -2], [-3, 22, 16, -3], [-3, 19, 19, -3], [-3, 16, 22, -3], [-2, 14, 24, -4], [-1, 11, 26, -4],
      [-1, 8, 28, -3], [-1, 6, 30, -3], [-1, 4, 31, -2], [-1, 2, 32, -1]];

   subtype Clipped is Integer range 0 .. 255;
   function Clip (Value : Integer) return Clipped is (Integer'Max (0, Integer'Min (255, Value)));
   function Halved (Value : Integer; By : Positive) return Integer is ((Value - Value mod By) / By);

   --  Samples of the layer below, from Start on (F.8.6.2.2).
   subtype Window_Index is Natural range 0 .. 95;
   type Sample_Window is array (Window_Index, Window_Index) of Integer;   --  by line and column
   type Flag_Window is array (Window_Index, Window_Index) of Boolean;

   procedure Predict_Intra
     (Codec       : AVC_Decoder;
      Address     : Natural;
      Field       : Boolean;
      Lower       : Boolean;
      Constrained : Boolean;
      P           : Plane_Index;
      First, Last : Integer;
      Step        : Positive;
      Shift       : Natural;
      Result      : in out Prediction)
   is
      Low    : AVC_Decoder renames Codec.Layer.Map.Below.all;
      Side   : constant Positive := (if P = 0 then 16 else 8);
      Spots  : constant Positions := Positions_Of (Codec, Address, Field, Lower, Side, First, Last, Step, Shift);
      --  Those of the first and last line of the macroblock itself, which the window depends on.
      Ends   : constant Positions := Positions_Of (Codec, Address, Field, Lower, Side, 0, 1, Side - 1, 0);
      X_Min  : constant Integer := Ends.X (0);
      X_Max  : constant Integer := Ends.X (Side - 1);
      Y_Min  : constant Integer := Ends.Y (0);
      Y_Max  : constant Integer := Ends.Y (1);
      Half   : constant Positive := Side / 2;
      X_0    : constant Integer := Halved (X_Min - 64, 16 * Side) * Side - Half;
      Y_0    : constant Integer := Halved (Y_Min - 64, 16 * Side) * Side - Half;
      Wide   : constant Integer := Halved (X_Max + 79, 16 * Side) * Side + 3 * Half - X_0;
      High   : constant Integer := Halved (Y_Max + 79, 16 * Side) * Side + 3 * Half - Y_0;
      Before : constant Natural := (if P = 0 then 1 else 0);
      Behind : constant Positive := (if P = 0 then 2 else 1);
      --  What the filter needs of the window.
      Left   : constant Window_Index := Whole_Of (Spots.X (0)) - X_0 - Before;
      Right  : constant Window_Index := Whole_Of (Spots.X (Side - 1)) - X_0 + Behind;
      Top    : constant Window_Index := Whole_Of (Spots.Y (First)) - Y_0 - Before;
      Bottom : constant Window_Index := Whole_Of (Spots.Y (Last)) - Y_0 + Behind;
      Width  : constant Positive := Low.Active.Width_MBs * Side;
      Source : Plane renames Low.Pool (Low.Current).Planes (P);
      Slice  : Natural := 0;
      Window : Sample_Window;
      There  : Flag_Window;
      Whole  : Boolean := True;

      function Column (X : Integer) return Natural is (Integer'Max (0, Integer'Min (Width - 1, X + X_0)));
      function Line (Y : Integer) return Natural is (Frame_Line (Low, Y + Y_0, Side, Lower));

      function Usable (Kind : Layer_Mode; Number : Natural) return Boolean is
        (Is_Intra (Kind) and then (not Constrained or else (Slice > 0 and then Number = Slice)));

      procedure Load (X_From, X_To, Y_From, Y_To : Window_Index) is
         Place, Inside : Natural;
         Row           : Natural;
         Known         : Integer;
      begin
         for Y in Y_From .. Y_To loop
            Row := Line (Y);
            Known := -1;
            for X in X_From .. X_To loop
               if Column (X) / Side /= Known then
                  Known := Column (X) / Side;
                  Locate_Line (Low, Row, Known, Side, Place, Inside);
               end if;
               There (Y, X) := Usable (Low.Layer.Macroblocks (Place).Kind, Low.Layer.Macroblocks (Place).Slice);
               Window (Y, X) := (if There (Y, X) then Integer (Source.Data (Row * Source.Stride + Column (X))) else 0);
               Whole := Whole and then There (Y, X);
            end loop;
         end loop;
      end Load;

      --  The slice whose macroblocks count when intra resampling is constrained.
      procedure Find_Slice is
         Place, Inside : Natural;
      begin
         for Y in Halved (Y_Min, 16) - Y_0 + 1 .. Halved (Y_Max + 15, 16) - Y_0 - 1 loop
            for X in Halved (X_Min, 16) - X_0 + 1 .. Halved (X_Max + 15, 16) - X_0 - 1 loop
               Locate_Line (Low, Line (Y), Column (X) / Side, Side, Place, Inside);
               if Is_Intra (Low.Layer.Macroblocks (Place).Kind) then
                  Slice := Low.Layer.Macroblocks (Place).Slice;
                  return;
               end if;
            end loop;
         end loop;
      end Find_Slice;

      --  F.8.6.2.2.2 for one sample.
      procedure Fill (X, Y : Window_Index) is
         R_X  : constant Natural := (X + X_0) mod Side;
         R_Y  : constant Natural := (Y + Y_0) mod Side;
         D_X  : constant Integer := (if R_X >= Half then R_X - Side else R_X + 1);
         D_Y  : Integer := (if R_Y >= Half then R_Y - Side else R_Y + 1);
         A_Y  : constant Integer := D_Y - (Half + 1) * (if D_Y > 0 then 1 else -1);
         Beside, Above, Corner, Other, Far : Boolean;
         Sign : Integer;
      begin
         Beside := There (Y, X - D_X);
         Above := There (Y - D_Y, X);
         Corner := There (Y - D_Y, X - D_X);
         Other := There (Y - A_Y, X);
         Far := There (Y - A_Y, X - D_X);
         if (not Above and then Other and then Beside)
           or else (not Beside and then not Above and then not Corner and then (Other or else Far))
           or else (abs A_Y < abs D_Y
                    and then ((Above and then Other)
                              or else ((Above or else Corner) and then (Other or else Far) and then not Beside)))
         then
            D_Y := A_Y;
            Above := Other;
            Corner := Far;
         end if;
         if Beside and then Above then
            declare
               S_X  : constant Integer := (if D_X > 0 then 1 else -1);
               S_Y  : constant Integer := (if D_Y > 0 then 1 else -1);
               Edge : constant Integer :=
                 (if Corner then Window (Y - D_Y, X - D_X)
                  else (Window (Y - D_Y + S_Y, X - D_X) + Window (Y - D_Y, X - D_X + S_X) + 1) / 2);

               function Value (Line, Column : Window_Index) return Integer is
                 (if Line = Y - D_Y and then Column = X - D_X then Edge else Window (Line, Column));
               C : Window_Index;
            begin
               Sign := S_X * S_Y;
               if abs D_X > abs D_Y then
                  C := X - Sign * D_Y;
                  Window (Y, X) :=
                    (Value (Y - D_Y, C - 1) + 2 * Value (Y - D_Y, C) + Value (Y - D_Y, C + 1) + 2) / 4;
               elsif abs D_X < abs D_Y then
                  C := Y - Sign * D_X;
                  Window (Y, X) :=
                    (Value (C - 1, X - D_X) + 2 * Value (C, X - D_X) + Value (C + 1, X - D_X) + 2) / 4;
               else
                  Window (Y, X) :=
                    (Value (Y - D_Y, X - D_X + S_X) + 2 * Edge + Value (Y - D_Y + S_Y, X - D_X) + 2) / 4;
               end if;
            end;
         elsif Beside then
            Window (Y, X) := Window (Y, X - D_X);
         elsif Above then
            Window (Y, X) := Window (Y - D_Y, X);
         elsif Corner then
            Window (Y, X) := Window (Y - D_Y, X - D_X);
         end if;
      end Fill;

      type Line_Buffer is array (Window_Index) of Integer;
      Buffer : Line_Buffer;
      At_X, At_Y, Phase : Natural;
   begin
      if Constrained then
         Find_Slice;
      end if;
      Load (Left, Right, Top, Bottom);
      if not Whole then
         Load (0, Wide - 1, 0, High - 1);
         for Y in Integer'Max (Top, Half) .. Integer'Min (Bottom, High - Half - 1) loop
            for X in Integer'Max (Left, Half) .. Integer'Min (Right, Wide - Half - 1) loop
               if not There (Y, X) then
                  Fill (X, Y);
               end if;
            end loop;
         end loop;
      end if;
      for Y in First .. Last loop
         At_Y := Whole_Of (Spots.Y (Y)) - Y_0;
         Phase := Spots.Y (Y) mod 16;
         for X in Left .. Right loop
            Buffer (X) :=
              (if P = 0
               then Taps (Phase, 0) * Window (At_Y - 1, X) + Taps (Phase, 1) * Window (At_Y, X)
                    + Taps (Phase, 2) * Window (At_Y + 1, X) + Taps (Phase, 3) * Window (At_Y + 2, X)
               else (16 - Phase) * Window (At_Y, X) + Phase * Window (At_Y + 1, X));
         end loop;
         for X in 0 .. Side - 1 loop
            At_X := Whole_Of (Spots.X (X)) - X_0;
            Phase := Spots.X (X) mod 16;
            Result (Y, X) :=
              (if P = 0
               then Clip (Halved (Taps (Phase, 0) * Buffer (At_X - 1) + Taps (Phase, 1) * Buffer (At_X)
                                  + Taps (Phase, 2) * Buffer (At_X + 1) + Taps (Phase, 3) * Buffer (At_X + 2)
                                  + 512, 1024))
               else ((16 - Phase) * Buffer (At_X) + Phase * Buffer (At_X + 1) + 128) / 256);
         end loop;
      end loop;
   end Predict_Intra;

   procedure Take_Intra (Codec : in out AVC_Decoder; Address : Natural; Field : Boolean; Constrained : Boolean) is
      Kind  : constant Manner := Manner_Of (Codec, Address, Field);
      Lower : constant Boolean := Is_Lower (Codec, Address, Field);
      Wide  : constant Boolean := Field or else Codec.Header.Field;
   begin
      for P in Plane_Index loop
         declare
            Side   : constant Positive := (if P = 0 then 16 else 8);
            Border : constant Positive := (if P = 0 then 2 else 1);
            Target : Plane renames Codec.Pool (Codec.Current).Planes (P);
            Start  : constant Natural := Start_Of (Codec, Address, Field, Side, Target.Stride);
            Step   : constant Positive := Target.Stride * (if Wide then 2 else 1);
            Main, Second : Prediction;

            --  A line between line Y and the next one.
            function Between (X : Natural; Y : Integer) return Clipped is
              (if P = 0
               then Clip (Halved (19 * (Main (Y, X) + Main (Y + 1, X)) - 3 * (Main (Y - 1, X) + Main (Y + 2, X)) + 16,
                                  32))
               else (Main (Y, X) + Main (Y + 1, X) + 1) / 2);

            procedure Put (X, Y : Natural; Value : Clipped) is
            begin
               Target.Data (Start + Y * Step + X) := Unsigned_8 (Value);
            end Put;
         begin
            case Kind is
               when Straight =>
                  Predict_Intra (Codec, Address, Field, Lower, Constrained, P, 0, Side - 1, 1, 0, Main);
                  for Y in 0 .. Side - 1 loop
                     for X in 0 .. Side - 1 loop
                        Put (X, Y, Main (Y, X));
                     end loop;
                  end loop;
               when Between_Lines =>
                  Predict_Intra
                    (Codec, Address, Field, Lower, Constrained, P, -Border, Side + Border - 1, 1, 0, Main);
                  --  The bottom field lies half a line below the top field: F-310 with botFieldFlag 0.
                  for Y in 0 .. Side - 1 loop
                     for X in 0 .. Side - 1 loop
                        Put (X, Y, Between (X, Y));
                     end loop;
                  end loop;
               when From_Field =>
                  Predict_Intra
                    (Codec, Address, Field, Lower, Constrained, P, -Border, Side / 2 + Border - 1, 2,
                     Boolean'Pos (Lower), Main);
                  for Y in 0 .. Side - 1 loop
                     for X in 0 .. Side - 1 loop
                        Put (X, Y, (if Y mod 2 = Boolean'Pos (Lower) then Main (Y / 2, X)
                                    else Between (X, Y / 2 - Boolean'Pos (Lower))));
                     end loop;
                  end loop;
               when From_Both =>
                  Predict_Intra (Codec, Address, Field, False, Constrained, P, 0, Side / 2 - 1, 2, 0, Main);
                  Predict_Intra (Codec, Address, Field, True, Constrained, P, 0, Side / 2 - 1, 2, 1, Second);
                  for Y in 0 .. Side - 1 loop
                     for X in 0 .. Side - 1 loop
                        Put (X, Y, (if Y mod 2 = 0 then Main (Y / 2, X) else Second (Y / 2, X)));
                     end loop;
                  end loop;
            end case;
         end;
      end loop;
   end Take_Intra;

   ---------------------------------------------------------------------------------------------------------------
   --  Residuals.

   procedure Predict_Residual
     (Codec       : AVC_Decoder;
      Address     : Natural;
      Field       : Boolean;
      Lower       : Boolean;
      P           : Plane_Index;
      First, Last : Integer;
      Step        : Positive;
      Shift       : Natural;
      Result      : in out Prediction)
   is
      Low    : AVC_Decoder renames Codec.Layer.Map.Below.all;
      Side   : constant Positive := (if P = 0 then 16 else 8);
      Spots  : constant Positions := Positions_Of (Codec, Address, Field, Lower, Side, First, Last, Step, Shift);
      Stride : constant Positive := Low.Pool (Low.Current).Planes (P).Stride;
      Width  : constant Positive := Low.Active.Width_MBs * Side;
      Source : Residual_Array renames Low.Layer.Residuals (P).all;

      --  Two columns of a line, and the transform blocks they belong to (F-334 and F-335).
      type Pair is array (Natural range 0 .. 1) of Integer;
      type Column_Pairs is array (Natural range 0 .. 15) of Pair;
      type Line_Pairs is array (Natural range 0 .. 1) of Column_Pairs;
      Values, Blocks : Line_Pairs := [others => [others => [others => 0]]];
      Loaded : array (Natural range 0 .. 1) of Integer := [others => Integer'First];

      procedure Load (Which : Natural; Line : Integer) is
         Row    : constant Natural := Frame_Line (Low, Line, Side, Lower);
         Known  : Integer := -1;
         Place  : Natural := 0;
         Inside : Natural := 0;
         Column : Natural;
      begin
         if Loaded (Which) = Line then
            return;
         end if;
         Loaded (Which) := Line;
         for X in 0 .. Side - 1 loop
            for N in 0 .. 1 loop
               Column := Integer'Max (0, Integer'Min (Width - 1, Whole_Of (Spots.X (X)) + N));
               if Column / Side /= Known then
                  Known := Column / Side;
                  Locate_Line (Low, Row, Known, Side, Place, Inside);
               end if;
               Values (Which) (X) (N) := Integer (Source (Row * Stride + Column));
               Blocks (Which) (X) (N) :=
                 (if P = 0 and then Low.Layer.Macroblocks (Place).Transform = AVC_Layers.Of_8x8
                  then 1 + 2 * (4 * Place + 2 * (Inside / 8) + (Column mod Side) / 8)
                  else 2 * (16 * Place + 4 * (Inside / 4) + (Column mod Side) / 4));
            end loop;
         end loop;
      end Load;

      Line    : Integer;
      Phase_X : Natural;
      Phase_Y : Natural;
      Near    : Natural;
      Sums    : Pair;
   begin
      for Y in First .. Last loop
         Line := Whole_Of (Spots.Y (Y));
         Phase_Y := Spots.Y (Y) mod 16;
         if Loaded (1) = Line then
            Loaded (0) := Line;
            Values (0) := Values (1);
            Blocks (0) := Blocks (1);
         end if;
         Load (0, Line);
         Load (1, Line + 1);
         for X in 0 .. Side - 1 loop
            Phase_X := Spots.X (X) mod 16;
            Near := Phase_X / 8;
            for D in 0 .. 1 loop
               Sums (D) :=
                 (if Blocks (D) (X) (0) = Blocks (D) (X) (1)
                  then (16 - Phase_X) * Values (D) (X) (0) + Phase_X * Values (D) (X) (1)
                  else 16 * Values (D) (X) (Near));
            end loop;
            Result (Y, X) :=
              (if Blocks (0) (X) (Near) = Blocks (1) (X) (Near)
               then Halved ((16 - Phase_Y) * Sums (0) + Phase_Y * Sums (1) + 128, 256)
               else Halved (Sums (Phase_Y / 8) + 8, 16));
         end loop;
      end loop;
   end Predict_Residual;

   procedure Take_Residual (Codec : in out AVC_Decoder; Address : Natural; Field : Boolean) is
      Kind  : constant Manner := Manner_Of (Codec, Address, Field);
      Lower : constant Boolean := Is_Lower (Codec, Address, Field);
      Wide  : constant Boolean := Field or else Codec.Header.Field;
   begin
      for P in Plane_Index loop
         declare
            Side   : constant Positive := (if P = 0 then 16 else 8);
            Stride : constant Positive := Codec.Pool (Codec.Current).Planes (P).Stride;
            Start  : constant Natural := Start_Of (Codec, Address, Field, Side, Stride);
            Step   : constant Positive := Stride * (if Wide then 2 else 1);
            Main, Second : Prediction;

            function Between (X : Natural; Y : Integer) return Integer is
              (Halved (Main (Y, X) + Main (Y + 1, X) + 1, 2));

            procedure Put (X, Y : Natural; Value : Integer) is
            begin
               Codec.Layer.Residuals (P) (Start + Y * Step + X) := Integer_16 (Value);
            end Put;
         begin
            case Kind is
               when Straight =>
                  Predict_Residual (Codec, Address, Field, Lower, P, 0, Side - 1, 1, 0, Main);
                  for Y in 0 .. Side - 1 loop
                     for X in 0 .. Side - 1 loop
                        Put (X, Y, Main (Y, X));
                     end loop;
                  end loop;
               when Between_Lines =>
                  Predict_Residual (Codec, Address, Field, Lower, P, -1, Side, 1, 0, Main);
                  for Y in 0 .. Side - 1 loop
                     for X in 0 .. Side - 1 loop
                        Put (X, Y, Between (X, Y));
                     end loop;
                  end loop;
               when From_Field =>
                  Predict_Residual
                    (Codec, Address, Field, Lower, P, -1, Side / 2, 2, Boolean'Pos (Lower), Main);
                  for Y in 0 .. Side - 1 loop
                     for X in 0 .. Side - 1 loop
                        Put (X, Y, (if Y mod 2 = Boolean'Pos (Lower) then Main (Y / 2, X)
                                    else Between (X, Y / 2 - Boolean'Pos (Lower))));
                     end loop;
                  end loop;
               when From_Both =>
                  Predict_Residual (Codec, Address, Field, False, P, 0, Side / 2 - 1, 2, 0, Main);
                  Predict_Residual (Codec, Address, Field, True, P, 0, Side / 2 - 1, 2, 1, Second);
                  for Y in 0 .. Side - 1 loop
                     for X in 0 .. Side - 1 loop
                        Put (X, Y, (if Y mod 2 = 0 then Main (Y / 2, X) else Second (Y / 2, X)));
                     end loop;
                  end loop;
            end case;
         end;
      end loop;
   end Take_Residual;

end Videolib.Internal.Codecs.AVC.Resampling;
