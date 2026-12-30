with Ada.Containers;
with Ada.Streams;
with Interfaces;

package body Videolib.Internal.Network.File_Indexes is

   use type Ada.Containers.Count_Type;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_64;

   --  Count bytes from Place on, the highest first; Place is inside Data as far as needed.
   function Number (Data : Byte_Array; Place : Byte_Offset; Count : Positive) return Interfaces.Unsigned_64 is
      Result : Interfaces.Unsigned_64 := 0;
   begin
      for K in 0 .. Byte_Offset (Count) - 1 loop
         Result := Interfaces.Shift_Left (Result, 8) or Interfaces.Unsigned_64 (Data (Place + K));
      end loop;
      return Result;
   end Number;

   --  Larger values than this are refused, so that sums cannot overflow.
   Largest : constant := 2 ** 62;

   procedure Read_Boxes
     (Data   : Byte_Array;
      Origin : Byte_Count;
      Scale  : out Natural_64;
      Pieces : out Piece_Vectors.Vector;
      Start  : out Byte_Count;
      Need   : out Byte_Count;
      Status : out Status_Code)
   is
      Next  : Byte_Offset := Data'First;
      Size  : Interfaces.Unsigned_64;
      Head  : Byte_Offset;
      Left  : Byte_Offset;

      function Is_Kind (Name : String) return Boolean is
        (for all K in Name'Range =>
           Character'Val (Data (Next + 3 + Byte_Offset (K - Name'First + 1))) = Name (K));

      procedure Want (Count : Interfaces.Unsigned_64) is
      begin
         Need := Byte_Count (Next - Data'First) + Byte_Count (Count);
         Status := Need_Input;
      end Want;

      procedure Read_Index (Past : Byte_Offset) is
         Place   : Byte_Offset := Next + Head;
         Version : Interfaces.Unsigned_64;
         Wide    : Positive;
         Time    : Interfaces.Unsigned_64;
         From    : Interfaces.Unsigned_64;
         Count   : Interfaces.Unsigned_64;
         One     : Piece;
      begin
         if Past - Place < 24 then
            Status := Malformed;
            return;
         end if;
         Version := Number (Data, Place, 1);
         Scale := Natural_64 (Number (Data, Place + 8, 4));
         Place := Place + 12;
         Wide := (if Version = 0 then 4 else 8);
         if Version > 1 or else Scale = 0 or else Past - Place < Byte_Offset (2 * Wide + 4) then
            Status := Malformed;
            return;
         end if;
         Time := Number (Data, Place, Wide);
         From := Number (Data, Place + Byte_Offset (Wide), Wide);
         Place := Place + Byte_Offset (2 * Wide + 2);
         Count := Number (Data, Place, 2);
         Place := Place + 2;
         if Time >= Largest or else From >= Largest or else Past - Place < Byte_Offset (Count) * 12 then
            Status := Malformed;
            return;
         end if;
         From := From + Interfaces.Unsigned_64 (Origin) + Interfaces.Unsigned_64 (Past - Data'First);
         for K in 1 .. Count loop
            One.Nested := Number (Data, Place, 1) >= 128;
            One.First := Byte_Count (From);
            One.Count := Byte_Count (Number (Data, Place, 4) mod 2 ** 31);
            One.Time := Natural_64 (Time);
            One.Length := Natural_64 (Number (Data, Place + 4, 4));
            if One.Count = 0 then
               Status := Malformed;
               return;
            end if;
            --  A piece without a duration adds nothing to the timeline.
            if One.Length > 0 then
               Pieces.Append (One);
            end if;
            From := From + Interfaces.Unsigned_64 (One.Count);
            Time := Time + Interfaces.Unsigned_64 (One.Length);
            Place := Place + 12;
         end loop;
         Status := (if Pieces.Is_Empty then Malformed else Ok);
      end Read_Index;
   begin
      Scale := 1;
      Pieces := Piece_Vectors.Empty_Vector;
      Start := 0;
      Need := 0;
      Status := Unknown_Format;
      if Origin >= Largest then
         Status := Malformed;
         return;
      end if;
      loop
         Left := Data'Last - Next + 1;
         if Left < 8 then
            Want (16);
            return;
         end if;
         Size := Number (Data, Next, 4);
         Head := 8;
         if Size = 1 then
            if Left < 16 then
               Want (16);
               return;
            end if;
            Size := Number (Data, Next + 8, 8);
            Head := 16;
         end if;
         if (for some K in Byte_Offset range 4 .. 7 => Data (Next + K) not in 32 .. 126) then
            Status := Unknown_Format;
            return;
         elsif Is_Kind ("moof") or else Is_Kind ("mdat") then
            Status := Unknown_Format;
            return;
         elsif Size < Interfaces.Unsigned_64 (Head) or else Size >= Largest then
            Status := Malformed;
            return;
         elsif Size > Interfaces.Unsigned_64 (Left) then
            Want (Size + (if Is_Kind ("sidx") then 0 else 1_024));
            return;
         elsif Is_Kind ("sidx") then
            Start := Origin + Byte_Count (Next - Data'First);
            Read_Index (Next + Byte_Offset (Size));
            return;
         end if;
         Next := Next + Byte_Offset (Size);
      end loop;
   end Read_Boxes;

   ------------------------------------------------------------------------------------------------------------

   --  An EBML element: its identifier with the marker, where its content begins, and where it ends; Open for a
   --  size that is not known.
   type Element is record
      Id    : Interfaces.Unsigned_64 := 0;
      First : Byte_Offset := 0;
      Past  : Byte_Offset := 0;
      Open  : Boolean := False;
      Good  : Boolean := False;
   end record;

   --  The element at Place in Data (.. Past - 1). One whose content goes on behind Past ends there.
   function Element_At (Data : Byte_Array; Place, Past : Byte_Offset) return Element is
      Result : Element;
      First  : Interfaces.Unsigned_64;
      Width  : Positive := 1;
      Size   : Interfaces.Unsigned_64;

      procedure Get_Width (Most : Positive; Good : out Boolean) is
      begin
         First := Interfaces.Unsigned_64 (Data (Result.First));
         Width := 1;
         while Width <= Most and then First < Interfaces.Shift_Left (1, 8 - Width) loop
            Width := Width + 1;
         end loop;
         Good := Width <= Most and then Past - Result.First >= Byte_Offset (Width);
      end Get_Width;

      Good : Boolean;
   begin
      Result.First := Place;
      if Place >= Past then
         return Result;
      end if;
      Get_Width (4, Good);
      if not Good then
         return Result;
      end if;
      Result.Id := Number (Data, Place, Width);
      Result.First := Place + Byte_Offset (Width);
      if Result.First >= Past then
         return Result;
      end if;
      Get_Width (8, Good);
      if not Good then
         return Result;
      end if;
      Size := Number (Data, Result.First, Width) and (Interfaces.Shift_Left (1, 7 * Width) - 1);
      Result.Open := Size = Interfaces.Shift_Left (1, 7 * Width) - 1;
      Result.First := Result.First + Byte_Offset (Width);
      Result.Good := True;
      Result.Past :=
        (if Result.Open or else Size > Interfaces.Unsigned_64 (Past - Result.First) then Past
         else Result.First + Byte_Offset (Size));
      return Result;
   end Element_At;

   procedure Read_Cues
     (Head   : Byte_Array;
      Cues   : Byte_Array;
      Scale  : out Natural_64;
      Pieces : out Piece_Vectors.Vector;
      Status : out Status_Code)
   is
      Past    : constant Byte_Offset := Head'Last + 1;
      E       : Element := Element_At (Head, Head'First, Past);
      Inner   : Element;
      Place   : Byte_Offset;
      Base    : Byte_Count;
      Unit    : Interfaces.Unsigned_64 := 1_000_000;

      --  An unsigned number of an element; Good is cleared when it is none.
      function Value (Data : Byte_Array; Of_Element : Element; Good : in out Boolean)
         return Interfaces.Unsigned_64
      is
         Count : constant Byte_Offset := Of_Element.Past - Of_Element.First;
         Result : Interfaces.Unsigned_64 := 0;
      begin
         if Count in 1 .. 8 then
            Result := Number (Data, Of_Element.First, Positive (Count));
         end if;
         Good := Good and then Count in 1 .. 8 and then Result < Largest;
         return (if Good then Result else 0);
      end Value;

      Good : Boolean := True;
   begin
      Scale := 1_000;
      Pieces := Piece_Vectors.Empty_Vector;
      Status := Unknown_Format;
      if not E.Good or else E.Id /= 16#1A45_DFA3# then
         return;
      end if;
      E := Element_At (Head, E.Past, Past);
      if not E.Good or else E.Id /= 16#1853_8067# then
         return;
      end if;
      Base := Byte_Count (E.First - Head'First);
      Place := E.First;
      while Place < Past loop
         E := Element_At (Head, Place, Past);
         exit when not E.Good or else E.Id = 16#1F43_B675#;
         if E.Id = 16#1549_A966# then
            Place := E.First;
            while Place < E.Past loop
               Inner := Element_At (Head, Place, E.Past);
               exit when not Inner.Good;
               if Inner.Id = 16#2AD7B1# then
                  Unit := Value (Head, Inner, Good);
               end if;
               Place := Inner.Past;
            end loop;
         end if;
         Place := E.Past;
      end loop;
      Status := Malformed;
      if not Good or else Unit not in 1 .. 1_000_000_000 or else 1_000_000_000 mod Unit /= 0 then
         return;
      end if;
      Scale := Natural_64 (1_000_000_000 / Unit);

      E := Element_At (Cues, Cues'First, Cues'Last + 1);
      if not E.Good or else E.Id /= 16#1C53_BB6B# then
         return;
      end if;
      Place := E.First;
      while Place < E.Past loop
         declare
            Point     : constant Element := Element_At (Cues, Place, E.Past);
            Within    : Byte_Offset := Point.First;
            One       : Piece;
            Has_Time  : Boolean := False;
            Has_Place : Boolean := False;
         begin
            if not Point.Good then
               return;
            end if;
            if Point.Id = 16#BB# then
               while Within < Point.Past loop
                  Inner := Element_At (Cues, Within, Point.Past);
                  if not Inner.Good then
                     return;
                  end if;
                  if Inner.Id = 16#B3# then
                     One.Time := Natural_64 (Value (Cues, Inner, Good));
                     Has_Time := True;
                  elsif Inner.Id = 16#B7# and then not Has_Place then
                     declare
                        Deep : Byte_Offset := Inner.First;
                        Leaf : Element;
                     begin
                        while Deep < Inner.Past loop
                           Leaf := Element_At (Cues, Deep, Inner.Past);
                           if not Leaf.Good then
                              return;
                           end if;
                           if Leaf.Id = 16#F1# then
                              One.First := Base + Byte_Count (Value (Cues, Leaf, Good));
                              Has_Place := True;
                           end if;
                           Deep := Leaf.Past;
                        end loop;
                     end;
                  end if;
                  Within := Inner.Past;
               end loop;
               if not Good or else not Has_Time or else not Has_Place then
                  return;
               elsif Pieces.Length >= Max_Pieces then
                  Status := Over_Limit;
                  return;
               end if;
               if Pieces.Is_Empty then
                  Pieces.Append (One);
               else
                  declare
                     Before : Piece := Pieces.Last_Element;
                  begin
                     if One.Time < Before.Time or else One.First < Before.First then
                        return;
                     elsif One.Time > Before.Time and then One.First > Before.First then
                        Before.Count := One.First - Before.First;
                        Before.Length := One.Time - Before.Time;
                        Pieces.Replace_Element (Pieces.Last_Index, Before);
                        Pieces.Append (One);
                     end if;
                     --  Else another point of the same cluster.
                  end;
               end if;
            end if;
            Place := Point.Past;
         end;
      end loop;
      Status := (if Pieces.Is_Empty then Malformed else Ok);
   end Read_Cues;

   procedure Set_Free (Data : in out Byte_Array) is
      Past  : constant Byte_Offset := Data'Last + 1;
      E     : Element := Element_At (Data, Data'First, Past);
      Place : Byte_Offset;
      Rest  : Byte_Offset;
   begin
      if not E.Good or else E.Id /= 16#1A45_DFA3# then
         return;
      end if;
      Place := E.Past;
      E := Element_At (Data, Place, Past);
      if not E.Good or else E.Id /= 16#1853_8067# then
         return;
      end if;
      --  The size keeps its width; all of its value bits set mean unknown.
      Data (Place + 4) := Data (Place + 4) or (2 ** (8 - Natural (E.First - Place - 4)) - 1);
      Data (Place + 5 .. E.First - 1) := [others => 255];
      Place := E.First;
      while Place < Past loop
         E := Element_At (Data, Place, Past);
         exit when not E.Good or else E.Id = 16#1F43_B675#;
         if E.Id = 16#114D_9B74# then
            --  A void element of the same size, whose own size takes four bytes.
            Rest := E.Past - Place - 5;
            Data (Place) := 16#EC#;
            Data (Place + 1) := 16#10# or Ada.Streams.Stream_Element (Rest / 2 ** 24 mod 16);
            Data (Place + 2) := Ada.Streams.Stream_Element (Rest / 2 ** 16 mod 256);
            Data (Place + 3) := Ada.Streams.Stream_Element (Rest / 2 ** 8 mod 256);
            Data (Place + 4) := Ada.Streams.Stream_Element (Rest mod 256);
         end if;
         Place := E.Past;
      end loop;
   end Set_Free;

end Videolib.Internal.Network.File_Indexes;
