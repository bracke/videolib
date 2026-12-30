with Ada.Unchecked_Deallocation;
with Videolib.Internal.Codecs.AVC_Planes;
with Videolib.Internal.Encoders.AVC_Transforms;
with Videolib.Internal.Encoders.Measures;

package body Videolib.Internal.Encoders.AVC_Pictures is

   use Videolib.Internal.Codecs;
   use type Worker_Pools.Pool_Access;

   package Pixels renames AVC_Planes.Pixel_Samples;

   procedure Release is new Ada.Unchecked_Deallocation (Macroblock_Array, Macroblocks_Access);

   function Size_Of (Width_MBs, Height_MBs : Positive) return Byte_Count is
     (4 * Byte_Count (16 * Width_MBs + 2 * Border) * Byte_Count (16 * Height_MBs + 2 * Border)
      + Byte_Count (Width_MBs) * Byte_Count (Height_MBs) * (128 + Macroblock'Size / 8));

   procedure Allocate (P : in out Picture; Width_MBs, Height_MBs : Positive) is
   begin
      Free (P);
      P.Width_MBs := Width_MBs;
      P.Height_MBs := Height_MBs;
      P.Stride := 16 * Width_MBs + 2 * Border;
      P.Origin := Border * P.Stride + Border;
      for S in Shift_Index loop
         P.Luma (S) := new Pixel_Array (0 .. P.Stride * (16 * Height_MBs + 2 * Border) - 1);
      end loop;
      for C in P.Chroma'Range loop
         P.Chroma (C) := new Pixel_Array (0 .. 64 * Width_MBs * Height_MBs - 1);
      end loop;
      P.Macroblocks := new Macroblock_Array (0 .. Width_MBs * Height_MBs - 1);
   end Allocate;

   procedure Free (P : in out Picture) is
   begin
      for L of P.Luma loop
         Stills.Release (L);
      end loop;
      for C of P.Chroma loop
         Stills.Release (C);
      end loop;
      Release (P.Macroblocks);
   end Free;

   ---------------------------------------------------------------------------------------------------------------

   type Row_Job
     (P : not null access Picture; Last_Row : Natural) is limited new Worker_Pools.Job with record
      Lists, Later : Reference_List;
      QP           : QP_Range := 0;
      Position     : Worker_Pools.Progress (Last_Row);
   end record;

   overriding procedure Run (Item : in out Row_Job; Part : Natural);

   overriding procedure Run (Item : in out Row_Job; Part : Natural) is
      P     : Picture renames Item.P.all;
      MBs   : Macroblock_Array renames P.Macroblocks.all;
      Above : Natural := 0;

      Chroma_Q : constant QP_Range := AVC_Transforms.Chroma_QP (Item.QP);

      type Strengths is array (0 .. 3) of Natural range 0 .. 4;

      --  The pictures that a block is predicted from, -1 for none.
      function Serial_Of (List : List_Id; M : Macroblock; Q : Quarter_Index) return Integer_64 is
        (if M.References (List) (Q) < 0 then -1
         elsif List = 0 then Item.Lists (Natural (M.References (List) (Q))).Serial
         else Item.Later (Natural (M.References (List) (Q))).Serial);

      function Strength (Before, Behind : Macroblock; A, B : Block_Index) return Natural is
         function Apart (List_A, List_B : List_Id) return Boolean is
            V : constant Vector := Before.Vectors (List_A) (A);
            W : constant Vector := Behind.Vectors (List_B) (B);
         begin
            return abs (Integer (V.X) - Integer (W.X)) >= 4 or else abs (Integer (V.Y) - Integer (W.Y)) >= 4;
         end Apart;
      begin
         if (Shift_Right (Before.Filled, A) and 1) = 1 or else (Shift_Right (Behind.Filled, B) and 1) = 1 then
            return 2;
         end if;
         declare
            A_0 : constant Integer_64 := Serial_Of (0, Before, Quarter_Of (A));
            A_1 : constant Integer_64 := Serial_Of (1, Before, Quarter_Of (A));
            B_0 : constant Integer_64 := Serial_Of (0, Behind, Quarter_Of (B));
            B_1 : constant Integer_64 := Serial_Of (1, Behind, Quarter_Of (B));
            Straight : constant Boolean := A_0 = B_0 and then A_1 = B_1;
            Crossed  : constant Boolean := A_0 = B_1 and then A_1 = B_0;
         begin
            if Straight and then Crossed then
               return Boolean'Pos ((Apart (0, 0) or else Apart (1, 1)) and then (Apart (0, 1) or else Apart (1, 0)));
            elsif Straight then
               return Boolean'Pos (Apart (0, 0) or else Apart (1, 1));
            elsif Crossed then
               return Boolean'Pos (Apart (0, 1) or else Apart (1, 0));
            else
               return 1;
            end if;
         end;
      end Strength;

      procedure Filter
        (Data : in out Pixel_Array; Q0 : Natural; Across, Along, Count : Positive; Luma : Boolean; QP : QP_Range;
         S : Strengths)
      is
         Alpha : constant Natural := AVC_Tables.Alpha (QP);
         Beta  : constant Natural := AVC_Tables.Beta (QP);
      begin
         if Alpha = 0 or else Beta = 0 then
            return;
         end if;
         for I in S'Range loop
            if S (I) > 0 then
               Pixels.Filter_Edge
                 (Data, Q0 + I * Count * Along, Across, Along, Count, Luma, S (I), Alpha, Beta,
                  (if S (I) = 4 then 0 else AVC_Tables.Clip_Limit (S (I), QP)), 8);
            end if;
         end loop;
      end Filter;

      procedure Filter_One (Column : Natural) is
         Here  : Macroblock renames MBs (Part * P.Width_MBs + Column);
         Step  : constant Positive := (if Here.Transform_8x8 then 2 else 1);
         First : constant Natural := P.Origin + 16 * Part * P.Stride + 16 * Column;
         C_Stride : constant Positive := 8 * P.Width_MBs;
         C_First  : constant Natural := 8 * Part * C_Stride + 8 * Column;

         procedure Edge_Of (Other : Macroblock; Upright : Boolean; Edge : Natural) is
            S     : Strengths;
            Outer : constant Boolean := Edge = 0;
         begin
            if Here.Kind /= Inter or else Other.Kind /= Inter then
               S := [others => (if Outer then 4 else 3)];
            else
               for I in S'Range loop
                  S (I) :=
                    (if Upright
                     then Strength (Other, Here, (if Outer then I * 4 + 3 else I * 4 + Edge - 1), I * 4 + Edge)
                     else Strength (Other, Here, (if Outer then 12 + I else Edge * 4 - 4 + I), Edge * 4 + I));
               end loop;
               if S = [0, 0, 0, 0] then
                  return;
               end if;
            end if;
            if Upright then
               Filter (P.Luma (0).all, First + 4 * Edge, 1, P.Stride, 4, True, Item.QP, S);
            else
               Filter (P.Luma (0).all, First + 4 * Edge * P.Stride, P.Stride, 1, 4, True, Item.QP, S);
            end if;
            if Edge mod 2 = 0 then
               for C in P.Chroma'Range loop
                  if Upright then
                     Filter (P.Chroma (C).all, C_First + 2 * Edge, 1, C_Stride, 2, False, Chroma_Q, S);
                  else
                     Filter (P.Chroma (C).all, C_First + 2 * Edge * C_Stride, C_Stride, 1, 2, False, Chroma_Q, S);
                  end if;
               end loop;
            end if;
         end Edge_Of;

         Edge : Natural := Step;
      begin
         if Column > 0 then
            Edge_Of (MBs (Part * P.Width_MBs + Column - 1), True, 0);
         end if;
         while Edge < 4 loop
            Edge_Of (Here, True, Edge);
            Edge := Edge + Step;
         end loop;
         if Part > 0 then
            Edge_Of (MBs ((Part - 1) * P.Width_MBs + Column), False, 0);
         end if;
         Edge := Step;
         while Edge < 4 loop
            Edge_Of (Here, False, Edge);
            Edge := Edge + Step;
         end loop;
      end Filter_One;
   begin
      for Column in 0 .. P.Width_MBs - 1 loop
         if Part > 0 and then Above < Natural'Min (Column + 2, P.Width_MBs) then
            Worker_Pools.Wait (Item.Position, Part - 1, Natural'Min (Column + 2, P.Width_MBs), Above);
         end if;
         Filter_One (Column);
         Worker_Pools.Publish (Item.Position, Part, Column + 1);
      end loop;
   exception
      when others =>
         Worker_Pools.Publish (Item.Position, Part, P.Width_MBs);
         raise;
   end Run;

   --  Borders and half samples of the rows of one macroblock row, or of those above and below the picture. A part of
   --  the first kind must not look at the borders of others, so the two steps are jobs of their own.
   type Border_Job (P : not null access Picture) is limited new Worker_Pools.Job with null record;
   overriding procedure Run (Item : in out Border_Job; Part : Natural);

   type Halves_Job (P : not null access Picture) is limited new Worker_Pools.Job with null record;
   overriding procedure Run (Item : in out Halves_Job; Part : Natural);

   overriding procedure Run (Item : in out Border_Job; Part : Natural) is
      P    : Picture renames Item.P.all;
      Data : Pixel_Array renames P.Luma (0).all;
      F    : Natural;
      Wide : constant Positive := 16 * P.Width_MBs;
   begin
      for Row in 16 * Part .. 16 * Part + 15 loop
         F := P.Origin + Row * P.Stride;
         Data (F - Border .. F - 1) := [others => Data (F)];
         Data (F + Wide .. F + Wide + Border - 1) := [others => Data (F + Wide - 1)];
      end loop;
      if Part = 0 then
         for Row in 0 .. Border - 1 loop
            Data (Row * P.Stride .. (Row + 1) * P.Stride - 1) :=
              Data (Border * P.Stride .. (Border + 1) * P.Stride - 1);
         end loop;
      end if;
      if Part = P.Height_MBs - 1 then
         F := (Border + 16 * P.Height_MBs) * P.Stride;
         for Row in 0 .. Border - 1 loop
            Data (F + Row * P.Stride .. F + (Row + 1) * P.Stride - 1) := Data (F - P.Stride .. F - 1);
         end loop;
      end if;
   end Run;

   --  Half samples stand up to so many samples outside.
   Half_Border : constant := Border - 4;

   overriding procedure Run (Item : in out Halves_Job; Part : Natural) is
      P     : Picture renames Item.P.all;
      Count : constant Positive := 16 * P.Width_MBs + 2 * Half_Border;
      First : constant Integer := (if Part = 0 then -Half_Border else 16 * Part);
      Last  : constant Integer :=
        (if Part = P.Height_MBs - 1 then 16 * P.Height_MBs + Half_Border - 1 else 16 * Part + 15);
      F     : Natural;
   begin
      for Row in First .. Last loop
         F := P.Origin + Row * P.Stride - Half_Border;
         Measures.Halves
           (P.Luma (0).all, F, P.Stride, Count, P.Luma (1) (F .. F + Count - 1), P.Luma (2) (F .. F + Count - 1),
            P.Luma (3) (F .. F + Count - 1));
      end loop;
   end Run;

   procedure Execute (Pool : Worker_Pools.Pool_Access; Work : aliased in out Worker_Pools.Job'Class; Parts : Positive)
   is
   begin
      if Pool = null then
         for Part in 0 .. Parts - 1 loop
            Work.Run (Part);
         end loop;
      else
         Worker_Pools.Execute (Pool.all, Work, Parts);
      end if;
   end Execute;

   procedure Complete
     (P            : aliased in out Picture;
      Lists        : Reference_List;
      Later        : Reference_List;
      QP           : QP_Range;
      Is_Reference : Boolean;
      Pool         : Worker_Pools.Pool_Access)
   is
      Filtering : aliased Row_Job (P'Unchecked_Access, P.Height_MBs - 1);
      Borders   : aliased Border_Job (P'Unchecked_Access);
      Halving   : aliased Halves_Job (P'Unchecked_Access);
   begin
      --  Below 16 the filter does nothing.
      if AVC_Tables.Alpha (QP) > 0 then
         Filtering.Lists := Lists;
         Filtering.Later := Later;
         Filtering.QP := QP;
         Execute (Pool, Filtering, P.Height_MBs);
      end if;
      if Is_Reference then
         Execute (Pool, Borders, P.Height_MBs);
         Execute (Pool, Halving, P.Height_MBs);
      end if;
   end Complete;

   function Locate (P : Picture; X, Y : Natural; V_X, V_Y : Integer) return Source is
      Part_X : constant Natural := V_X mod 4;
      Part_Y : constant Natural := V_Y mod 4;
      F      : constant Natural :=
        P.Origin + (Y + (V_Y - Part_Y) / 4) * P.Stride + X + (V_X - Part_X) / 4;
      --  The plane with half samples across and its row, and that with half samples down and its column.
      Row    : constant Natural := (if Part_Y = 3 then F + P.Stride else F);
      Column : constant Natural := (if Part_X = 3 then F + 1 else F);
   begin
      if Part_X mod 2 = 0 and then Part_Y mod 2 = 0 then
         return (False, Shift_Index (Part_X / 2 + Part_Y), 0, F, 0);
      elsif Part_Y = 0 then
         return (True, 0, 1, Column, F);
      elsif Part_X = 0 then
         return (True, 0, 2, Row, F);
      elsif Part_X = 2 then
         return (True, 1, 3, Row, F);
      elsif Part_Y = 2 then
         return (True, 2, 3, Column, F);
      else
         return (True, 1, 2, Row, Column);
      end if;
   end Locate;

end Videolib.Internal.Encoders.AVC_Pictures;
