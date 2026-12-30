with Ada.Directories;
with Ada.IO_Exceptions;
with Ada.Unchecked_Deallocation;
with GNAT.OS_Lib;

package body Videolib.Outputs is

   package IO renames Ada.Streams.Stream_IO;
   package US renames Ada.Strings.Unbounded;
   use type Ada.Directories.File_Kind;
   use type Byte_Offset;

   --  Every input and output file is named in UTF-8 whatever the system's own encoding is.
   --  A file being written may be read through a second handle.
   Names_Form : constant String := "encoding=utf8,shared=no";

   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Byte_Array_Access);

   --  Tells apart the unfinished files of one process.
   protected Numbers is
      procedure Next (Value : out Natural);
   private
      Count : Natural := 0;
   end Numbers;

   protected body Numbers is
      procedure Next (Value : out Natural) is
      begin
         Count := (Count + 1) mod 1_000_000;
         Value := Count;
      end Next;
   end Numbers;

   procedure Reset (Item : in out Output; Kind : Output_Kind) is
   begin
      Free (Item.Held);
      Item.Kind := Kind;
      Item.Opened := True;
      Item.Changes := True;
      Item.Failed := Ok;
      Item.Length := 0;
      Item.Most := Byte_Count'Last;
      Item.Fill := 0;
      Item.Adapter := null;
   end Reset;

   procedure Open_File (Item : in out Output; Path : String; Status : out Status_Code; Replace : Boolean := True) is
   begin
      if Item.Opened then
         Status := Invalid_State;
         return;
      elsif Path = "" then
         Status := Invalid_Argument;
         return;
      end if;
      declare
         Place : constant String := GNAT.OS_Lib.Normalize_Pathname (Path, Resolve_Links => True);
         Mark  : Natural;
      begin
         if Place = "" then
            Status := Io_Error;
            return;
         elsif Ada.Directories.Exists (Place)
           and then (not Replace or else Ada.Directories.Kind (Place) /= Ada.Directories.Ordinary_File)
         then
            Status := Invalid_Argument;
            return;
         end if;
         loop
            Numbers.Next (Mark);
            declare
               Id   : constant String := Integer'Image (GNAT.OS_Lib.Pid_To_Integer (GNAT.OS_Lib.Current_Process_Id));
               Text : constant String := Natural'Image (Mark);
               Name : constant String :=
                 Place & "." & Id (Id'First + 1 .. Id'Last) & "-" & Text (Text'First + 1 .. Text'Last) & ".part";
            begin
               if not Ada.Directories.Exists (Name) then
                  IO.Create (Item.File, IO.Out_File, Name, Names_Form);
                  Reset (Item, To_File);
                  Item.Target := US.To_Unbounded_String (Place);
                  Item.Temporary := US.To_Unbounded_String (Name);
                  exit;
               end if;
            end;
         end loop;
      end;
      Item.Held := new Byte_Array (1 .. Chunk_Size);
      Status := Ok;
   exception
      when Ada.IO_Exceptions.Name_Error | Ada.IO_Exceptions.Use_Error | Ada.IO_Exceptions.Device_Error =>
         Status := Io_Error;
   end Open_File;

   procedure Open_Memory (Item : in out Output; Status : out Status_Code; Max_Bytes : Byte_Count := 512 * 1024 * 1024)
   is
   begin
      if Item.Opened then
         Status := Invalid_State;
         return;
      end if;
      Reset (Item, To_Memory);
      Item.Most := Max_Bytes;
      Status := Ok;
   end Open_Memory;

   procedure Open_Adapter
     (Item        : in out Output;
      Adapter     : not null access Output_Adapter'Class;
      Can_Rewrite : Boolean;
      Status      : out Status_Code) is
   begin
      if Item.Opened then
         Status := Invalid_State;
         return;
      end if;
      Reset (Item, To_Adapter);
      Item.Changes := Can_Rewrite;
      --  The caller keeps the adapter longer than the output, as the specification demands.
      Item.Adapter := Adapter.all'Unchecked_Access;
      Item.Held := new Byte_Array (1 .. Chunk_Size);
      Status := Ok;
   end Open_Adapter;

   function Is_Open (Item : Output) return Boolean is (Item.Opened);

   function Can_Rewrite (Item : Output) return Boolean is (Item.Opened and then Item.Changes);

   function Size (Item : Output) return Byte_Count is (Item.Length);

   function Failure (Item : Output) return Status_Code is (Item.Failed);

   --  Hand bytes to the file or the adapter.
   procedure Send (Item : in out Output; Data : Byte_Array) is
      Status : Status_Code := Ok;
   begin
      if Data'Length = 0 or else Item.Failed /= Ok then
         return;
      elsif Item.Kind = To_File then
         IO.Write (Item.File, Data);
      else
         Item.Adapter.Append (Data, Status);
      end if;
      Item.Failed := Status;
   exception
      when Ada.IO_Exceptions.Use_Error | Ada.IO_Exceptions.Device_Error =>
         Item.Failed := Io_Error;
   end Send;

   procedure Flush (Item : in out Output) is
   begin
      if Item.Kind in To_File | To_Adapter and then Item.Fill > 0 then
         Send (Item, Item.Held (1 .. Item.Fill));
         Item.Fill := 0;
      end if;
   end Flush;

   --  Memory grows by half at a time.
   procedure Grow (Item : in out Output; Needed : Byte_Offset) is
      Wider : Byte_Array_Access;
   begin
      if Item.Held = null then
         Item.Held := new Byte_Array (1 .. Byte_Offset'Max (Needed, 4_096));
      elsif Item.Held'Length < Needed then
         Wider := new Byte_Array (1 .. Byte_Offset'Max (Needed, Item.Held'Length + Item.Held'Length / 2));
         Wider (1 .. Item.Fill) := Item.Held (1 .. Item.Fill);
         Free (Item.Held);
         Item.Held := Wider;
      end if;
   end Grow;

   procedure Append (Item : in out Output; Data : Byte_Array; Status : out Status_Code) is
   begin
      if not Item.Opened then
         Status := Invalid_State;
         return;
      elsif Item.Failed = Ok and then Data'Length > 0 then
         if Byte_Count (Data'Length) > Item.Most - Byte_Count'Min (Item.Most, Item.Length) then
            Item.Failed := Over_Limit;
         elsif Item.Kind = To_Memory then
            begin
               Grow (Item, Item.Fill + Data'Length);
               Item.Held (Item.Fill + 1 .. Item.Fill + Data'Length) := Data;
               Item.Fill := Item.Fill + Data'Length;
            exception
               when Storage_Error =>
                  Item.Failed := Out_Of_Memory;
            end;
         elsif Data'Length > Item.Held'Length - Item.Fill then
            Flush (Item);
            if Data'Length >= Item.Held'Length then
               Send (Item, Data);
            else
               Item.Held (1 .. Data'Length) := Data;
               Item.Fill := Data'Length;
            end if;
         else
            Item.Held (Item.Fill + 1 .. Item.Fill + Data'Length) := Data;
            Item.Fill := Item.Fill + Data'Length;
         end if;
         if Item.Failed = Ok then
            Item.Length := Item.Length + Byte_Count (Data'Length);
         end if;
      end if;
      Status := Item.Failed;
   end Append;

   procedure Rewrite (Item : in out Output; Offset : Byte_Count; Data : Byte_Array; Status : out Status_Code) is
   begin
      if not Item.Opened then
         Status := Invalid_State;
         return;
      elsif Offset > Item.Length or else Byte_Count (Data'Length) > Item.Length - Offset then
         Status := Invalid_Argument;
         return;
      elsif not Item.Changes then
         Status := Not_Seekable;
         return;
      elsif Item.Failed = Ok and then Data'Length > 0 then
         if Item.Kind = To_Memory then
            Item.Held (Byte_Offset (Offset) + 1 .. Byte_Offset (Offset) + Data'Length) := Data;
         else
            Flush (Item);
            if Item.Failed /= Ok then
               null;
            elsif Item.Kind = To_File then
               IO.Set_Index (Item.File, IO.Positive_Count (Offset + 1));
               IO.Write (Item.File, Data);
               IO.Set_Index (Item.File, IO.Positive_Count (Item.Length + 1));
            else
               Item.Adapter.Rewrite (Offset, Data, Item.Failed);
            end if;
         end if;
      end if;
      Status := Item.Failed;
   exception
      when Ada.IO_Exceptions.Use_Error | Ada.IO_Exceptions.Device_Error =>
         Item.Failed := Io_Error;
         Status := Io_Error;
   end Rewrite;

   --  Put the finished file in its place. Systems whose rename does not replace a file get the old one moved aside
   --  first, and back when that was in vain.
   procedure Take_Place (Item : in out Output) is
      Name  : constant String := US.To_String (Item.Temporary);
      Place : constant String := US.To_String (Item.Target);
      Aside : constant String := Name & ".old";
      Done  : Boolean;
      Moved : Boolean := False;
   begin
      GNAT.OS_Lib.Rename_File (Name, Place, Done);
      if not Done and then GNAT.OS_Lib.Is_Regular_File (Place) then
         GNAT.OS_Lib.Rename_File (Place, Aside, Moved);
         if Moved then
            GNAT.OS_Lib.Rename_File (Name, Place, Done);
            if Done then
               GNAT.OS_Lib.Delete_File (Aside, Moved);
            else
               GNAT.OS_Lib.Rename_File (Aside, Place, Moved);
            end if;
         end if;
      end if;
      if not Done then
         Item.Failed := Io_Error;
         GNAT.OS_Lib.Delete_File (Name, Done);
      end if;
   end Take_Place;

   --  Close the file; what the system still held can fail to be written only now.
   procedure Close_File (Item : in out Output) is
   begin
      if IO.Is_Open (Item.File) then
         IO.Close (Item.File);
      end if;
   exception
      when Ada.IO_Exceptions.Use_Error | Ada.IO_Exceptions.Device_Error =>
         Item.Failed := Io_Error;
   end Close_File;

   function Can_Insert (Item : Output) return Boolean is
     (Item.Opened and then Item.Kind in To_File | To_Memory);

   procedure Insert (Item : in out Output; Offset : Byte_Count; Data : Byte_Array; Status : out Status_Code) is
      Before : constant Byte_Count := Item.Length;
      Moved  : constant Byte_Count := Data'Length;

      --  Move what lies behind the place, the last part first.
      procedure Move_File is
         Reader : IO.File_Type;
         Part   : Byte_Array_Access := new Byte_Array (1 .. 1024 * 1024);
         Ends   : Byte_Count := Before;
         Size   : Byte_Offset;
         Last   : Byte_Offset;
      begin
         IO.Flush (Item.File);
         IO.Open (Reader, IO.In_File, US.To_String (Item.Temporary), Names_Form);
         while Ends > Offset and then Item.Failed = Ok loop
            Size := Byte_Offset (Byte_Count'Min (Ends - Offset, Part'Length));
            Ends := Ends - Byte_Count (Size);
            IO.Set_Index (Reader, IO.Positive_Count (Ends + 1));
            IO.Read (Reader, Part (1 .. Size), Last);
            if Last /= Size then
               Item.Failed := Io_Error;
            else
               IO.Set_Index (Item.File, IO.Positive_Count (Ends + Moved + 1));
               IO.Write (Item.File, Part (1 .. Size));
               IO.Flush (Item.File);
            end if;
         end loop;
         IO.Close (Reader);
         Free (Part);
      exception
         when Ada.IO_Exceptions.Name_Error | Ada.IO_Exceptions.Use_Error | Ada.IO_Exceptions.Device_Error =>
            Item.Failed := Io_Error;
            Free (Part);
            if IO.Is_Open (Reader) then
               IO.Close (Reader);
            end if;
      end Move_File;
   begin
      if Item.Opened and then Offset > Before then
         Status := Invalid_Argument;
         return;
      elsif Item.Opened and then not Can_Insert (Item) then
         Status := Not_Seekable;
         return;
      end if;
      --  Make the output longer first: the bytes themselves stand in for what comes there.
      Append (Item, Data, Status);
      if Status /= Ok or else Data'Length = 0 then
         return;
      end if;
      if Item.Kind = To_Memory then
         Item.Held (Byte_Offset (Offset + Moved) + 1 .. Byte_Offset (Before + Moved)) :=
           Item.Held (Byte_Offset (Offset) + 1 .. Byte_Offset (Before));
      else
         Flush (Item);
         if Item.Failed = Ok then
            Move_File;
         end if;
      end if;
      if Item.Failed = Ok then
         Rewrite (Item, Offset, Data, Status);
      else
         Status := Item.Failed;
      end if;
   end Insert;

   procedure Commit (Item : in out Output; Status : out Status_Code) is
      Result : Status_Code;
   begin
      if not Item.Opened then
         Status := Invalid_State;
         return;
      end if;
      Flush (Item);
      if Item.Failed /= Ok then
         Status := Item.Failed;
         Discard (Item);
         return;
      end if;
      case Item.Kind is
         when To_File =>
            Close_File (Item);
            if Item.Failed /= Ok then
               Status := Item.Failed;
               Discard (Item);
               return;
            end if;
            Take_Place (Item);
         when To_Adapter =>
            Item.Adapter.Finish (True, Result);
            Item.Failed := Result;
         when To_Memory | Nothing =>
            null;
      end case;
      Item.Opened := False;
      if Item.Kind /= To_Memory then
         Free (Item.Held);
         Item.Fill := 0;
      end if;
      Status := Item.Failed;
   end Commit;

   procedure Discard (Item : in out Output) is
      Ignored : Status_Code;
      Gone    : Boolean;
   begin
      if not Item.Opened then
         return;
      end if;
      Item.Opened := False;
      case Item.Kind is
         when To_File =>
            Close_File (Item);
            GNAT.OS_Lib.Delete_File (US.To_String (Item.Temporary), Gone);
         when To_Adapter =>
            Item.Adapter.Finish (False, Ignored);
         when To_Memory | Nothing =>
            null;
      end case;
      Free (Item.Held);
      Item.Fill := 0;
      Item.Length := 0;
   end Discard;

   function Contents (Item : Output) return Byte_Array is
     (if Item.Kind = To_Memory and then not Item.Opened and then Item.Held /= null
      then Item.Held (1 .. Item.Fill) else [1 .. 0 => 0]);

   overriding procedure Finalize (Item : in out Output) is
   begin
      Discard (Item);
      Free (Item.Held);
   end Finalize;

end Videolib.Outputs;
