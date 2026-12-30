with Ada.Unchecked_Deallocation;
with Videolib.Internal.Codecs.VP3_Transform;

package body Videolib.Internal.Codecs.Theora_Pictures is

   use VP3_Transform;

   procedure Free is new Ada.Unchecked_Deallocation (Pixel_Array, Pixel_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Number_List, Number_Access);
   procedure Free is new Ada.Unchecked_Deallocation (State_Array, State_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Level_Array, Level_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Mode_Array, Mode_Access);

   procedure Release (Item : in out Store; Account : Memory_Budget.Account) is
   begin
      for Planes of Item.Pool loop
         for P of Planes loop
            Free (P);
         end loop;
      end loop;
      Free (Item.States);
      Free (Item.Levels);
      Free (Item.Modes);
      Free (Item.Order);
      Free (Item.Macro_Order);
      Free (Item.Supers);
      Free (Item.Active);
      if Item.Reserved > 0 then
         Memory_Budget.Release (Account, Item.Reserved);
      end if;
      Item := (others => <>);
   end Release;

   --  Note the coded order of blocks and macroblocks.
   procedure Set_Orders (Item : in out Store) is
      Next  : Natural := 0;
      Super : Natural := 0;
   begin
      for Shape of Item.Shapes loop
         for Row in 0 .. (Shape.Rows + 3) / 4 - 1 loop
            for Column in 0 .. (Shape.Columns + 3) / 4 - 1 loop
               Item.Supers (Super) := Next;
               Super := Super + 1;
               for P of Block_Order loop
                  if 4 * Column + P.Column < Shape.Columns and then 4 * Row + P.Row < Shape.Rows then
                     Item.Order (Next) := Shape.First + (4 * Row + P.Row) * Shape.Columns + 4 * Column + P.Column;
                     Next := Next + 1;
                  end if;
               end loop;
            end loop;
         end loop;
      end loop;
      Item.Supers (Super) := Next;
      Next := 0;
      for Row in 0 .. (Item.Rows + 1) / 2 - 1 loop
         for Column in 0 .. (Item.Columns + 1) / 2 - 1 loop
            for P of Macroblock_Order loop
               if 2 * Column + P.Column < Item.Columns and then 2 * Row + P.Row < Item.Rows then
                  Item.Macro_Order (Next) := (2 * Row + P.Row) * Item.Columns + 2 * Column + P.Column;
                  Next := Next + 1;
               end if;
            end loop;
         end loop;
      end loop;
   end Set_Orders;

   procedure Allocate
     (Item          : in out Store;
      Account       : Memory_Budget.Account;
      Columns, Rows : Positive;
      Sampling      : Subsampling;
      Status        : out Status_Code)
   is
      Count  : constant Positive := Columns * Rows;
      Shapes : Shape_List;
      Blocks : Natural := 0;
      Supers : Natural := 0;
      Need   : Byte_Count;
   begin
      Release (Item, Account);
      for P in Plane_Number loop
         declare
            Half_X : constant Boolean := P > 1 and then Sampling /= Sampling_444;
            Half_Y : constant Boolean := P > 1 and then Sampling = Sampling_420;
         begin
            Shapes (P) :=
              (Columns  => (if Half_X then Columns else 2 * Columns),
               Rows     => (if Half_Y then Rows else 2 * Rows),
               First    => Blocks,
               Halved_X => Half_X,
               Halved_Y => Half_Y);
            Blocks := Blocks + Shapes (P).Columns * Shapes (P).Rows;
            Supers := Supers + ((Shapes (P).Columns + 3) / 4) * ((Shapes (P).Rows + 3) / 4);
         end;
      end loop;
      Need := Byte_Count (Blocks)
        * (64 * Byte_Count (Item.Pool'Length) + 128 + 2 * 4
           + Byte_Count (Block_State'Max_Size_In_Storage_Elements))
        + 8 * Byte_Count (Count) + 4 * Byte_Count (Supers + 1);
      Memory_Budget.Reserve (Account, Need, Status);
      if Status /= Ok then
         return;
      end if;
      Item.Reserved := Need;
      Item.Shapes := Shapes;
      Item.Columns := Columns;
      Item.Rows := Rows;
      Item.Sampling := Sampling;
      begin
         for Planes of Item.Pool loop
            for P in Plane_Number loop
               Planes (P) := new Pixel_Array'(0 .. 64 * Shapes (P).Columns * Shapes (P).Rows - 1 => 0);
            end loop;
         end loop;
         Item.States := new State_Array (0 .. Blocks - 1);
         Item.Levels := new Level_Array'(0 .. 64 * Blocks - 1 => 0);
         Item.Modes := new Mode_Array'(0 .. Count - 1 => Intra);
         Item.Order := new Number_List'(0 .. Blocks - 1 => 0);
         Item.Active := new Number_List'(0 .. Blocks - 1 => 0);
         Item.Macro_Order := new Number_List'(0 .. Count - 1 => 0);
         Item.Supers := new Number_List'(0 .. Supers => 0);
      exception
         when Storage_Error =>
            Release (Item, Account);
            Status := Out_Of_Memory;
            return;
      end;
      Item.Blocks := Blocks;
      Set_Orders (Item);
   end Allocate;

   ---------------------------------------------------------------------------------------------------------------

   function Clip (Value : Integer_32) return Unsigned_8 is
     (if Value in 0 .. 255 then Unsigned_8 (Value) elsif Value < 0 then 0 else 255);
   pragma Inline_Always (Clip);

   subtype Sample_Block is Pixel_Array (Place);

   --  The samples a vector leads to; positions outside the plane take the nearest one in it (7.9.1).
   procedure Predict
     (Source        : Pixel_Array;
      Width, Height : Positive;
      Left, Bottom  : Natural;
      Movement      : Vector;
      Part_X, Part_Y : Positive;
      Result        : out Sample_Block)
   is
      --  Away from zero where the other rounds towards it.
      function Outer (Value : Integer; Part : Positive) return Integer is
        (if Value >= 0 then (Value + Part - 1) / Part else -((Part - 1 - Value) / Part));

      X1     : constant Integer := Left + Movement.X / Part_X;
      Y1     : constant Integer := Bottom + Movement.Y / Part_Y;
      X2     : constant Integer := Left + Outer (Movement.X, Part_X);
      Y2     : constant Integer := Bottom + Outer (Movement.Y, Part_Y);
      Inside : constant Boolean :=
        Integer'Min (X1, X2) >= 0 and then Integer'Max (X1, X2) + 7 < Width
        and then Integer'Min (Y1, Y2) >= 0 and then Integer'Max (Y1, Y2) + 7 < Height;

      function Near (X, Y : Integer) return Unsigned_8 is
        (Source (Integer'Max (0, Integer'Min (Height - 1, Y)) * Width + Integer'Max (0, Integer'Min (Width - 1, X))));
   begin
      if Inside then
         for J in 0 .. 7 loop
            declare
               From  : constant Natural := (Y1 + J) * Width + X1;
               Other : constant Natural := (Y2 + J) * Width + X2;
            begin
               if From = Other then
                  Result (8 * J .. 8 * J + 7) := Source (From .. From + 7);
               else
                  for I in 0 .. 7 loop
                     Result (8 * J + I) :=
                       Unsigned_8 ((Unsigned_32 (Source (From + I)) + Unsigned_32 (Source (Other + I))) / 2);
                  end loop;
               end if;
            end;
         end loop;
      else
         for J in 0 .. 7 loop
            for I in 0 .. 7 loop
               Result (8 * J + I) :=
                 Unsigned_8 ((Unsigned_32 (Near (X1 + I, Y1 + J)) + Unsigned_32 (Near (X2 + I, Y2 + J))) / 2);
            end loop;
         end loop;
      end if;
   end Predict;

   procedure Reconstruct (Item : in out Store; Steps : Step_Table) is
      Previous_Set : Plane_Set renames Item.Pool (Item.Previous_Slot);
      Golden_Set   : Plane_Set renames Item.Pool (Item.Golden_Slot);
      Target_Set   : Plane_Set renames Item.Pool (Item.Target);
      Samples      : Sample_Block;
      Values       : Value_Block;
   begin
      for P in Plane_Number loop
         declare
            Shape   : Plane_Shape renames Item.Shapes (P);
            Width   : constant Positive := 8 * Shape.Columns;
            Height  : constant Positive := 8 * Shape.Rows;
            Block   : Natural := Shape.First;
            To      : Pixel_Array renames Target_Set (P).all;
            Sources : constant array (Reference_Kind) of Pixel_Access :=
              [No_Reference => null, Previous => Previous_Set (P), Golden => Golden_Set (P)];
         begin
            for Row in 0 .. Shape.Rows - 1 loop
               for Column in 0 .. Shape.Columns - 1 loop
                  declare
                     State : Block_State renames Item.States (Block);
                     First : constant Natural := 8 * (Row * Width + Column);
                     Kind  : constant Block_Kind :=
                       (if State.Reference = No_Reference then Intra_Block else Inter_Block);
                     Base  : constant Natural := 64 * Block;
                     DC    : Integer_32;
                  begin
                     if not State.Coded then
                        for J in 0 .. 7 loop
                           To (First + J * Width .. First + J * Width + 7) :=
                             Previous_Set (P) (First + J * Width .. First + J * Width + 7);
                        end loop;
                     else
                        if Kind = Intra_Block then
                           Samples := [others => 128];
                        else
                           Predict
                             (Sources (State.Reference).all, Width, Height, 8 * Column, 8 * Row, State.Movement,
                              (if Shape.Halved_X then 4 else 2), (if Shape.Halved_Y then 4 else 2), Samples);
                        end if;
                        DC := Integer_32 (Item.Levels (Base)) * Integer_32 (Steps (Kind, P, 0) (0));
                        if State.Count < 2 then
                           DC := Short (Down (DC + 15, 5));
                           for J in 0 .. 7 loop
                              for I in 0 .. 7 loop
                                 To (First + J * Width + I) := Clip (Integer_32 (Samples (8 * J + I)) + DC);
                              end loop;
                           end loop;
                        else
                           Values (0) := Short (DC);
                           for K in 1 .. 63 loop
                              Values (K) :=
                                Short (Integer_32 (Item.Levels (Base + K))
                                       * Integer_32 (Steps (Kind, P, State.Quantizer) (K)));
                           end loop;
                           Transform (Values);
                           for J in 0 .. 7 loop
                              for I in 0 .. 7 loop
                                 To (First + J * Width + I) :=
                                   Clip (Integer_32 (Samples (8 * J + I)) + Values (8 * J + I));
                              end loop;
                           end loop;
                        end if;
                     end if;
                  end;
                  Block := Block + 1;
               end loop;
            end loop;
         end;
      end loop;
   end Reconstruct;

   ---------------------------------------------------------------------------------------------------------------
   --  The loop filter (7.10).

   procedure Filter (Item : in out Store; Limit : Natural) is
      L        : constant Integer_32 := Integer_32 (Limit);
      Response : array (Integer_32 range -128 .. 128) of Integer_32;
   begin
      if Limit = 0 then
         return;
      end if;
      for R in Response'Range loop
         Response (R) :=
           (if abs R >= 2 * L then 0
            elsif abs R < L then R
            elsif R > 0 then 2 * L - R
            else -(2 * L) - R);
      end loop;
      for P in Plane_Number loop
         declare
            Shape  : Plane_Shape renames Item.Shapes (P);
            Width  : constant Positive := 8 * Shape.Columns;
            Pixels : Pixel_Array renames Item.Pool (Item.Target) (P).all;
            Block  : Natural := Shape.First;

            --  Smooth the edge of eight samples, Along apart, that begins at sample At_Edge; Across leads over it.
            procedure Smooth (At_Edge : Natural; Across, Along : Positive) is
               Place : Natural := At_Edge;
            begin
               for K in 0 .. 7 loop
                  declare
                     A : constant Integer_32 := Integer_32 (Pixels (Place - 2 * Across));
                     B : constant Integer_32 := Integer_32 (Pixels (Place - Across));
                     C : constant Integer_32 := Integer_32 (Pixels (Place));
                     D : constant Integer_32 := Integer_32 (Pixels (Place + Across));
                     R : constant Integer_32 := Response (Down (A - 3 * B + 3 * C - D + 4, 3));
                  begin
                     Pixels (Place - Across) := Clip (B + R);
                     Pixels (Place) := Clip (C - R);
                  end;
                  if K < 7 then
                     Place := Place + Along;
                  end if;
               end loop;
            end Smooth;
         begin
            for Row in 0 .. Shape.Rows - 1 loop
               for Column in 0 .. Shape.Columns - 1 loop
                  if Item.States (Block).Coded then
                     declare
                        First : constant Natural := 8 * (Row * Width + Column);
                     begin
                        if Column > 0 then
                           Smooth (First, 1, Width);
                        end if;
                        if Row > 0 then
                           Smooth (First, Width, 1);
                        end if;
                        if Column < Shape.Columns - 1 and then not Item.States (Block + 1).Coded then
                           Smooth (First + 8, 1, Width);
                        end if;
                        if Row < Shape.Rows - 1 and then not Item.States (Block + Shape.Columns).Coded then
                           Smooth (First + 8 * Width, Width, 1);
                        end if;
                     end;
                  end if;
                  Block := Block + 1;
               end loop;
            end loop;
         end;
      end loop;
   end Filter;

end Videolib.Internal.Codecs.Theora_Pictures;
