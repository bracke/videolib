with Ada.Directories;
with Ada.Streams.Stream_IO;
with AUnit.Assertions;
with Interfaces;

package body Videolib.Testing.Support is

   use type Ada.Streams.Stream_Element_Offset;

   procedure Check (Condition : Boolean; Message : String) is
   begin
      AUnit.Assertions.Assert (Condition, Message);
   end Check;

   procedure Check_Status (Got, Want : Status_Code; Message : String) is
   begin
      AUnit.Assertions.Assert
        (Got = Want, Message & ": got " & Status_Image (Got) & ", want " & Status_Image (Want));
   end Check_Status;

   procedure Check_Equal (Got, Want : Long_Long_Integer; Message : String) is
   begin
      AUnit.Assertions.Assert
        (Got = Want, Message & ": got" & Long_Long_Integer'Image (Got) & ", want" & Long_Long_Integer'Image (Want));
   end Check_Equal;

   overriding procedure Read
     (Adapter : in out Sparse_Adapter;
      Offset  : Byte_Count;
      Buffer  : out Byte_Array;
      Last    : out Byte_Offset;
      Status  : out Status_Code) is
   begin
      Adapter.Calls := Adapter.Calls + 1;
      Videolib_Fixtures.AVI.Read (Adapter.File.all, Interfaces.Unsigned_64 (Offset), Buffer, Last);
      if Last >= Buffer'First then
         Adapter.Served := Adapter.Served + Byte_Count (Last - Buffer'First + 1);
      end if;
      Status := Ok;
   end Read;

   overriding procedure Read
     (Adapter : in out Chunked_Adapter;
      Offset  : Byte_Count;
      Buffer  : out Byte_Array;
      Last    : out Byte_Offset;
      Status  : out Status_Code) is
   begin
      Adapter.Calls := Adapter.Calls + 1;
      Last := Buffer'First - 1;
      if Adapter.Fail_At_Call /= 0 and then Adapter.Calls >= Adapter.Fail_At_Call then
         Status := Adapter.Fail_With;
         return;
      end if;
      if Offset >= Byte_Count (Adapter.Length) then
         Status := (if Adapter.Live then Need_Input else Ok);
         return;
      end if;
      declare
         Available : constant Byte_Offset := Adapter.Length - Byte_Offset (Offset);
         Count     : constant Byte_Offset :=
           Byte_Offset'Min (Byte_Offset'Min (Available, Adapter.Chunk), Buffer'Length);
         From      : constant Byte_Offset := Byte_Offset (Offset) + 1;
      begin
         Buffer (Buffer'First .. Buffer'First + Count - 1) := Adapter.Data (From .. From + Count - 1);
         Last := Buffer'First + Count - 1;
         Adapter.Position := Offset + Byte_Count (Count);
         Status := Ok;
      end;
   end Read;

   procedure Write_File (Path : String; Data : Byte_Array) is
      use Ada.Streams.Stream_IO;
      F : File_Type;
   begin
      Create (F, Out_File, Path);
      Write (F, Data);
      Close (F);
   end Write_File;

   function Scratch_Path (Name : String) return String is
      Dir : constant String := "artifacts";
   begin
      if not Ada.Directories.Exists (Dir) then
         Ada.Directories.Create_Path (Dir);
      end if;
      return Dir & "/" & Name;
   end Scratch_Path;

end Videolib.Testing.Support;
