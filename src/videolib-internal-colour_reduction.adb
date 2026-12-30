with Ada.Unchecked_Deallocation;

package body Videolib.Internal.Colour_Reduction is

   use type Byte;
   use type Byte_Offset;

   procedure Release is new Ada.Unchecked_Deallocation (Storage, Storage_Access);

   procedure Free (Item : in out Workspace) is
   begin
      Release (Item.Data);
   end Free;

   type Channel is (Red, Green, Blue);

   --  A colour as numbers.
   type Point is array (Channel) of Integer;

   function Cell_Of (P : Point) return Cell_Number is (P (Red) / 4 * 4_096 + P (Green) / 4 * 64 + P (Blue) / 4);

   function Level_Of (Cell : Cell_Number; C : Channel) return Natural is
     (case C is when Red => Cell / 4_096, when Green => Cell / 64 mod 64, when Blue => Cell mod 64);

   function Part (S : Sum; C : Channel) return Integer_64 is
     (case C is when Red => S.Red, when Green => S.Green, when Blue => S.Blue);

   function "+" (A, B : Sum) return Sum is (A.Count + B.Count, A.Red + B.Red, A.Green + B.Green, A.Blue + B.Blue);
   function "-" (A, B : Sum) return Sum is (A.Count - B.Count, A.Red - B.Red, A.Green - B.Green, A.Blue - B.Blue);

   function Middle (S : Sum) return Point is
     ([for C in Channel => Integer ((Part (S, C) + S.Count / 2) / S.Count)]);

   --  The part of the squared error that a split takes away is what the squares of the sums over the counts gain.
   --  A picture has fewer than 2 ** 32 pixels, so a sum is below 2 ** 40; the quotient and remainder keep the square
   --  within 64 bits.
   function Square_Over_Count (S : Sum) return Integer_64 is
      Total : Integer_64 := 0;
   begin
      for C in Channel loop
         declare
            Whole : constant Integer_64 := Part (S, C) / S.Count;
            Rest  : constant Integer_64 := Part (S, C) mod S.Count;
         begin
            Total := Total + Whole * Whole * S.Count + 2 * Whole * Rest + Rest * Rest / S.Count;
         end;
      end loop;
      return Total;
   end Square_Over_Count;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures with few colours

   --  An open hash table of 24-bit colours, four times as large as they may be.
   subtype Bucket is Natural range 0 .. 1_023;
   type Key_Table is array (Bucket) of Integer;
   type Number_Table is array (Bucket) of Byte;

   procedure Try_Exact
     (Source  : Pixels;
      First   : Natural;       --  the number of the first colour that is free
      Colours : in out Palette;
      Count   : in out Natural;
      Into    : out Index_Array;
      Good    : out Boolean)
   is
      Keys    : Key_Table := [others => -1];
      Numbers : Number_Table := [others => 0];
      K       : Byte_Offset := Source'First;
   begin
      Good := True;
      Count := First;
      for Pixel of Into loop
         if Source (K + 3) = 0 then
            Pixel := 0;
         else
            declare
               Key   : constant Natural :=
                 Natural (Source (K)) * 65_536 + Natural (Source (K + 1)) * 256 + Natural (Source (K + 2));
               Place : Bucket :=
                 Natural (Shift_Right (Unsigned_32 (Key) * 16#9E37_79B1#, 22));
            begin
               while Keys (Place) not in -1 | Key loop
                  Place := (Place + 1) mod 1_024;
               end loop;
               if Keys (Place) = -1 then
                  if Count = 256 then
                     Good := False;
                     Pixel := 0;
                     return;
                  end if;
                  Keys (Place) := Key;
                  Numbers (Place) := Byte (Count);
                  Colours (Byte (Count)) := (Source (K), Source (K + 1), Source (K + 2));
                  Count := Count + 1;
               end if;
               Pixel := Numbers (Place);
            end;
         end if;
         K := K + 4;
      end loop;
   end Try_Exact;

   ---------------------------------------------------------------------------------------------------------------
   --  Others

   --  The cells Sorted (First .. Last), and how to split them best.
   type Box is record
      First, Last : Cell_Number := 0;
      Total       : Sum;
      Gain        : Integer_64 := 0;   --  0 when it cannot be split
      Axis        : Channel := Red;
      Cut         : Natural := 0;      --  the highest level of the lower part
   end record;

   procedure Plan_Split (D : Storage; B : in out Box) is
      type Level_Sums is array (0 .. 63) of Sum;
      Whole : constant Integer_64 := Square_Over_Count (B.Total);
   begin
      B.Gain := 0;
      if B.First = B.Last then
         return;
      end if;
      for C in Channel loop
         declare
            Levels : Level_Sums := [others => (others => 0)];
            Below  : Sum;
         begin
            for K in B.First .. B.Last loop
               declare
                  L : Sum renames Levels (Level_Of (D.Sorted (K), C));
               begin
                  L := L + D.Sums (D.Sorted (K));
               end;
            end loop;
            for Level in 0 .. 62 loop
               Below := Below + Levels (Level);
               exit when Below.Count = B.Total.Count;
               if Levels (Level).Count > 0 then
                  declare
                     Gain : constant Integer_64 :=
                       Square_Over_Count (Below) + Square_Over_Count (B.Total - Below) - Whole;
                  begin
                     if Gain > B.Gain then
                        B.Gain := Gain;
                        B.Axis := C;
                        B.Cut := Level;
                     end if;
                  end;
               end if;
            end loop;
         end;
      end loop;
   end Plan_Split;

   --  Split B; its upper part becomes Upper.
   procedure Split (D : in out Storage; B : in out Box; Upper : out Box) is
      Low  : Natural := B.First;
      High : Integer := B.Last;
      Held : Cell_Number;
      S    : Sum;
   begin
      while Low <= High loop
         if Level_Of (D.Sorted (Low), B.Axis) <= B.Cut then
            S := S + D.Sums (D.Sorted (Low));
            Low := Low + 1;
         else
            Held := D.Sorted (Low);
            D.Sorted (Low) := D.Sorted (High);
            D.Sorted (High) := Held;
            High := High - 1;
         end if;
      end loop;
      Upper := (First => Low, Last => B.Last, Total => B.Total - S, others => <>);
      B := (First => B.First, Last => Low - 1, Total => S, others => <>);
      Plan_Split (D, B);
      Plan_Split (D, Upper);
   end Split;

   type Point_Array is array (Byte range <>) of Point;

   --  The nearest of the colours, by the squared distance.
   function Nearest (P : Point; Points : Point_Array) return Byte is
      Best   : Natural := Natural'Last;
      Result : Byte := Points'First;
   begin
      for K in Points'Range loop
         declare
            G : constant Integer := P (Green) - Points (K) (Green);
            R : constant Integer := P (Red) - Points (K) (Red);
            B : constant Integer := P (Blue) - Points (K) (Blue);
            Distance : constant Natural := G * G + R * R + B * B;
         begin
            if Distance < Best then
               Best := Distance;
               Result := K;
            end if;
         end;
      end loop;
      return Result;
   end Nearest;

   --  Floyd and Steinberg.
   procedure Map_Dithered
     (D : in out Storage; Source : Pixels; Width : Positive; Points : Point_Array; Into : out Index_Array)
   is
      --  What the pixels of this row and the next get from others, in sixteenths; a border on both sides.
      type Error_Row is array (Integer range <>) of Point;
      type Two_Rows is array (0 .. 1) of Error_Row (-1 .. Width);
      Errors : Two_Rows := [others => [others => [others => 0]]];
      Height : constant Natural := Into'Length / Width;
   begin
      for Y in 0 .. Height - 1 loop
         declare
            Now     : Error_Row renames Errors (Y mod 2);
            Next    : Error_Row renames Errors (1 - Y mod 2);
            Forward : constant Integer := (if Y mod 2 = 0 then 1 else -1);
         begin
            Next := [others => [others => 0]];
            for N in 0 .. Width - 1 loop
               declare
                  X     : constant Natural := (if Forward = 1 then N else Width - 1 - N);
                  Place : constant Natural := Y * Width + X;
                  K     : constant Byte_Offset := Source'First + 4 * Byte_Offset (Place);
                  P     : Point;
                  Cell  : Cell_Number;
                  E     : Integer;
               begin
                  if Source (K + 3) = 0 then
                     Into (Into'First + Place) := 0;
                  else
                     P := [Integer (Source (K)), Integer (Source (K + 1)), Integer (Source (K + 2))];
                     for C in Channel loop
                        P (C) := Integer'Max (0, Integer'Min (255, P (C) + Now (X) (C) / 16));
                     end loop;
                     Cell := Cell_Of (P);
                     if D.Nearest (Cell) < 0 then
                        D.Nearest (Cell) :=
                          Integer_16 (Nearest ([for C in Channel => 4 * Level_Of (Cell, C) + 2], Points));
                     end if;
                     Into (Into'First + Place) := Byte (D.Nearest (Cell));
                     for C in Channel loop
                        E := P (C) - Points (Byte (D.Nearest (Cell))) (C);
                        Now (X + Forward) (C) := Now (X + Forward) (C) + 7 * E;
                        Next (X - Forward) (C) := Next (X - Forward) (C) + 3 * E;
                        Next (X) (C) := Next (X) (C) + 5 * E;
                        Next (X + Forward) (C) := Next (X + Forward) (C) + E;
                     end loop;
                  end if;
               end;
            end loop;
         end;
      end loop;
   end Map_Dithered;

   procedure Reduce
     (Item        : in out Workspace;
      Source      : Pixels;
      Width       : Positive;
      Rounds      : Natural;
      Dither      : Boolean;
      Colours     : out Palette;
      Count       : out Positive;
      Transparent : out Boolean;
      Into        : out Index_Array)
   is
      Good  : Boolean;
      Found : Natural := 0;
   begin
      Colours := [others => <>];
      Transparent := (for some K in 1 .. Byte_Offset (Into'Length) => Source (Source'First + 4 * K - 1) = 0);
      Try_Exact (Source, (if Transparent then 1 else 0), Colours, Found, Into, Good);
      if Good then
         Count := Positive'Max (Found, 1);
         return;
      end if;

      if Item.Data = null then
         Item.Data := new Storage;
      end if;
      declare
         D      : Storage renames Item.Data.all;
         First  : constant Byte := (if Transparent then 1 else 0);
         Points : Point_Array (First .. 255) := [others => [others => 0]];
         Boxes  : array (Byte range First .. 255) of Box;
         Last   : Byte := First;
         K      : Byte_Offset := Source'First;
      begin
         --  Forget the last picture.
         for N in 0 .. D.Cells - 1 loop
            D.Sums (D.Used (N)) := (others => 0);
         end loop;
         D.Cells := 0;
         D.Nearest := [others => -1];

         for N in 1 .. Into'Length loop
            if Source (K + 3) /= 0 then
               declare
                  P    : constant Point := [Integer (Source (K)), Integer (Source (K + 1)), Integer (Source (K + 2))];
                  Cell : constant Cell_Number := Cell_Of (P);
                  S    : Sum renames D.Sums (Cell);
               begin
                  if S.Count = 0 then
                     D.Used (D.Cells) := Cell;
                     D.Cells := D.Cells + 1;
                  end if;
                  S := (S.Count + 1, S.Red + Integer_64 (P (Red)), S.Green + Integer_64 (P (Green)),
                        S.Blue + Integer_64 (P (Blue)));
               end;
            end if;
            K := K + 4;
         end loop;

         D.Sorted (0 .. D.Cells - 1) := D.Used (0 .. D.Cells - 1);
         Boxes (First) := (First => 0, Last => D.Cells - 1, others => <>);
         for N in 0 .. D.Cells - 1 loop
            Boxes (First).Total := Boxes (First).Total + D.Sums (D.Used (N));
         end loop;
         Plan_Split (D, Boxes (First));
         while Last < 255 loop
            declare
               Best : Byte := First;
            begin
               for B in First .. Last loop
                  if Boxes (B).Gain > Boxes (Best).Gain then
                     Best := B;
                  end if;
               end loop;
               exit when Boxes (Best).Gain = 0;
               Last := Last + 1;
               Split (D, Boxes (Best), Boxes (Last));
            end;
         end loop;
         for B in First .. Last loop
            Points (B) := Middle (Boxes (B).Total);
         end loop;

         for Round in 0 .. Rounds loop
            declare
               Sums : array (First .. Last) of Sum;
               Mine : Byte;
            begin
               for N in 0 .. D.Cells - 1 loop
                  Mine := Nearest (Middle (D.Sums (D.Used (N))), Points (First .. Last));
                  D.Nearest (D.Used (N)) := Integer_16 (Mine);
                  Sums (Mine) := Sums (Mine) + D.Sums (D.Used (N));
               end loop;
               exit when Round = Rounds;
               for B in First .. Last loop
                  if Sums (B).Count > 0 then
                     Points (B) := Middle (Sums (B));
                  end if;
               end loop;
            end;
         end loop;

         for B in First .. Last loop
            Colours (B) := (Byte (Points (B) (Red)), Byte (Points (B) (Green)), Byte (Points (B) (Blue)));
         end loop;
         Count := Natural (Last) + 1;
         if Dither then
            Map_Dithered (D, Source, Width, Points (First .. Last), Into);
         else
            K := Source'First;
            for Pixel of Into loop
               Pixel :=
                 (if Source (K + 3) = 0 then 0
                  else Byte (D.Nearest (Cell_Of ([Integer (Source (K)), Integer (Source (K + 1)),
                                                  Integer (Source (K + 2))]))));
               K := K + 4;
            end loop;
         end if;
      end;
   end Reduce;

end Videolib.Internal.Colour_Reduction;
