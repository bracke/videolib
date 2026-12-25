with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with GNAT.MD5;

package body Videolib_Fixtures.External is

   function File_Digest (Path : String) return String is
      use Ada.Streams;
      File    : Stream_IO.File_Type;
      Context : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
      Chunk   : Stream_Element_Array (1 .. 65_536);
      Last    : Stream_Element_Offset;
   begin
      Stream_IO.Open (File, Stream_IO.In_File, Path);
      loop
         Stream_IO.Read (File, Chunk, Last);
         exit when Last < Chunk'First;
         GNAT.MD5.Update (Context, Chunk (Chunk'First .. Last));
      end loop;
      Stream_IO.Close (File);
      return GNAT.MD5.Digest (Context);
   end File_Digest;

   function Matches (Directory : String; File : Corpus_File) return Boolean is
      Path : constant String := Directory & "/" & File.Name.all;
   begin
      return Ada.Directories.Exists (Path) and then File_Digest (Path) = File.Digest;
   end Matches;

   function Mismatches (Directory : String; Files : Corpus_Files) return String is
      use Ada.Strings.Unbounded;
      Result : Unbounded_String;
      Count  : Natural := 0;
   begin
      for F of Files loop
         begin
            if not Matches (Directory, F) then
               Count := Count + 1;
               if Count <= 5 then
                  Append (Result, (if Count > 1 then ", " else "") & F.Name.all);
               end if;
            end if;
         end;
      end loop;
      if Count > 5 then
         Append (Result, " and" & Natural'Image (Count - 5) & " more");
      end if;
      return To_String (Result);
   end Mismatches;

end Videolib_Fixtures.External;
