with Ada.Unchecked_Deallocation;
with Videolib.Internal.Network.Fetches;

package body Videolib.Internal.Network.Downloads is

   use Ada.Strings.Unbounded;

   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Bytes_Access);

   overriding procedure Finalize (Item : in out Buffer) is
   begin
      Free (Item.Data);
      Item.Last := 0;
   end Finalize;

   procedure Reserve (Item : in out Buffer; Count : Byte_Offset) is
      Bigger : Bytes_Access;
   begin
      if Item.Data = null then
         Item.Data := new Byte_Array (1 .. Byte_Offset'Max (Count, 4_096));
      elsif Item.Data'Last < Count then
         Bigger := new Byte_Array (1 .. Byte_Offset'Max (Count, Item.Data'Last * 3 / 2));
         Bigger (1 .. Item.Last) := Item.Data (1 .. Item.Last);
         Free (Item.Data);
         Item.Data := Bigger;
      end if;
   end Reserve;

   procedure Append (Item : in out Buffer; Data : Byte_Array) is
   begin
      Reserve (Item, Item.Last + Data'Length);
      Item.Data (Item.Last + 1 .. Item.Last + Data'Length) := Data;
      Item.Last := Item.Last + Data'Length;
   end Append;

   function Text (Item : Buffer) return String is
   begin
      return Result : String (1 .. Natural (Item.Last)) do
         for K in Result'Range loop
            Result (K) := Character'Val (Item.Data (Byte_Offset (K)));
         end loop;
      end return;
   end Text;

   procedure Get
     (Item    : in out Buffer;
      Where   : Videolib.Internal.Network.Playlists.Resource;
      Parent  : String;
      Rules   : Context;
      Maximum : Byte_Count;
      Final   : out Unbounded_String;
      Status  : out Status_Code)
   is
      Transfer : Fetches.Fetch;
      Last     : Byte_Offset;
      Got      : Byte_Count := 0;
   begin
      Final := Null_Unbounded_String;
      if Where.Count > Maximum then
         Status := Over_Limit;
         return;
      end if;
      Fetches.Open
        (Transfer, To_String (Where.Address), Rules.Set, Status, To_String (Rules.Origin), Parent, Where.First,
         Where.Count, Rules.Token);
      if Status /= Ok then
         return;
      end if;
      Final := To_Unbounded_String (Fetches.Final_Address (Transfer));
      if Where.Count > 0 then
         Reserve (Item, Item.Last + Byte_Offset (Where.Count));
      elsif Fetches.Size_Known (Transfer) then
         if Fetches.Size (Transfer) > Maximum + Where.First then
            Fetches.Close (Transfer);
            Status := Over_Limit;
            return;
         end if;
         --  What a server announces is believed only up to a bound; the rest grows with what comes.
         Reserve
           (Item, Item.Last + Byte_Offset (Byte_Count'Min (Fetches.Size (Transfer), 16 * 1_048_576)));
      end if;
      loop
         if Item.Data = null or else Item.Last = Item.Data'Last then
            Reserve (Item, Item.Last + 65_536);
         end if;
         Fetches.Read (Transfer, Item.Data (Item.Last + 1 .. Item.Data'Last), Last, Status);
         exit when Status /= Ok or else Last <= Item.Last;
         Got := Got + Byte_Count (Last - Item.Last);
         Item.Last := Last;
         if Got > Maximum then
            Status := Over_Limit;
            exit;
         end if;
      end loop;
      Fetches.Close (Transfer);
      if Status = Ok and then Where.Count > 0 and then Got /= Where.Count then
         Status := Truncated;
      end if;
   end Get;

end Videolib.Internal.Network.Downloads;
