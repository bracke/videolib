with Ada.Command_Line;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with GNAT.SHA256;
with Project_Tools.Processes;
with Videolib_Fixtures.FFV1;
with Videolib_Tool_Support;

--  The FFV1 offline oracle (owner decision 2026-12-25, docs/TESTING.md). For each case of
--  Videolib_Fixtures.FFV1 this writes the frames of its formula as raw video, encodes them losslessly with
--  FFmpeg's FFV1 encoder into Matroska under tests/fixtures/ffv1/, and prints each file's SHA-256 for the
--  case table. With --check it only verifies the committed files against their digests. It is run by hand
--  when the cases change, never by check_all or the tests; FFmpeg is not needed otherwise.
procedure Make_FFV1_Oracle is
   use Ada.Strings.Unbounded;
   package Processes renames Project_Tools.Processes;
   package FFV1 renames Videolib_Fixtures.FFV1;
   function A (Value : String) return Unbounded_String renames Processes.Argument;

   Target   : constant String := Videolib_Tool_Support.Root & "/" & FFV1.Directory;
   Check    : constant Boolean :=
     Ada.Command_Line.Argument_Count = 1 and then Ada.Command_Line.Argument (1) = "--check";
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

   function Image (N : Natural) return String is
     (Videolib_Tool_Support.Image (Long_Long_Integer (N)));

   procedure Encode (Item : FFV1.Case_Info) is
      Raw    : constant String := Target & "/input.raw";
      Output : constant String := Target & "/" & Item.Name.all;
      First_Pass : constant String := Target & "/first_pass.mkv";
      Log    : constant String := Target & "/first_pass";
      Args   : Processes.Argument_Vectors.Vector;

      procedure Add (Value : String) is
      begin
         Args.Append (A (Value));
      end Add;
   begin
      Videolib_Tool_Support.Write_Bytes (Raw, FFV1.Raw_Frames (Item));
      for Pass in 1 .. (if Item.Two_Pass then 2 else 1) loop
         Args.Clear;
         Add ("-hide_banner"); Add ("-loglevel"); Add ("error"); Add ("-y");
         Add ("-f"); Add ("rawvideo"); Add ("-pix_fmt"); Add (FFV1.Pixel_Format_Name (Item.Kind));
         Add ("-s"); Add (Image (Item.Width) & "x" & Image (Item.Height)); Add ("-r"); Add ("25");
         Add ("-i"); Add (Raw); Add ("-c:v"); Add ("ffv1"); Add ("-level"); Add (Image (Item.Level));
         Add ("-coder");
         Add (case Item.Entropy is
                 when FFV1.Rice => "rice", when FFV1.Range_Default => "range_def",
                 when FFV1.Range_Custom => "range_tab");
         Add ("-context"); Add (if Item.Large_Context then "1" else "0");
         Add ("-slices"); Add (Image (Item.Slices)); Add ("-slicecrc"); Add (if Item.Slice_CRC then "1" else "0");
         Add ("-g"); Add (Image (Item.GOP)); Add ("-threads"); Add ("1");
         if Item.Two_Pass then
            Add ("-pass"); Add (Image (Pass)); Add ("-passlogfile"); Add (Log);
         end if;
         Add ("-fflags"); Add ("+bitexact"); Add ("-flags:v"); Add ("+bitexact");
         case Item.Inside is
            when FFV1.Matroska  => Add ("-f"); Add ("matroska");
            when FFV1.AVI       => Add ("-f"); Add ("avi");
            when FFV1.QuickTime => Add ("-f"); Add ("mov");
            --  FFmpeg's MP4 writer has no tag for FFV1; its QuickTime writer takes the brand.
            when FFV1.MP4       => Add ("-f"); Add ("mov"); Add ("-brand"); Add ("mp42");
         end case;
         Add (if Item.Two_Pass and then Pass = 1 then First_Pass else Output);
         if Processes.Run_Status ("encode " & Item.Name.all, Target, Processes.Locate_Command ("ffmpeg"), Args) /= 0
         then
            Ada.Text_IO.Put_Line ("make_ffv1_oracle: FFmpeg could not encode " & Item.Name.all);
            Failures := Failures + 1;
         end if;
      end loop;
      if Item.Two_Pass then
         Ada.Directories.Delete_File (First_Pass);
         Ada.Directories.Delete_File (Log & "-0.log");
      end if;
      Ada.Directories.Delete_File (Raw);
   end Encode;
begin
   Ada.Directories.Create_Path (Target);
   for Item of FFV1.Cases loop
      if not Check then
         Encode (Item);
      end if;
      declare
         Path : constant String := Target & "/" & Item.Name.all;
      begin
         if not Ada.Directories.Exists (Path) then
            Ada.Text_IO.Put_Line ("make_ffv1_oracle: missing " & Item.Name.all);
            Failures := Failures + 1;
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
end Make_FFV1_Oracle;
