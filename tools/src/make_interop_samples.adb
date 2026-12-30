with Ada.Command_Line;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with GNAT.SHA256;
with Project_Tools.Processes;
with Videolib_Fixtures.Interop;
with Videolib_Tool_Support;

--  The M17-04 interoperability samples (the offline oracle of owner decision 2026-12-25, docs/TESTING.md).
--  For each case of Videolib_Fixtures.Interop this writes the case's frames as raw video, has FFmpeg encode and
--  multiplex them into tests/fixtures/interop/, and prints each file's SHA-256 and, for VP8 and AVC, FFmpeg's
--  decoded per-frame MD5s, for the case table. Names as arguments choose cases.
--  With --check it only verifies the committed files against their digests. It is run by hand when the cases
--  change, never by the tests; check_all runs only --check.
procedure Make_Interop_Samples is
   use Ada.Strings.Unbounded;
   package Processes renames Project_Tools.Processes;
   package Interop renames Videolib_Fixtures.Interop;
   use type Interop.Oracle_Kind;
   function A (Value : String) return Unbounded_String renames Processes.Argument;

   Target   : constant String := Videolib_Tool_Support.Root & "/" & Interop.Directory;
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

   procedure Encode (Item : Interop.Case_Info) is
      Raw    : constant String := Target & "/input.raw";
      Output : constant String := Target & "/" & Item.Name.all;
      Args   : Processes.Argument_Vectors.Vector;

      procedure Add (Value : String) is
      begin
         Args.Append (A (Value));
      end Add;
   begin
      Videolib_Tool_Support.Write_Bytes (Raw, Interop.Raw_Frames (Item.Source));
      Add ("-hide_banner"); Add ("-loglevel"); Add ("error"); Add ("-y");
      Add ("-f"); Add ("rawvideo"); Add ("-pix_fmt"); Add (Interop.Pixel_Format_Name (Item.Source));
      Add ("-s"); Add (Image (Interop.Width) & "x" & Image (Interop.Height)); Add ("-r"); Add ("10");
      Add ("-i"); Add (Raw); Add ("-threads"); Add ("1");
      case Item.Kind is
         when Interop.Raw =>
            Add ("-c:v"); Add ("rawvideo");
         when Interop.MJPEG =>
            Add ("-c:v"); Add ("mjpeg"); Add ("-q:v"); Add ("2");
         when Interop.GIF_Codec =>
            Add ("-c:v"); Add ("gif");
         when Interop.VP8_Codec =>
            Add ("-c:v"); Add ("libvpx"); Add ("-b:v"); Add ("400k"); Add ("-deadline"); Add ("good");
            Add ("-cpu-used"); Add ("0"); Add ("-auto-alt-ref"); Add ("0"); Add ("-lag-in-frames"); Add ("0");
            Add ("-g"); Add ("2");
         when Interop.VP9_Codec =>
            Add ("-c:v"); Add ("libvpx-vp9"); Add ("-lossless"); Add ("1"); Add ("-deadline"); Add ("good");
            Add ("-cpu-used"); Add ("4"); Add ("-auto-alt-ref"); Add ("0"); Add ("-lag-in-frames"); Add ("0");
            Add ("-row-mt"); Add ("0"); Add ("-g"); Add ("2");
         when Interop.AVC_Codec =>
            --  B pictures (reordering) where the container has presentation times; AVI has decode times only.
            Add ("-c:v"); Add ("libx264"); Add ("-profile:v"); Add ("high"); Add ("-preset"); Add ("slow");
            Add ("-crf"); Add ("20"); Add ("-g"); Add ("4"); Add ("-b_strategy"); Add ("0"); Add ("-bf");
            Add (case Item.Box is when Interop.AVI_File => "0", when others => "2");
         when Interop.Screen_1 =>
            Add ("-c:v"); Add ("flashsv"); Add ("-g"); Add ("2");
         when Interop.Screen_2 =>
            Add ("-c:v"); Add ("flashsv2"); Add ("-g"); Add ("2");
      end case;
      Add ("-fflags"); Add ("+bitexact"); Add ("-flags:v"); Add ("+bitexact");
      Add ("-f");
      Add (case Item.Box is
              when Interop.Y4M_File => "yuv4mpegpipe", when Interop.AVI_File => "avi",
              when Interop.GIF_File => "gif", when Interop.Matroska_File => "matroska",
              when Interop.WebM_File => "webm", when Interop.MP4_File => "mp4", when Interop.MOV_File => "mov",
              when Interop.FLV_File => "flv");
      Add (Output);
      if Processes.Run_Status ("encode " & Item.Name.all, Target, Processes.Locate_Command ("ffmpeg"), Args) /= 0
      then
         Ada.Text_IO.Put_Line ("make_interop_samples: FFmpeg could not write " & Item.Name.all);
         Failures := Failures + 1;
      end if;
      Ada.Directories.Delete_File (Raw);
   end Encode;

   --  FFmpeg's decoded per-frame MD5s of a file (framemd5 of yuv420p).
   procedure Print_Decoder_Digests (Item : Interop.Case_Info) is
      Args  : Processes.Argument_Vectors.Vector;
      Code  : aliased Integer := 0;

      procedure Add (Value : String) is
      begin
         Args.Append (A (Value));
      end Add;
   begin
      Add ("-hide_banner"); Add ("-loglevel"); Add ("error"); Add ("-i"); Add (Target & "/" & Item.Name.all);
      Add ("-pix_fmt"); Add ("yuv420p"); Add ("-f"); Add ("framemd5"); Add ("-");
      declare
         Output : constant String :=
           Processes.Command_Output (Processes.Locate_Command ("ffmpeg"), Args, Status => Code'Access);
         First  : Positive := Output'First;
         Frame  : Natural := 0;

         procedure Take (Line : String) is
            Comma : constant Natural := Ada.Strings.Fixed.Index (Line, ",", Ada.Strings.Backward);
         begin
            if Line'Length > 0 and then Line (Line'First) /= '#' and then Comma > 0 then
               Frame := Frame + 1;
               declare
                  Digest : constant String := Ada.Strings.Fixed.Trim (Line (Comma + 1 .. Line'Last), Ada.Strings.Both);
               begin
                  Ada.Text_IO.Put_Line ("  frame" & Frame'Image & " " & Digest
                                        & (if Frame <= Interop.Frames
                                             and then Digest = Item.Frame_Digests (Frame).all then ""
                                           else "  (differs from the case table)"));
               end;
            end if;
         end Take;
      begin
         --  One line per frame; the last may lack its line feed.
         for I in Output'Range loop
            if Output (I) = ASCII.LF then
               Take (Output (First .. I - 1));
               First := I + 1;
            end if;
         end loop;
         Take (Output (First .. Output'Last));
         if Code /= 0 or else Frame /= Interop.Frames then
            Ada.Text_IO.Put_Line ("make_interop_samples: FFmpeg decoded" & Frame'Image & " frames of "
                                  & Item.Name.all);
            Failures := Failures + 1;
         end if;
      end;
   end Print_Decoder_Digests;
begin
   Ada.Directories.Create_Path (Target);
   for Item of Interop.Cases loop
      if not Check
        and then (Ada.Command_Line.Argument_Count = 0
                  or else (for some I in 1 .. Ada.Command_Line.Argument_Count =>
                             Ada.Command_Line.Argument (I) = Item.Name.all))
      then
         Encode (Item);
      end if;
      declare
         Path : constant String := Target & "/" & Item.Name.all;
      begin
         if not Ada.Directories.Exists (Path) then
            Ada.Text_IO.Put_Line ("make_interop_samples: missing " & Item.Name.all);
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
               if not Check and then Item.Oracle = Interop.Decoder_Digests then
                  Print_Decoder_Digests (Item);
               end if;
            end;
         end if;
      end;
   end loop;
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Make_Interop_Samples;
