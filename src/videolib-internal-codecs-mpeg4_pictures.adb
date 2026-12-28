with Interfaces;
with Ada.Unchecked_Deallocation;

package body Videolib.Internal.Codecs.MPEG4_Pictures is

   use Interfaces;

   procedure Free is new Ada.Unchecked_Deallocation (Pixel_Array, Pixel_Access);
   procedure Free is new Ada.Unchecked_Deallocation (State_Grid, State_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Edge_Grid, Edge_Access);

   --  Value / 2 ** Count, rounded down.
   function Down (Value : Integer; Count : Natural) return Integer is
     ((Value - Value mod 2 ** Count) / 2 ** Count);

   --  Half of Value rounded down, then made odd if there was a fraction.
   function Sticky_Half (Value : Integer) return Integer is
     (if Value mod 4 = 1 then Down (Value, 1) + 1 else Down (Value, 1));

   ---------------------------------------------------------------------------------------------------------------

   procedure Release (Item : in out Store; Account : Memory_Budget.Account) is
   begin
      for P of Item.Pool loop
         for Data of P.Planes loop
            Free (Data);
         end loop;
         Free (P.States);
      end loop;
      Free (Item.Edges);
      if Item.Reserved > 0 then
         Memory_Budget.Release (Account, Item.Reserved);
      end if;
      Item.Reserved := 0;
      Item.Width := 0;
      Item.Height := 0;
      Item.Columns := 0;
      Item.Rows := 0;
   end Release;

   procedure Allocate
     (Item : in out Store; Account : Memory_Budget.Account; Width, Height : Positive; Status : out Status_Code)
   is
      Columns : constant Positive := (Width + 15) / 16;
      Rows    : constant Positive := (Height + 15) / 16;
      Count   : constant Positive := Columns * Rows;
      Need    : constant Byte_Count :=
        Byte_Count (Count)
        * (Byte_Count (Item.Pool'Length) * (384 + Byte_Count (Macroblock_State'Max_Size_In_Storage_Elements))
           + Byte_Count (Block_Edges'Max_Size_In_Storage_Elements));
   begin
      Release (Item, Account);
      Memory_Budget.Reserve (Account, Need, Status);
      if Status /= Ok then
         return;
      end if;
      Item.Reserved := Need;
      begin
         for P of Item.Pool loop
            P.Planes (1) := new Pixel_Array'(0 .. 256 * Count - 1 => 0);
            P.Planes (2) := new Pixel_Array'(0 .. 64 * Count - 1 => 128);
            P.Planes (3) := new Pixel_Array'(0 .. 64 * Count - 1 => 128);
            P.States := new State_Grid (0 .. Count - 1);
         end loop;
         Item.Edges := new Edge_Grid (0 .. Count - 1);
      exception
         when Storage_Error =>
            Release (Item, Account);
            Status := Out_Of_Memory;
            return;
      end;
      Item.Width := Width;
      Item.Height := Height;
      Item.Columns := Columns;
      Item.Rows := Rows;
      Item.Edge_Width := 16 * Columns;
      Item.Edge_Height := 16 * Rows;
   end Allocate;

   ---------------------------------------------------------------------------------------------------------------

   function Representative (Item : Motion) return Vector_List is
   begin
      case Item.Shape is
         when Quartered      => return Item.Vectors;
         when Whole | Warped => return [others => Item.Vectors (0)];
         when Fields         =>
            return [others =>
                      (X => Sticky_Half (Item.Vectors (0).X + Item.Vectors (1).X),
                       Y => Item.Vectors (0).Y + Item.Vectors (1).Y)];
      end case;
   end Representative;

   function Mean_Of_Four (Sum : Integer) return Integer is
      Rest : constant Natural := Sum mod 16;
   begin
      return 2 * Down (Sum, 4) + (if Rest <= 2 then 0 elsif Rest <= 13 then 1 else 2);
   end Mean_Of_Four;

   --  A chroma component, in half samples, of a luma component in quarter samples, not of a field.
   function Quarter_Chroma (Value : Integer; Rounding : Chroma_Rounding) return Integer is
      Half : Integer;
   begin
      case Rounding is
         when Standard => Half := Value / 2;
         when Sticky   => Half := Sticky_Half (Value);
         when Tabled   => Half := Down (Value, 1) + (if Value mod 8 in 2 | 3 | 7 then 1 else 0);
      end case;
      return Sticky_Half (Half);
   end Quarter_Chroma;

   --  The same of a luma component in half samples: any fraction gives the half position.
   function Half_Chroma (Value : Integer) return Integer is
     (2 * Down (Value, 2) + (if Value mod 4 = 0 then 0 else 1));

   procedure Predict
     (Item        : Store;
      Reference   : Slot;
      Column, Row : Natural;
      Movement    : Motion;
      Style       : Motion_Style;
      Result      : in out Prediction_Set)
   is
      Source : Plane_Set renames Item.Pool (Reference).Planes;
      Luma   : constant Plane_View :=
        (Stride => 16 * Item.Columns, Width => Item.Edge_Width, Height => Item.Edge_Height, others => <>);
      Chroma : constant Plane_View :=
        (Stride => 8 * Item.Columns, Width => Integer'Max (1, Item.Edge_Width / 2),
         Height => Integer'Max (1, Item.Edge_Height / 2), others => <>);

      --  Fetch both chroma blocks with a vector in half samples.
      procedure Fetch_Chroma (X, Y : Integer) is
      begin
         for P in 2 .. 3 loop
            Fetch_Half (Source (P).all, Chroma, 16 * Column + X, 16 * Row + Y, 8, 8, Style.Rounding, Result (P));
         end loop;
      end Fetch_Chroma;

      procedure Fetch_Luma (View : Plane_View; Left, Top : Natural; V : Vector; Width, Rows : Positive;
                            Into : in out Prediction; To : Natural) is
      begin
         if Style.Quarter_Sample then
            Fetch_Quarter (Source (1).all, View, 4 * Left + V.X, 4 * Top + V.Y, Width, Rows, Style.Rounding, Into, To);
         else
            Fetch_Half (Source (1).all, View, 2 * Left + V.X, 2 * Top + V.Y, Width, Rows, Style.Rounding, Into, To);
         end if;
      end Fetch_Luma;

      procedure Predict_Fields is
         Lines : Prediction := [others => 0];
      begin
         for F in Field_Number loop
            declare
               V      : Vector renames Movement.Vectors (F);
               Choice : constant Natural := (if Movement.Bottom (F) then 1 else 0);
               View   : Plane_View := (Luma with delta Step => 2, Parity => Choice);
               X, Y   : Integer;
            begin
               Fetch_Luma (View, 16 * Column, 8 * Row, V, 16, 8, Lines, 0);
               for J in 0 .. 7 loop
                  Result (1) ((2 * J + F) * 16 .. (2 * J + F) * 16 + 15) := Lines (J * 16 .. J * 16 + 15);
               end loop;
               if Style.Quarter_Sample then
                  X := Sticky_Half (V.X / 2);
                  Y := Sticky_Half (Down (V.Y, 1));
               elsif Style.Field_Chroma then
                  X := Sticky_Half (V.X);
                  Y := Down (V.Y, 1);
               else
                  X := Half_Chroma (V.X);
                  Y := Half_Chroma (V.Y);
               end if;
               View := (Chroma with delta Step => 2, Parity => Choice);
               for P in 2 .. 3 loop
                  Fetch_Half (Source (P).all, View, 16 * Column + X, 8 * Row + Y, 8, 4, Style.Rounding, Lines);
                  for J in 0 .. 3 loop
                     Result (P) ((2 * J + F) * 16 .. (2 * J + F) * 16 + 7) := Lines (J * 16 .. J * 16 + 7);
                  end loop;
               end loop;
            end;
         end loop;
      end Predict_Fields;

      --  The position of the macroblock, Size samples wide, in the warped picture.
      function Moved (From : Warp_Position; Size : Positive) return Warp_Position is
         I : constant Integer_64 := Integer_64 (Size * Column);
         J : constant Integer_64 := Integer_64 (Size * Row);
      begin
         return P : Warp_Position := From do
            P.X := From.X + From.Dxx * I + From.Dxy * J;
            P.Y := From.Y + From.Dyx * I + From.Dyy * J;
         end return;
      end Moved;

      Sum : Vector := Zero;
   begin
      case Movement.Shape is
         when Whole =>
            declare
               V : Vector renames Movement.Vectors (0);
            begin
               Fetch_Luma (Luma, 16 * Column, 16 * Row, V, 16, 16, Result (1), 0);
               if Style.Quarter_Sample then
                  Fetch_Chroma (Quarter_Chroma (V.X, Style.Chroma), Quarter_Chroma (V.Y, Style.Chroma));
               else
                  Fetch_Chroma (Half_Chroma (V.X), Half_Chroma (V.Y));
               end if;
            end;
         when Quartered =>
            for K in Quarter loop
               declare
                  V : Vector renames Movement.Vectors (K);
               begin
                  Fetch_Luma (Luma, 16 * Column + 8 * (K mod 2), 16 * Row + 8 * (K / 2), V, 8, 8, Result (1),
                              8 * (K mod 2) + 128 * (K / 2));
                  Sum := (if Style.Quarter_Sample then (Sum.X + V.X / 2, Sum.Y + V.Y / 2)
                          else (Sum.X + V.X, Sum.Y + V.Y));
               end;
            end loop;
            Fetch_Chroma (Mean_Of_Four (Sum.X), Mean_Of_Four (Sum.Y));
         when Fields =>
            Predict_Fields;
         when Warped =>
            Fetch_Warped (Source (1).all, Luma, Moved (Style.Global.Luma, 16), 16, Style.Rounding, Result (1));
            for P in 2 .. 3 loop
               Fetch_Warped (Source (P).all, Chroma, Moved (Style.Global.Chroma, 8), 8, Style.Rounding, Result (P));
            end loop;
      end case;
   end Predict;

   procedure Write (Item : in out Store; Target : Slot; Column, Row : Natural; Source : Prediction_Set) is
   begin
      for P in Plane_Number loop
         declare
            Side   : constant Positive := (if P = 1 then 16 else 8);
            Stride : constant Positive := Side * Item.Columns;
            First  : constant Natural := Side * (Row * Stride + Column);
         begin
            for J in 0 .. Side - 1 loop
               Item.Pool (Target).Planes (P) (First + J * Stride .. First + J * Stride + Side - 1) :=
                 Source (P) (J * Prediction_Stride .. J * Prediction_Stride + Side - 1);
            end loop;
         end;
      end loop;
   end Write;

   procedure Write_Blocks (Item : in out Store; Target : Slot; Column, Row : Natural; MB : Macroblock) is
      Values : Difference_Block;
   begin
      for B in Block_Number loop
         if MB.Coded (B) or else MB.Intra then
            Transform (MB.Blocks (B), Values);
            declare
               P      : constant Plane_Number := (if B < 4 then 1 else B - 2);
               Line   : constant Positive := (if P = 1 then 16 else 8) * Item.Columns;
               First  : constant Natural := (if P = 1 then 16 else 8) * (Row * Line + Column);
               Stride : constant Positive := (if P = 1 and then MB.Field_DCT then 2 * Line else Line);
               Place  : constant Natural :=
                 (if P > 1 then First
                  else First + 8 * (B mod 2) + (B / 2) * (if MB.Field_DCT then Line else 8 * Line));
            begin
               if MB.Intra then
                  Put (Values, Item.Pool (Target).Planes (P).all, Place, Stride);
               else
                  Add (Values, Item.Pool (Target).Planes (P).all, Place, Stride);
               end if;
            end;
         end if;
      end loop;
   end Write_Blocks;

   procedure Reconstruct
     (Item        : in out Store;
      Target      : Slot;
      References  : Reference_Slots;
      Column, Row : Natural;
      MB          : Macroblock;
      Style       : Motion_Style)
   is
      First, Second : Prediction_Set;
   begin
      if not MB.Intra then
         if MB.Used (Forward) then
            Predict (Item, References (Forward), Column, Row, MB.Movement (Forward), Style, First);
            if MB.Used (Backward) then
               Predict (Item, References (Backward), Column, Row, MB.Movement (Backward), Style, Second);
               for P in Plane_Number loop
                  Average (First (P), Second (P));
               end loop;
            end if;
         else
            Predict (Item, References (Backward), Column, Row, MB.Movement (Backward), Style, First);
         end if;
         Write (Item, Target, Column, Row, First);
      end if;
      Write_Blocks (Item, Target, Column, Row, MB);
   end Reconstruct;

end Videolib.Internal.Codecs.MPEG4_Pictures;
