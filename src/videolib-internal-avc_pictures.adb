with Interfaces;
with Ada.Streams;
with Videolib.Internal.Bit_Readers;

package body Videolib.Internal.AVC_Pictures is

   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_32;

   --  The most bytes of a unit that are read.
   Set_Bytes   : constant := 4_096;
   Slice_Bytes : constant := 64;

   --  More than a slice header with weights for 64 pictures has.
   Header_Bytes : constant := 2_048;

   --  The payload of a unit without its header and emulation prevention bytes (7.3.1).
   function Plain (Unit : Byte_Array; Limit : Byte_Offset) return Byte_Array is
      Result : Byte_Array (1 .. Byte_Offset'Min (Unit'Length, Limit));
      Length : Byte_Offset := 0;
      Zeros  : Natural := 0;
   begin
      for I in Unit'First + 1 .. Unit'Last loop
         exit when Length = Result'Last;
         if Zeros >= 2 and then Unit (I) = 3 then
            Zeros := 0;
         else
            Length := Length + 1;
            Result (Length) := Unit (I);
            Zeros := (if Unit (I) = 0 then Zeros + 1 else 0);
         end if;
      end loop;
      return Result (1 .. Length);
   end Plain;

   --  An unsigned code number of at most Max; anything else fails.
   function Get (R : in out Bit_Readers.Reader; Max : Natural) return Natural is
      Value : constant Interfaces.Unsigned_32 := Bit_Readers.Read_UE (R);
   begin
      if Value > Interfaces.Unsigned_32 (Max) then
         Bit_Readers.Fail (R);
         return 0;
      end if;
      return Natural (Value);
   end Get;

   function Flag (R : in out Bit_Readers.Reader) return Boolean renames Bit_Readers.Read_Flag;

   procedure Skip_Lists (R : in out Bit_Readers.Reader; Count : Positive) is
      Last, Next : Integer;
   begin
      for I in 0 .. Count - 1 loop
         if Flag (R) then
            Last := 8;
            Next := 8;
            for J in 1 .. (if I < 6 then 16 else 64) loop
               if Next /= 0 then
                  Next := (Last + Integer (Bit_Readers.Read_SE (R)) mod 256) mod 256;
               end if;
               Last := (if Next = 0 then Last else Next);
            end loop;
         end if;
         exit when R.Failed;
      end loop;
   end Skip_Lists;

   --  Sample aspect ratios by aspect_ratio_idc (table E-1).
   type Pair is array (1 .. 2) of Natural;
   Aspects : constant array (Natural range 0 .. 16) of Pair :=
     [[0, 0], [1, 1], [12, 11], [10, 11], [16, 11], [40, 33], [24, 11], [20, 11], [32, 11], [80, 33], [18, 11],
      [15, 11], [64, 33], [160, 99], [4, 3], [3, 2], [2, 1]];

   procedure Read_Sequence_Set (Sets : in out Set_Store; Unit : Byte_Array; Id : out Natural; Good : out Boolean) is
      Data    : aliased constant Byte_Array := Plain (Unit, Set_Bytes);
      R       : Bit_Readers.Reader (Data'Access);
      Item    : Sequence_Set;
      Profile : Natural;
      Format  : Natural := 1;
      Ignored : Interfaces.Unsigned_32;
      Side    : constant := 1_024;
      Columns, Rows : Positive;
   begin
      Good := False;
      Profile := Natural (Bit_Readers.Read_Bits (R, 8));
      Ignored := Bit_Readers.Read_Bits (R, 16);
      Id := Get (R, 31);
      if Profile in 100 | 110 | 122 | 244 | 44 | 83 | 86 | 118 | 128 | 138 | 139 | 134 | 135 then
         Format := Get (R, 3);
         Item.Split := Format = 3 and then Flag (R);
         Item.Grey := Item.Split or else Format = 0;
         Ignored := Interfaces.Unsigned_32 (Get (R, 6) + Get (R, 6));
         Ignored := Bit_Readers.Read_Bits (R, 1);
         if Flag (R) then
            Skip_Lists (R, (if Format = 3 then 12 else 8));
         end if;
      end if;
      Item.Frame_Bits := 4 + Get (R, 12);
      Item.Order_Type := Get (R, 2);
      if Item.Order_Type = 0 then
         Item.Order_Bits := 4 + Get (R, 12);
      elsif Item.Order_Type = 1 then
         Item.Order_Fixed := Flag (R);
         Item.Order_Between := Integer (Bit_Readers.Read_SE (R));
         Item.Order_Below := Integer (Bit_Readers.Read_SE (R));
         Item.Order_Count := Get (R, 255);
         for I in 1 .. Item.Order_Count loop
            Item.Order_Offsets (I) := Integer (Bit_Readers.Read_SE (R));
         end loop;
      end if;
      Ignored := Bit_Readers.Read_UE (R);
      Ignored := Bit_Readers.Read_Bits (R, 1);
      Columns := 1 + Get (R, Side - 1);
      Rows := 1 + Get (R, Side - 1);
      Item.Frames_Only := Flag (R);
      if not Item.Frames_Only then
         Rows := 2 * Rows;
         Ignored := Bit_Readers.Read_Bits (R, 1);
      end if;
      Ignored := Bit_Readers.Read_Bits (R, 1);
      Item.Width := 16 * Columns;
      Item.Height := 16 * Rows;
      if Flag (R) then
         declare
            Unit_X : constant Positive := (if Item.Split or else Format in 0 | 3 then 1 else 2);
            Unit_Y : constant Positive := (if Format = 1 then 2 else 1) * (if Item.Frames_Only then 1 else 2);
            Across : constant Natural := Unit_X * (Get (R, 16 * Side) + Get (R, 16 * Side));
            Down   : constant Natural := Unit_Y * (Get (R, 32 * Side) + Get (R, 32 * Side));
         begin
            if Across >= Item.Width or else Down >= Item.Height then
               return;
            end if;
            Item.Width := Item.Width - Across;
            Item.Height := Item.Height - Down;
         end;
      end if;
      if Flag (R) then
         --  Video usability information (E.1.1) up to the timing.
         if Flag (R) then
            declare
               Code : constant Natural := Natural (Bit_Readers.Read_Bits (R, 8));
            begin
               if Code = 255 then
                  Item.Aspect_Width := Natural (Bit_Readers.Read_Bits (R, 16));
                  Item.Aspect_Height := Natural (Bit_Readers.Read_Bits (R, 16));
               elsif Code in Aspects'Range then
                  Item.Aspect_Width := Aspects (Code) (1);
                  Item.Aspect_Height := Aspects (Code) (2);
               end if;
            end;
         end if;
         if Flag (R) then
            Ignored := Bit_Readers.Read_Bits (R, 1);
         end if;
         if Flag (R) then
            Ignored := Bit_Readers.Read_Bits (R, 4);
            if Flag (R) then
               Ignored := Bit_Readers.Read_Bits (R, 24);
            end if;
         end if;
         if Flag (R) then
            Ignored := Bit_Readers.Read_UE (R);
            Ignored := Bit_Readers.Read_UE (R);
         end if;
         if Flag (R) then
            Item.Units := Natural_64 (Bit_Readers.Read_Bits (R, 32));
            Item.Scale := Natural_64 (Bit_Readers.Read_Bits (R, 32));
         end if;
         if R.Failed then
            --  Some encoders cut the usability information short; nothing here depends on it.
            Item.Units := 0;
            Item.Scale := 0;
            R.Failed := False;
         end if;
      end if;
      if R.Failed then
         return;
      end if;
      Item.Known := True;
      if (Unit (Unit'First) and 31) = 15 then
         Sets.Subsets (Id) := Brief (Item);
      else
         Sets.Sequences (Id) := Item;
      end if;
      Good := True;
   end Read_Sequence_Set;

   procedure Read_Picture_Set (Sets : in out Set_Store; Unit : Byte_Array; Good : out Boolean) is
      Data    : aliased constant Byte_Array := Plain (Unit, Byte_Offset'Last);
      R       : Bit_Readers.Reader (Data'Access);
      Item    : Picture_Set;
      Id      : Natural;
      Groups  : Positive;
      Ignored : Interfaces.Unsigned_32;
   begin
      Good := False;
      Id := Get (R, 255);
      Item.Sequence := Get (R, 31);
      Ignored := Bit_Readers.Read_Bits (R, 1);
      Item.Order_Present := Flag (R);
      Groups := 1 + Get (R, 7);
      if Groups > 1 then
         case Get (R, 6) is
            when 0 =>
               for I in 1 .. Groups loop
                  Ignored := Bit_Readers.Read_UE (R);
               end loop;
            when 2 =>
               for I in 1 .. 2 * (Groups - 1) loop
                  Ignored := Bit_Readers.Read_UE (R);
               end loop;
            when 3 .. 5 =>
               Ignored := Bit_Readers.Read_Bits (R, 1);
               Ignored := Bit_Readers.Read_UE (R);
            when 6 =>
               for I in 0 .. Get (R, 2 ** 18) loop
                  Ignored := Bit_Readers.Read_Bits (R, (if Groups <= 2 then 1 elsif Groups <= 4 then 2 else 3));
                  exit when R.Failed;
               end loop;
            when others =>
               null;
         end case;
      end if;
      Item.First_List := 1 + Get (R, 31);
      Item.Second_List := 1 + Get (R, 31);
      Item.Weighted := Flag (R);
      Item.Weighted_Pairs := Bit_Readers.Read_Bits (R, 2) = 1;
      for I in 1 .. 3 loop
         Ignored := Bit_Readers.Read_UE (R);
      end loop;
      Ignored := Bit_Readers.Read_Bits (R, 2);
      Item.Redundant := Flag (R);
      if R.Failed then
         return;
      end if;
      Item.Known := True;
      Sets.Pictures (Id) := Item;
      Good := True;
   end Read_Picture_Set;

   --  Read a slice header with the header byte Kind up to its redundant_pic_cnt.
   procedure Read_Start
     (R : in out Bit_Readers.Reader; Sets : Set_Store; Kind : Byte; Item : out Slice_Start; Layered : Boolean := False)
   is
      Ignored : Interfaces.Unsigned_32;
   begin
      Item := (others => <>);
      Item.Reference := Natural (Kind) / 32 mod 4;
      Item.IDR := Natural (Kind) mod 32 = 5;
      Ignored := Bit_Readers.Read_UE (R);
      Item.Kind := Get (R, 9) mod 5;
      Item.Intra := Item.Kind = 2;
      Item.Set := Get (R, 255);
      if R.Failed or else not Sets.Pictures (Item.Set).Known then
         return;
      end if;
      declare
         Picture  : Picture_Set renames Sets.Pictures (Item.Set);
         Sequence : constant Brief_Set :=
           (if Layered then Sets.Subsets (Picture.Sequence) else Brief (Sets.Sequences (Picture.Sequence)));
      begin
         if not Sequence.Known then
            return;
         end if;
         if Sequence.Split then
            Ignored := Bit_Readers.Read_Bits (R, 2);
         end if;
         Item.Frame := Natural (Bit_Readers.Read_Bits (R, Sequence.Frame_Bits));
         if not Sequence.Frames_Only then
            Item.Field := Flag (R);
            Item.Bottom := Item.Field and then Flag (R);
         end if;
         if Item.IDR then
            Item.IDR_Id := Get (R, 65_535);
         end if;
         if Sequence.Order_Type = 0 then
            Item.Order := Natural (Bit_Readers.Read_Bits (R, Sequence.Order_Bits));
            Item.Order_Range := 2 ** Sequence.Order_Bits;
            if Picture.Order_Present and then not Item.Field then
               Item.Order_Bottom := Integer (Bit_Readers.Read_SE (R));
            end if;
         elsif Sequence.Order_Type = 1 and then not Sequence.Order_Fixed then
            Item.Order_0 := Integer (Bit_Readers.Read_SE (R));
            if Picture.Order_Present and then not Item.Field then
               Item.Order_1 := Integer (Bit_Readers.Read_SE (R));
            end if;
         end if;
         Item.Redundant := Picture.Redundant and then Get (R, 127) > 0;
      end;
      Item.Known := not R.Failed;
   end Read_Start;

   function Read_Slice (Sets : Set_Store; Unit : Byte_Array) return Slice_Start is
      Data : aliased constant Byte_Array := Plain (Unit, Slice_Bytes);
      R    : Bit_Readers.Reader (Data'Access);
      Item : Slice_Start;
   begin
      if Unit'Length >= 2 then
         Read_Start (R, Sets, Unit (Unit'First), Item);
      end if;
      return Item;
   end Read_Slice;

   --  The bytes of a slice from the last one before its header on: the extension of scalable video is left out.
   function Slice_Of (Unit : Byte_Array) return Byte_Array is
     (Unit ((if Is_Layer_Slice (Unit) then Unit'First + 3 else Unit'First) .. Unit'Last));

   --  A header byte for such a slice, as Read_Start wants it: idr_flag stands in the extension.
   function Head_Of (Unit : Byte_Array) return Byte is
     (if Is_Layer_Slice (Unit)
      then (Unit (Unit'First) and 16#60#) or (if (Unit (Unit'First + 1) and 64) /= 0 then 5 else 1)
      else Unit (Unit'First));

   function Read_Layer_Slice (Sets : Set_Store; Unit : Byte_Array) return Slice_Start is
      Item : Slice_Start;
   begin
      if Is_Layer_Slice (Unit) then
         declare
            Data : aliased constant Byte_Array := Plain (Slice_Of (Unit), Slice_Bytes);
            R    : Bit_Readers.Reader (Data'Access);
         begin
            Read_Start (R, Sets, Head_Of (Unit), Item, Layered => True);
         end;
      end if;
      return Item;
   end Read_Layer_Slice;

   function Restarts_Order (Sets : Set_Store; Unit : Byte_Array) return Boolean is
      Layered : constant Boolean := Is_Layer_Slice (Unit);
      Data    : aliased constant Byte_Array := Plain (Slice_Of (Unit), Header_Bytes);
      R       : Bit_Readers.Reader (Data'Access);
      Item    : Slice_Start;
      Ignored : Interfaces.Unsigned_32;
      Lists   : Natural;
      Actives : array (1 .. 2) of Positive;
      Code    : Natural;

      procedure Skip (Count : Natural) is
      begin
         for I in 1 .. Count loop
            Ignored := Bit_Readers.Read_UE (R);
         end loop;
      end Skip;
   begin
      if Unit'Length < 2 then
         return False;
      end if;
      Read_Start (R, Sets, Head_Of (Unit), Item, Layered);
      if not Item.Known or else Item.IDR or else Item.Reference = 0 then
         return False;
      end if;
      declare
         Picture  : Picture_Set renames Sets.Pictures (Item.Set);
         Grey     : constant Boolean := not Layered and then Sets.Sequences (Picture.Sequence).Grey;
      begin
         Lists := (case Item.Kind is when 0 | 3 => 1, when 1 => 2, when others => 0);
         Actives := [Picture.First_List, Picture.Second_List];
         if Item.Kind = 1 then
            Ignored := Bit_Readers.Read_Bits (R, 1);
         end if;
         if Lists > 0 and then Flag (R) then
            for L in 1 .. Lists loop
               Actives (L) := 1 + Get (R, 31);
            end loop;
         end if;
         --  7.3.3.1.
         for L in 1 .. Lists loop
            if Flag (R) then
               loop
                  Code := Get (R, 3);
                  exit when Code = 3 or else R.Failed;
                  Skip (1);
               end loop;
            end if;
         end loop;
         --  7.3.3.2.
         if ((Picture.Weighted and then Lists = 1) or else (Picture.Weighted_Pairs and then Lists = 2))
           --  F.7.3.3.4: they may be those of the layer below, unless it is not referred to.
           and then (not Layered or else Unit (Unit'First + 2) >= 128 or else not Flag (R))
         then
            Skip (if Grey then 1 else 2);
            for L in 1 .. Lists loop
               for I in 1 .. Actives (L) loop
                  if Flag (R) then
                     Skip (2);
                  end if;
                  if not Grey and then Flag (R) then
                     Skip (4);
                  end if;
               end loop;
            end loop;
         end if;
      end;
      --  7.3.3.3.
      if Flag (R) then
         loop
            Code := Get (R, 6);
            exit when Code in 0 | 5 or else R.Failed;
            Skip (if Code = 3 then 2 else 1);
         end loop;
         return Code = 5 and then not R.Failed;
      end if;
      return False;
   end Restarts_Order;

   function Starts_Picture (Before, Next : Slice_Start) return Boolean is
     (Before.Frame /= Next.Frame or else Before.Set /= Next.Set
      or else Before.Field /= Next.Field or else Before.Bottom /= Next.Bottom
      or else (Before.Reference = 0) /= (Next.Reference = 0)
      or else Before.IDR /= Next.IDR or else (Next.IDR and then Before.IDR_Id /= Next.IDR_Id)
      or else Before.Order /= Next.Order or else Before.Order_Bottom /= Next.Order_Bottom
      or else Before.Order_0 /= Next.Order_0 or else Before.Order_1 /= Next.Order_1);

   function Has_Recovery_Point (Unit : Byte_Array) return Boolean is
      Data  : constant Byte_Array := Plain (Unit, Set_Bytes);
      Place : Byte_Offset := 1;

      function Number return Byte_Offset is
         Result : Byte_Offset := 0;
      begin
         while Place <= Data'Last loop
            Result := Result + Byte_Offset (Data (Place));
            Place := Place + 1;
            exit when Data (Place - 1) /= 255;
         end loop;
         return Result;
      end Number;

      Kind, Size : Byte_Offset;
   begin
      --  The last byte ends the unit.
      while Place + 1 < Data'Last loop
         Kind := Number;
         Size := Number;
         if Kind = 6 then
            return True;
         end if;
         Place := Place + Size;
      end loop;
      return False;
   end Has_Recovery_Point;

end Videolib.Internal.AVC_Pictures;
