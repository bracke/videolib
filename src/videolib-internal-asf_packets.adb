package body Videolib.Internal.ASF_Packets is

   use type Byte;
   use type Byte_Offset;

   --  The meaning of a two-bit length type.
   Widths : constant array (Byte range 0 .. 3) of Width := [0, 1, 2, 4];

   --  Read a field, the lowest byte first; 0 when it has no bytes. Valid becomes False when it does not fit.
   procedure Read
     (Data  : Byte_Array;
      Place : in out Byte_Offset;
      Stop  : Byte_Offset;
      Bytes : Width;
      Value : out Natural_64;
      Valid : in out Boolean) is
   begin
      Value := 0;
      if Place + Byte_Offset (Bytes) - 1 > Stop then
         Valid := False;
         return;
      end if;
      for K in reverse 0 .. Byte_Offset (Bytes) - 1 loop
         Value := Value * 256 + Natural_64 (Data (Place + K));
      end loop;
      Place := Place + Byte_Offset (Bytes);
   end Read;

   procedure Open (Data : Byte_Array; Reader : out Packet_Reader; Valid : out Boolean) is
      Place   : Byte_Offset := Data'First;
      Flags   : Byte;
      Widest  : Byte;
      Size    : Natural_64;
      Ignored : Natural_64;
      Padding : Natural_64;
      Count   : Natural_64;
   begin
      Reader := (others => <>);
      Valid := Data'Length >= 8;
      if not Valid then
         return;
      end if;
      if (Data (Place) and 16#80#) /= 0 then
         --  Error correction data; only sizes in the low bits are defined.
         if (Data (Place) and 16#60#) /= 0 then
            Valid := False;
            return;
         end if;
         Place := Place + 1 + Byte_Offset (Data (Place) and 16#0F#);
      end if;
      if Place + 1 > Data'Last then
         Valid := False;
         return;
      end if;
      Flags := Data (Place);
      Widest := Data (Place + 1);
      Place := Place + 2;
      Read (Data, Place, Data'Last, Widths (Flags / 32 mod 4), Size, Valid);
      Read (Data, Place, Data'Last, Widths (Flags / 2 mod 4), Ignored, Valid);
      Read (Data, Place, Data'Last, Widths (Flags / 8 mod 4), Padding, Valid);
      --  The send time and the duration.
      Place := Place + 6;
      Reader.Extra_Width := Widths (Widest mod 4);
      Reader.Offset_Width := Widths (Widest / 4 mod 4);
      Reader.Object_Width := Widths (Widest / 16 mod 4);
      if Size not in 1 .. Data'Length then
         --  It is not stated, or the packet is said to be longer than all are.
         Valid := Valid and then Size = 0;
         Size := Data'Length;
      end if;
      if not Valid or else Padding >= Size then
         Valid := False;
         return;
      end if;
      Reader.Stop := Data'First + Byte_Offset (Size - Padding) - 1;
      if (Flags and 1) = 0 then
         Reader.Left := 1;
      else
         Read (Data, Place, Reader.Stop, 1, Count, Valid);
         Reader.Left := Natural (Count mod 64);
         Reader.Length_Width := Widths (Byte (Count / 64));
         Valid := Valid and then Reader.Left > 0 and then Reader.Length_Width > 0;
      end if;
      Reader.Place := Place;
      Valid := Valid and then Place <= Reader.Stop;
   end Open;

   --  The next object of a compressed payload.
   procedure Next_Inner
     (Data : Byte_Array; Reader : in out Packet_Reader; Item : out Payload; Valid : in out Boolean)
   is
      Size : Natural_64;
   begin
      Item := Reader.Current;
      Read (Data, Reader.Place, Reader.Inner_Stop, 1, Size, Valid);
      if not Valid or else Reader.Place + Byte_Offset (Size) - 1 > Reader.Inner_Stop then
         Valid := False;
         return;
      end if;
      Item.Total := Size;
      Item.First := Reader.Place;
      Item.Last := Reader.Place + Byte_Offset (Size) - 1;
      Reader.Place := Item.Last + 1;
      Reader.Inner := Reader.Place <= Reader.Inner_Stop;
      Reader.Current.Object := Reader.Current.Object + 1;
      Reader.Current.Time := Reader.Current.Time + Reader.Step;
   end Next_Inner;

   procedure Next
     (Data   : Byte_Array;
      Reader : in out Packet_Reader;
      Item   : out Payload;
      Found  : out Boolean;
      Valid  : out Boolean)
   is
      Stream : Natural_64;
      Extra  : Natural_64;
      Length : Natural_64;
   begin
      Item := (others => <>);
      Found := False;
      Valid := True;
      if Reader.Inner then
         Next_Inner (Data, Reader, Item, Valid);
         Found := Valid;
         return;
      elsif Reader.Left = 0 then
         return;
      end if;
      Reader.Left := Reader.Left - 1;
      Read (Data, Reader.Place, Reader.Stop, 1, Stream, Valid);
      Item.Stream := Natural (Stream mod 128);
      Item.Key := Stream >= 128;
      Read (Data, Reader.Place, Reader.Stop, Reader.Object_Width, Item.Object, Valid);
      Read (Data, Reader.Place, Reader.Stop, Reader.Offset_Width, Item.Offset, Valid);
      Read (Data, Reader.Place, Reader.Stop, Reader.Extra_Width, Extra, Valid);
      if Extra = 1 then
         --  The offset is a time instead, and the byte the step to the next one.
         Read (Data, Reader.Place, Reader.Stop, 1, Reader.Step, Valid);
      elsif Extra >= 8 then
         Read (Data, Reader.Place, Reader.Stop, 4, Item.Total, Valid);
         Read (Data, Reader.Place, Reader.Stop, 4, Item.Time, Valid);
         Item.Described := True;
         if Valid and then Extra - 8 <= Natural_64 (Reader.Stop - Reader.Place + 1) then
            Reader.Place := Reader.Place + Byte_Offset (Extra - 8);
         else
            Valid := False;
         end if;
      elsif Extra > 0 then
         Valid := False;
      end if;
      if Reader.Length_Width > 0 then
         Read (Data, Reader.Place, Reader.Stop, Reader.Length_Width, Length, Valid);
      else
         Length := Natural_64 (Byte_Offset'Max (0, Reader.Stop - Reader.Place + 1));
      end if;
      if not Valid or else Length > Natural_64 (Byte_Offset'Max (0, Reader.Stop - Reader.Place + 1)) then
         Valid := False;
         Reader.Left := 0;
         return;
      end if;
      if Extra = 1 then
         Reader.Inner := Length > 0;
         Reader.Inner_Stop := Reader.Place + Byte_Offset (Length) - 1;
         Reader.Current :=
           (Stream => Item.Stream, Key => Item.Key, Object => Item.Object, Offset => 0, Described => True,
            Time => Item.Offset, others => <>);
         if Reader.Inner then
            Next_Inner (Data, Reader, Item, Valid);
         end if;
      else
         Item.First := Reader.Place;
         Item.Last := Reader.Place + Byte_Offset (Length) - 1;
         Reader.Place := Item.Last + 1;
      end if;
      if not Valid then
         Reader.Left := 0;
         Reader.Inner := False;
      end if;
      Found := Valid;
   end Next;

end Videolib.Internal.ASF_Packets;
