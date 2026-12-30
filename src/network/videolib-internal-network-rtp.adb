with Ada.Streams;

package body Videolib.Internal.Network.RTP is

   use Interfaces;
   use type Ada.Streams.Stream_Element;

   --  Numbers are counted from here, so that a packet before the first one has a number too.
   Origin : constant Natural_64 := 2 ** 32;

   --  This many packets waiting for one is enough, and a jump beyond Longest_Jump is a new start.
   Most_Waiting : constant := 512;
   Longest_Jump : constant := 3_000;

   function Word (Data : Byte_Array; Place : Byte_Offset) return Unsigned_16 is
     (Shift_Left (Unsigned_16 (Data (Place)), 8) or Unsigned_16 (Data (Place + 1)));

   function Double (Data : Byte_Array; Place : Byte_Offset) return Unsigned_32 is
     (Shift_Left (Unsigned_32 (Word (Data, Place)), 16) or Unsigned_32 (Word (Data, Place + 2)));

   function Image (Value : Unsigned_32) return Byte_Array is
     [Byte (Shift_Right (Value, 24)), Byte (Shift_Right (Value, 16) and 255), Byte (Shift_Right (Value, 8) and 255),
      Byte (Value and 255)];

   function Read (Data : Byte_Array) return Header is
      Result : Header;
      Place  : Byte_Offset := Data'First + 12;
      Last   : Byte_Offset := Data'Last;
      Size   : Byte_Offset;
   begin
      if Data'Length < 12 or else Data (Data'First) / 64 /= 2 then
         return Result;
      end if;
      Place := Place + 4 * Byte_Offset (Data (Data'First) mod 16);
      if Data (Data'First) / 16 mod 2 = 1 then
         if Place + 3 > Last then
            return Result;
         end if;
         Place := Place + 4 + 4 * Byte_Offset (Word (Data, Place + 2));
      end if;
      if Data (Data'First) / 32 mod 2 = 1 then
         Size := Byte_Offset (Data (Last));
         if Size = 0 or else Last - Size < Place - 1 then
            return Result;
         end if;
         Last := Last - Size;
      end if;
      if Place > Last + 1 then
         return Result;
      end if;
      Result :=
        (Good     => True,
         Marker   => Data (Data'First + 1) >= 128,
         Payload  => Natural (Data (Data'First + 1) mod 128),
         Sequence => Word (Data, Data'First + 2),
         Stamp    => Double (Data, Data'First + 4),
         Source   => Double (Data, Data'First + 8),
         First    => Place,
         Last     => Last);
      return Result;
   end Read;

   procedure Reset (Item : in out Queue; Known : Boolean := False; First : Unsigned_16 := 0) is
   begin
      Item.Waiting.Clear;
      Item.Begun := Known;
      Item.Next := Origin + Natural_64 (First);
      Item.Highest := Item.Next;
      Item.First := Item.Next;
      Item.Has_Source := False;
      Item.Restarted := False;
      Item.Gap := False;
      Item.Lost := 0;
      Item.Late := 0;
      Item.Came := 0;
      Item.Told_High := Item.Next;
      Item.Told_Came := 0;
      Item.Has_Transit := False;
      Item.Jitter := 0.0;
      Item.Sent_At := 0;
   end Reset;

   procedure Begin_At (Item : in out Queue; First : Unsigned_16) is
      Step  : Integer;
      Place : Natural_64;
   begin
      if not Item.Waiting.Is_Empty then
         Step := Integer (First - Unsigned_16 (Item.Waiting.First_Key mod 65_536));
         Step := (if Step >= 32_768 then Step - 65_536 else Step);
         Place := Natural_64 (Tick (Item.Waiting.First_Key) + Tick (Step));
         while not Item.Waiting.Is_Empty and then Item.Waiting.First_Key < Place loop
            Item.Waiting.Delete_First;
         end loop;
      end if;
      if Item.Waiting.Is_Empty then
         Reset (Item, True, First);
      else
         Item.Next := Place;
         Item.First := Place;
         Item.Told_High := Place;
         Item.Came := Natural_64 (Item.Waiting.Length);
         Item.Told_Came := 0;
         Item.Restarted := False;
         Item.Gap := False;
      end if;
   end Begin_At;

   procedure Put (Item : in out Queue; Data : Byte_Array; Now : Ada.Real_Time.Time) is
      Head  : constant Header := Read (Data);
      Place : Natural_64;
      Step  : Integer;

      --  Another source, or another count: what waits is given up.
      procedure Begin_Anew is
      begin
         Item.Waiting.Clear;
         Item.Next := Origin + Natural_64 (Head.Sequence);
         Item.Highest := Item.Next;
         Item.First := Item.Next;
         Item.Came := 0;
         Item.Told_High := Item.Next;
         Item.Told_Came := 0;
         Item.Gap := False;
         Item.Restarted := Item.Begun;
         Item.Begun := True;
      end Begin_Anew;
   begin
      if not Head.Good then
         return;
      end if;
      if not Item.Begun or else (Item.Has_Source and then Head.Source /= Item.Source) then
         Begin_Anew;
      end if;
      Item.Source := Head.Source;
      Item.Has_Source := True;
      --  The way from the highest number so far, at most half a round in either direction.
      Step := Integer (Head.Sequence - Unsigned_16 (Item.Highest mod 65_536));
      if Step >= 32_768 then
         Step := Step - 65_536;
      end if;
      if abs Step > Longest_Jump then
         Begin_Anew;
         Step := 0;
      end if;
      Place := Natural_64 (Tick (Item.Highest) + Tick (Step));
      if Place < Item.Next or else Item.Waiting.Contains (Place) then
         Item.Late := Item.Late + 1;
         return;
      end if;
      Item.Came := Item.Came + 1;
      Item.Highest := Natural_64'Max (Item.Highest, Place);
      Item.Waiting.Insert (Place, Data);
      if not Item.Gap and then Item.Waiting.First_Key > Item.Next then
         Item.Gap := True;
         Item.Gap_From := Now;
      end if;
   end Put;

   procedure Take
     (Item     : in out Queue;
      Now      : Ada.Real_Time.Time;
      Patience : Ada.Real_Time.Time_Span;
      Data     : out Byte_Holders.Holder;
      Broken   : out Boolean;
      Found    : out Boolean)
   is
      First : Natural_64;
   begin
      Data.Clear;
      Broken := False;
      Found := False;
      if Item.Waiting.Is_Empty then
         return;
      end if;
      First := Item.Waiting.First_Key;
      if First > Item.Next then
         if not Item.Gap then
            Item.Gap := True;
            Item.Gap_From := Now;
         end if;
         if Now < Item.Gap_From + Patience and then Natural (Item.Waiting.Length) < Most_Waiting then
            return;
         end if;
         Item.Lost := Item.Lost + (First - Item.Next);
         Broken := True;
      end if;
      Broken := Broken or else Item.Restarted;
      Item.Restarted := False;
      Item.Gap := False;
      Data.Replace_Element (Item.Waiting.First_Element);
      Item.Waiting.Delete_First;
      Item.Next := First + 1;
      Found := True;
   end Take;

   function Is_Empty (Item : Queue) return Boolean is (Item.Waiting.Is_Empty);
   function Lost (Item : Queue) return Natural_64 is (Item.Lost);
   function Late (Item : Queue) return Natural_64 is (Item.Late);

   procedure Read_Control
     (Item : in out Queue; Data : Byte_Array; Now : Ada.Real_Time.Time; Clock : out Clock_Report; Bye : out Boolean)
   is
      Place : Byte_Offset := Data'First;
      Size  : Byte_Offset;
      Mine  : Boolean;
   begin
      Clock := (others => <>);
      Bye := False;
      while Place + 7 <= Data'Last and then Data (Place) / 64 = 2 loop
         Size := 4 * (Byte_Offset (Word (Data, Place + 2)) + 1);
         exit when Size > Data'Last - Place + 1;
         Mine := not Item.Has_Source or else (Size >= 8 and then Double (Data, Place + 4) = Item.Source);
         case Data (Place + 1) is
            when 200 =>
               if Mine and then Size >= 28 then
                  Clock :=
                    (Known => True,
                     Wall  => Tick (Double (Data, Place + 8)) * 1_000_000_000
                              + Tick (Shift_Right (Unsigned_64 (Double (Data, Place + 12)) * 1_000_000_000, 32)),
                     Stamp => Double (Data, Place + 16));
                  Item.Sent_At :=
                    Shift_Left (Double (Data, Place + 8), 16) or Shift_Right (Double (Data, Place + 12), 16);
                  Item.Heard_At := Now;
               end if;
            when 203 =>
               Bye := Bye or else (Mine and then Data (Place) mod 32 > 0);
            when others =>
               null;
         end case;
         Place := Place + Size;
      end loop;
   end Read_Control;

   procedure Note_Arrival (Item : in out Queue; Stamp : Unsigned_32; Now : Ada.Real_Time.Time; Rate : Positive) is
      --  Appendix A.8.
      Whole   : Ada.Real_Time.Seconds_Count;
      Rest    : Ada.Real_Time.Time_Span;
      Transit : Unsigned_32;
      Way     : Unsigned_32;
   begin
      Ada.Real_Time.Split (Now, Whole, Rest);
      Transit := Unsigned_32'Mod (Whole) * Unsigned_32'Mod (Rate)
        + Unsigned_32'Mod (Long_Long_Integer (Long_Float (Ada.Real_Time.To_Duration (Rest)) * Long_Float (Rate)))
        - Stamp;
      if Item.Has_Transit then
         Way := Transit - Item.Transit;
         Way := Unsigned_32'Min (Way, -Way);
         Item.Jitter := Item.Jitter + (Long_Float (Way) - Item.Jitter) / 16.0;
      end if;
      Item.Transit := Transit;
      Item.Has_Transit := True;
   end Note_Arrival;

   function Report (Item : in out Queue; Own : Unsigned_32; Now : Ada.Real_Time.Time) return Byte_Array is
      Wanted   : constant Natural_64 := Item.Highest - Item.First + 1;
      Since    : constant Natural_64 := Item.Highest - Item.Told_High;
      Got      : constant Natural_64 := Item.Came - Item.Told_Came;
      Fraction : constant Natural_64 :=
        (if Since = 0 or else Got >= Since then 0 else Natural_64'Min (255, (Since - Got) * 256 / Since));
      Missing  : constant Natural_64 :=
        (if Item.Came >= Wanted then 0 else Natural_64'Min (Wanted - Item.Came, 16#7F_FFFF#));
      Delayed  : Unsigned_32 := 0;
      Name     : constant Byte_Array := [118, 105, 100, 101, 111, 108, 105, 98];   --  videolib
   begin
      if Item.Sent_At /= 0 then
         Delayed := Unsigned_32'Mod
           (Long_Long_Integer (Long_Float (Ada.Real_Time.To_Duration (Now - Item.Heard_At)) * 65_536.0));
      end if;
      Item.Told_High := Item.Highest;
      Item.Told_Came := Item.Came;
      return Byte_Array'[16#81#, 201, 0, 7] & Image (Own) & Image (Item.Source)
        & Image (Shift_Left (Unsigned_32 (Fraction), 24) or Unsigned_32 (Missing))
        & Image (Unsigned_32 (Item.Highest mod 2 ** 32))
        & Image (Unsigned_32 (Long_Float'Min (Item.Jitter, 4.0E9))) & Image (Item.Sent_At) & Image (Delayed)
        --  A description with the name, a null byte to end the list and one to fill the word.
        & Byte_Array'[16#81#, 202, 0, 4] & Image (Own) & Byte_Array'[1, 8] & Name & Byte_Array'[0, 0];
   end Report;

end Videolib.Internal.Network.RTP;
