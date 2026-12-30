package body Videolib_Fixtures.ASF is

   use Interfaces;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Streams.Stream_Element_Offset;

   --  Append an identifier written as "XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX".
   procedure Id (B : in out Builder; Text : String) is
      Plain : String (1 .. 32);
      Count : Natural := 0;
      Order : constant array (1 .. 16) of Positive := [4, 3, 2, 1, 6, 5, 8, 7, 9, 10, 11, 12, 13, 14, 15, 16];

      function Digit (Item : Character) return Natural is
        (if Item in '0' .. '9' then Character'Pos (Item) - Character'Pos ('0')
         else Character'Pos (Item) - Character'Pos ('A') + 10);
   begin
      for C of Text loop
         if C /= '-' then
            Count := Count + 1;
            Plain (Count) := C;
         end if;
      end loop;
      for K of Order loop
         B.U8 (16 * Digit (Plain (2 * K - 1)) + Digit (Plain (2 * K)));
      end loop;
   end Id;

   Data_Name : constant String := "75B22636-668E-11CF-A6D9-00AA0062CE6C";

   function Object (Name : String; Content : Builder) return Builder is
   begin
      return Result : Builder do
         Id (Result, Name);
         Result.U64_LE (Unsigned_64 (24 + Content.Length));
         Result.Append (Content);
      end return;
   end Object;

   procedure Wide (B : in out Builder; Value : String) is
   begin
      for C of Value loop
         B.U16_LE (Character'Pos (C));
      end loop;
      B.U16_LE (0);
   end Wide;

   procedure Zeros (B : in out Builder; Count : Natural) is
   begin
      for K in 1 .. Count loop
         B.U8 (0);
      end loop;
   end Zeros;

   --  A Stream Properties Object.
   function Description (Item : Stream) return Builder is
      Own, Check, Result : Builder;
      Count              : constant Natural := Natural (Item.Setup.Length);
   begin
      case Item.Kind is
         when Picture =>
            Own.U32_LE (Unsigned_32 (Item.Width));
            Own.U32_LE (Unsigned_32 (Item.Height));
            Own.U8 (2);
            Own.U16_LE (40 + Count);
            Own.U32_LE (Unsigned_32 (40 + Count));
            Own.U32_LE (Unsigned_32 (Item.Width));
            Own.U32_LE (Unsigned_32 (Item.Height));
            Own.U16_LE (1);
            Own.U16_LE (24);
            Own.Text (Item.Tag);
            Zeros (Own, 20);
            Own.Append (Builder'(Data => Item.Setup));
         when Sound =>
            Own.Append (Builder'(Data => Item.Setup));
         when Command =>
            null;
      end case;
      Id (Result, (case Item.Kind is
                      when Picture => "BC19EFC0-5B4D-11CF-A8FD-00805F5C442B",
                      when Sound   => "F8699E40-5B4D-11CF-A8FD-00805F5C442B",
                      when Command => "59DACFC0-59E6-11D0-A3AC-00A0C90348F6"));
      if Item.Span > 1 then
         Id (Result, "BFC3CD50-618F-11CF-8BB2-00AA00B4E220");
         Check.U8 (Item.Span);
         Check.U16_LE (Item.Portion);
         Check.U16_LE (Item.Piece);
         Check.U16_LE (1);
         Check.U8 (0);
      else
         Id (Result, "20FB5700-5B55-11CF-A8FD-00805F5C442B");
      end if;
      Result.U64_LE (Unsigned_64 (Item.Offset) * 10_000);
      Result.U32_LE (Unsigned_32 (Own.Length));
      Result.U32_LE (Unsigned_32 (Check.Length));
      Result.U16_LE (Item.Number + (if Item.Locked then 2 ** 15 else 0));
      Result.U32_LE (0);
      Result.Append (Own);
      Result.Append (Check);
      return Object ("B7DC0791-A9B7-11CF-8EE6-00C00C205365", Result);
   end Description;

   --  An Extended Stream Properties Object.
   function Extended (Item : Stream) return Builder is
      Result, Name : Builder;
   begin
      Zeros (Result, 16);
      Result.U32_LE (Unsigned_32 (Item.Bit_Rate));
      Zeros (Result, 28);
      Result.U16_LE (Item.Number);
      Result.U16_LE (1);
      Result.U64_LE (Unsigned_64 (Item.Frame_Time));
      Result.U16_LE (1);
      Result.U16_LE (1);
      Wide (Name, Item.Name);
      Result.U16_LE (0);
      Result.U16_LE (Name.Length);
      Result.Append (Name);
      --  A payload extension system.
      Zeros (Result, 18);
      Result.U32_LE (3);
      Zeros (Result, 3);
      if Item.Inside then
         Result.Append (Description (Item));
      end if;
      return Object ("14E6A5CB-C672-4332-8399-A96952065B5A", Result);
   end Extended;

   function Build (Streams : Stream_List; Objects : Object_Vectors.Vector; Form : Shape := (others => <>))
      return Byte_Array
   is
      package Number_Vectors is new Ada.Containers.Vectors (Positive, Natural);

      Room       : constant Positive := Form.Packet_Size;
      Packets    : Builder;
      Count      : Natural := 0;
      Current    : Builder;                        --  the payloads of the packet being written
      Payloads   : Natural := 0;
      Send       : Natural := 0;
      Homes      : Number_Vectors.Vector;          --  the packet in which each object begins

      --  The bytes before the payloads.
      function Head_Size return Natural is
        ((if Form.Correction then 3 else 0) + 2 + (if Form.Lengths then 2 else 0) + 2 + 6
         + (if Form.Packets = Single then 0 else 1));

      procedure Flush is
         Head : Builder;
      begin
         if Payloads = 0 then
            return;
         end if;
         if Form.Correction then
            Head.U8 (16#82#);
            Head.U8 (0);
            Head.U8 (0);
         end if;
         Head.U8 ((if Form.Packets = Single then 0 else 1) + 16#10# + (if Form.Lengths then 16#40# else 0));
         Head.U8 (16#5D#);
         if Form.Lengths then
            Head.U16_LE (Room);
         end if;
         Head.U16_LE (Room - Head_Size - Current.Length);
         Head.U32_LE (Unsigned_32 (Send));
         Head.U16_LE (40);
         if Form.Packets /= Single then
            Head.U8 (Payloads + 16#80#);
         end if;
         Packets.Append (Head);
         Packets.Append (Current);
         Zeros (Packets, Room - Head.Length - Current.Length);
         Count := Count + 1;
         Payloads := 0;
         Current := (others => <>);
      end Flush;

      procedure Begin_Payload (Item : Media_Object; Number : Natural; Offset : Natural; Size : Natural) is
         Stream : Videolib_Fixtures.ASF.Stream renames Streams (Item.Source);
      begin
         if Payloads = 0 then
            Send := Item.Time;
         end if;
         Payloads := Payloads + 1;
         Current.U8 (Stream.Number + (if Item.Key then 128 else 0));
         Current.U8 (Number mod 256);
         Current.U32_LE (Unsigned_32 (Offset));
         Current.U8 (8);
         Current.U32_LE (Unsigned_32 (Size));
         Current.U32_LE (Unsigned_32 (Item.Time + Form.Preroll));
         if Form.Packets /= Single then
            null;
         end if;
      end Begin_Payload;

      --  Spread sound out: the pieces column by column.
      function Spread (Item : Media_Object) return Byte_Vectors.Vector is
         S      : Stream renames Streams (Item.Source);
         Pieces : constant Positive := S.Portion / S.Piece;
         Result : Byte_Vectors.Vector := Item.Data;
      begin
         if S.Span > 1 and then Natural (Item.Data.Length) = S.Span * S.Portion then
            for K in 0 .. Pieces * S.Span - 1 loop
               for B in 0 .. S.Piece - 1 loop
                  Result (((K / S.Span) + (K mod S.Span) * Pieces) * S.Piece + B) := Item.Data (K * S.Piece + B);
               end loop;
            end loop;
         end if;
         return Result;
      end Spread;

      Payload_Head : constant Positive := 15 + (if Form.Packets = Single then 0 else 2);

      procedure Write_Whole (Item : Media_Object; Number : Natural) is
         Data  : constant Byte_Vectors.Vector := Spread (Item);
         Size  : constant Natural := Natural (Data.Length);
         Place : Natural := 0;
         Part  : Natural;
      begin
         while Place < Size loop
            if Payloads > 0
              and then (Form.Packets = Single or else Payloads = 63
                        or else Room - Head_Size - Current.Length < Payload_Head + 1)
            then
               Flush;
            end if;
            Part := Integer'Min (Size - Place, Room - Head_Size - Current.Length - Payload_Head);
            if Place = 0 then
               Homes.Append (Count);
            end if;
            Begin_Payload (Item, Number, Place, Size);
            if Form.Packets /= Single then
               Current.U16_LE (Part);
            end if;
            for K in Place .. Place + Part - 1 loop
               Current.Data.Append (Data (K));
            end loop;
            Place := Place + Part;
         end loop;
      end Write_Whole;

      --  Whether an object can stand in one payload with the one before it.
      function Joins (Number, First, Step, Size : Natural) return Boolean is
        (Number <= Objects.Last_Index
         and then Objects (Number).Source = Objects (First).Source
         and then Objects (Number).Key = Objects (First).Key
         and then Natural (Objects (Number).Data.Length) <= 255
         and then Objects (Number).Time = Objects (First).Time + (Number - First) * Step
         and then Size + 1 + Natural (Objects (Number).Data.Length) <= Room - Head_Size - 10);

      procedure Write_Packed is
         First : Positive := 1;
         Last  : Natural;
         Step  : Natural;
         Inner : Builder;
      begin
         while First <= Objects.Last_Index loop
            Inner := (others => <>);
            Last := First - 1;
            Step := (if First < Objects.Last_Index
                     then Integer'Min (255, Integer'Max (0, Objects (First + 1).Time - Objects (First).Time)) else 0);
            while Joins (Last + 1, First, Step, Inner.Length) loop
               Last := Last + 1;
               Inner.U8 (Natural (Objects (Last).Data.Length));
               Inner.Append (Builder'(Data => Objects (Last).Data));
            end loop;
            if Last < First then
               Write_Whole (Objects (First), First);
               First := First + 1;
            else
               if Payloads = 63 or else Room - Head_Size - Current.Length < Inner.Length + 10 then
                  Flush;
               end if;
               if Payloads = 0 then
                  Send := Objects (First).Time;
               end if;
               Payloads := Payloads + 1;
               Current.U8 (Streams (Objects (First).Source).Number + (if Objects (First).Key then 128 else 0));
               Current.U8 (First mod 256);
               Current.U32_LE (Unsigned_32 (Objects (First).Time + Form.Preroll));
               Current.U8 (1);
               Current.U8 (Step);
               Current.U16_LE (Inner.Length);
               Current.Append (Inner);
               for K in First .. Last loop
                  Homes.Append (Count);
               end loop;
               First := Last + 1;
            end if;
         end loop;
      end Write_Packed;

      --  The packet with the last key picture of a stream not after a time, or the first one.
      function Home_At (Source : Positive; Time : Natural) return Natural is
         Result : Natural := 0;
         Found  : Boolean := False;
      begin
         for K in 1 .. Objects.Last_Index loop
            if Objects (K).Source = Source and then Objects (K).Key
              and then (not Found or else Objects (K).Time <= Time)
            then
               Result := Homes (K);
               Found := True;
            end if;
         end loop;
         return Result;
      end Home_At;

      Header, Inner, Item, Result, Content : Builder;
      Number   : Natural := 0;
      Longest  : Natural := 0;

      procedure Add (Name : String; What : Builder) is
      begin
         Header.Append (Object (Name, What));
         Number := Number + 1;
      end Add;
   begin
      if Form.Packets = Packed then
         Write_Packed;
      else
         for K in 1 .. Objects.Last_Index loop
            Write_Whole (Objects (K), K);
         end loop;
      end if;
      Flush;
      for O of Objects loop
         Longest := Integer'Max (Longest, O.Time + 40);
      end loop;

      --  File Properties.
      Zeros (Item, 16);
      Item.U64_LE (0);
      Item.U64_LE (0);
      Item.U64_LE (if Form.Live then 0 else Unsigned_64 (Count));
      Item.U64_LE (Unsigned_64 (Longest + Form.Preroll) * 10_000);
      Item.U64_LE (Unsigned_64 (Longest) * 10_000);
      Item.U64_LE (Unsigned_64 (Form.Preroll));
      Item.U32_LE (if Form.Live then 1 else 2);
      Item.U32_LE (Unsigned_32 (Room));
      Item.U32_LE (Unsigned_32 (Room));
      Item.U32_LE (100_000);
      Add ("8CABDCA1-A947-11CF-8EE4-00C00C205365", Item);
      for S of Streams loop
         if not S.Inside then
            Header.Append (Description (S));
            Number := Number + 1;
         end if;
      end loop;
      --  The Header Extension with languages, extended descriptions and shapes of pixels.
      Item := (others => <>);
      Item.U16_LE (2);
      Item.U8 (12);
      Wide (Item, "en-us");
      Item.U8 (6);
      Wide (Item, "da");
      Inner.Append (Object ("7C4346A9-EFE0-4BFC-B229-393EDE415C85", Item));
      for S of Streams loop
         if S.Frame_Time > 0 or else S.Inside or else S.Bit_Rate > 0 then
            Inner.Append (Extended (S));
         end if;
         if S.Aspect_X > 0 then
            Item := (others => <>);
            Item.U16_LE (2);
            for K in 1 .. 2 loop
               Item.U16_LE (0);
               Item.U16_LE (S.Number);
               Item.U16_LE (26);
               Item.U16_LE (3);
               Item.U32_LE (4);
               Wide (Item, (if K = 1 then "AspectRatioX" else "AspectRatioY"));
               Item.U32_LE (Unsigned_32 (if K = 1 then S.Aspect_X else S.Aspect_Y));
            end loop;
            Inner.Append (Object ("C5F8CBEA-5BAF-4877-8467-AA8C44FA4CCA", Item));
         end if;
      end loop;
      if Form.Lock = Advanced then
         Item := (others => <>);
         Item.U16_LE (1);
         Zeros (Item, 20);
         Item.U16_LE (1);
         Item.U16_LE (1);
         Item.U16_LE (2);
         Item.U16_LE (Streams (Streams'First).Number);
         Item.U32_LE (4);
         Zeros (Item, 4);
         Inner.Append (Object ("43058533-6981-49E6-9B74-AD12CB86D58C", Item));
      end if;
      Item := (others => <>);
      Id (Item, "ABD3D211-A9BA-11CF-8EE6-00C00C205365");
      Item.U16_LE (6);
      Item.U32_LE (Unsigned_32 (Inner.Length));
      Item.Append (Inner);
      Add ("5FBF03B5-A92E-11CF-8EE3-00C00C205365", Item);
      if Form.Lock in Old | Extended then
         Item := (others => <>);
         Zeros (Item, 16);
         Add ((if Form.Lock = Old then "2211B3FB-BD23-11D2-B4B7-00A0C955FC6E"
               else "298AE614-2622-4C17-B935-DAE07EE9289C"), Item);
      end if;
      if Form.Title /= null then
         Item := (others => <>);
         Content := (others => <>);
         Wide (Content, Form.Title.all);
         Item.U16_LE (Content.Length);
         Zeros (Item, 8);
         Item.Append (Content);
         Add ("75B22633-668E-11CF-A6D9-00AA0062CE6C", Item);
         if Form.Marker then
            Item := (others => <>);
            Zeros (Item, 16);
            Item.U32_LE (1);
            Item.U16_LE (0);
            Item.U16_LE (0);
            Item.U64_LE (0);
            Item.U64_LE (Unsigned_64 (Form.Preroll + 40) * 10_000);
            Item.U16_LE (12 + Content.Length);
            Item.U32_LE (0);
            Item.U32_LE (0);
            Item.U32_LE (Unsigned_32 (Content.Length / 2));
            Item.Append (Content);
            Add ("F487CD01-A951-11CF-8EE6-00C00C205365", Item);
         end if;
      end if;
      Id (Result, "75B22630-668E-11CF-A6D9-00AA0062CE6C");
      Result.U64_LE (Unsigned_64 (30 + Header.Length));
      Result.U32_LE (Unsigned_32 (Number));
      Result.U8 (1);
      Result.U8 (2);
      Result.Append (Header);
      if Form.Strange then
         Item := (others => <>);
         Zeros (Item, 100);
         Result.Append (Object ("01234567-89AB-CDEF-0123-456789ABCDEF", Item));
      end if;

      Id (Result, Data_Name);
      Result.U64_LE (if Form.Live then 0 else Unsigned_64 (50 + Packets.Length));
      Zeros (Result, 16);
      Result.U64_LE (if Form.Live then 0 else Unsigned_64 (Count));
      Result.U16_LE (16#101#);
      Result.Append (Packets);

      if Form.Index in Simple | Wrong then
         --  One for each video stream, an entry every 100 ms.
         for S in Streams'Range loop
            if Streams (S).Kind = Picture then
               Item := (others => <>);
               Zeros (Item, 16);
               Item.U64_LE (1_000_000);
               Item.U32_LE (1);
               Item.U32_LE (Unsigned_32 ((Longest + Form.Preroll) / 100 + 1));
               for K in 0 .. (Longest + Form.Preroll) / 100 loop
                  Item.U32_LE
                    (Unsigned_32
                       (if Form.Index = Wrong then Count - 1
                        else Home_At (S, Integer'Max (0, 100 * K - Form.Preroll))));
                  Item.U16_LE (1);
               end loop;
               Result.Append (Object ("33000890-E5B1-11CF-89F4-00A0C90349CB", Item));
            end if;
         end loop;
      elsif Form.Index = Common then
         --  In two blocks.
         declare
            Total : constant Positive := (Longest + Form.Preroll) / 100 + 1;
            Half  : constant Positive := Integer'Max (1, Total / 2);
         begin
            Item := (others => <>);
            Item.U32_LE (100);
            Item.U16_LE (Streams'Length);
            Item.U32_LE (2);
            for S of Streams loop
               Item.U16_LE (S.Number);
               Item.U16_LE (3);
            end loop;
            for Block in 0 .. 1 loop
               Item.U32_LE (Unsigned_32 (if Block = 0 then Half else Total - Half));
               for S of Streams loop
                  Item.U64_LE (0);
               end loop;
               for K in (if Block = 0 then 0 else Half) .. (if Block = 0 then Half else Total) - 1 loop
                  for S in Streams'Range loop
                     Item.U32_LE
                       (Unsigned_32 (Room * Home_At (S, Integer'Max (0, 100 * K - Form.Preroll))));
                  end loop;
               end loop;
            end loop;
            Result.Append (Object ("D6E229D3-35DA-11D1-9034-00A0C90349BE", Item));
         end;
      end if;
      return Result.To_Array;
   end Build;

   function First_Packet (File : Byte_Array) return Natural is
      Mark : Builder;
   begin
      Id (Mark, Data_Name);
      declare
         Wanted : constant Byte_Array := Mark.To_Array;
      begin
         for K in File'First .. File'Last - Wanted'Length + 1 loop
            if File (K) = Wanted (Wanted'First) and then File (K .. K + Wanted'Length - 1) = Wanted then
               return Natural (K - File'First) + 50;
            end if;
         end loop;
      end;
      raise Program_Error with "no data packets";
   end First_Packet;

end Videolib_Fixtures.ASF;
