package body Videolib_Fixtures.MPEG is

   use Interfaces;

   Wrap : constant := 2 ** 33;

   --  The stream_id_extension of the AC-3 packets inside a TrueHD stream.
   Embedded : constant := 16#76#;

   --  A 33-bit time in 5 bytes with the marker bits; Mark is the first half byte (2.4.3.7).
   procedure Put_Time (B : in out Builder; Mark : Natural; Time : Ticks) is
      T : constant Natural := Natural ((Time mod Wrap) / 2 ** 30);
      L : constant Natural := Natural ((Time mod Wrap) mod 2 ** 30);
   begin
      B.U8 (16 * Mark + 2 * T + 1);
      B.U16_BE (2 * (L / 2 ** 15) + 1);
      B.U16_BE (2 * (L mod 2 ** 15) + 1);
   end Put_Time;

   --  The header of a PES packet with Size bytes of data; Size 0 leaves the length open.
   function PES_Header (Item : Unit; Stream_Id, Size : Natural; First, Scrambled : Boolean; Extension : Natural := 0)
      return Builder
   is
      B     : Builder;
      Timed : constant Boolean := First and then Item.PTS /= No_Time;
      Both  : constant Boolean := Timed and then Item.DTS not in No_Time | Item.PTS;
      Extra : constant Natural := (if Both then 10 elsif Timed then 5 else 0)
        + (if Extension > 0 then 3 else 0);
   begin
      B.U24_BE (1);
      B.U8 (Stream_Id);
      --  Longer packets of video leave their length out.
      B.U16_BE (if Size = 0 or else Size + 3 + Extra > 65_535 then 0 else Size + 3 + Extra);
      B.U8 (if Scrambled then 16#90# else 16#80#);
      B.U8 ((if Both then 16#C0# elsif Timed then 16#80# else 0) + Boolean'Pos (Extension > 0));
      B.U8 (Extra);
      if Timed then
         Put_Time (B, (if Both then 3 else 2), Item.PTS);
      end if;
      if Both then
         Put_Time (B, 1, Item.DTS);
      end if;
      if Extension > 0 then
         B.U8 (16#0F#);
         B.U8 (16#81#);
         B.U8 (Extension);
      end if;
      return B;
   end PES_Header;

   --  CRC_32 of Annex A.
   function CRC (B : Builder; From : Natural) return Unsigned_32 is
      R : Unsigned_32 := Unsigned_32'Last;
   begin
      for I in From .. B.Length - 1 loop
         R := R xor Shift_Left (Unsigned_32 (Byte'(B.Data (I))), 24);
         for K in 1 .. 8 loop
            R := (if (R and 16#8000_0000#) /= 0 then Shift_Left (R, 1) xor 16#04C1_1DB7# else Shift_Left (R, 1));
         end loop;
      end loop;
      return R;
   end CRC;

   function Transport
     (Streams : Stream_List; Units : Unit_Vectors.Vector; Stride : Positive := 188; Lead : Natural := 0)
      return Byte_Array
   is
      Result   : Builder;
      Counters : array (0 .. 16#1FFF#) of Natural := [others => 15];
      Programs : Natural := 0;
      Count    : Natural := 0;

      --  One packet of 188 bytes with as much of Data from Next on as fits.
      procedure Put_Packet
        (PID : Natural; Data : Builder; Next : in out Natural; Clock : Ticks; Scrambled : Boolean := False)
      is
         Field : Builder;
         Left  : constant Natural := Data.Length - Next;
         Room  : Natural;
         Start : constant Boolean := Next = 0;
      begin
         if Clock /= No_Time then
            --  The clock reference: 33 bits, 6 reserved, 9 of the extension.
            Field.U8 (16#10#);
            Field.U32_BE (Unsigned_32 ((Clock mod Wrap) / 2));
            Field.U16_BE (Natural (Clock mod 2) * 2 ** 15 + 16#7E00#);
         end if;
         Room := 184 - (if Field.Length > 0 then Field.Length + 1 else 0);
         if Left < Room then
            if Field.Length = 0 and then Left < 183 then
               Field.U8 (0);
            end if;
            while Field.Length + 1 + Left < 184 loop
               Field.U8 (16#FF#);
            end loop;
            Room := Left;
         end if;
         if Stride = 192 then
            Result.U32_BE (Unsigned_32 (300 * Count));
         end if;
         Count := Count + 1;
         Counters (PID) := (Counters (PID) + 1) mod 16;
         Result.U8 (16#47#);
         Result.U16_BE ((if Start then 16#4000# else 0) + PID);
         Result.U8 ((if Scrambled then 16#80# else 0) + (if Room < 184 then 16#30# else 16#10#) + Counters (PID));
         if Room < 184 then
            Result.U8 (Field.Length);
            Result.Append (Field);
         end if;
         for K in Next .. Next + Room - 1 loop
            Result.Data.Append (Data.Data (K));
         end loop;
         Next := Next + Room;
         for K in 1 .. (if Stride = 204 then 16 else 0) loop
            Result.U8 (16#47#);
         end loop;
      end Put_Packet;

      procedure Put_Section (PID : Natural; Section : Builder) is
         B    : Builder;
         Next : Natural := 0;
      begin
         B.U8 (0);
         B.Append (Section);
         B.U32_BE (CRC (B, 1));
         while B.Length < 184 loop
            B.U8 (16#FF#);
         end loop;
         Put_Packet (PID, B, Next, No_Time);
      end Put_Section;

      function PID_Of (S : Stream; Number : Positive) return Positive is
        (if S.Changes_At > 0 and then Number >= S.Changes_At then S.Later_PID else S.PID);

      --  The tables as they are before unit Number.
      procedure Put_Tables (Number : Positive) is
         B : Builder;
      begin
         B.U8 (0);
         B.U16_BE (16#B000# + 9 + 4 * Programs);
         B.U16_BE (1);
         B.U24_BE (16#C10000#);
         for P in 1 .. Programs loop
            B.U16_BE (P);
            B.U16_BE (16#E000# + 16#1000# + P);
         end loop;
         Put_Section (0, B);
         for P in 1 .. Programs loop
            declare
               M       : Builder;
               List    : Builder;
               Clock   : Natural := 0;
               Version : Natural := 0;
            begin
               for S of Streams loop
                  if S.Program = P and then S.Extension /= Embedded then
                     Clock := (if Clock = 0 then PID_Of (S, Number) else Clock);
                     Version := Version + Boolean'Pos (S.Changes_At in 1 .. Number);
                     List.U8 (S.Kind);
                     List.U16_BE (16#E000# + PID_Of (S, Number));
                     List.U16_BE (16#F000#);
                  end if;
               end loop;
               M.U8 (2);
               M.U16_BE (16#B000# + 13 + List.Length);
               M.U16_BE (P);
               M.U8 (16#C1# + 2 * Version);
               M.U16_BE (0);
               M.U16_BE (16#E000# + Clock);
               M.U16_BE (16#F000#);
               M.Append (List);
               Put_Section (16#1000# + P, M);
            end;
         end loop;
      end Put_Tables;
   begin
      for S of Streams loop
         Programs := Natural'Max (Programs, S.Program);
      end loop;
      for K in 1 .. Lead loop
         Result.U8 ((37 * K) mod 64);
      end loop;
      for I in 1 .. Units.Last_Index loop
         declare
            Item  : Unit renames Units.Constant_Reference (I);
            S     : Stream renames Streams (Item.Source);
            Bytes : Builder;
            Next  : Natural := 0;
            Clock : Ticks :=
              (if Item.DTS /= No_Time then Item.DTS - 9_000 elsif Item.PTS /= No_Time then Item.PTS - 9_000
               else No_Time);
         begin
            if Item.Source = 1 then
               Put_Tables (I);
            end if;
            if (for some K in 1 .. Item.Source - 1 => Streams (K).Program = S.Program) then
               Clock := No_Time;
            end if;
            Bytes.Append (PES_Header (Item, S.Stream_Id, 0, True, False));
            if S.Stream_Id not in 16#E0# .. 16#EF# then
               Bytes := PES_Header (Item, S.Stream_Id, Natural (Item.Data.Length), True, False, S.Extension);
            end if;
            Bytes.Data.Append_Vector (Item.Data);
            while Next < Bytes.Length loop
               Put_Packet (PID_Of (S, I), Bytes, Next, Clock, S.Scrambled);
               Clock := No_Time;
            end loop;
         end;
      end loop;
      return Result.To_Array;
   end Transport;

   function Packs (Streams : Stream_List; Units : Unit_Vectors.Vector) return Byte_Array is
      Result : Builder;
      Clock  : Ticks := 0;
   begin
      for Item of Units loop
         declare
            S     : Stream renames Streams (Item.Source);
            Next  : Natural := 0;
            Size  : Natural;
            High  : Natural;
            Head  : Builder;
            --  The header of the substream: one byte more for the TrueHD of HD DVDs.
            Extra : constant Natural := (if S.Sub_Id = 0 then 0 elsif S.Sub_Id in 16#B0# .. 16#BF# then 5 else 4);
         begin
            if Item.DTS /= No_Time or else Item.PTS /= No_Time then
               Clock := (if Item.DTS /= No_Time then Item.DTS else Item.PTS) + Wrap - 9_000;
            end if;
            while Next < Natural (Item.Data.Length) loop
               --  pack_header: 01, 33 bits of the clock with marker bits, 9 of its extension, the rate.
               Result.U32_BE (16#1BA#);
               High := Natural ((Clock mod Wrap) / 2 ** 30);
               Result.U8 (16#44# + 8 * High + Natural ((Clock / 2 ** 28) mod 4));
               Result.U8 (Natural ((Clock / 2 ** 20) mod 256));
               Result.U8 (8 * Natural ((Clock / 2 ** 15) mod 32) + 4 + Natural ((Clock / 2 ** 13) mod 4));
               Result.U8 (Natural ((Clock / 2 ** 5) mod 256));
               Result.U8 (8 * Natural (Clock mod 32) + 4);
               Result.U8 (1);
               Result.U24_BE (4 * 25_200 + 3);
               Result.U8 (16#F8#);
               Size := Natural'Min (Natural (Item.Data.Length) - Next, 2_010 - Extra);
               Head := PES_Header (Item, S.Stream_Id, Size + Extra, Next = 0, S.Scrambled, S.Extension);
               if S.Sub_Id > 0 then
                  --  The substream, the frames that start here, and where the first one does.
                  Head.U8 (S.Sub_Id);
                  Head.U8 (Boolean'Pos (Next = 0));
                  Head.U16_BE (Boolean'Pos (Next = 0));
                  if Extra = 5 then
                     Head.U8 (0);
                  end if;
               end if;
               Result.Append (Head);
               for K in Next .. Next + Size - 1 loop
                  Result.Data.Append (Item.Data (K));
               end loop;
               Next := Next + Size;
            end loop;
         end;
      end loop;
      Result.U32_BE (16#1B9#);
      return Result.To_Array;
   end Packs;

end Videolib_Fixtures.MPEG;
