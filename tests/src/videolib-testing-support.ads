with Videolib.Sources;
with Videolib_Fixtures.AVI;

--  Assertions and mock sources shared by the test packages.
package Videolib.Testing.Support is

   procedure Check (Condition : Boolean; Message : String);

   procedure Check_Status (Got, Want : Status_Code; Message : String);

   procedure Check_Equal (Got, Want : Long_Long_Integer; Message : String);

   --  A seekable adapter over fixed bytes that delivers at most Chunk bytes per call and counts calls.
   type Chunked_Adapter (Length : Byte_Offset) is limited new Videolib.Sources.Source_Adapter with record
      Data  : Byte_Array (1 .. Length);
      Chunk : Byte_Offset := 3;
      Calls : Natural := 0;
      Live  : Boolean := False;
      Fail_At_Call : Natural := 0;
      Fail_With    : Status_Code := Io_Error;
      Position     : Byte_Count := 0;
   end record;

   overriding procedure Read
     (Adapter : in out Chunked_Adapter;
      Offset  : Byte_Count;
      Buffer  : out Byte_Array;
      Last    : out Byte_Offset;
      Status  : out Status_Code);

   --  A seekable adapter over a sparse fixture file, which may be larger than memory; counts calls and the
   --  bytes it served.
   type Sparse_Adapter (File : not null access constant Videolib_Fixtures.AVI.Sparse_File) is
     limited new Videolib.Sources.Source_Adapter with record
      Calls  : Natural := 0;
      Served : Byte_Count := 0;
   end record;

   overriding procedure Read
     (Adapter : in out Sparse_Adapter;
      Offset  : Byte_Count;
      Buffer  : out Byte_Array;
      Last    : out Byte_Offset;
      Status  : out Status_Code);

   --  Write bytes to a file (test scaffolding only).
   procedure Write_File (Path : String; Data : Byte_Array);

   --  A scratch path for a test file.
   function Scratch_Path (Name : String) return String;

end Videolib.Testing.Support;
