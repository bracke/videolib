package body Videolib_Fixtures.MXF is

   use Interfaces;
   use type Ada.Streams.Stream_Element_Offset;

   type Numbers is array (Positive range <>) of Natural;

   --  Keys of pieces and labels: the same first bytes for all.
   procedure Name (B : in out Builder; Middle, Rest : Numbers) is
   begin
      Bytes (B, [16#06#, 16#0E#, 16#2B#, 16#34#]);
      for N of Middle loop
         U8 (B, N);
      end loop;
      for N of Rest loop
         U8 (B, N);
      end loop;
   end Name;

   --  A length in four bytes.
   procedure Size (B : in out Builder; Value : Natural) is
   begin
      U8 (B, 16#83#);
      U24_BE (B, Value);
   end Size;

   --  The bytes of a piece's key and length.
   Head : constant := 20;

   Fill_Key : constant Numbers := [3, 1, 2, 16#10#, 1, 0, 0, 0];

   procedure Fill (B : in out Builder; Count : Natural) is
   begin
      Name (B, [1, 1, 1, 2], Fill_Key);
      Size (B, Count);
      for K in 1 .. Count loop
         U8 (B, 0);
      end loop;
   end Fill;

   ---------------------------------------------------------------------------------------------------------------
   --  Sound

   --  Sample N of a channel, 16 bits.
   function Level (N, Channel : Natural) return Natural is ((N * 37 + Channel * 11_003 + N / 256 * 5) mod 65_536);

   function Sound_Data (Form : Sound_Form; First, Count : Natural) return Byte_Array is
      B : Builder;
   begin
      for N in First * Samples_Per_Unit .. (First + Count) * Samples_Per_Unit - 1 loop
         case Form is
            when Silent    => null;
            when Linear    => U16_LE (B, Level (N, 0));
            when A_Law     => U8 (B, Level (N, 0) mod 256);
            when Words     => U16_LE (B, Level (N, 0));
                              U16_LE (B, Level (N, 1));
            when Linear_24 =>
               for C in 0 .. 1 loop
                  U8 (B, (N + C) mod 256);
                  U16_LE (B, Level (N, C));
               end loop;
         end case;
      end loop;
      return To_Array (B);
   end Sound_Data;

   --  The sound of a picture as it is stored.
   function Stored_Sound (Form : Sound_Form; First, Count : Natural) return Byte_Array is
      B    : Builder;
      Word : Unsigned_32;
   begin
      if Form /= Words then
         return Sound_Data (Form, First, Count);
      end if;
      --  A header, then eight channels in 32 bits each; the sample is in the bits 4 to 27.
      U8 (B, 0);
      U16_LE (B, Samples_Per_Unit);
      U8 (B, 16#03#);
      for N in First * Samples_Per_Unit .. (First + Count) * Samples_Per_Unit - 1 loop
         for C in 0 .. 7 loop
            Word := (if C < 2 then Shift_Left (Unsigned_32 (Level (N, C)), 12) else 0) or Unsigned_32 (C)
              or 16#C000_0000#;
            U32_LE (B, Word);
         end loop;
      end loop;
      return To_Array (B);
   end Stored_Sound;

   ---------------------------------------------------------------------------------------------------------------
   --  Metadata

   procedure Property (B : in out Builder; Tag : Natural; Value : Builder) is
   begin
      U16_BE (B, Tag);
      U16_BE (B, Length (Value));
      Append (B, Value);
   end Property;

   procedure Property (B : in out Builder; Tag, Bytes_Used : Natural; Value : Natural) is
   begin
      U16_BE (B, Tag);
      U16_BE (B, Bytes_Used);
      for K in reverse 0 .. Bytes_Used - 1 loop
         U8 (B, (if K > 3 then 0 else Natural (Shift_Right (Unsigned_32 (Value), 8 * K) and 255)));
      end loop;
   end Property;

   --  The identifier of set N, and that of package N.
   procedure Identifier (B : in out Builder; N : Natural) is
   begin
      Bytes (B, [16#A1#, 16#B2#, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
      U16_BE (B, N);
   end Identifier;

   procedure Package_Name (B : in out Builder; N : Natural) is
   begin
      Name (B, [1, 1, 1, 5], [1, 1, 15, 32, 19, 0, 0, 0]);
      Identifier (B, 1_000 + N);
   end Package_Name;

   procedure Refer (B : in out Builder; Tag, N : Natural) is
      V : Builder;
   begin
      Identifier (V, N);
      Property (B, Tag, V);
   end Refer;

   procedure Refer (B : in out Builder; Tag : Natural; List : Numbers) is
      V : Builder;
   begin
      U32_BE (V, Unsigned_32 (List'Length));
      U32_BE (V, 16);
      for N of List loop
         Identifier (V, N);
      end loop;
      Property (B, Tag, V);
   end Refer;

   procedure Ratio (B : in out Builder; Tag, Above, Below : Natural) is
      V : Builder;
   begin
      U32_BE (V, Unsigned_32 (Above));
      U32_BE (V, Unsigned_32 (Below));
      Property (B, Tag, V);
   end Ratio;

   procedure Named (B : in out Builder; Tag : Natural; Rest : Numbers) is
      V : Builder;
   begin
      Name (V, [4, 1, 1, 1], Rest);
      Property (B, Tag, V);
   end Named;

   --  A set of a kind.
   procedure Put_Set (B : in out Builder; Kind, N : Natural; Properties : Builder) is
   begin
      Name (B, [2, 16#53#, 1, 1], [16#0D#, 1, 1, 1, 1, 1, Kind, 0]);
      Size (B, Length (Properties) + 20);
      Refer (B, 16#3C0A#, N);
      Append (B, Properties);
   end Put_Set;

   --  The numbers of the tracks, which the keys of the pieces end with.
   function Picture_Key (Item : Settings) return Numbers is
     (case Item.Form is
         when Planar | Pairs | Letters => [16#15#, 1, (if Item.Cut = Each then 2 else 3), 1],
         when MPEG                     => [16#15#, 1, (if Item.Cut = Each then 5 else 6), 1],
         when Camera                   => [5, 1, 1, 1],
         when Apple                    => [16#15#, 1, 16#17#, 1],
         when Visual | Windows         => [16#15#, 1, (if Item.Cut = Each then 5 else 6), 1],
         when Unknown                  => [16#15#, 1, 16#7F#, 1]);

   function Sound_Key (Item : Settings) return Numbers is
     (case Item.Sound is
         when Words  => [6, 1, 16#10#, 1],
         when A_Law  => [16#16#, 1, (if Item.Cut = Each then 8 else 9), 1],
         when others => [16#16#, 1, (if Item.Cut = Each then 1 else 2), 1]);

   function Code_Of (Item : Settings) return Numbers is
     (case Item.Form is
         when Planar  => [4, 1, 2, 1, 1, 3, 1, 2],
         when Pairs   => [4, 1, 2, 1, 1, 2, 1, 1],
         when Letters => [4, 1, 2, 1, 1, 0, 0, 0],
         when MPEG    => [4, 1, 2, 2, 1, 4, 3, 0],
         when Camera  => [4, 1, 2, 2, 1, 2, 1, 1],
         when Apple   => [4, 1, 2, 2, 3, 6, 1, 0],
         when Visual  => [4, 1, 2, 2, 1, 16#20#, 2, 3],
         when Windows => [4, 1, 2, 2, 4, 1, 1, 0],
         when Unknown => [4, 1, 2, 2, 16#7F#, 1, 0, 0]);

   --  The container label of the pictures.
   function Mapping (Item : Settings) return Numbers is
      Way : constant Positive := (case Item.Cut is when Each => 1, when Whole => 2, when Anywhere => 3);
   begin
      if Item.Locked then
         return [16#0D#, 1, 3, 1, 2, 16#0B#, 1, 0];
      end if;
      return
        (case Item.Form is
            when Planar | Pairs | Letters => [16#0D#, 1, 3, 1, 2, 5, 16#7F#, Way],
            when MPEG                     => [16#0D#, 1, 3, 1, 2, 4, 16#60#, Way],
            when Camera                   => [16#0D#, 1, 3, 1, 2, 1, 1, 1],
            when Apple                    => [16#0D#, 1, 3, 1, 2, 16#1C#, Way, 0],
            when Visual                   => [16#0D#, 1, 3, 1, 2, 4, 16#60#, Way],
            when Windows                  => [16#0D#, 1, 3, 1, 2, 16#12#, Way, 0],
            when Unknown                  => [16#0D#, 1, 3, 1, 2, 16#6F#, Way, 0]);
   end Mapping;

   --  The stream of the sound: with the pictures, or its own.
   function Sound_SID (Item : Settings) return Positive is (if Item.Cut = Each then 1 else 2);

   --  Header metadata. Count is the number of pictures, or -1 when it isn't known yet.
   procedure Put_Metadata (B : in out Builder; Item : Settings; Count : Integer; Headers : Byte_Array) is
      Has_Sound : constant Boolean := Item.Sound /= Silent;
      Tracks    : constant Positive := 1 + Boolean'Pos (Has_Sound);
      --  Sound that has a stream of its own has a package of its own too.
      Apart     : constant Boolean := Has_Sound and then Item.Cut /= Each;

      procedure Put_Length (P : in out Builder; Tag : Natural; Value : Integer) is
      begin
         if Value < 0 then
            U16_BE (P, Tag);
            U16_BE (P, 8);
            U64_BE (P, Unsigned_64'Last);
         else
            Property (P, Tag, 8, Value);
         end if;
      end Put_Length;

      procedure Put_Kind (P : in out Builder; T : Positive) is
      begin
         Named (P, 16#0201#, [1, 3, 2, 2, (if T = 1 then 1 else 2), 0, 0, 0]);
      end Put_Kind;

      --  A package and its tracks First to Last; Base is the first set's number.
      procedure Put_Package (Kind, Number, Base : Natural; First, Last : Positive; Material : Boolean) is
         P : Builder;
         V : Builder;
         Shown : constant Integer := (if Count < 0 then -1 else Count - Item.First);
      begin
         Package_Name (V, Number);
         Property (P, 16#4401#, V);
         Refer (P, 16#4403#, (if First = Last then [Base + 10 * First - 9] else [Base + 1, Base + 11]));
         if not Material then
            Refer (P, 16#4701#, (if First < Last then 90 else 90 + First));
         end if;
         Put_Set (B, Kind, Base, P);
         for T in First .. Last loop
            declare
               S    : constant Natural := Base + 10 * T - 9;
               Two  : constant Boolean := Material and then Item.Edited;
               K    : constant Numbers := (if T = 1 then Picture_Key (Item) else Sound_Key (Item));
               Text : Builder;
            begin
               P := (others => <>);
               Property (P, 16#4801#, 4, T + 1);
               for C of String'(if T = 1 then "Picture" else "Sound") loop
                  U16_BE (Text, Character'Pos (C));
               end loop;
               U16_BE (Text, 0);
               Property (P, 16#4802#, Text);
               Property (P, 16#4804#, 4,
                         (if Material then 0 else 16#100_0000# * K (1) + 16#1_0000# * K (2) + 256 * K (3) + K (4)));
               Ratio (P, 16#4B01#, Rate, 1);
               Property (P, 16#4B02#, 8, 0);
               Refer (P, 16#4803#, S + 1);
               Put_Set (B, 16#3B#, S, P);
               P := (others => <>);
               Put_Kind (P, T);
               Put_Length (P, 16#0202#, (if Material then Shown else Count));
               Refer (P, 16#1001#, (if Two then [S + 2, S + 3] else [1 => S + 2]));
               Put_Set (B, 16#0F#, S + 1, P);
               for Clip in 2 .. (if Two then 3 else 2) loop
                  P := (others => <>);
                  Put_Kind (P, T);
                  Put_Length (P, 16#0202#, (if not Material then Count elsif Two then 2 else Shown));
                  Property (P, 16#1201#, 8, (if Material then Item.First + 2 * (3 - Clip) * Boolean'Pos (Two) else 0));
                  V := (others => <>);
                  if Material then
                     Package_Name (V, (if Apart and then T = 2 then 3 else 2));
                  else
                     Bytes (V, [1 .. 32 => 0]);
                  end if;
                  Property (P, 16#1101#, V);
                  Property (P, 16#1102#, 4, (if Material then T + 1 else 0));
                  Put_Set (B, 16#11#, S + Clip, P);
               end loop;
            end;
         end loop;
      end Put_Package;

      P, V : Builder;
      Rows : constant Positive := (if Item.Two_Fields then Item.Height / 2 else Item.Height);
   begin
      --  The primer pack: the tags are those that everybody uses but one, so two lines are enough.
      Name (B, [2, 5, 1, 1], [16#0D#, 1, 2, 1, 1, 5, 1, 0]);
      Size (B, 44);
      U32_BE (B, 2);
      U32_BE (B, 18);
      U16_BE (B, 16#3C0A#);
      Name (B, [1, 1, 1, 1], [1, 1, 15, 2, 0, 0, 0, 0]);
      U16_BE (B, 16#8001#);
      Name (B, [4, 1, 1, 1], [16#0E#, 6, 6, 2, 2, 1, 0, 0]);
      --  Storage, with the streams.
      Refer (P, 16#1901#, (if Apart then [130, 160, 260] else [130, 160]));
      Refer (P, 16#1902#, (if Item.Elsewhere then Numbers'[1 .. 0 => 0] elsif Apart then [20, 21] else [20]));
      Put_Set (B, 16#18#, 10, P);
      if not Item.Elsewhere then
         for Stream in 1 .. (if Apart then 2 else 1) loop
            P := (others => <>);
            V := (others => <>);
            Package_Name (V, Stream + 1);
            Property (P, 16#2701#, V);
            Property (P, 16#3F06#, 4, (if Item.Index = Nowhere or else Stream = 2 then 0 else 129));
            Property (P, 16#3F07#, 4, Stream);
            Put_Set (B, 16#23#, 19 + Stream, P);
         end loop;
      end if;
      Put_Package (16#36#, 1, 130, 1, Tracks, Material => True);
      Put_Package (16#37#, 2, 160, 1, (if Apart then 1 else Tracks), Material => False);
      if Apart then
         Put_Package (16#37#, 3, 260, 2, 2, Material => False);
      end if;
      if Has_Sound and then not Apart then
         P := (others => <>);
         Refer (P, 16#3F01#, [91, 92]);
         Put_Set (B, 16#44#, 90, P);
      end if;
      --  The pictures.
      P := (others => <>);
      Property (P, 16#3006#, 4, 2);
      Named (P, 16#3004#, Mapping (Item));
      Named (P, 16#3201#, Code_Of (Item));
      Property (P, 16#3203#, 4, Item.Width);
      Property (P, 16#3202#, 4, Rows);
      Property (P, 16#320C#, 1, Boolean'Pos (Item.Two_Fields));
      Ratio (P, 16#320E#, Item.Width, Item.Height);
      if Headers'Length > 0 then
         V := (others => <>);
         Bytes (V, Headers);
         Property (P, 16#8001#, V);
      end if;
      if Item.Form = Letters then
         V := (others => <>);
         Bytes (V, [16#52#, 8, 16#47#, 8, 16#42#, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
         Property (P, 16#3401#, V);
      else
         Property (P, 16#3301#, 4, 8);
         Property (P, 16#3302#, 4, 2);
         Property (P, 16#3308#, 4, (if Item.Form = Planar then 2 else 1));
      end if;
      Put_Set (B, (if Item.Form = Letters then 16#29# else 16#28#), 91, P);
      if Has_Sound then
         P := (others => <>);
         Property (P, 16#3006#, 4, 3);
         Named (P, 16#3004#,
                (case Item.Sound is
                    when Words  => [16#0D#, 1, 3, 1, 2, 1, 1, 1],
                    when A_Law  => [16#0D#, 1, 3, 1, 2, 16#0A#, (if Item.Cut = Each then 1 else 2), 0],
                    when others => [16#0D#, 1, 3, 1, 2, 6, (if Item.Cut = Each then 1 else 2), 0]));
         if Item.Sound = A_Law then
            Named (P, 16#3D06#, [4, 2, 2, 2, 3, 1, 1, 0]);
         end if;
         Ratio (P, 16#3D03#, Sound_Rate, 1);
         Property (P, 16#3D07#, 4, (if Item.Sound in Words | Linear_24 then 2 else 1));
         Property (P, 16#3D01#, 4, (if Item.Sound = Linear_24 then 24 elsif Item.Sound = A_Law then 8 else 16));
         Put_Set (B, 16#48#, 92, P);
      end if;
   end Put_Metadata;

   ---------------------------------------------------------------------------------------------------------------
   --  The file

   type Kind_Of_Partition is (First_One, Middle_One, Last_One);

   function Build
     (Item : Settings; Pictures : Picture_Vectors.Vector; Headers : Byte_Array := No_Headers) return Byte_Array
   is
      Count : constant Natural := Natural (Pictures.Length);
      File  : Builder;

      type Part is record
         Data       : Builder;
         Before     : Natural := 0;
         First, Stop : Natural := 0;
         SID        : Positive := 1;
      end record;
      package Part_Vectors is new Ada.Containers.Vectors (Positive, Part);
      package Place_Vectors is new Ada.Containers.Vectors (Natural, Natural);

      --  The partitions with data, where each picture is in its stream, and where the partitions begin.
      Parts   : Part_Vectors.Vector;
      Offsets : Place_Vectors.Vector;
      Places  : Place_Vectors.Vector;

      procedure Put_Piece (B : in out Builder; Key : Numbers; Data : Builder; Locked : Boolean := False) is
      begin
         if Locked then
            Name (B, [2, 4, 1, 1], [16#0D#, 1, 3, 1, 2, 16#7E#, 1, 0]);
         else
            Name (B, [1, 2, 1, 1], [16#0D#, 1, 3, 1, Key (1), Key (2), Key (3), Key (4)]);
         end if;
         Size (B, Length (Data));
         Append (B, Data);
         if Item.Filled then
            Fill (B, 511 - Length (B) mod 512);
         end if;
      end Put_Piece;

      function Data_Of (P : Picture) return Builder is ((Data => P.Data));

      function Sound_Of (First, Many : Natural) return Builder is
         B : Builder;
      begin
         Bytes (B, Stored_Sound (Item.Sound, First, Many));
         return B;
      end Sound_Of;

      procedure Make_Parts is
         Next : Part;
         All_Data : Builder;
         Done : Natural := 0;
      begin
         case Item.Cut is
            when Each =>
               for K in 1 .. Item.Parts loop
                  Next := (Before => Done, First => (K - 1) * Count / Item.Parts, Stop => K * Count / Item.Parts,
                           others => <>);
                  for N in Next.First .. Next.Stop - 1 loop
                     Offsets.Append (Done + Length (Next.Data));
                     if Item.Described then
                        Name (Next.Data, [2, 5, 1, 1], [16#0D#, 1, 3, 1, 4, 1, 1, 0]);
                        Size (Next.Data, 8);
                        U64_BE (Next.Data, Unsigned_64 (N));
                     end if;
                     Put_Piece (Next.Data, Picture_Key (Item), Data_Of (Pictures (N)), Item.Locked);
                     if Item.Sound /= Silent then
                        Put_Piece (Next.Data, Sound_Key (Item), Sound_Of (N, 1));
                     end if;
                  end loop;
                  Done := Done + Length (Next.Data);
                  Parts.Append (Next);
               end loop;
            when Whole | Anywhere =>
               for P of Pictures loop
                  Offsets.Append (Length (All_Data));
                  Append (All_Data, Data_Of (P));
               end loop;
               Next := (Stop => Count, others => <>);
               if Item.Cut = Whole then
                  Put_Piece (Next.Data, Picture_Key (Item), All_Data);
               else
                  while Done < Length (All_Data) loop
                     declare
                        Piece : Builder;
                     begin
                        for K in Done .. Natural'Min (Done + 1_000, Length (All_Data)) - 1 loop
                           Piece.Data.Append (All_Data.Data (K));
                        end loop;
                        Put_Piece (Next.Data, Picture_Key (Item), Piece);
                     end;
                     Done := Done + 1_000;
                  end loop;
               end if;
               Parts.Append (Next);
               if Item.Sound /= Silent then
                  Next := (Stop => 0, SID => Sound_SID (Item), others => <>);
                  Put_Piece (Next.Data, Sound_Key (Item), Sound_Of (0, Count));
                  Parts.Append (Next);
               end if;
         end case;
      end Make_Parts;

      --  The segments of the index for some pictures.
      procedure Put_Index (B : in out Builder; First, Stop : Natural) is
         From : Natural := First;
         Till : Natural;
      begin
         while From < Stop loop
            Till := From + Natural'Min (Item.Segment, Stop - From);
            declare
               P, V : Builder;
               Key  : Natural := From;
            begin
               Refer (P, 16#3C0A#, 200 + From);
               Ratio (P, 16#3F0B#, Rate, 1);
               Property (P, 16#3F0C#, 8, From);
               Property (P, 16#3F0D#, 8, Till - From);
               Property (P, 16#3F05#, 4, (if Item.Sized then Offsets (1) else 0));
               Property (P, 16#3F06#, 4, 129);
               Property (P, 16#3F07#, 4, 1);
               Property (P, 16#3F08#, 1, 0);
               if not Item.Sized then
                  U32_BE (V, Unsigned_32 (Till - From));
                  U32_BE (V, 11);
                  for N in From .. Till - 1 loop
                     --  Where the picture that is shown here is stored.
                     for S in 0 .. Count - 1 loop
                        if Pictures (S).Shown = N then
                           U8 (V, (S - N) mod 256);
                        end if;
                     end loop;
                     if Pictures (N).Key then
                        Key := N;
                     end if;
                     U8 (V, (Key - N) mod 256);
                     U8 (V, (if Pictures (N).Key then 128 else 0));
                     U64_BE (V, Unsigned_64 (Offsets.Element (N)));
                  end loop;
                  Property (P, 16#3F0A#, V);
               end if;
               Name (B, [2, 16#53#, 1, 1], [16#0D#, 1, 2, 1, 1, 16#10#, 1, 0]);
               Size (B, Length (P));
               Append (B, P);
            end;
            From := Till;
         end loop;
      end Put_Index;

      --  A partition: its pack, metadata, index and data. Footer is where the last one is, or 0.
      procedure Put_Partition
        (Kind : Kind_Of_Partition; Metadata, Index, Data : Builder; Before, SID : Natural; Ready : Boolean)
      is
         Here     : constant Natural := Length (File) - Item.Run_In;
         Previous : constant Natural := (if Places.Is_Empty then 0 else Places.Last_Element);
      begin
         Places.Append (Here);
         Name (File, [2, 5, 1, 1], [16#0D#, 1, 2, 1, 1, 2 + Kind_Of_Partition'Pos (Kind), (if Ready then 4 else 1), 0]);
         Size (File, 104);
         U16_BE (File, 1);
         U16_BE (File, 3);
         U32_BE (File, 1);
         U64_BE (File, Unsigned_64 (Here));
         U64_BE (File, Unsigned_64 (Previous));
         U64_BE (File, 0);
         U64_BE (File, Unsigned_64 (if Item.Uncounted then 0 else Length (Metadata)));
         U64_BE (File, Unsigned_64 (Length (Index)));
         U32_BE (File, (if Length (Index) > 0 then 129 else 0));
         U64_BE (File, Unsigned_64 (Before));
         U32_BE (File, Unsigned_32 (SID));
         Name (File, [4, 1, 1, 1], [16#0D#, 1, 2, 1, 1, 1, 9, 0]);
         U32_BE (File, 1);
         U32_BE (File, 16);
         Name (File, [4, 1, 1, 1], Mapping (Item));
         Append (File, Metadata);
         Append (File, Index);
         Append (File, Data);
      end Put_Partition;

      Empty, Metadata, Index : Builder;
      Footer                 : Natural;
   begin
      Make_Parts;
      for K in 1 .. Item.Run_In loop
         U8 (File, K mod 200);
      end loop;
      Put_Metadata (Metadata, Item, (if Item.Late then -1 else Count), Headers);
      if Item.Index = At_Start then
         Put_Index (Index, 0, Count);
      end if;
      Put_Partition (First_One, Metadata, Index, Empty, 0, 0, Ready => not Item.Late);
      if not Item.Elsewhere then
         for P of Parts loop
            Index := (others => <>);
            if Item.Index = In_Parts then
               Put_Index (Index, P.First, P.Stop);
            end if;
            Put_Partition (Middle_One, Empty, Index, P.Data, P.Before, P.SID, Ready => True);
         end loop;
      end if;
      Metadata := (others => <>);
      Index := (others => <>);
      if Item.Late then
         Put_Metadata (Metadata, Item, Count, Headers);
      end if;
      if Item.Index = At_End then
         Put_Index (Index, 0, Count);
      end if;
      Footer := Length (File) - Item.Run_In;
      Put_Partition (Last_One, Metadata, Index, Empty, 0, 0, Ready => True);
      --  Where the last partition is, in every pack.
      for K in Places.First_Index .. Places.Last_Index loop
         if K > 0 or else Item.Footer_Told then
            Patch_U32_BE (File, Item.Run_In + Places (K) + Head + 28, Unsigned_32 (Footer));
         end if;
      end loop;
      if Item.Listed then
         Name (File, [2, 5, 1, 1], [16#0D#, 1, 2, 1, 1, 16#11#, 1, 0]);
         Size (File, 12 * Natural (Places.Length) + 4);
         for K in Places.First_Index .. Places.Last_Index loop
            U32_BE (File, (if K in 1 .. Parts.Last_Index then Unsigned_32 (Parts (K).SID) else 0));
            U64_BE (File, Unsigned_64 (Places.Element (K)));
         end loop;
         U32_BE (File, Unsigned_32 (12 * Natural (Places.Length) + 4 + Head));
      end if;
      return To_Array (File);
   end Build;

end Videolib_Fixtures.MXF;
