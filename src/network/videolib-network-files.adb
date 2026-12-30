with Ada.Streams;

package body Videolib.Network.Files is

   package Fetches renames Videolib.Internal.Network.Fetches;

   use Ada.Strings.Unbounded;
   use type Ada.Streams.Stream_Element_Offset;

   procedure Open
     (Item    : in out File;
      Address : String;
      Set     : Videolib.Network.Rules.Rule_Set;
      Status  : out Videolib.Status_Code;
      Cache   : Videolib.Byte_Count := 8 * 1024 * 1024;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token) is
   begin
      Close (Item);
      if Cache / Block_Size not in 1 .. 65_536 then
         Status := Invalid_Argument;
         return;
      end if;
      Fetches.Open (Item.Transfer, Address, Set, Status, Token => Token);
      if Status /= Ok then
         return;
      end if;
      Item.Set := Set;
      Item.Token := Token;
      Item.Address := To_Unbounded_String (Address);
      Item.Mark := To_Unbounded_String (Fetches.Version (Item.Transfer));
      Item.Has_Total := Fetches.Size_Known (Item.Transfer);
      Item.Total := Fetches.Size (Item.Transfer);
      Item.Ranges := Fetches.Serves_Ranges (Item.Transfer);
      Item.Blocks := new Block_Array (1 .. Positive (Cache / Block_Size));
      Item.Clock := 0;
      Item.Bytes := 0;
      Item.Asked := 1;
      Item.Opened := True;
   end Open;

   function Capabilities (Item : File) return Videolib.Sources.Adapter_Capabilities is
     ((Seekable   => Item.Ranges and then Item.Has_Total,
       Size_Known => Item.Has_Total,
       Size       => Item.Total,
       Live       => False));

   procedure Close (Item : in out File) is
   begin
      Fetches.Close (Item.Transfer);
      if Item.Blocks /= null then
         for B of Item.Blocks.all loop
            Free (B);
         end loop;
         Free (Item.Blocks);
      end if;
      Item.Opened := False;
   end Close;

   function Received (Item : File) return Videolib.Byte_Count is (Item.Bytes);
   function Requests (Item : File) return Natural is (Item.Asked);

   --  Bring the transfer to the byte at Offset: by reading on when that is near, else with a new request.
   procedure Go_To (Item : in out File; Offset : Byte_Count; Status : out Status_Code) is
      Buffer : Byte_Array (1 .. 16_384);
      Last   : Byte_Offset;
   begin
      Status := Ok;
      if Fetches.Is_Open (Item.Transfer) and then Fetches.Position (Item.Transfer) <= Offset
        and then (Offset - Fetches.Position (Item.Transfer) <= Skip_Limit or else not Item.Ranges)
      then
         while Fetches.Position (Item.Transfer) < Offset loop
            Fetches.Read
              (Item.Transfer,
               Buffer (1 .. Byte_Offset (Byte_Count'Min (Buffer'Length, Offset - Fetches.Position (Item.Transfer)))),
               Last, Status);
            exit when Status /= Ok or else Last < 1;
            Item.Bytes := Item.Bytes + Byte_Count (Last);
         end loop;
         if Status = Ok or else not Item.Ranges then
            return;
         end if;
      elsif not Item.Ranges then
         Status := Not_Seekable;
         return;
      end if;
      Fetches.Open
        (Item.Transfer, To_String (Item.Address), Item.Set, Status, From => Offset, Token => Item.Token);
      Item.Asked := Item.Asked + 1;
      if Status = Ok
        and then (Fetches.Version (Item.Transfer) /= To_String (Item.Mark)
                  or else (Item.Has_Total and then Fetches.Size_Known (Item.Transfer)
                           and then Fetches.Size (Item.Transfer) /= Item.Total))
      then
         Fetches.Close (Item.Transfer);
         Status := Integrity_Error;
      end if;
   end Go_To;

   overriding procedure Read
     (Adapter : in out File;
      Offset  : Videolib.Byte_Count;
      Buffer  : out Videolib.Byte_Array;
      Last    : out Videolib.Byte_Offset;
      Status  : out Videolib.Status_Code)
   is
      Number : constant Byte_Count := Offset / Block_Size;
      Inside : constant Byte_Offset := Byte_Offset (Offset mod Block_Size);
      Place  : Natural := 0;
      Oldest : Positive := 1;
   begin
      Last := Buffer'First - 1;
      if not Adapter.Opened then
         Status := Invalid_State;
         return;
      elsif Buffer'Length = 0 or else (Adapter.Has_Total and then Offset >= Adapter.Total) then
         Status := Ok;
         return;
      end if;
      Adapter.Clock := Adapter.Clock + 1;
      for K in Adapter.Blocks'Range loop
         if Adapter.Blocks (K) = null then
            Oldest := K;
            exit;
         elsif Adapter.Blocks (K).Number = Number then
            Place := K;
            exit;
         elsif Adapter.Blocks (K).Used < Adapter.Blocks (Oldest).Used then
            Oldest := K;
         end if;
      end loop;
      if Place = 0 then
         Place := Oldest;
         if Adapter.Blocks (Place) = null then
            Adapter.Blocks (Place) := new Block;
         end if;
         Adapter.Blocks (Place).Number := Number;
         Adapter.Blocks (Place).Fill := 0;
      end if;
      declare
         B     : Block renames Adapter.Blocks (Place).all;
         Got   : Byte_Offset;
         Count : Byte_Offset;
      begin
         B.Used := Adapter.Clock;
         Status := Ok;
         if B.Fill <= Inside then
            Go_To (Adapter, Number * Block_Size + Byte_Count (B.Fill), Status);
            while Status = Ok and then B.Fill < Block_Size loop
               Fetches.Read (Adapter.Transfer, B.Data (B.Fill + 1 .. Block_Size), Got, Status);
               exit when Status /= Ok or else Got <= B.Fill;
               Adapter.Bytes := Adapter.Bytes + Byte_Count (Got - B.Fill);
               B.Fill := Got;
               --  Enough to go on with: the rest is read when it is wanted.
               exit when B.Fill > Inside;
            end loop;
         end if;
         if B.Fill > Inside then
            --  A failure after some bytes shows when the next ones are wanted.
            Status := Ok;
            Count := Byte_Offset'Min (B.Fill - Inside, Buffer'Length);
            Buffer (Buffer'First .. Buffer'First + Count - 1) := B.Data (Inside + 1 .. Inside + Count);
            Last := Buffer'First + Count - 1;
         elsif Status = Ok and then Adapter.Has_Total then
            Status := Truncated;
         end if;
      end;
   end Read;

   overriding procedure Finalize (Item : in out File) is
   begin
      Close (Item);
   end Finalize;

end Videolib.Network.Files;
