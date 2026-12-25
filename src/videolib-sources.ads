private with Ada.Finalization;
private with Ada.Streams.Stream_IO;
private with Videolib.Internal.Buffers;
private with Videolib.Internal.Memory_Budget;
with Videolib.Limits;

package Videolib.Sources is

   --  @summary
   --  Bounded read-only byte sources: files, memory and caller adapters.
   --  @description
   --  A Source gives the bytes a reader parses. It is read-only and never writes, creates or deletes files.
   --  Three kinds exist:
   --
   --  * a file opened by Open_File, in binary mode, at a path the caller authorised;
   --  * a copy of caller memory made by Open_Memory, charged to the source's own memory account (so the
   --    caller's array may go away at once);
   --  * a caller adapter attached by Open_Adapter: the caller's code delivers the bytes. videolib never calls
   --    a network API; an adapter that fetches bytes from elsewhere does so on the caller's authority.
   --
   --  Reads may be partial. Read_At returns what is available; Read_Exact_At loops, detects a source that
   --  makes no progress and reports Truncated at the end of final input and Need_Input on a live adapter
   --  that has no more bytes yet. End of data is never a zero-filled buffer.
   --
   --  A forward-only source (an adapter without random access) supports reads at or after its position and
   --  re-reads within the most recent cache window; an earlier offset is Not_Seekable. No random access is
   --  emulated by buffering the whole input.
   --
   --  Ownership: the source owns the file handle or memory copy it creates; an adapter remains the
   --  caller's and must outlive the source. A reader holds a lease on the source it reads (Acquire); Close
   --  fails with Invalid_State while a lease is held. A Source is used by one task at a time; a read issued
   --  from inside an adapter's own callback is refused (Invalid_State) rather than re-entered.

   --  What a caller adapter offers.
   --  @field Seekable Whether Read_At accepts any offset; otherwise offsets only move forward.
   --  @field Size_Known Whether Size is the total input size.
   --  @field Size The total size when Size_Known.
   --  @field Live Whether the adapter may answer Need_Input (more bytes later) rather than end of data.
   type Adapter_Capabilities is record
      Seekable   : Boolean := False;
      Size_Known : Boolean := False;
      Size       : Byte_Count := 0;
      Live       : Boolean := False;
   end record;

   --  Caller code delivering bytes.
   type Source_Adapter is limited interface;

   --  Deliver bytes starting at Offset.
   --
   --  For a forward-only adapter Offset is always the adapter's current position (the source skips by
   --  reading). Set Last to Buffer'First - 1 + the count delivered. Status: Ok with at least one byte; Ok
   --  with no byte means end of data; Need_Input for a live adapter with nothing yet; Io_Error, Unreadable,
   --  Cancelled or Timed_Out for failures. The adapter must not call the Source it serves.
   --  @param Adapter The adapter.
   --  @param Offset The absolute offset of Buffer'First.
   --  @param Buffer The bytes delivered.
   --  @param Last The index of the last byte delivered.
   --  @param Status The outcome.
   procedure Read
     (Adapter : in out Source_Adapter;
      Offset  : Byte_Count;
      Buffer  : out Byte_Array;
      Last    : out Byte_Offset;
      Status  : out Status_Code) is abstract;

   --  The kind of a source.
   --  @enum No_Source Not open.
   --  @enum File_Source A file opened by Open_File.
   --  @enum Memory_Source A memory copy made by Open_Memory.
   --  @enum Adapter_Source A caller adapter.
   type Source_Kind is (No_Source, File_Source, Memory_Source, Adapter_Source);

   --  A byte source.
   type Source is limited private;

   --  Open a file for reading in binary mode.
   --  @param Item The source; must not be open.
   --  @param Path The file's path (UTF-8), authorised by the caller.
   --  @param Bounds The limits; Max_Probe_Read_Bytes does not bound a file's size.
   --  @param Status Ok, Unreadable when the file cannot be opened, or Invalid_State when Item is open.
   procedure Open_File
     (Item   : in out Source;
      Path   : String;
      Bounds : Videolib.Limits.Limit_Set;
      Status : out Status_Code);

   --  Open a copy of bytes held in memory.
   --  @param Item The source; must not be open.
   --  @param Data The bytes; copied, so the caller may free them afterwards.
   --  @param Bounds The limits; the copy is charged against Max_Session_Memory.
   --  @param Status Ok, Over_Limit, Out_Of_Memory or Invalid_State.
   procedure Open_Memory
     (Item   : in out Source;
      Data   : Byte_Array;
      Bounds : Videolib.Limits.Limit_Set;
      Status : out Status_Code);

   --  Attach a caller adapter. Only an explicit call of this operation lets caller code supply bytes.
   --  @param Item The source; must not be open.
   --  @param Adapter The adapter; caller-owned, it must outlive the source.
   --  @param Capabilities What the adapter offers.
   --  @param Bounds The limits.
   --  @param Status Ok, or Invalid_State when Item is open.
   procedure Open_Adapter
     (Item         : in out Source;
      Adapter      : not null access Source_Adapter'Class;
      Capabilities : Adapter_Capabilities;
      Bounds       : Videolib.Limits.Limit_Set;
      Status       : out Status_Code);

   --  Whether the source is open.
   --  @param Item The source.
   --  @return True between a successful open and Close.
   function Is_Open (Item : Source) return Boolean;

   --  The kind of the source.
   --  @param Item The source.
   --  @return No_Source when closed.
   function Kind (Item : Source) return Source_Kind;

   --  Whether any offset may be read.
   --  @param Item The source.
   --  @return True for files, memory and seekable adapters.
   function Can_Seek (Item : Source) return Boolean;

   --  Whether the total size is known.
   --  @param Item The source.
   --  @return True when Size is meaningful.
   function Size_Known (Item : Source) return Boolean;

   --  The total size in bytes when Size_Known; 0 otherwise.
   --  @param Item The source.
   --  @return The size.
   function Size (Item : Source) return Byte_Count;

   --  The offset after the last byte delivered by a sequential read.
   --  @param Item The source.
   --  @return The sequential position.
   function Position (Item : Source) return Byte_Count;

   --  Read up to Buffer'Length bytes at Offset; a partial read is legal.
   --  @param Item The source.
   --  @param Offset The absolute offset.
   --  @param Buffer The bytes read.
   --  @param Last Buffer'First - 1 + the count read.
   --  @param Status Ok (zero bytes means end of data), Need_Input, Not_Seekable, Io_Error, Invalid_State.
   procedure Read_At
     (Item   : in out Source;
      Offset : Byte_Count;
      Buffer : out Byte_Array;
      Last   : out Byte_Offset;
      Status : out Status_Code);

   --  Read exactly Buffer'Length bytes at Offset.
   --  @param Item The source.
   --  @param Offset The absolute offset.
   --  @param Buffer The bytes read when Status is Ok.
   --  @param Status Ok, Truncated (final input ended), Need_Input (live input ended for now),
   --  Not_Seekable, Io_Error, Invalid_State.
   procedure Read_Exact_At
     (Item   : in out Source;
      Offset : Byte_Count;
      Buffer : out Byte_Array;
      Status : out Status_Code);

   --  Read from the sequential position, advancing it.
   --  @param Item The source.
   --  @param Buffer The bytes read.
   --  @param Last Buffer'First - 1 + the count read.
   --  @param Status As for Read_At.
   procedure Read_Sequential
     (Item   : in out Source;
      Buffer : out Byte_Array;
      Last   : out Byte_Offset;
      Status : out Status_Code);

   --  Move the sequential position.
   --  @param Item The source.
   --  @param Offset The new position; before the current one only when Can_Seek.
   --  @param Status Ok, Not_Seekable or Invalid_State.
   procedure Set_Position (Item : in out Source; Offset : Byte_Count; Status : out Status_Code);

   --  Take a lease: a reader is using the source.
   --  @param Item The source.
   procedure Acquire (Item : in out Source);

   --  Return a lease.
   --  @param Item The source.
   procedure Release (Item : in out Source);

   --  The number of leases held.
   --  @param Item The source.
   --  @return The count.
   function Leases (Item : Source) return Natural;

   --  Close the source, releasing its file handle or memory copy. Idempotent.
   --  @param Item The source.
   --  @param Status Ok, or Invalid_State while a lease is held (the source stays open).
   procedure Close (Item : in out Source; Status : out Status_Code);

   --  Bytes requested from the file, memory or adapter so far (not counting cache hits).
   --  @param Item The source.
   --  @return The count.
   function Bytes_Fetched (Item : Source) return Byte_Count;

   --  Calls made to the file or adapter so far.
   --  @param Item The source.
   --  @return The count.
   function Fetch_Calls (Item : Source) return Natural_64;

   --  The source's memory accounting: live and peak bytes of its memory copy and cache.
   --  @param Item The source.
   --  @param Live Bytes charged now.
   --  @param Peak The highest charge.
   procedure Accounting (Item : Source; Live : out Byte_Count; Peak : out Byte_Count);

private
   type Adapter_Access is access all Source_Adapter'Class;

   --  The cache window for files and adapters.
   Window_Size : constant := 65_536;

   type Source is new Ada.Finalization.Limited_Controlled with record
      Mode         : Source_Kind := No_Source;
      File         : Ada.Streams.Stream_IO.File_Type;
      Memory       : Videolib.Internal.Buffers.Shared_Buffer;
      Adapter      : Adapter_Access := null;
      Caps         : Adapter_Capabilities;
      Total        : Byte_Count := 0;
      Total_Known  : Boolean := False;
      Account      : Videolib.Internal.Memory_Budget.Account;
      Window       : Videolib.Internal.Buffers.Shared_Buffer;
      Window_Start : Byte_Count := 0;
      Window_Fill  : Byte_Count := 0;
      Adapter_Next : Byte_Count := 0;
      Sequential   : Byte_Count := 0;
      Busy         : Boolean := False;
      Lease_Count  : Natural := 0;
      Fetched      : Byte_Count := 0;
      Calls        : Natural_64 := 0;
      At_End       : Boolean := False;
   end record;

   --  Closes the source; a source still leased is closed regardless, as its owner is gone.
   --  @param Item The source being finalized.
   overriding procedure Finalize (Item : in out Source);
end Videolib.Sources;
