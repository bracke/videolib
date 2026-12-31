with Ada.Containers.Ordered_Maps;
with Ada.Strings.Unbounded;
with Videolib.Colour;
with Videolib.Pixel_Formats;
with Videolib.Timestamps;

package body Videolib.Internal.MXF_Structure is

   use Videolib.Tracks;
   use type Byte;
   use type Byte_Array;

   --  What every key and label of SMPTE begins with.
   Root : constant Byte_Array (1 .. 4) := [16#06#, 16#0E#, 16#2B#, 16#34#];

   --  Whether the bytes of Item from the given place on are Wanted. Byte 8 of labels is a version and never compared.
   function Has (Item : Label; From : Byte_Offset; Wanted : Byte_Array) return Boolean is
     (Item (From .. From + Wanted'Length - 1) = Wanted);

   function Kind_Of (Key : Label) return Triplet_Kind is
   begin
      if Key (1 .. 4) /= Root then
         return Damaged;
      elsif Has (Key, 5, [1, 2, 1])
        and then (Has (Key, 9, [16#0D#, 1, 3, 1]) or else Has (Key, 9, [16#0E#, 4, 3, 1]))
      then
         return Essence;
      elsif Key (5) = 2 and then Has (Key, 9, [16#0D#, 1, 3, 1]) then
         return (if Key (6) = 4 or else Key (13) = 2 then Encrypted else System);
      elsif Key (5) = 2 and then Has (Key, 9, [16#0D#, 1, 2, 1, 1]) then
         return
           (case Key (14) is
               when 2 .. 4  => Partition,
               when 5       => Primer,
               when 16#10#  => Index,
               when 16#11#  => Partition_List,
               when others  => Other);
      elsif Key (5) = 2 and then Key (6) = 16#53# and then Has (Key, 9, [16#0D#, 1, 1, 1, 1, 1]) then
         return Metadata;
      else
         return Other;
      end if;
   end Kind_Of;

   function Value (Data : Byte_Array; From : Byte_Offset; Size : Positive) return Natural_64 is
      Result : Natural_64 := 0;
   begin
      if Size = 8 and then Data (From) >= 128 then
         return Natural_64'Last;
      end if;
      for K in From .. From + Byte_Offset (Size) - 1 loop
         Result := 256 * Result + Natural_64 (Data (K));
      end loop;
      return Result;
   end Value;

   function Number_Of (Key : Label) return Natural_64 is (Value (Key, 13, 4));

   function Pack_Of (Key : Label; Data : Byte_Array) return Partition_Pack is
      B : constant Byte_Offset := Data'First;

      --  Places beyond any file are the last one.
      function Place (Offset : Byte_Offset) return Byte_Count is
        (Byte_Count (Natural_64'Min (Value (Data, B + Offset, 8), 2 ** 59)));
   begin
      return (Footer       => Key (14) = 4,
              Complete     => Key (15) = 4,
              This         => Place (8),
              Previous     => Place (16),
              Footer_At    => Place (24),
              Header_Bytes => Place (32),
              Index_Bytes  => Place (40),
              Index_SID    => Value (Data, B + 48, 4),
              Body_Offset  => Place (52),
              Body_SID     => Value (Data, B + 60, 4));
   end Pack_Of;

   ---------------------------------------------------------------------------------------------------------------
   --  Local sets

   --  The bytes of a property: none when First > Last.
   type Slice is record
      First : Byte_Offset := 1;
      Last  : Byte_Offset := 0;
   end record;

   function Size_Of (Item : Slice) return Byte_Offset is (Item.Last - Item.First + 1);

   --  A set: its instance identifier, the kind of thing it describes, and its properties.
   type Set is record
      Id    : Label := [others => 0];
      Kind  : Byte := 0;
      Bytes : Slice;
   end record;
   package Set_Vectors is new Ada.Containers.Vectors (Positive, Set);
   package Place_Maps is new Ada.Containers.Ordered_Maps (Label, Positive);

   --  Find a property of a set by its tag.
   function Property (Data : Byte_Array; Bytes : Slice; Tag : Natural_64) return Slice is
      Place  : Byte_Offset := Bytes.First;
      Length : Byte_Offset;
   begin
      while Place + 3 <= Bytes.Last loop
         Length := Byte_Offset (Value (Data, Place + 2, 2));
         exit when Length > Bytes.Last - Place - 3;
         if Value (Data, Place, 2) = Tag then
            return (Place + 4, Place + 3 + Length);
         end if;
         Place := Place + 4 + Length;
      end loop;
      return (others => <>);
   end Property;

   function Segment_Of (Data : Byte_Array) return Index_Segment is
      Whole  : constant Slice := (Data'First, Data'Last);
      Result : Index_Segment;

      function Number (Tag : Natural_64; Size : Positive) return Natural_64 is
         P : constant Slice := Property (Data, Whole, Tag);
      begin
         return (if Size_Of (P) = Byte_Offset (Size) then Value (Data, P.First, Size) else 0);
      end Number;

      List : constant Slice := Property (Data, Whole, 16#3F0A#);
   begin
      Result.Body_SID := Number (16#3F07#, 4);
      Result.Index_SID := Number (16#3F06#, 4);
      Result.Start := Number (16#3F0C#, 8);
      Result.Length := Number (16#3F0D#, 8);
      Result.Unit_Bytes := Number (16#3F05#, 4);
      if Size_Of (List) >= 8 then
         Result.Count := Value (Data, List.First, 4);
         Result.Stride := Byte_Offset (Value (Data, List.First + 4, 4));
         Result.Entries := List.First + 8;
         if Result.Stride < 11 then
            Result.Count := 0;
         else
            Result.Count :=
              Natural_64'Min (Result.Count, Natural_64 ((List.Last - Result.Entries + 1) / Result.Stride));
         end if;
      end if;
      Result.Valid := Result.Start < 2 ** 40 and then Result.Length < 2 ** 40
        and then (Result.Unit_Bytes > 0 or else Result.Count > 0);
      if Result.Unit_Bytes = 0 then
         --  Some writers add an entry for the end.
         Result.Length :=
           (if Result.Length = 0 then Result.Count else Natural_64'Min (Result.Length, Result.Count));
      end if;
      return Result;
   end Segment_Of;

   ---------------------------------------------------------------------------------------------------------------
   --  Metadata

   --  The kinds of sets.
   Sequence_Set     : constant := 16#0F#;
   Clip_Set         : constant := 16#11#;
   Storage_Set      : constant := 16#18#;
   Essence_Data_Set : constant := 16#23#;
   Material_Set     : constant := 16#36#;
   Source_Set       : constant := 16#37#;
   Multiple_Set     : constant := 16#44#;

   --  Where some cameras keep the headers of MPEG-4 pictures.
   MPEG4_Headers : constant Label := Root & [4, 1, 1, 1, 16#0E#, 6, 6, 2, 2, 1, 0, 0];

   --  The list of sets that a description has beside itself.
   Beside_Sets : constant Label := Root & [1, 1, 1, 9, 6, 1, 1, 4, 6, 16#10#, 0, 0];

   --  Where the configuration record of FFV1 pictures is, in a set of its own beside the description of the pictures
   --  (RFC 9043 defines the record).
   FFV1_Record : constant Label := Root & [1, 1, 1, 16#0E#, 4, 1, 6, 16#0C#, 1, 0, 0, 0];

   --  The most sets that are looked at.
   Max_Sets : constant := 20_000;

   --  The most properties, in sets of a common size, that are looked up. Real files need some thousands.
   Max_Lookups : constant := 10_000_000;

   procedure Read_Metadata (Data : Byte_Array; Most : Positive; Result : out Description) is
      Sets       : Set_Vectors.Vector;
      Places     : Place_Maps.Map;       --  of the sets, by their identifiers
      Lookups    : Natural_64 := 0;
      Primer_Tag : Slice;

      --  The tag that this file gives a property, or 0.
      function Tag_Of (Property_Label : Label) return Natural_64 is
         Place : Byte_Offset := Primer_Tag.First + 8;
      begin
         while Place + 17 <= Primer_Tag.Last loop
            if Data (Place + 2 .. Place + 8) = Property_Label (1 .. 7)
              and then Data (Place + 10 .. Place + 17) = Property_Label (9 .. 16)
            then
               return Value (Data, Place, 2);
            end if;
            Place := Place + 18;
         end loop;
         return 0;
      end Tag_Of;

      --  A property; nothing any more once a file has asked for too much.
      function Get (Item : Set; Tag : Natural_64) return Slice is
      begin
         if Lookups >= Max_Lookups then
            return (others => <>);
         end if;
         Lookups := Lookups + 1 + Natural_64 (Byte_Offset'Max (Size_Of (Item.Bytes), 0)) / 256;
         return Property (Data, Item.Bytes, Tag);
      end Get;

      --  A number of Size bytes, or Default.
      function Number (Item : Set; Tag : Natural_64; Size : Positive; Default : Natural_64 := 0) return Natural_64 is
         P : constant Slice := Get (Item, Tag);
      begin
         return (if Size_Of (P) = Byte_Offset (Size) then Value (Data, P.First, Size) else Default);
      end Number;

      function Label_Of (Item : Set; Tag : Natural_64) return Label is
         P : constant Slice := Get (Item, Tag);
      begin
         return (if Size_Of (P) = 16 then Data (P.First .. P.Last) else [others => 0]);
      end Label_Of;

      --  The set with an identifier; its kind is 0 when there is none.
      function Find (Id : Label) return Set is
         Place : constant Place_Maps.Cursor := Places.Find (Id);
      begin
         return (if Place_Maps.Has_Element (Place) then Sets (Place_Maps.Element (Place)) else (others => <>));
      end Find;

      --  The K-th member of a list of identifiers, from 0; its kind is 0 after the last one.
      function Member (List : Slice; K : Natural) return Set is
         F : constant Byte_Offset := List.First + 8 + 16 * Byte_Offset (K);
      begin
         return
           (if Size_Of (List) < 24 or else F + 15 > List.Last then (others => <>) else Find (Data (F .. F + 15)));
      end Member;

      function Members (List : Slice) return Natural is
        (Natural (Byte_Offset'Max (0, Size_Of (List) - 8) / 16));

      --  A text in UTF-16.
      function Text (Item : Set; Tag : Natural_64) return Ada.Strings.Unbounded.Unbounded_String is
         use Ada.Strings.Unbounded;
         P     : constant Slice := Get (Item, Tag);
         Place : Byte_Offset := P.First;
         Code  : Natural;
         Whole : Unbounded_String;
      begin
         while Place + 1 <= P.Last and then Length (Whole) < 1_000 loop
            Code := Natural (Value (Data, Place, 2));
            Place := Place + 2;
            exit when Code = 0;
            if Code in 16#D800# .. 16#DBFF# and then Place + 1 <= P.Last
              and then Value (Data, Place, 2) in 16#DC00# .. 16#DFFF#
            then
               Code := 16#1_0000# + (Code - 16#D800#) * 1_024 + Natural (Value (Data, Place, 2)) - 16#DC00#;
               Place := Place + 2;
            elsif Code in 16#D800# .. 16#DFFF# then
               Code := 16#FFFD#;
            end if;
            if Code < 128 then
               Append (Whole, Character'Val (Code));
            elsif Code < 2_048 then
               Append (Whole, Character'Val (192 + Code / 64) & Character'Val (128 + Code mod 64));
            elsif Code < 65_536 then
               Append (Whole, Character'Val (224 + Code / 4_096) & Character'Val (128 + Code / 64 mod 64)
                       & Character'Val (128 + Code mod 64));
            else
               Append (Whole, Character'Val (240 + Code / 262_144) & Character'Val (128 + Code / 4_096 mod 64)
                       & Character'Val (128 + Code / 64 mod 64) & Character'Val (128 + Code mod 64));
            end if;
         end loop;
         return Whole;
      end Text;

      ------------------------------------------------------------------------------------------------------------

      procedure Describe_Colours (Item : Set; Track : in out Essence_Track) is
         use Videolib.Colour;
         C : Colour_Description renames Track.Info.Video.Colour;
         L : Light_Metadata renames Track.Info.Video.Light;

         --  The last meaningful byte of a label of the group 04.01.01.01.Group, or 0.
         function Code (Tag : Natural_64; Group : Byte) return Natural is
            Name : constant Label := Label_Of (Item, Tag);
         begin
            return (if Has (Name, 1, Root) and then Has (Name, 9, [4, 1, 1, 1, Group]) then Natural (Name (14)) else 0);
         end Code;

         --  Where the codes of Rec. ITU-T H.273 are; 2 for unknown.
         Transfer  : constant Natural :=
           (case Code (16#3210#, 1) is
               when 1 => 6, when 2 | 4 => 1, when 3 => 7, when 5 => 12, when 6 => 8, when 7 => 17, when 8 => 11,
               when 9 => 14, when 10 => 16, when 11 => 18, when others => 2);
         Primaries : constant Natural :=
           (case Code (16#3219#, 3) is
               when 1 => 6, when 2 => 5, when 3 => 1, when 4 => 9, when 5 => 10, when 6 => 12, when 7 => 11,
               when others => 2);
         Matrix    : constant Natural :=
           (case Code (16#321A#, 2) is
               when 1 => 6, when 2 => 1, when 3 => 7, when 4 => 8, when 5 => 0, when 6 => 9, when others => 2);
         Black     : Slice;

         --  The place of a property of SMPTE ST 2067-21, whose tag the primer gives.
         function Mastering (Group : Byte; Which : Byte; Content : Boolean := False) return Slice is
            Name : constant Label :=
              (if Content then Label'(Root & [1, 1, 1, 16#0E#, 16#0E#, 16#20#, 4, 1, 5, 3, Group, Which])
               else Label'(Root & [1, 1, 1, 16#0E#, 4, 16#20#, 4, 1, 1, Which, 0, 0]));
            Tag  : constant Natural_64 := Tag_Of (Name);
         begin
            return (if Tag = 0 then (others => <>) else Get (Item, Tag));
         end Mastering;

         function Point (P : Slice; K : Byte_Offset) return Chromaticity is
           (X => Natural (Value (Data, P.First + 4 * K, 2)), Y => Natural (Value (Data, P.First + 4 * K + 2, 2)));

         P : Slice;
      begin
         if Transfer /= 2 then
            C.Transfer := Transfer_From_Code (Transfer);
            C.Transfer_Source := From_Container;
         end if;
         if Primaries /= 2 then
            C.Primaries := Primaries_From_Code (Primaries);
            C.Primaries_Source := From_Container;
         end if;
         if Matrix /= 2 then
            C.Matrix := Matrix_From_Code (Matrix);
            C.Matrix_Source := From_Container;
         end if;
         --  The level of black, or the lowest level of RGB pictures.
         Black := Get (Item, (if Item.Kind = 16#29# then 16#3407# else 16#3304#));
         if Size_Of (Black) = 4 then
            C.Sample_Range := (if Value (Data, Black.First, 4) = 0 then Full_Range else Limited_Range);
            C.Range_Source := From_Container;
         end if;
         P := Mastering (0, 1);
         if Size_Of (P) = 12 then
            L.Mastering.Known := True;
            L.Mastering.Red := Point (P, 0);
            L.Mastering.Green := Point (P, 1);
            L.Mastering.Blue := Point (P, 2);
         end if;
         P := Mastering (0, 2);
         if Size_Of (P) = 4 then
            L.Mastering.White := Point (P, 0);
         end if;
         P := Mastering (0, 3);
         if Size_Of (P) = 4 then
            L.Mastering.Maximum := Value (Data, P.First, 4);
         end if;
         P := Mastering (0, 4);
         if Size_Of (P) = 4 then
            L.Mastering.Minimum := Value (Data, P.First, 4);
         end if;
         P := Mastering (1, 1, Content => True);
         if Size_Of (P) = 2 then
            L.Content.Known := True;
            L.Content.Maximum_Content := Natural (Value (Data, P.First, 2));
         end if;
         P := Mastering (1, 2, Content => True);
         if Size_Of (P) = 2 then
            L.Content.Maximum_Average := Natural (Value (Data, P.First, 2));
         end if;
      end Describe_Colours;

      --  The codec of pictures, from the label of their coding or that of their mapping.
      function Picture_Codec (Coding, Container : Label) return Codec_Id is
      begin
         if Has (Coding, 9, [4, 1, 2, 2, 1]) then
            return
              (case Coding (14) is
                  when 16#10#             => MPEG1_Video,
                  when 1 .. 16#0F# | 16#11# => MPEG2_Video,
                  when 16#20# .. 16#2F#   => MPEG4_Part2,
                  when 16#30# .. 16#3F#   => AVC,
                  when 16#40# .. 16#4F#   => HEVC,
                  when others             => Other_Video);
         elsif Has (Coding, 9, [4, 1, 2, 2, 16#71#]) or else Has (Coding, 9, [16#0E#, 4, 2, 1, 2, 4]) then
            return Videolib.VC3;
         elsif Has (Coding, 9, [4, 1, 2, 2, 3, 6]) then
            return Videolib.ProRes;
         elsif Has (Coding, 9, [4, 1, 2, 1]) then
            return Raw_Video;
         elsif Has (Container, 9, [16#0D#, 1, 3, 1, 2]) then
            return
              (case Container (14) is
                  when 1               => MPEG2_Video,
                  when 5               => Raw_Video,
                  when 16#0F# | 16#10# => AVC,
                  when 16#11#          => Videolib.VC3,
                  when 16#12#          => VC1,
                  when 16#1C#          => Videolib.ProRes,
                  when 16#23#          => FFV1,
                  when others          => Other_Video);
         else
            return Other_Video;
         end if;
      end Picture_Codec;

      procedure Describe_Raw (Item : Set; Coding : Label; Track : in out Essence_Track) is
         use Videolib.Pixel_Formats;
         V      : Video_Description renames Track.Info.Video;
         Layout : constant Slice := Get (Item, 16#3401#);
         Name   : String (1 .. 4) := "    ";
         Known  : Boolean := True;
      begin
         if Size_Of (Layout) >= 8 then
            --  RGB: pairs of a letter and a number of bits.
            for K in 0 .. 3 loop
               declare
                  Letter : constant Byte := Data (Layout.First + 2 * Byte_Offset (K));
               begin
                  exit when Letter = 0;
                  Known := Known and then Data (Layout.First + 2 * Byte_Offset (K) + 1) = 8;
                  Name (K + 1) := Character'Val (Letter);
               end;
            end loop;
            V.Native_Format :=
              (if Name = "RGB " then RGB_24 elsif Name = "BGR " then BGR_24 elsif Name = "RGBA" then RGBA_32
               elsif Name = "BGRA" then BGRA_32 elsif Name in "RGBF" | "RGBx" then RGBX_32
               elsif Name in "BGRF" | "BGRx" then BGRX_32 else Gray_8);
            Known := Known and then (V.Native_Format /= Gray_8 or else Name in "Y   " | "A   ");
         elsif Number (Item, 16#3301#, 4) /= 8 then
            Known := False;
         elsif Has (Coding, 9, [4, 1, 2, 1, 1, 2, 1, 3]) then
            V.Native_Format := YUV422_8;
         elsif Has (Coding, 9, [4, 1, 2, 1, 1, 3, 1, 2]) then
            V.Native_Format := YUV420_8;
         elsif Number (Item, 16#3302#, 4) = 2 and then Number (Item, 16#3308#, 4, 1) = 1 then
            V.Native_Format := YUYV_422;
            if not Has (Coding, 9, [4, 1, 2, 1, 1, 2, 1, 2]) then
               Track.Change := Swap_Pairs;
            end if;
         else
            Known := False;
         end if;
         V.Format_Known := Known;
         V.Bit_Depth := 8;
         --  The rows lie one field after the other.
         Track.Two_Fields := Number (Item, 16#320C#, 1) = 1;
         if not Known then
            Track.Info.Support := Unsupported_Feature;
         end if;
      end Describe_Raw;

      procedure Describe_Picture (Item : Set; Container : Label; Track : in out Essence_Track) is
         T       : Track_Info renames Track.Info;
         V       : Video_Description renames T.Video;
         Coding  : constant Label := Label_Of (Item, 16#3201#);
         Fields  : constant Boolean := Number (Item, 16#320C#, 1) in 1 | 2;
         Width   : constant Natural_64 := Number (Item, 16#3203#, 4);
         Height  : constant Natural_64 := Number (Item, 16#3202#, 4) * (if Fields then 2 else 1);
         Shown_W : Natural_64 := Number (Item, 16#3209#, 4, Width);
         Shown_H : Natural_64 := Number (Item, 16#3208#, 4) * (if Fields then 2 else 1);
         Aspect  : constant Slice := Get (Item, 16#320E#);
         Above, Below, Unit : Positive_64;
         Headers : Natural_64;
         Beside  : Natural_64;
         Left    : Natural_64;
         Top     : Natural_64;
      begin
         T.Codec := Picture_Codec (Coding, Container);
         if Item.Kind = 16#29# and then T.Codec = Other_Video and then Coding = [1 .. 16 => 0]
           and then Size_Of (Get (Item, 16#3401#)) >= 8
         then
            --  Nothing but the order of the components: uncompressed.
            T.Codec := Raw_Video;
         end if;
         T.Support := (if T.Codec in Other_Video | HEVC then Unsupported_Codec else Ok);
         if Width in 1 .. 65_536 and then Height in 1 .. 65_536 then
            V.Size_Known := True;
            V.Coded_Width := Natural (Width);
            V.Coded_Height := Natural (Height);
            if Shown_W not in 1 .. Width then
               Shown_W := Width;
            end if;
            if Shown_H not in 1 .. Height then
               Shown_H := Height;
            end if;
            if Shown_W < Width or else Shown_H < Height then
               Left := Number (Item, 16#3207#, 4) + Number (Item, 16#320A#, 4);
               Top := (Number (Item, 16#3206#, 4) + Number (Item, 16#320B#, 4)) * (if Fields then 2 else 1);
               if Left <= Width - Shown_W and then Top <= Height - Shown_H then
                  V.Shown_Left := Natural (Left);
                  V.Shown_Top := Natural (Top);
                  V.Shown_Width := Natural (Shown_W);
                  V.Shown_Height := Natural (Shown_H);
               end if;
            end if;
            if Size_Of (Aspect) = 8 and then Value (Data, Aspect.First, 4) in 1 .. 65_535
              and then Value (Data, Aspect.First + 4, 4) in 1 .. 65_535
            then
               Above := Positive_64 (Value (Data, Aspect.First, 4) * Shown_H);
               Below := Positive_64 (Value (Data, Aspect.First + 4, 4) * Shown_W);
               Unit := Videolib.Timestamps.GCD (Above, Below);
               V.Aspect_Known := True;
               --  Aspects of the whole picture are rounded: less than a hundredth from square is square.
               V.Sample_Aspect :=
                 (if 100 * abs (Long_Long_Integer (Above) - Long_Long_Integer (Below)) < Long_Long_Integer (Below)
                  then (1, 1) else (Above / Unit, Below / Unit));
            end if;
         end if;
         V.Rate_Known := True;
         V.Frame_Rate := (Track.Rate_Above, Track.Rate_Below);
         V.Scan :=
           (case Number (Item, 16#320C#, 1, 255) is
               when 0 | 4 => Progressive, when 1 .. 3 => Interlaced, when others => Unknown_Scan);
         V.Top_First := Number (Item, 16#3212#, 1, 1) /= 2;
         Describe_Colours (Item, Track);
         if T.Codec = Raw_Video then
            Describe_Raw (Item, Coding, Track);
            Track.Alignment := Positive_64 (Natural_64'Max (1, Number (Item, 16#3211#, 4, 1)));
         elsif T.Codec = MPEG4_Part2 then
            --  Some cameras leave the headers of the pictures out of the stream and put them here.
            Headers := Tag_Of (MPEG4_Headers);
            if Headers > 0 then
               declare
                  P : constant Slice := Get (Item, Headers);
               begin
                  if Size_Of (P) in 5 .. 4_096 then
                     for K in P.First .. P.Last loop
                        T.Codec_Private.Append (Data (K));
                     end loop;
                  end if;
               end;
            end if;
         elsif T.Codec = FFV1 then
            --  Versions 0 and 1 have none.
            Headers := Tag_Of (FFV1_Record);
            Beside := Tag_Of (Beside_Sets);
            if Headers > 0 and then Beside > 0 then
               for M in 0 .. Integer'Min (Members (Get (Item, Beside)), 16) - 1 loop
                  declare
                     Next : constant Set := Member (Get (Item, Beside), M);
                     P    : constant Slice := (if Next.Kind = 0 then (others => <>) else Get (Next, Headers));
                  begin
                     if Size_Of (P) in 5 .. 65_536 then
                        for K in P.First .. P.Last loop
                           T.Codec_Private.Append (Data (K));
                        end loop;
                        exit;
                     end if;
                  end;
               end loop;
            end if;
         end if;
      end Describe_Picture;

      procedure Describe_Sound (Item : Set; Container : Label; Track : in out Essence_Track) is
         use Ada.Strings.Unbounded;
         T        : Track_Info renames Track.Info;
         A        : Audio_Description renames T.Audio;
         Coding   : constant Label := Label_Of (Item, 16#3D06#);
         Rate     : constant Slice := Get (Item, 16#3D03#);
         Channels : constant Natural_64 := Number (Item, 16#3D07#, 4);
         Bits     : constant Natural_64 := Number (Item, 16#3D01#, 4);
         Align    : constant Natural_64 := Number (Item, 16#3D0A#, 2);
         Tag      : Unbounded_String := To_Unbounded_String ("A_PCM/INT/LIT");
      begin
         T.Codec := PCM_Audio;
         T.Support := Ok;
         if Size_Of (Rate) = 8 and then Value (Data, Rate.First + 4, 4) > 0 then
            A.Sample_Rate := Value (Data, Rate.First, 4) / Value (Data, Rate.First + 4, 4);
         end if;
         A.Rate_Known := A.Sample_Rate in 1 .. 10_000_000;
         A.Channels_Known := Channels in 1 .. 255;
         A.Channels := (if A.Channels_Known then Natural (Channels) else 0);
         A.Bits_Known := Bits in 1 .. 64;
         A.Bits_Per_Sample := (if A.Bits_Known then Natural (Bits) else 0);
         if Has (Container, 9, [16#0D#, 1, 3, 1, 2, 1]) and then Track.Number / 2 ** 24 = 6 then
            --  SMPTE ST 386: always eight channels, of which the first are described.
            Track.Change := AES3_Words;
            A.Channels := Natural'Min (A.Channels, 8);
            A.Bits_Per_Sample := (if A.Bits_Per_Sample <= 16 then 16 else 24);
         elsif Has (Coding, 9, [4, 2, 2, 2, 3, 1, 1])
           or else (Coding (1) = 0 and then Has (Container, 9, [16#0D#, 1, 3, 1, 2, 16#0A#]))
         then
            Tag := To_Unbounded_String ("alaw");
            A.Bits_Per_Sample := 8;
         elsif Has (Coding, 9, [4, 2, 2, 1, 16#7E#]) then
            Tag := To_Unbounded_String ("A_PCM/INT/BIG");
         elsif Has (Coding, 9, [4, 2, 2, 2]) then
            T.Codec :=
              (if Has (Coding, 13, [3, 2, 1]) then AC3 elsif Has (Coding, 13, [3, 2, 5]) then MP2
               elsif Has (Coding, 13, [3, 2, 4]) then MP1 elsif Has (Coding, 13, [3, 3]) then AAC else Other_Audio);
            Tag := Null_Unbounded_String;
            T.Support := Unsupported_Codec;
         end if;
         T.Codec_Tag := Tag;
         if T.Support = Ok
           and then not (A.Rate_Known and then A.Channels_Known and then A.Bits_Per_Sample in 8 | 16 | 24 | 32)
         then
            T.Support := Unsupported_Feature;
         end if;
         Track.Block_Bytes := A.Channels * (A.Bits_Per_Sample / 8);
         if T.Support = Ok and then Track.Change = As_Stored and then Align > 0
           and then Align /= Natural_64 (Track.Block_Bytes)
         then
            --  Samples with more room than they need.
            if Align = Natural_64 (4 * A.Channels) and then A.Bits_Per_Sample = 24 then
               A.Bits_Per_Sample := 32;
               Track.Block_Bytes := Natural (Align);
            end if;
         end if;
      end Describe_Sound;

      function Wrapping_Of (Container : Label) return Wrapping is
      begin
         if not Has (Container, 9, [16#0D#, 1, 3, 1, 2]) then
            return Unknown_Wrapping;
         end if;
         case Container (14) is
            when 1 | 3 =>
               return Frame_Wrapping;
            when 2 | 4 | 5 | 7 | 8 | 9 | 16#0F# | 16#10# | 16#23# =>
               return
                 (case Container (16) is
                     when 1 => Frame_Wrapping, when 2 => Clip_Wrapping, when 0 => Unknown_Wrapping,
                     when others => Other_Wrapping);
            when 6 =>
               return
                 (case Container (15) is
                     when 1 | 3 => Frame_Wrapping, when 2 | 4 => Clip_Wrapping, when others => Other_Wrapping);
            when 16#0A# | 16#0C# | 16#11# | 16#12# | 16#1C# =>
               return
                 (case Container (15) is
                     when 1 => Frame_Wrapping, when 2 => Clip_Wrapping, when others => Other_Wrapping);
            when others =>
               return Unknown_Wrapping;
         end case;
      end Wrapping_Of;

      --  What kind of data a sequence says it has.
      function Kind_From (Definition : Label; Track_Number : Natural_64) return Track_Kind is
      begin
         case Track_Number / 2 ** 24 is
            when 5 | 16#15# | 16#18# => return Video_Track;
            when 6 | 16#16#          => return Audio_Track;
            when 7 | 16#17#          => return Other_Track;
            when others              => null;
         end case;
         return (if Has (Definition, 9, [1, 3, 2, 2, 1]) then Video_Track
                 elsif Has (Definition, 9, [1, 3, 2, 2, 2]) then Audio_Track else Other_Track);
      end Kind_From;

      --  Find which part of a track the material package shows.
      procedure Find_Clip (Package_Id : Slice; Track_Id : Natural_64; Track : in out Essence_Track) is
         Found : Boolean := False;
      begin
         for Material of Sets when Material.Kind = Material_Set loop
            for K in 0 .. Members (Get (Material, 16#4403#)) - 1 loop
               exit when Lookups >= Max_Lookups;
               declare
                  Timeline : constant Set := Member (Get (Material, 16#4403#), K);
                  Sequence : constant Set := Find (Label_Of (Timeline, 16#4803#));
                  Parts    : constant Slice := Get (Sequence, 16#1001#);

                  procedure Look (Clip : Set) is
                     Source : constant Slice := Get (Clip, 16#1101#);
                     Length : constant Natural_64 := Number (Clip, 16#0202#, 8, Natural_64'Last);
                  begin
                     if Clip.Kind = Clip_Set and then Size_Of (Source) = 32 and then Size_Of (Package_Id) = 32
                       and then Data (Source.First .. Source.Last) = Data (Package_Id.First .. Package_Id.Last)
                       and then Number (Clip, 16#1102#, 4) = Track_Id
                     then
                        if Found then
                           Track.Edited := True;
                        else
                           Found := True;
                           Track.First := Number (Clip, 16#1201#, 8);
                           Track.Length := (if Length < 2 ** 40 then Tick (Length) else -1);
                        end if;
                     end if;
                  end Look;
               begin
                  if Sequence.Kind = Sequence_Set then
                     for J in 0 .. Members (Parts) - 1 loop
                        exit when Lookups >= Max_Lookups;
                        Look (Member (Parts, J));
                     end loop;
                  else
                     Look (Sequence);
                  end if;
               end;
            end loop;
         end loop;
         if Track.First >= 2 ** 40 then
            Track.First := 0;
         end if;
      end Find_Clip;

      --  The descriptor of a track: one of several, or the only one.
      function Descriptor_Of (Source : Set; Track_Id : Natural_64; Kind : Track_Kind) return Set is
         Whole : constant Set := Find (Label_Of (Source, 16#4701#));
         Parts : constant Slice := Get (Whole, 16#3F01#);
         Part  : Set;
         Best  : Set;
      begin
         if Whole.Kind /= Multiple_Set then
            return Whole;
         end if;
         for K in 0 .. Members (Parts) - 1 loop
            Part := Member (Parts, K);
            if Number (Part, 16#3006#, 4) = Track_Id then
               return Part;
            elsif Best.Kind = 0 and then Size_Of (Get (Part, 16#3006#)) = 0
              and then (if Kind = Audio_Track then Part.Kind in 16#42# | 16#47# | 16#48#
                        else Part.Kind in 16#27# .. 16#29# | 16#51#)
            then
               Best := Part;
            end if;
         end loop;
         return Best;
      end Descriptor_Of;

      procedure Read_Source (Source : Set) is
         Package_Id : constant Slice := Get (Source, 16#4401#);
         Body_SID   : Natural_64 := 0;
         Inside     : Boolean := False;
         Any        : Boolean := False;
         Timelines  : constant Slice := Get (Source, 16#4403#);
      begin
         --  Going through all sets counts too.
         Lookups := Lookups + Natural_64 (Sets.Length) / 8;
         for Item of Sets when Item.Kind = Essence_Data_Set loop
            Any := True;
            declare
               Linked : constant Slice := Get (Item, 16#2701#);
            begin
               if Size_Of (Linked) = 32 and then Size_Of (Package_Id) = 32
                 and then Data (Linked.First .. Linked.Last) = Data (Package_Id.First .. Package_Id.Last)
               then
                  Inside := True;
                  Body_SID := Number (Item, 16#3F07#, 4);
               end if;
            end;
         end loop;
         if Any and then not Inside then
            return;
         end if;
         for K in 0 .. Members (Timelines) - 1 loop
            exit when Natural (Result.Tracks.Length) >= Most or else Lookups >= Max_Lookups;
            declare
               Timeline : constant Set := Member (Timelines, K);
               Sequence : constant Set := Find (Label_Of (Timeline, 16#4803#));
               Rate     : constant Slice := Get (Timeline, 16#4B01#);
               Id       : constant Natural_64 := Number (Timeline, 16#4801#, 4);
               Track    : Essence_Track;
               Kind     : Track_Kind;
               Part     : Set;
               Label_1  : Label;
               Length   : Natural_64;
               Unit     : Positive_64;
            begin
               Track.Body_SID := Body_SID;
               Track.Number := Number (Timeline, 16#4804#, 4);
               Kind := Kind_From (Label_Of (Sequence, 16#0201#), Track.Number);
               if Kind in Video_Track | Audio_Track and then Size_Of (Rate) = 8
                 and then Value (Data, Rate.First, 4) in 1 .. 2 ** 31 - 1
                 and then Value (Data, Rate.First + 4, 4) in 1 .. 2 ** 31 - 1
               then
                  Part := Descriptor_Of (Source, Id, Kind);
                  --  A track without a descriptor of its own has nothing in this file.
                  if Part.Kind /= 0 then
                     Track.Rate_Above := Positive_64 (Value (Data, Rate.First, 4));
                     Track.Rate_Below := Positive_64 (Value (Data, Rate.First + 4, 4));
                     Unit := Videolib.Timestamps.GCD (Track.Rate_Above, Track.Rate_Below);
                     Track.Rate_Above := Track.Rate_Above / Unit;
                     Track.Rate_Below := Track.Rate_Below / Unit;
                     Length := Number (Sequence, 16#0202#, 8, Natural_64'Last);
                     if Length < 2 ** 40 then
                        Track.Length := Tick (Length);
                     end if;
                     Find_Clip (Package_Id, Id, Track);
                     Length := Number (Timeline, 16#4B02#, 8);
                     if Length < 2 ** 40 then
                        --  Positions count from the origin.
                        Track.First := Track.First + Length;
                     end if;
                     Track.Info.Container_Number := Id;
                     Track.Info.Kind := Kind;
                     Track.Info.Name := Text (Timeline, 16#4802#);
                     Label_1 := Label_Of (Part, 16#3004#);
                     Track.Wrapped := Wrapping_Of (Label_1);
                     if Kind = Video_Track then
                        Describe_Picture (Part, Label_1, Track);
                     else
                        Describe_Sound (Part, Label_1, Track);
                     end if;
                     if Has (Label_1, 9, [16#0D#, 1, 3, 1, 2, 16#0B#]) then
                        Track.Info.Encrypted := True;
                        Track.Info.Support := Protected_Content;
                     end if;
                     Result.Tracks.Append (Track);
                  end if;
               end if;
            end;
         end loop;
      end Read_Source;

      Place  : Byte_Offset := Data'First;
      Length : Natural_64;
      Count  : Byte_Offset;
      Item   : Set;
      Id     : Slice;
   begin
      Result := (others => <>);
      while Place + 16 <= Data'Last and then Natural (Sets.Length) < Max_Sets loop
         Count := 0;
         Length := Natural_64 (Data (Place + 16));
         if Length > 128 then
            Count := Byte_Offset (Length) - 128;
            exit when Count > 8 or else Place + 16 + Count > Data'Last;
            Length := Value (Data, Place + 17, Positive (Count));
         end if;
         exit when Length > Natural_64 (Data'Last - Place - 16 - Count);
         Item.Bytes := (Place + 17 + Count, Place + 16 + Count + Byte_Offset (Length));
         case Kind_Of (Data (Place .. Place + 15)) is
            when Metadata =>
               Item.Kind := Data (Place + 14);
               Id := Property (Data, Item.Bytes, 16#3C0A#);
               if Size_Of (Id) = 16 then
                  Item.Id := Data (Id.First .. Id.Last);
                  Sets.Append (Item);
                  --  Of sets with the same identifier the first counts.
                  if not Places.Contains (Item.Id) then
                     Places.Insert (Item.Id, Sets.Last_Index);
                  end if;
               end if;
            when Primer =>
               Primer_Tag := Item.Bytes;
            when others =>
               null;
         end case;
         Place := Item.Bytes.Last + 1;
      end loop;
      Result.Found := (for some S of Sets => S.Kind in Storage_Set | Source_Set);
      for S of Sets when S.Kind = Source_Set loop
         exit when Lookups >= Max_Lookups;
         Read_Source (S);
      end loop;
      Result.External := Result.Tracks.Is_Empty and then (for some S of Sets => S.Kind = Source_Set)
        and then (for all S of Sets => S.Kind /= Essence_Data_Set);
   end Read_Metadata;

end Videolib.Internal.MXF_Structure;
