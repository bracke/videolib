with Ada.Unchecked_Deallocation;

package body Videolib.Internal.Image_Scaling is

   use type Ada.Streams.Stream_Element_Offset;

   type Value_Array is array (Natural range <>) of Float;
   type Value_Access is access Value_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Value_Array, Value_Access);

   --  The source pixels an output pixel takes, First .. Last, and the weights of the two at the ends; those
   --  between weigh Inner.
   type Span is record
      First, Last : Natural := 0;
      At_First    : Float := 1.0;
      At_Last     : Float := 0.0;
      Inner       : Float := 0.0;
   end record;

   function Span_Of (Position : Natural; Source, Target : Positive) return Span is
      Ratio : constant Long_Float := Long_Float (Source) / Long_Float (Target);
   begin
      if Target < Source then
         declare
            From  : constant Long_Float := Long_Float (Position) * Ratio;
            To    : constant Long_Float := Long_Float'Min (Long_Float (Source), From + Ratio);
            First : constant Natural := Natural'Min (Source - 1, Natural (Long_Float'Floor (From)));
            Last  : constant Natural :=
              Natural'Max (First, Natural'Min (Source - 1, Natural (Long_Float'Ceiling (To)) - 1));
         begin
            if First = Last then
               return (First, Last, 1.0, 0.0, 0.0);
            end if;
            return (First, Last, Float ((Long_Float (First + 1) - From) / Ratio),
                    Float ((To - Long_Float (Last)) / Ratio), Float (1.0 / Ratio));
         end;
      else
         declare
            Centre : constant Long_Float :=
              Long_Float'Max (0.0, Long_Float'Min (Long_Float (Source - 1),
                                                   (Long_Float (Position) + 0.5) * Ratio - 0.5));
            First  : constant Natural := Natural (Long_Float'Floor (Centre));
            Part   : constant Float := Float (Centre - Long_Float (First));
         begin
            if First = Source - 1 then
               return (First, First, 1.0, 0.0, 0.0);
            end if;
            return (First, First + 1, 1.0 - Part, Part, 0.0);
         end;
      end if;
   end Span_Of;

   procedure Scale
     (Source                     : Byte_Array;
      Source_Width, Source_Height : Positive;
      Target                     : out Byte_Array;
      Target_Width, Target_Height : Positive)
   is
      type Span_Table is array (Natural range <>) of Span;
      Columns : Span_Table (0 .. Target_Width - 1);
      --  One source row scaled across, premultiplied, and the sum for one output row.
      Row     : Value_Access := new Value_Array (0 .. 4 * Target_Width - 1);
      Sum     : Value_Access := new Value_Array (0 .. 4 * Target_Width - 1);
      --  Which source row Row holds.
      Held    : Integer := -1;

      function Get (From : Byte_Offset) return Float is
        (Float (Natural (Source (From)) + 256 * Natural (Source (From + 1))));

      procedure Load (Y : Natural) is
         Base : constant Byte_Offset := Source'First + Byte_Offset (Y) * Byte_Offset (Source_Width) * 8;
      begin
         if Held = Y then
            return;
         end if;
         Held := Y;
         for X in Columns'Range loop
            declare
               S   : Span renames Columns (X);
               Acc : array (0 .. 3) of Float := [others => 0.0];
            begin
               for K in S.First .. S.Last loop
                  declare
                     From   : constant Byte_Offset := Base + Byte_Offset (K) * 8;
                     Weight : constant Float :=
                       (if K = S.First then S.At_First elsif K = S.Last then S.At_Last else S.Inner);
                     Alpha  : constant Float := Get (From + 6) / 65_535.0 * Weight;
                  begin
                     Acc := [Acc (0) + Get (From) * Alpha, Acc (1) + Get (From + 2) * Alpha,
                             Acc (2) + Get (From + 4) * Alpha, Acc (3) + Alpha];
                  end;
               end loop;
               for C in Acc'Range loop
                  Row (4 * X + C) := Acc (C);
               end loop;
            end;
         end loop;
      end Load;

      procedure Put (To : Byte_Offset; Value : Float) is
         Code : constant Natural := Natural (Float'Max (0.0, Float'Min (65_535.0, Value)));
      begin
         Target (To) := Byte (Code mod 256);
         Target (To + 1) := Byte (Code / 256);
      end Put;
   begin
      for X in Columns'Range loop
         Columns (X) := Span_Of (X, Source_Width, Target_Width);
      end loop;
      for Y in 0 .. Target_Height - 1 loop
         declare
            S  : constant Span := Span_Of (Y, Source_Height, Target_Height);
            To : Byte_Offset := Target'First + Byte_Offset (Y) * Byte_Offset (Target_Width) * 8;
         begin
            Sum.all := [others => 0.0];
            for K in S.First .. S.Last loop
               Load (K);
               declare
                  Weight : constant Float :=
                    (if K = S.First then S.At_First elsif K = S.Last then S.At_Last else S.Inner);
               begin
                  for I in Sum'Range loop
                     Sum (I) := Sum (I) + Weight * Row (I);
                  end loop;
               end;
            end loop;
            for X in Columns'Range loop
               declare
                  Alpha : constant Float := Sum (4 * X + 3);
               begin
                  for C in 0 .. 2 loop
                     Put (To + 2 * Byte_Offset (C), (if Alpha > 0.000_001 then Sum (4 * X + C) / Alpha else 0.0));
                  end loop;
                  Put (To + 6, Alpha * 65_535.0);
               end;
               To := To + 8;
            end loop;
         end;
      end loop;
      Free (Row);
      Free (Sum);
   exception
      when others =>
         Free (Row);
         Free (Sum);
         raise;
   end Scale;

end Videolib.Internal.Image_Scaling;
