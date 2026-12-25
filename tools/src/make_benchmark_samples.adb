with Ada.Command_Line;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Text_IO;
with GNAT.SHA256;
with Project_Tools.Processes;
with Videolib_Benchmark_Cases;
with Videolib_Tool_Support;

--  The M18-03 benchmark datasets (Videolib_Benchmark_Cases). Without arguments this writes every file below
--  tests/fixtures/benchmark/: the source pictures as a Y4M stream, which is itself the raw case or is encoded
--  by FFmpeg with the case's settings (the offline oracle of owner decision 2026-12-25). It prints each file's
--  size and SHA-256 and whether it equals the case table. With --check it only verifies the files present
--  (a missing file is reported, not a failure); with --require every file must be present and match. It is
--  run by hand; the tests never run FFmpeg.
procedure Make_Benchmark_Samples is
   package Processes renames Project_Tools.Processes;
   package Cases renames Videolib_Benchmark_Cases;
   use type Cases.Codec_Kind;

   Target   : constant String := Videolib_Tool_Support.Root & "/" & Cases.Directory;
   Check    : constant Boolean := Processes.Has_Argument ("--check") or else Processes.Has_Argument ("--require");
   Require  : constant Boolean := Processes.Has_Argument ("--require");
   Failures : Natural := 0;

   function Digest_Of (Path : String) return String is
      File    : Ada.Streams.Stream_IO.File_Type;
      Context : GNAT.SHA256.Context := GNAT.SHA256.Initial_Context;
      Buffer  : Ada.Streams.Stream_Element_Array (1 .. 65_536);
      Last    : Ada.Streams.Stream_Element_Offset;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Path);
      while not Ada.Streams.Stream_IO.End_Of_File (File) loop
         Ada.Streams.Stream_IO.Read (File, Buffer, Last);
         GNAT.SHA256.Update (Context, Buffer (1 .. Last));
      end loop;
      Ada.Streams.Stream_IO.Close (File);
      return GNAT.SHA256.Digest (Context);
   end Digest_Of;

   function Image (N : Natural) return String is (Videolib_Tool_Support.Image (Long_Long_Integer (N)));

   --  The source pictures of a case as a YUV4MPEG2 stream at Path.
   procedure Write_Source (Item : Cases.Case_Info; Path : String) is
      File : Ada.Streams.Stream_IO.File_Type;
      Out_Stream : Ada.Streams.Stream_IO.Stream_Access;
   begin
      Ada.Streams.Stream_IO.Create (File, Ada.Streams.Stream_IO.Out_File, Path);
      Out_Stream := Ada.Streams.Stream_IO.Stream (File);
      String'Write (Out_Stream, "YUV4MPEG2 W" & Image (Cases.Width (Item.Size))
                    & " H" & Image (Cases.Height (Item.Size)) & " F" & Image (Cases.Rate)
                    & ":1 Ip A1:1 C420jpeg" & ASCII.LF);
      for Index in 0 .. Cases.Frames - 1 loop
         String'Write (Out_Stream, "FRAME" & ASCII.LF);
         Ada.Streams.Stream_IO.Write (File, Cases.Picture (Item.Content, Item.Size, Index));
      end loop;
      Ada.Streams.Stream_IO.Close (File);
   end Write_Source;

   procedure Make (Item : Cases.Case_Info) is
      Output : constant String := Target & "/" & Item.Name.all;
      Source : constant String := Target & "/source.y4m";
      Args   : Processes.Argument_Vectors.Vector;

      procedure Add (Value : String) is
      begin
         Args.Append (Processes.Argument (Value));
      end Add;
   begin
      if Item.Codec = Cases.Raw_Y4M then
         Write_Source (Item, Output);
         return;
      end if;
      Write_Source (Item, Source);
      Add ("-hide_banner"); Add ("-loglevel"); Add ("error"); Add ("-y"); Add ("-i"); Add (Source);
      Add ("-threads"); Add ("1");
      for Argument of Cases.Encoder_Arguments (Item) loop
         Add (Argument.all);
      end loop;
      Add ("-fflags"); Add ("+bitexact"); Add ("-flags:v"); Add ("+bitexact"); Add (Output);
      if Processes.Run_Status ("encode " & Item.Name.all, Target, Processes.Locate_Command ("ffmpeg"), Args) /= 0
      then
         Ada.Text_IO.Put_Line ("make_benchmark_samples: FFmpeg could not write " & Item.Name.all);
         Failures := Failures + 1;
      end if;
      Ada.Directories.Delete_File (Source);
   end Make;
begin
   Ada.Directories.Create_Path (Target);
   for Item of Cases.Cases loop
      if not Check then
         Make (Item);
      end if;
      declare
         Path : constant String := Target & "/" & Item.Name.all;
      begin
         if not Ada.Directories.Exists (Path) then
            Ada.Text_IO.Put_Line ("make_benchmark_samples: missing " & Item.Name.all);
            if Require or else not Check then
               Failures := Failures + 1;
            end if;
         else
            declare
               Digest : constant String := Digest_Of (Path);
            begin
               Ada.Text_IO.Put_Line
                 (Item.Name.all & " " & Image (Natural (Ada.Directories.Size (Path))) & " " & Digest
                  & (if Digest = Item.Digest.all then "" else "  (differs from the case table)"));
               if Check and then Digest /= Item.Digest.all then
                  Failures := Failures + 1;
               end if;
            end;
         end if;
      end;
   end loop;
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Make_Benchmark_Samples;
