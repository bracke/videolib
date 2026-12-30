with Interfaces;

package body Videolib.Internal.Encoders.Lookahead is

   use Interfaces;
   use type Worker_Pools.Pool_Access;

   Border : constant := 24;

   function Blocks (V : Positive) return Positive is ((V + 15) / 16);

   function Size_Of (Width, Height : Positive) return Byte_Count is
     (Byte_Count (Blocks (Width) * 8 + 2 * Border) * Byte_Count (Blocks (Height) * 8 + 2 * Border));

   procedure Allocate (S : in out Sketch; Width, Height : Positive) is
   begin
      Free (S);
      S.Wide := Blocks (Width) * 8;
      S.High := Blocks (Height) * 8;
      S.Stride := S.Wide + 2 * Border;
      S.Origin := Border * S.Stride + Border;
      S.Data := new Pixel_Array (0 .. S.Stride * (S.High + 2 * Border) - 1);
   end Allocate;

   procedure Free (S : in out Sketch) is
   begin
      Stills.Release (S.Data);
   end Free;

   procedure Draw (S : in out Sketch; From : Stills.Still) is
      Data : Pixel_Array renames S.Data.all;
      F    : Natural;
   begin
      for Y in 0 .. S.High - 1 loop
         F := S.Origin + Y * S.Stride;
         Measures.Shrink (From.Planes (0).all, 2 * Y * From.Wide, From.Wide, S.Wide, Data, F);
         Data (F - Border .. F - 1) := [others => Data (F)];
         Data (F + S.Wide .. F + S.Wide + Border - 1) := [others => Data (F + S.Wide - 1)];
      end loop;
      for Y in 0 .. Border - 1 loop
         Data (Y * S.Stride .. (Y + 1) * S.Stride - 1) := Data (Border * S.Stride .. (Border + 1) * S.Stride - 1);
         F := (Border + S.High + Y) * S.Stride;
         Data (F .. F + S.Stride - 1) :=
           Data ((Border + S.High - 1) * S.Stride .. (Border + S.High) * S.Stride - 1);
      end loop;
   end Draw;

   type Step_List is array (Positive range <>) of Positive;
   type Offset is array (1 .. 2) of Integer;
   type Offset_List is array (Positive range <>) of Offset;
   Around : constant Offset_List := [[1, 0], [-1, 0], [0, 1], [0, -1]];

   type Row_Costs is array (Natural range <>) of Costs;

   type Row_Job (This, Before : not null access constant Sketch; Last_Row : Natural) is
     limited new Worker_Pools.Job with record
      Results : Row_Costs (0 .. Last_Row);
   end record;

   overriding procedure Run (Item : in out Row_Job; Part : Natural);

   overriding procedure Run (Item : in out Row_Job; Part : Natural) is
      S      : Sketch renames Item.This.all;
      A      : Pixel_Array renames S.Data.all;
      B      : Pixel_Array renames Item.Before.Data.all;
      Sum    : Costs;
      M_X, M_Y : Integer := 0;
      Flat   : Pixel_Array (0 .. 63);

      function Alone (P : Natural) return Natural is
         Least : Natural;
         Mean  : Natural := 8;
      begin
         --  From the row above, the column to the left and their mean, in the source itself.
         for I in 0 .. 7 loop
            Mean := Mean + Natural (A (P - S.Stride + I)) + Natural (A (P + I * S.Stride - 1));
         end loop;
         Flat := [others => Unsigned_8 (Mean / 16)];
         Least := Measures.Transformed (A, P, S.Stride, Flat, 0, 8, 8, 8);
         for I in 0 .. 7 loop
            Flat (8 * I .. 8 * I + 7) := A (P - S.Stride .. P - S.Stride + 7);
         end loop;
         Least := Natural'Min (Least, Measures.Transformed (A, P, S.Stride, Flat, 0, 8, 8, 8));
         for I in 0 .. 7 loop
            Flat (8 * I .. 8 * I + 7) := [others => A (P + I * S.Stride - 1)];
         end loop;
         return Natural'Min (Least, Measures.Transformed (A, P, S.Stride, Flat, 0, 8, 8, 8));
      end Alone;

      function Moved (X, Y : Natural; P : Natural) return Natural is
         Least : Natural;

         function Within (D_X, D_Y : Integer) return Boolean is
           (X + D_X >= 4 - Border and then X + D_X + 8 <= S.Wide + Border - 4
            and then Y + D_Y >= 4 - Border and then Y + D_Y + 8 <= S.High + Border - 4);

         function At_Vector (D_X, D_Y : Integer) return Natural is
           (Measures.Difference (A, P, S.Stride, B, P + D_Y * S.Stride + D_X, S.Stride, 8, 8));

         Try     : Natural;
         C_X, C_Y : Integer;
         Better  : Boolean;
      begin
         if not Within (M_X, M_Y) then
            M_X := 0;
            M_Y := 0;
         end if;
         Least := At_Vector (M_X, M_Y);
         Try := At_Vector (0, 0);
         if Try <= Least then
            Least := Try;
            M_X := 0;
            M_Y := 0;
         end if;
         for Step of Step_List'[4, 2, 1] loop
            for Turn in 1 .. 8 loop
               Better := False;
               C_X := M_X;
               C_Y := M_Y;
               for D of Around loop
                  if Within (C_X + D (1) * Step, C_Y + D (2) * Step) then
                     Try := At_Vector (C_X + D (1) * Step, C_Y + D (2) * Step);
                     if Try < Least then
                        Least := Try;
                        M_X := C_X + D (1) * Step;
                        M_Y := C_Y + D (2) * Step;
                        Better := True;
                     end if;
                  end if;
               end loop;
               exit when not Better;
            end loop;
         end loop;
         return Measures.Transformed (A, P, S.Stride, B, P + M_Y * S.Stride + M_X, S.Stride, 8, 8);
      end Moved;

      P, By_Itself, By_Motion : Natural;
   begin
      for Column in 0 .. S.Wide / 8 - 1 loop
         P := S.Origin + Part * 8 * S.Stride + Column * 8;
         By_Itself := Alone (P);
         By_Motion := Moved (Column * 8, Part * 8, P);
         Sum.Alone := Sum.Alone + Natural_64 (By_Itself);
         Sum.Moved := Sum.Moved + Natural_64 (Natural'Min (By_Itself, By_Motion));
         if By_Itself < By_Motion then
            Sum.Fresh := Sum.Fresh + 1;
         end if;
      end loop;
      Item.Results (Part) := Sum;
   end Run;

   function Compare (This, Before : aliased Sketch; Pool : Worker_Pools.Pool_Access) return Costs is
      Work   : aliased Row_Job (This'Access, Before'Access, This.High / 8 - 1);
      Result : Costs;
   begin
      if Pool = null then
         for Part in 0 .. Work.Last_Row loop
            Work.Run (Part);
         end loop;
      else
         Worker_Pools.Execute (Pool.all, Work, Work.Last_Row + 1);
      end if;
      for R of Work.Results loop
         Result.Alone := Result.Alone + R.Alone;
         Result.Moved := Result.Moved + R.Moved;
         Result.Fresh := Result.Fresh + R.Fresh;
      end loop;
      Result.Fresh := Natural
        (Natural_64 (Result.Fresh) * 1_000 / (Natural_64 (This.Wide / 8) * Natural_64 (This.High / 8)));
      return Result;
   end Compare;

end Videolib.Internal.Encoders.Lookahead;
