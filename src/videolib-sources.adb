with Ada.IO_Exceptions;
with Ada.Streams.Stream_IO.C_Streams;
with GNAT.OS_Lib;
with Hostkit.Regular_Files;
with Interfaces.C_Streams;

package body Videolib.Sources is

   use type Ada.Streams.Stream_Element_Offset;

   use Ada.Streams.Stream_IO;
   use Videolib.Internal;

   function Is_Open (Item : Source) return Boolean is (Item.Mode /= No_Source);

   function Kind (Item : Source) return Source_Kind is (Item.Mode);

   function Can_Seek (Item : Source) return Boolean is
     (case Item.Mode is
         when No_Source => False,
         when File_Source | Memory_Source => True,
         when Adapter_Source => Item.Caps.Seekable);

   function Size_Known (Item : Source) return Boolean is (Item.Mode /= No_Source and then Item.Total_Known);

   function Size (Item : Source) return Byte_Count is (if Size_Known (Item) then Item.Total else 0);

   function Position (Item : Source) return Byte_Count is (Item.Sequential);

   function Leases (Item : Source) return Natural is (Item.Lease_Count);

   function Bytes_Fetched (Item : Source) return Byte_Count is (Item.Fetched);

   function Fetch_Calls (Item : Source) return Natural_64 is (Item.Calls);

   procedure Accounting (Item : Source; Live : out Byte_Count; Peak : out Byte_Count) is
   begin
      Live := Memory_Budget.Live (Item.Account);
      Peak := Memory_Budget.Peak (Item.Account);
   end Accounting;

   procedure Reset_State (Item : in out Source) is
   begin
      Item.Mode := No_Source;
      Item.Adapter := null;
      Item.Caps := (others => <>);
      Item.Total := 0;
      Item.Total_Known := False;
      Item.Window.Clear;
      Item.Memory.Clear;
      Item.Window_Start := 0;
      Item.Window_Fill := 0;
      Item.Adapter_Next := 0;
      Item.Sequential := 0;
      Item.Busy := False;
      Item.Fetched := 0;
      Item.Calls := 0;
      Item.At_End := False;
   end Reset_State;

   procedure Prepare_Window (Item : in out Source; Status : out Status_Code) is
   begin
      Buffers.Allocate (Item.Window, Item.Account, Window_Size, Status);
   end Prepare_Window;

   --  Transfer the checked descriptor to Stream_IO for all subsequent
   --  positioning, reads and finalization. Never reopen the pathname.
   procedure Open_Regular (File : in out File_Type; Path : String) is
      package OS renames GNAT.OS_Lib;
      package C renames Interfaces.C_Streams;
      use type OS.File_Descriptor, C.FILEs;
      Mode : aliased constant String := "rb" & ASCII.NUL;
      Supported : Boolean;
      FD : constant OS.File_Descriptor := Hostkit.Regular_Files.Open_Read (Path, False, Supported);
      Stream : C.FILEs;
   begin
      if FD = OS.Invalid_FD then
         raise Ada.IO_Exceptions.Use_Error;
      elsif not Supported then
         OS.Close (FD);
         raise Ada.IO_Exceptions.Use_Error;
      end if;
      Stream := C.fdopen (C.int (FD), Mode'Address);
      if Stream = C.NULL_Stream then
         OS.Close (FD);
         raise Ada.IO_Exceptions.Use_Error;
      end if;
      begin
         C_Streams.Open (File, In_File, Stream, Form => "shared=no");
      exception
         when others =>
            declare
               Ignored : constant C.int := C.fclose (Stream);
               pragma Unreferenced (Ignored);
            begin
               raise;
            end;
      end;
   end Open_Regular;

   procedure Open_File
     (Item   : in out Source;
      Path   : String;
      Bounds : Videolib.Limits.Limit_Set;
      Status : out Status_Code) is
   begin
      if Item.Mode /= No_Source then
         Status := Invalid_State;
         return;
      end if;
      Reset_State (Item);
      Item.Account := Memory_Budget.Create (Bounds.Max_Session_Memory);
      begin
         if Bounds.Regular_Only then
            Open_Regular (Item.File, Path);
         else
            Open (Item.File, In_File, Path, Form => "shared=no,encoding=utf8");
         end if;
      exception
         when Ada.IO_Exceptions.Name_Error | Ada.IO_Exceptions.Use_Error | Ada.IO_Exceptions.Device_Error =>
            Status := Unreadable;
            return;
      end;
      begin
         Item.Total := Byte_Count (Ada.Streams.Stream_IO.Size (Item.File));
         Item.Total_Known := True;
      exception
         when Ada.IO_Exceptions.Use_Error | Ada.IO_Exceptions.Device_Error =>
            Close (Item.File);
            Status := Unreadable;
            return;
      end;
      Prepare_Window (Item, Status);
      if Status /= Ok then
         Close (Item.File);
         return;
      end if;
      Item.Mode := File_Source;
   end Open_File;

   procedure Open_Memory
     (Item   : in out Source;
      Data   : Byte_Array;
      Bounds : Videolib.Limits.Limit_Set;
      Status : out Status_Code) is
   begin
      if Item.Mode /= No_Source then
         Status := Invalid_State;
         return;
      end if;
      Reset_State (Item);
      Item.Account := Memory_Budget.Create (Bounds.Max_Session_Memory);
      Buffers.Allocate_Copy (Item.Memory, Item.Account, Data, Status);
      if Status /= Ok then
         return;
      end if;
      Item.Total := Byte_Count (Data'Length);
      Item.Total_Known := True;
      Item.Mode := Memory_Source;
   end Open_Memory;

   procedure Open_Adapter
     (Item         : in out Source;
      Adapter      : not null access Source_Adapter'Class;
      Capabilities : Adapter_Capabilities;
      Bounds       : Videolib.Limits.Limit_Set;
      Status       : out Status_Code) is
   begin
      if Item.Mode /= No_Source then
         Status := Invalid_State;
         return;
      end if;
      Reset_State (Item);
      Item.Account := Memory_Budget.Create (Bounds.Max_Session_Memory);
      Prepare_Window (Item, Status);
      if Status /= Ok then
         return;
      end if;
      --  The caller guarantees that the adapter outlives the source (see the package description).
      Item.Adapter := Adapter.all'Unchecked_Access;
      Item.Caps := Capabilities;
      Item.Total := Capabilities.Size;
      Item.Total_Known := Capabilities.Size_Known;
      Item.Mode := Adapter_Source;
   end Open_Adapter;

   --  One call to the underlying file or adapter at Offset, into Buffer.
   procedure Fetch
     (Item   : in out Source;
      Offset : Byte_Count;
      Buffer : out Byte_Array;
      Last   : out Byte_Offset;
      Status : out Status_Code) is
   begin
      Last := Buffer'First - 1;
      if Buffer'Length = 0 then
         Status := Ok;
         return;
      end if;
      Item.Calls := Item.Calls + 1;
      case Item.Mode is
         when No_Source | Memory_Source =>
            Status := Invalid_State;
         when File_Source =>
            if Offset >= Item.Total then
               Status := Ok;
               return;
            end if;
            begin
               Set_Index (Item.File, Positive_Count (Offset + 1));
               Read (Item.File, Buffer, Last);
               Status := Ok;
            exception
               when Ada.IO_Exceptions.End_Error =>
                  Last := Buffer'First - 1;
                  Status := Ok;
               when Ada.IO_Exceptions.Device_Error | Ada.IO_Exceptions.Use_Error
                  | Ada.IO_Exceptions.Data_Error =>
                  Last := Buffer'First - 1;
                  Status := Io_Error;
            end;
         when Adapter_Source =>
            if Item.Busy then
               Status := Invalid_State;
               return;
            end if;
            Item.Busy := True;
            Item.Adapter.Read (Offset, Buffer, Last, Status);
            Item.Busy := False;
            if Last < Buffer'First - 1 or else Last > Buffer'Last then
               --  An adapter that reports an impossible count is treated as failing.
               Last := Buffer'First - 1;
               Status := Io_Error;
            elsif Status /= Ok then
               Last := Buffer'First - 1;
            end if;
            if Status = Ok then
               Item.Adapter_Next := Offset + Byte_Count (Last - Buffer'First + 1);
            end if;
      end case;
      if Last >= Buffer'First then
         Item.Fetched := Item.Fetched + Byte_Count (Last - Buffer'First + 1);
      end if;
   end Fetch;

   --  Advance a forward-only adapter to Target by reading and discarding.
   procedure Skip_Adapter (Item : in out Source; Target : Byte_Count; Status : out Status_Code) is
      Scratch : Byte_Array (1 .. 4_096);
      Last    : Byte_Offset;
   begin
      Status := Ok;
      while Item.Adapter_Next < Target loop
         declare
            Want : constant Byte_Offset :=
              Byte_Offset (Byte_Count'Min (Target - Item.Adapter_Next, Scratch'Length));
         begin
            Fetch (Item, Item.Adapter_Next, Scratch (1 .. Want), Last, Status);
            exit when Status /= Ok;
            if Last < 1 then
               --  End of data before the target: nothing more to skip.
               return;
            end if;
         end;
      end loop;
   end Skip_Adapter;

   procedure Read_At
     (Item   : in out Source;
      Offset : Byte_Count;
      Buffer : out Byte_Array;
      Last   : out Byte_Offset;
      Status : out Status_Code) is
   begin
      Last := Buffer'First - 1;
      if Item.Mode = No_Source then
         Status := Invalid_State;
         return;
      elsif Item.Busy then
         Status := Invalid_State;
         return;
      elsif Buffer'Length = 0 then
         Status := Ok;
         return;
      end if;

      if Item.Mode = Memory_Source then
         if Offset >= Item.Total then
            Status := Ok;
            return;
         end if;
         declare
            Available : constant Byte_Count := Item.Total - Offset;
            Count     : constant Byte_Offset := Byte_Offset (Byte_Count'Min (Available, Buffer'Length));
            From      : constant Byte_Offset := Byte_Offset (Offset) + 1;
         begin
            Buffer (Buffer'First .. Buffer'First + Count - 1) :=
              Item.Memory.Data (From .. From + Count - 1);
            Last := Buffer'First + Count - 1;
            Item.Fetched := Item.Fetched + Byte_Count (Count);
            Status := Ok;
         end;
         return;
      end if;

      --  Serve from the cache window when the offset lies inside it.
      if Offset >= Item.Window_Start and then Offset < Item.Window_Start + Item.Window_Fill then
         declare
            Inside : constant Byte_Count := Offset - Item.Window_Start;
            Count  : constant Byte_Offset :=
              Byte_Offset (Byte_Count'Min (Item.Window_Fill - Inside, Buffer'Length));
            From   : constant Byte_Offset := Byte_Offset (Inside) + 1;
         begin
            Buffer (Buffer'First .. Buffer'First + Count - 1) := Item.Window.Data (From .. From + Count - 1);
            Last := Buffer'First + Count - 1;
            Status := Ok;
         end;
         return;
      end if;

      if not Can_Seek (Item) then
         --  Forward only. The window always ends where the adapter stands: it is extended by reading on, and
         --  when an offset lies beyond it, slid forward keeping up to half a window of look-back.
         if Offset < Item.Window_Start then
            Status := Not_Seekable;
            return;
         end if;
         if Offset + Byte_Count (Buffer'Length) > Item.Window_Start + Window_Size then
            declare
               New_Start : constant Byte_Count :=
                 Byte_Count'Max (Item.Window_Start, Offset - Byte_Count'Min (Offset, Window_Size / 2));
               Old_End   : constant Byte_Count := Item.Window_Start + Item.Window_Fill;
            begin
               if New_Start >= Old_End then
                  Skip_Adapter (Item, New_Start, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  Item.Window_Start := Item.Adapter_Next;
                  Item.Window_Fill := 0;
                  if Item.Adapter_Next < New_Start then
                     --  The input ended before Offset.
                     return;
                  end if;
               else
                  declare
                     Keep : constant Byte_Offset := Byte_Offset (Old_End - New_Start);
                     From : constant Byte_Offset := Byte_Offset (New_Start - Item.Window_Start) + 1;
                  begin
                     Item.Window.Data (1 .. Keep) := Item.Window.Data (From .. From + Keep - 1);
                     Item.Window_Start := New_Start;
                     Item.Window_Fill := Byte_Count (Keep);
                  end;
               end if;
            end;
         end if;
         declare
            Fill : Byte_Offset := Byte_Offset (Item.Window_Fill);
            Got  : Byte_Offset;
         begin
            Status := Ok;
            while Item.Window_Start + Byte_Count (Fill) <= Offset and then Fill < Window_Size loop
               Fetch (Item, Item.Window_Start + Byte_Count (Fill), Item.Window.Data (Fill + 1 .. Window_Size), Got,
                      Status);
               exit when Status /= Ok or else Got <= Fill;
               Fill := Got;
            end loop;
            Item.Window_Fill := Byte_Count (Fill);
            if Status /= Ok or else Offset >= Item.Window_Start + Item.Window_Fill then
               --  A failure, or the end of the data.
               return;
            end if;
            declare
               Inside : constant Byte_Count := Offset - Item.Window_Start;
               Count  : constant Byte_Offset :=
                 Byte_Offset (Byte_Count'Min (Item.Window_Fill - Inside, Buffer'Length));
               From   : constant Byte_Offset := Byte_Offset (Inside) + 1;
            begin
               Buffer (Buffer'First .. Buffer'First + Count - 1) := Item.Window.Data (From .. From + Count - 1);
               Last := Buffer'First + Count - 1;
            end;
            return;
         end;
      end if;

      if Buffer'Length >= Window_Size and then Can_Seek (Item) then
         --  A large read bypasses the window.
         Fetch (Item, Offset, Buffer, Last, Status);
         return;
      end if;

      --  Refill the window at Offset and serve from it.
      declare
         Fill : Byte_Offset;
      begin
         Item.Window_Start := Offset;
         Item.Window_Fill := 0;
         Fetch (Item, Offset, Item.Window.Data.all, Fill, Status);
         if Status /= Ok then
            return;
         end if;
         Item.Window_Fill := Byte_Count (Fill);
         if Fill < 1 then
            Status := Ok;
            return;
         end if;
         declare
            Count : constant Byte_Offset := Byte_Offset'Min (Fill, Buffer'Length);
         begin
            Buffer (Buffer'First .. Buffer'First + Count - 1) := Item.Window.Data (1 .. Count);
            Last := Buffer'First + Count - 1;
         end;
      end;
   end Read_At;

   procedure Read_Exact_At
     (Item   : in out Source;
      Offset : Byte_Count;
      Buffer : out Byte_Array;
      Status : out Status_Code)
   is
      Next : Byte_Offset := Buffer'First;
      Last : Byte_Offset;
      At_Offset : Byte_Count := Offset;
   begin
      Status := Ok;
      while Next <= Buffer'Last loop
         Read_At (Item, At_Offset, Buffer (Next .. Buffer'Last), Last, Status);
         if Status /= Ok then
            return;
         end if;
         if Last < Next then
            --  No progress: final input ended (a live adapter says Need_Input itself).
            Status := Truncated;
            return;
         end if;
         At_Offset := At_Offset + Byte_Count (Last - Next + 1);
         Next := Last + 1;
      end loop;
   end Read_Exact_At;

   procedure Read_Sequential
     (Item   : in out Source;
      Buffer : out Byte_Array;
      Last   : out Byte_Offset;
      Status : out Status_Code) is
   begin
      Read_At (Item, Item.Sequential, Buffer, Last, Status);
      if Status = Ok and then Last >= Buffer'First then
         Item.Sequential := Item.Sequential + Byte_Count (Last - Buffer'First + 1);
      end if;
   end Read_Sequential;

   procedure Set_Position (Item : in out Source; Offset : Byte_Count; Status : out Status_Code) is
   begin
      if Item.Mode = No_Source then
         Status := Invalid_State;
      elsif Offset < Item.Sequential and then not Can_Seek (Item)
        and then Offset < Item.Window_Start
      then
         Status := Not_Seekable;
      else
         Item.Sequential := Offset;
         Status := Ok;
      end if;
   end Set_Position;

   procedure Acquire (Item : in out Source) is
   begin
      Item.Lease_Count := Item.Lease_Count + 1;
   end Acquire;

   procedure Release (Item : in out Source) is
   begin
      if Item.Lease_Count = 0 then
         raise Program_Error with "source lease released twice";
      end if;
      Item.Lease_Count := Item.Lease_Count - 1;
   end Release;

   procedure Close (Item : in out Source; Status : out Status_Code) is
   begin
      if Item.Lease_Count > 0 then
         Status := Invalid_State;
         return;
      end if;
      if Item.Mode = File_Source and then Is_Open (Item.File) then
         begin
            Close (Item.File);
         exception
            when Ada.IO_Exceptions.Device_Error | Ada.IO_Exceptions.Use_Error =>
               null;
         end;
      end if;
      Reset_State (Item);
      Status := Ok;
   end Close;

   overriding procedure Finalize (Item : in out Source) is
   begin
      if Item.Mode = File_Source and then Is_Open (Item.File) then
         begin
            Close (Item.File);
         exception
            when Ada.IO_Exceptions.Device_Error | Ada.IO_Exceptions.Use_Error =>
               null;
         end;
      end if;
      Item.Lease_Count := 0;
      Reset_State (Item);
   end Finalize;

end Videolib.Sources;
