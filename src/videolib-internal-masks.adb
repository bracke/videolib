with Ada.Containers.Generic_Array_Sort;
with Ada.Numerics.Elementary_Functions;
with Ada.Unchecked_Deallocation;

package body Videolib.Internal.Masks is

   use Ada.Numerics.Elementary_Functions;
   use type Byte;

   function Kept (Value : Float) return Float is
     (if not Value'Valid then 0.0 else Float'Max (-Far, Float'Min (Far, Value)));

   function Kept (Place : Point) return Point is (Kept (Place.X), Kept (Place.Y));

   procedure Put (Item : in out Outline; Place : Point) is
   begin
      if Natural (Item.Length) < Max_Points then
         Item.Append (Vertex'(Place => Place, others => <>));
      end if;
   end Put;

   procedure Close (Item : in out Outline; By : in out Pen) is
   begin
      if By.Open and then not Item.Is_Empty then
         Item.Reference (Item.Last_Index).Last := True;
      end if;
      By.Open := False;
   end Close;

   procedure Move (Item : in out Outline; By : in out Pen; To : Point) is
   begin
      Close (Item, By);
      By.Now := Kept (To);
      By.First := By.Now;
   end Move;

   procedure Draw_Line (Item : in out Outline; By : in out Pen; To : Point) is
   begin
      if not By.Open then
         By.Open := True;
         Put (Item, By.Now);
      end if;
      By.Now := Kept (To);
      Put (Item, By.Now);
   end Draw_Line;

   procedure Draw_Curve (Item : in out Outline; By : in out Pen; Control_1, Control_2, To : Point) is
      P : constant array (0 .. 3) of Point := [By.Now, Kept (Control_1), Kept (Control_2), Kept (To)];
      --  How far a curve is from its chords goes with its second differences.
      Bend  : constant Float :=
        By.Zoom * (abs (P (0).X - 2.0 * P (1).X + P (2).X) + abs (P (0).Y - 2.0 * P (1).Y + P (2).Y)
                   + abs (P (1).X - 2.0 * P (2).X + P (3).X) + abs (P (1).Y - 2.0 * P (2).Y + P (3).Y));
      Count : constant Positive := Integer (Float'Min (64.0, 1.0 + Sqrt (Bend * 2.0)));
      T, U  : Float;
   begin
      for I in 1 .. Count loop
         T := Float (I) / Float (Count);
         U := 1.0 - T;
         Draw_Line (Item, By,
               (U * U * U * P (0).X + 3.0 * U * U * T * P (1).X + 3.0 * U * T * T * P (2).X + T * T * T * P (3).X,
                U * U * U * P (0).Y + 3.0 * U * U * T * P (1).Y + 3.0 * U * T * T * P (2).Y + T * T * T * P (3).Y));
      end loop;
   end Draw_Curve;

   procedure Draw_Curve (Item : in out Outline; By : in out Pen; Control, To : Point) is
      From : constant Point := By.Now;
   begin
      Draw_Curve (Item, By,
             (From.X + 2.0 / 3.0 * (Control.X - From.X), From.Y + 2.0 / 3.0 * (Control.Y - From.Y)),
             (To.X + 2.0 / 3.0 * (Control.X - To.X), To.Y + 2.0 / 3.0 * (Control.Y - To.Y)), To);
   end Draw_Curve;

   procedure End_Group (Item : in out Outline) is
   begin
      if not Item.Is_Empty then
         Item.Reference (Item.Last_Index).Group := True;
      end if;
   end End_Group;

   procedure Add_Box (Item : in out Outline; Left, Top, Right, Bottom : Float) is
   begin
      Put (Item, Kept (Point'(Left, Top)));
      Put (Item, Kept (Point'(Right, Top)));
      Put (Item, Kept (Point'(Right, Bottom)));
      Put (Item, Kept (Point'(Left, Bottom)));
      if not Item.Is_Empty then
         Item.Reference (Item.Last_Index).Last := True;
      end if;
   end Add_Box;

   procedure Add_Stroke (Item : in out Outline; Source : Outline; Wide, High : Float) is
      Rx    : constant Float := Float'Max (0.001, Float'Min (Wide, 10_000.0));
      Ry    : constant Float := Float'Max (0.001, Float'Min (High, 10_000.0));
      Sides : constant Positive := Integer (Float'Max (6.0, Float'Min (48.0, 6.0 * Sqrt (Float'Max (Rx, Ry)))));
      First : Positive := 1;

      --  In units of the half axes the stroke is a circle of radius 1.
      function At_Unit (X, Y : Float) return Point is (X * Rx, Y * Ry);

      procedure Dot (Centre : Point) is
      begin
         for I in 0 .. Sides - 1 loop
            declare
               Angle : constant Float := Float (I) * 2.0 * Ada.Numerics.Pi / Float (Sides);
               D     : constant Point := At_Unit (Cos (Angle), Sin (Angle));
            begin
               Put (Item, (Centre.X + D.X, Centre.Y + D.Y));
            end;
         end loop;
         Item.Reference (Item.Last_Index).Last := True;
      end Dot;

      --  The gap on the outside of a turn, as a part of a circle.
      procedure Join (Centre, Before, After : Point) is
         Turn  : constant Float := Before.X * After.Y - Before.Y * After.X;
         Same  : constant Float := Before.X * After.X + Before.Y * After.Y;
         Side  : constant Float := (if Turn > 0.0 then -1.0 else 1.0);
         Angle : Float;
         Steps : Positive;
         D     : Point;
      begin
         if Same > 0.0 and then abs Turn < 0.001 then
            return;
         end if;
         Angle := Arctan (Turn, Same);
         Steps := 1 + Integer (Float'Floor (abs Angle * Float (Sides) / (2.0 * Ada.Numerics.Pi)));
         Put (Item, Centre);
         --  In the same sense as the other pieces.
         for I in 0 .. Steps loop
            declare
               Part : constant Float := Float (if Side < 0.0 then I else Steps - I) / Float (Steps) * Angle;
               X    : constant Float := Before.X * Cos (Part) - Before.Y * Sin (Part);
               Y    : constant Float := Before.X * Sin (Part) + Before.Y * Cos (Part);
            begin
               D := At_Unit (-Side * Y, Side * X);
               Put (Item, (Centre.X + D.X, Centre.Y + D.Y));
            end;
         end loop;
         Item.Reference (Item.Last_Index).Last := True;
      end Join;

      --  The direction between two points in those units; False when they are one.
      procedure Get_Way (From, To : Point; Way : out Point; Known : out Boolean) is
         X : constant Float := (To.X - From.X) / Rx;
         Y : constant Float := (To.Y - From.Y) / Ry;
         L : constant Float := Sqrt (X * X + Y * Y);
      begin
         Known := L > 1.0E-4;
         Way := (if Known then (X / L, Y / L) else (0.0, 0.0));
      end Get_Way;

      procedure Contour (From, To : Positive) is
         Start     : Point := Source (To).Place;
         Way, Last : Point := (0.0, 0.0);
         Known     : Boolean;
         Moved     : Boolean := False;
      begin
         --  The way into the first point.
         for I in reverse From .. To loop
            Get_Way (Source (I).Place, Source (From).Place, Last, Known);
            exit when Known;
         end loop;
         Start := Source (From).Place;
         for I in From .. To loop
            declare
               Stop : constant Point := Source (if I = To then From else I + 1).Place;
               N    : Point;
            begin
               Get_Way (Start, Stop, Way, Known);
               if Known then
                  Moved := True;
                  Join (Start, Last, Way);
                  N := At_Unit (-Way.Y, Way.X);
                  --  In the same sense as the dots.
                  Put (Item, (Start.X - N.X, Start.Y - N.Y));
                  Put (Item, (Stop.X - N.X, Stop.Y - N.Y));
                  Put (Item, (Stop.X + N.X, Stop.Y + N.Y));
                  Put (Item, (Start.X + N.X, Start.Y + N.Y));
                  Item.Reference (Item.Last_Index).Last := True;
                  Last := Way;
                  Start := Stop;
               end if;
            end;
         end loop;
         if not Moved then
            Dot (Start);
         end if;
      end Contour;
   begin
      for I in 1 .. Natural (Source.Length) loop
         if Source (I).Last then
            exit when Natural (Item.Length) > Max_Points - 1_000;
            Contour (First, I);
            First := I + 1;
            if Source (I).Group then
               End_Group (Item);
            end if;
         end if;
      end loop;
   end Add_Stroke;

   procedure Get_Extent (Item : Outline; Low, High : out Point; Found : out Boolean) is
   begin
      Low := (Far, Far);
      High := (-Far, -Far);
      Found := not Item.Is_Empty;
      for V of Item loop
         Low := (Float'Min (Low.X, V.Place.X), Float'Min (Low.Y, V.Place.Y));
         High := (Float'Max (High.X, V.Place.X), Float'Max (High.Y, V.Place.Y));
      end loop;
   end Get_Extent;

   ------------------------------------------------------------------------------------------------------------

   procedure Release is new Ada.Unchecked_Deallocation (Coverage, Coverage_Access);

   procedure Free (Item : in out Mask) is
   begin
      Release (Item.Data);
      Item.Wide := 0;
      Item.High := 0;
   end Free;

   overriding procedure Finalize (Item : in out Mask) is
   begin
      Release (Item.Data);
   end Finalize;

   procedure Open (Item : in out Mask; Left, Top, Right, Bottom : Integer) is
   begin
      Free (Item);
      Item.Left := Left;
      Item.Top := Top;
      Item.Wide := Right - Left;
      Item.High := Bottom - Top;
      Item.Data := new Coverage'(0 .. Item.Wide * Item.High - 1 => 0);
   end Open;

   --  Rows of samples in a pixel; across, coverage is exact.
   Rows : constant := 8;

   type Edge is record
      --  The rows of samples it crosses, and its place at the first and step to the next.
      First, Last : Integer;
      X, Step     : Float;
      Turn        : Integer range -1 .. 1;
      Next        : Natural := 0;
   end record;

   type Edge_List is array (Positive range <>) of Edge;
   type Edge_Access is access Edge_List;
   procedure Release is new Ada.Unchecked_Deallocation (Edge_List, Edge_Access);

   type Index_List is array (Integer range <>) of Natural;
   type Index_Access is access Index_List;
   procedure Release is new Ada.Unchecked_Deallocation (Index_List, Index_Access);

   type Row_Edges is array (Positive range <>) of Natural;
   type Row_Access is access Row_Edges;
   procedure Release is new Ada.Unchecked_Deallocation (Row_Edges, Row_Access);

   type Row_Sums is array (Natural range <>) of Float;

   function Effort (Source : Outline; Top, Bottom : Integer) return Long_Long_Integer is
      Limit_Low  : constant Float := Float (Top);
      Limit_High : constant Float := Float (Bottom);
      Before     : Float := 0.0;
      Now        : Float;
      Low        : Float := Limit_High;
      High       : Float := Limit_Low;
      Sum        : Long_Float := 0.0;
      Total      : Long_Long_Integer := 0;
   begin
      for I in 1 .. Source.Last_Index loop
         Now := Float'Max (Limit_Low, Float'Min (Limit_High, Source (I).Place.Y));
         Low := Float'Min (Low, Now);
         High := Float'Max (High, Now);
         if I > 1 then
            Sum := Sum + Long_Float (abs (Now - Before));
         end if;
         Before := Now;
         if Source (I).Group or else I = Source.Last_Index then
            --  Rows with many lines may have to be sorted anew.
            Total := Total
              + Long_Long_Integer (Sum) * Rows * (if Sum > 100.0 * Long_Float (High - Low + 1.0) then 60 else 2);
            Low := Limit_High;
            High := Limit_Low;
            Sum := 0.0;
         end if;
      end loop;
      return Total;
   end Effort;

   --  Add the shape of the points First to Final to a mask, within its rectangle and a window.
   procedure Fill_Part
     (Item                     : in out Mask;
      Source                   : Outline;
      First, Final             : Positive;
      Left, Top, Right, Bottom : Integer)
   is
      Low       : Point := (Far, Far);
      High      : Point := (-Far, -Far);
      X0, X1, Y0, Y1 : Integer;
      Edges     : Edge_Access;
      Count     : Natural := 0;
      Starts    : Index_Access;
      --  The edges that a row crosses.
      Crossings : Row_Access;

      function Before (Left, Right : Natural) return Boolean is (Edges (Left).X < Edges (Right).X);
      procedure Sort is new Ada.Containers.Generic_Array_Sort (Positive, Natural, Row_Edges, Before);

      procedure Add_Edge (From, To : Point) is
         Down : constant Boolean := To.Y > From.Y;
         A    : constant Point := (if Down then From else To);
         B    : constant Point := (if Down then To else From);
         --  Samples are in the middle of their rows.
         First : constant Integer :=
           Integer'Max (Y0 * Rows, Integer (Float'Ceiling (A.Y * Float (Rows) - 0.5)));
         Last  : constant Integer :=
           Integer'Min (Y1 * Rows, Integer (Float'Ceiling (B.Y * Float (Rows) - 0.5))) - 1;
         Slope : Float;
      begin
         if Last >= First then
            Slope := (B.X - A.X) / (B.Y - A.Y);
            Count := Count + 1;
            Edges (Count) :=
              (First => First,
               Last  => Last,
               X     => A.X + ((Float (First) + 0.5) / Float (Rows) - A.Y) * Slope,
               Step  => Slope / Float (Rows),
               Turn  => (if Down then 1 else -1),
               Next  => Starts (First));
            Starts (First) := Count;
         end if;
      end Add_Edge;
   begin
      for I in First .. Final loop
         declare
            P : constant Point := Source (I).Place;
         begin
            Low := (Float'Min (Low.X, P.X), Float'Min (Low.Y, P.Y));
            High := (Float'Max (High.X, P.X), Float'Max (High.Y, P.Y));
         end;
      end loop;
      X0 := Integer'Max (Integer'Max (Left, Item.Left), Integer (Float'Floor (Low.X)));
      Y0 := Integer'Max (Integer'Max (Top, Item.Top), Integer (Float'Floor (Low.Y)));
      X1 := Integer'Min (Integer'Min (Right, Item.Left + Item.Wide), Integer (Float'Ceiling (High.X)));
      Y1 := Integer'Min (Integer'Min (Bottom, Item.Top + Item.High), Integer (Float'Ceiling (High.Y)));
      if X0 >= X1 or else Y0 >= Y1 then
         return;
      end if;
      Edges := new Edge_List (1 .. Final - First + 1);
      Starts := new Index_List'(Y0 * Rows .. Y1 * Rows => 0);
      declare
         Begun : Point;
         Fresh : Boolean := True;
         Last  : Point;
      begin
         for I in First .. Final loop
            declare
               V : constant Vertex := Source (I);
            begin
               if Fresh then
                  Begun := V.Place;
               else
                  Add_Edge (Last, V.Place);
               end if;
               Last := V.Place;
               Fresh := V.Last;
               if V.Last then
                  Add_Edge (Last, Begun);
               end if;
            end;
         end loop;
      end;
      Crossings := new Row_Edges (1 .. Integer'Max (1, Count));
      declare
         --  Differences of the coverage from pixel to pixel.
         Sums   : Row_Sums (0 .. X1 - X0 + 1);
         Active : Natural := 0;
         --  How much the order changed at the row before.
         Moves  : Long_Long_Integer := 0;
         Hits   : Natural;

         procedure Add_Span (From, To : Float) is
            A : constant Float := Float'Max (0.0, From - Float (X0));
            B : constant Float := Float'Min (Float (X1 - X0), To - Float (X0));
            I, J : Natural;

            --  Coverage from X to the right: part of its pixel, and all behind.
            procedure Step (Place : Natural; X, Sign : Float) is
               Part : constant Float := 1.0 - (X - Float (Place));
            begin
               Sums (Place) := Sums (Place) + Sign * Part;
               Sums (Place + 1) := Sums (Place + 1) + Sign * (1.0 - Part);
            end Step;
         begin
            if B > A then
               I := Natural (Float'Floor (A));
               J := Natural'Min (X1 - X0, Natural (Float'Floor (B)));
               Step (I, A, 1.0);
               if J < X1 - X0 then
                  Step (J, B, -1.0);
               end if;
            end if;
         end Add_Span;
      begin
         for Y in Y0 .. Y1 - 1 loop
            Sums := [others => 0.0];
            for R in Y * Rows .. Y * Rows + Rows - 1 loop
               --  Those that ended before leave, and new ones come in.
               Hits := 0;
               for I in 1 .. Active loop
                  if Edges (Crossings (I)).Last >= R then
                     Hits := Hits + 1;
                     Crossings (Hits) := Crossings (I);
                  end if;
               end loop;
               declare
                  E : Natural := Starts (R);
               begin
                  while E > 0 loop
                     Hits := Hits + 1;
                     Crossings (Hits) := E;
                     E := Edges (E).Next;
                  end loop;
               end;
               Active := Hits;
               --  From left to right. The order hardly changes from row to row.
               if Hits > 100 and then Moves > 4 * Long_Long_Integer (Hits) then
                  --  A tangle, for which the other way is too slow.
                  Sort (Crossings (1 .. Hits));
                  Moves := 4 * Long_Long_Integer (Hits) + 1;
               else
                  Moves := 0;
               end if;
               for I in 2 .. Hits loop
                  declare
                     E : constant Positive := Crossings (I);
                     X : constant Float := Edges (E).X;
                     J : Natural := I - 1;
                  begin
                     while J >= 1 and then Edges (Crossings (J)).X > X loop
                        Crossings (J + 1) := Crossings (J);
                        J := J - 1;
                        Moves := Moves + 1;
                     end loop;
                     Crossings (J + 1) := E;
                  end;
               end loop;
               declare
                  Winding : Integer := 0;
                  From    : Float := 0.0;
               begin
                  for E of Crossings (1 .. Hits) loop
                     if Winding = 0 then
                        From := Edges (E).X;
                     end if;
                     Winding := Winding + Edges (E).Turn;
                     if Winding = 0 then
                        Add_Span (From, Edges (E).X);
                     end if;
                     Edges (E).X := Edges (E).X + Edges (E).Step;
                  end loop;
               end;
            end loop;
            declare
               Total : Float := 0.0;
               Place : Natural := (Y - Item.Top) * Item.Wide + X0 - Item.Left;
               Value : Byte;
            begin
               for X in 0 .. X1 - X0 - 1 loop
                  Total := Total + Sums (X);
                  Value := Byte (Float'Max (0.0, Float'Min (255.0, Total * (255.0 / Float (Rows)))));
                  if Value > Item.Data (Place) then
                     Item.Data (Place) := Value;
                  end if;
                  Place := Place + 1;
               end loop;
            end;
         end loop;
      end;
      Release (Crossings);
      Release (Starts);
      Release (Edges);
   end Fill_Part;

   procedure Fill
     (Item                     : in out Mask;
      Source                   : Outline;
      Left, Top, Right, Bottom : Integer;
      Margin                   : Natural := 0;
      Merge                    : Boolean := False)
   is
      Low, High      : Point;
      Found          : Boolean;
      X0, X1, Y0, Y1 : Integer;
      First          : Positive := 1;
   begin
      if not Merge then
         Free (Item);
         Get_Extent (Source, Low, High, Found);
         X0 := Integer'Max (Left, Integer (Float'Floor (Low.X)));
         Y0 := Integer'Max (Top, Integer (Float'Floor (Low.Y)));
         X1 := Integer'Min (Right, Integer (Float'Ceiling (High.X)));
         Y1 := Integer'Min (Bottom, Integer (Float'Ceiling (High.Y)));
         if not Found or else X0 >= X1 or else Y0 >= Y1 then
            return;
         end if;
         Open (Item, X0 - Margin, Y0 - Margin, X1 + Margin, Y1 + Margin);
      elsif Item.Data = null then
         return;
      end if;
      for I in 1 .. Source.Last_Index loop
         if Source (I).Group or else I = Source.Last_Index then
            Fill_Part (Item, Source, First, I, Left, Top, Right, Bottom);
            First := I + 1;
         end if;
      end loop;
   end Fill;

   ------------------------------------------------------------------------------------------------------------
   --  Blurring

   type Weights is array (Integer range <>) of Float;

   procedure Filter (Item : in out Mask; Kernel : Weights) is
      Reach : constant Natural := Kernel'Last;
      Line  : Row_Sums (0 .. Natural'Max (Item.Wide, Item.High));

      --  Filter Count values that are Step apart, the first at First.
      procedure Run (First, Step, Count : Natural) is
         Sum : Float;
      begin
         for I in 0 .. Count - 1 loop
            Line (I) := Float (Item.Data (First + I * Step));
         end loop;
         for I in 0 .. Count - 1 loop
            Sum := 0.0;
            for K in Integer'Max (-Reach, -I) .. Integer'Min (Reach, Count - 1 - I) loop
               Sum := Sum + Kernel (K) * Line (I + K);
            end loop;
            Item.Data (First + I * Step) := Byte (Float'Min (255.0, Sum));
         end loop;
      end Run;
   begin
      if Item.Data = null then
         return;
      end if;
      for Y in 0 .. Item.High - 1 loop
         Run (Y * Item.Wide, 1, Item.Wide);
      end loop;
      for X in 0 .. Item.Wide - 1 loop
         Run (X, Item.Wide, Item.High);
      end loop;
   end Filter;

   procedure Blur (Item : in out Mask; Deviation : Float) is
      Sigma : constant Float := Float'Min (100.0, Deviation);
      Reach : constant Natural := Natural (Float'Ceiling (3.0 * Sigma));
      Kernel : Weights (-Reach .. Reach);
      Sum    : Float := 0.0;
   begin
      if Sigma < 0.01 then
         return;
      end if;
      for I in Kernel'Range loop
         Kernel (I) := Exp (-Float (I * I) / (2.0 * Sigma * Sigma));
         Sum := Sum + Kernel (I);
      end loop;
      for K of Kernel loop
         K := K / Sum;
      end loop;
      Filter (Item, Kernel);
   end Blur;

   procedure Soften (Item : in out Mask) is
   begin
      Filter (Item, [-1 => 0.25, 0 => 0.5, 1 => 0.25]);
   end Soften;

end Videolib.Internal.Masks;
