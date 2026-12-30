private with Ada.Finalization;
private with Ada.Streams.Stream_IO;
private with Ada.Strings.Unbounded;

package Videolib.Outputs is

   --  @summary
   --  Where written files go: a file, memory, or the program's own sink.
   --  @description
   --  A file is written under another name beside its place and takes that place only when it is complete, in Commit.
   --  Until then a file that was there before stays as it is; Discard, or an Output that goes out of scope, removes
   --  what was written. A failure is kept: every later operation answers with it, and Commit then changes nothing.

   --  A sink of the program's own.
   type Output_Adapter is limited interface;

   --  Take the bytes that follow those taken before.
   --  @param Adapter The adapter.
   --  @param Data The bytes.
   --  @param Status Ok when all of them were taken; otherwise the failure, which ends the output.
   procedure Append (Adapter : in out Output_Adapter; Data : Byte_Array; Status : out Status_Code) is abstract;

   --  Put other bytes in place of some taken before. Called only when the output was opened with Can_Rewrite.
   --  @param Adapter The adapter.
   --  @param Offset Where the first of them is, counted from 0.
   --  @param Data The bytes; they end no later than the last byte taken.
   --  @param Status Ok, or the failure, which ends the output.
   procedure Rewrite
     (Adapter : in out Output_Adapter; Offset : Byte_Count; Data : Byte_Array; Status : out Status_Code) is abstract;

   --  Learn how the output ended. Called once.
   --  @param Adapter The adapter.
   --  @param Complete True for Commit; False when what was taken is not a whole file and is to be thrown away.
   --  @param Status Ok, or a failure, which Commit then answers.
   procedure Finish (Adapter : in out Output_Adapter; Complete : Boolean; Status : out Status_Code) is abstract;

   --  An output.
   type Output is limited private;

   --  Begin a file.
   --  @param Item The output; must not be open.
   --  @param Path The place of the file (UTF-8). Its folder must exist. Of a link, the file it leads to is meant.
   --  @param Status Ok; Io_Error when no file can be made there; Invalid_Argument when Path is a folder, or a file
   --  exists there and Replace is False; Invalid_State when Item is open.
   --  @param Replace Whether a file that is there already may be replaced.
   procedure Open_File (Item : in out Output; Path : String; Status : out Status_Code; Replace : Boolean := True);

   --  Begin a file in memory.
   --  @param Item The output; must not be open.
   --  @param Status Ok, or Invalid_State when Item is open.
   --  @param Max_Bytes The most it may hold; more fails with Over_Limit.
   procedure Open_Memory (Item : in out Output; Status : out Status_Code; Max_Bytes : Byte_Count := 512 * 1024 * 1024);

   --  Write to a sink of the program's own.
   --  @param Item The output; must not be open.
   --  @param Adapter The sink; caller-owned, it must outlive the output.
   --  @param Can_Rewrite Whether it can change what it has taken. Some formats need that.
   --  @param Status Ok, or Invalid_State when Item is open.
   procedure Open_Adapter
     (Item        : in out Output;
      Adapter     : not null access Output_Adapter'Class;
      Can_Rewrite : Boolean;
      Status      : out Status_Code);

   --  Whether the output takes bytes.
   --  @param Item The output.
   --  @return True from a successful open to Commit or Discard.
   function Is_Open (Item : Output) return Boolean;

   --  Whether bytes written before can be changed.
   --  @param Item The output.
   --  @return True for files, memory and adapters that say so.
   function Can_Rewrite (Item : Output) return Boolean;

   --  The bytes written.
   --  @param Item The output.
   --  @return Their number; it stays after Commit.
   function Size (Item : Output) return Byte_Count;

   --  The first failure.
   --  @param Item The output.
   --  @return Ok while there was none.
   function Failure (Item : Output) return Status_Code;

   --  Write bytes after the others.
   --  @param Item The output.
   --  @param Data The bytes.
   --  @param Status Ok; Io_Error, for example when the disk is full; Over_Limit; an adapter's failure; or
   --  Invalid_State when Item is not open.
   procedure Append (Item : in out Output; Data : Byte_Array; Status : out Status_Code);

   --  Change bytes written before.
   --  @param Item The output.
   --  @param Offset Where they begin, counted from 0.
   --  @param Data The new bytes; they must end no later than Size.
   --  @param Status As for Append; Invalid_Argument when they reach beyond Size; Not_Seekable when bytes can't be
   --  changed.
   procedure Rewrite (Item : in out Output; Offset : Byte_Count; Data : Byte_Array; Status : out Status_Code);

   --  Whether bytes can be put between others.
   --  @param Item The output.
   --  @return True for files and memory; adapters can't be read, so that nothing in them can be moved.
   function Can_Insert (Item : Output) return Boolean;

   --  Put bytes between others written before; those behind the place move.
   --  @param Item The output.
   --  @param Offset Where the first of them will be, counted from 0; at most Size.
   --  @param Data The bytes.
   --  @param Status As for Append; Invalid_Argument when Offset is beyond Size; Not_Seekable when the output can't.
   procedure Insert (Item : in out Output; Offset : Byte_Count; Data : Byte_Array; Status : out Status_Code);

   --  Finish: a file takes its place, memory stays readable by Contents. After a failure nothing takes any place.
   --  @param Item The output; closed afterwards.
   --  @param Status Ok; the first failure; Io_Error when the file could not take its place; or Invalid_State.
   procedure Commit (Item : in out Output; Status : out Status_Code);

   --  Give up and remove what was written. Idempotent.
   --  @param Item The output; closed afterwards.
   procedure Discard (Item : in out Output);

   --  What was written to memory.
   --  @param Item An output that was opened by Open_Memory and committed.
   --  @return The bytes; none for other outputs.
   function Contents (Item : Output) return Byte_Array;

private

   Chunk_Size : constant := 65_536;

   type Byte_Array_Access is access Byte_Array;

   type Output_Kind is (Nothing, To_File, To_Memory, To_Adapter);

   type Adapter_Access is access all Output_Adapter'Class;

   type Output is new Ada.Finalization.Limited_Controlled with record
      Kind      : Output_Kind := Nothing;
      Opened    : Boolean := False;
      Changes   : Boolean := False;
      Failed    : Status_Code := Ok;
      Length    : Byte_Count := 0;
      Most      : Byte_Count := 0;
      Held      : Byte_Array_Access;
      Fill      : Byte_Offset := 0;
      File      : Ada.Streams.Stream_IO.File_Type;
      Target    : Ada.Strings.Unbounded.Unbounded_String;
      Temporary : Ada.Strings.Unbounded.Unbounded_String;
      Adapter   : Adapter_Access;
   end record;

   --  Discards an output that was not committed.
   --  @param Item The output being finalized.
   overriding procedure Finalize (Item : in out Output);

end Videolib.Outputs;
