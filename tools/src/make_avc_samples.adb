with Ada.Command_Line;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with GNAT.MD5;
with GNAT.SHA256;
with Interfaces;
with Project_Tools.Processes;
with Videolib_Fixtures.AVC;
with Videolib_Tool_Support;

--  The AVC streams of M13-11 and M13-12 (the offline oracle of owner decision 2026-12-25, docs/TESTING.md).
--  With the folder of a built JM 19.1 (its bin/lencod_static, bin/ldecod_static and cfg/), this writes the source of
--  each case of Videolib_Fixtures.AVC as raw video, has FFmpeg or JM encode it into tests/fixtures/avc/, and prints
--  each file's SHA-256 and the MD5 of its oracle's pictures, for the case table. With --check it only verifies the
--  committed files against their digests. It is run by hand when the cases change, never by the tests; check_all runs
--  only --check.
procedure Make_AVC_Samples is
   use Ada.Strings.Unbounded;
   use type Ada.Streams.Stream_Element_Offset;
   package Processes renames Project_Tools.Processes;
   package AVC renames Videolib_Fixtures.AVC;
   use type AVC.Maker;
   use type AVC.Planes;
   subtype Bytes is Ada.Streams.Stream_Element_Array;
   subtype Offset is Ada.Streams.Stream_Element_Offset;

   Target   : constant String := Videolib_Tool_Support.Root & "/" & AVC.Directory;
   Check    : constant Boolean :=
     Ada.Command_Line.Argument_Count = 1 and then Ada.Command_Line.Argument (1) = "--check";
   JM       : constant String :=
     (if Ada.Command_Line.Argument_Count = 1 then Ada.Command_Line.Argument (1) else "");
   --  JM writes logs beside its output.
   Work     : constant String := Videolib_Tool_Support.Root & "/obj/avc_samples";
   Failures : Natural := 0;

   function Read_File (Path : String) return Bytes is
      File   : Ada.Streams.Stream_IO.File_Type;
      Result : Bytes (1 .. Offset (Ada.Directories.Size (Path)));
      Last   : Offset;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Path);
      Ada.Streams.Stream_IO.Read (File, Result, Last);
      Ada.Streams.Stream_IO.Close (File);
      return Result (1 .. Last);
   end Read_File;

   function Image (N : Natural) return String is (Videolib_Tool_Support.Image (Long_Long_Integer (N)));

   procedure Run (Label, Command : String; Args : Processes.Argument_Vectors.Vector) is
   begin
      if Processes.Run_Status (Label, Work, Command, Args, Quiet => True) /= 0 then
         Ada.Text_IO.Put_Line ("make_avc_samples: could not " & Label);
         Failures := Failures + 1;
      end if;
   end Run;

   --  Append the words of Options.
   procedure Add_Words (Args : in out Processes.Argument_Vectors.Vector; Options : String) is
      First : Positive := Options'First;
   begin
      for I in Options'Range loop
         if Options (I) = ' ' then
            if I > First then
               Args.Append (Processes.Argument (Options (First .. I - 1)));
            end if;
            First := I + 1;
         end if;
      end loop;
      if First <= Options'Last then
         Args.Append (Processes.Argument (Options (First .. Options'Last)));
      end if;
   end Add_Words;

   function FFmpeg_Format (Item : AVC.Case_Info) return String is
     ((case Item.Source is
          when AVC.Alone => "gray",
          when AVC.Halved => "yuv420p", when AVC.Wide => "yuv422p", when AVC.Full => "yuv444p",
          when AVC.Green_First => "gbrp")
      & (if Item.Luma_Depth = 10 then "10le" else ""));

   Size_Text : constant String := Image (AVC.Width) & "x" & Image (AVC.Height);

   procedure Encode_X264 (Item : AVC.Case_Info) is
      Args : Processes.Argument_Vectors.Vector;
      Raw_Format : AVC.Case_Info := Item;
   begin
      Raw_Format.Luma_Depth := 8;
      Add_Words
        (Args, "-hide_banner -loglevel error -y -f rawvideo -pix_fmt " & FFmpeg_Format (Raw_Format) & " -s " & Size_Text
         & " -r 10 -i source.yuv -threads 1 -c:v "
         & (if Item.Source = AVC.Green_First then "libx264rgb" else "libx264") & " -pix_fmt "
         & (if Item.Source = AVC.Green_First then "rgb24" else FFmpeg_Format (Item)) & " " & Item.Options.all
         & " -flags:v +bitexact -bsf:v filter_units=remove_types=6 -f h264 stream.264");
      Run ("encode " & Item.Name.all, Processes.Locate_Command ("ffmpeg"), Args);
      Args.Clear;
      Add_Words (Args, "-hide_banner -loglevel error -y -f h264 -i stream.264 "
                 --  FFmpeg decodes gray as 4:2:0, and would change its range on the way to a gray format.
                 & (if Item.Source = AVC.Alone then "-vf extractplanes=y" else "-pix_fmt " & FFmpeg_Format (Item))
                 & " -f rawvideo decoded.yuv");
      Run ("decode " & Item.Name.all, Processes.Locate_Command ("ffmpeg"), Args);
   end Encode_X264;

   procedure Encode_JM (Item : AVC.Case_Info) is
      Options : constant String := Item.Options.all;
      Blank   : constant Positive := Ada.Strings.Unbounded.Index (To_Unbounded_String (Options), " ");
      Start   : constant String := Options (Options'First .. Blank - 1);
      Rest    : constant String := Options (Blank + 1 .. Options'Last);

      procedure Encode (More, Output : String) is
         Args : Processes.Argument_Vectors.Vector;
      begin
         Args.Append (Processes.Argument ("-d"));
         Args.Append (Processes.Argument
           (JM & "/cfg/" & (if Start = "high" then "encoder.cfg" else "encoder_extended.cfg")));
         Add_Words
           (Args, "-p InputFile=source.yuv -p SourceWidth=" & Image (AVC.Width) & " -p SourceHeight="
            & Image (AVC.Height) & " -p OutputWidth=" & Image (AVC.Width) & " -p OutputHeight=" & Image (AVC.Height)
            & " -p FramesToBeEncoded=" & Image (AVC.Frames) & " -p ReconFile=rebuilt.yuv -p OutputFile=" & Output);
         if Start = "high" then
            Add_Words
              (Args, "-p YUVFormat="
               & (case Item.Source is when AVC.Alone => "0", when AVC.Halved => "1", when AVC.Wide => "2",
                  when others => "3")
               & " -p SourceBitDepthRescale=1 -p OutputBitDepthLuma=" & Image (Item.Luma_Depth)
               & " -p OutputBitDepthChroma=" & Image (Item.Chroma_Depth));
         end if;
         Add_Words (Args, Rest & " " & More);
         Run ("encode " & Item.Name.all, JM & "/bin/lencod_static", Args);
      end Encode;

      Args : Processes.Argument_Vectors.Vector;
   begin
      if Start = "switch" then
         Encode ("-p SP2_FRAMES=0 -p SPSwitchPeriod=0 -p SP_output=1 -p SP_output_name=low_quality.dat", "first.264");
         Encode ("-p SP2_FRAMES=0 -p SPSwitchPeriod=0 -p SP_output=1 -p SP_output_name=high_quality.dat"
                 & " -p QPISlice=16 -p QPPSlice=16 -p QPSPSlice=20", "second.264");
      end if;
      Encode ("", "stream.264");
      if Item.By = AVC.JM_Encoder then
         Ada.Directories.Copy_File (Work & "/rebuilt.yuv", Work & "/decoded.yuv");
      else
         Add_Words (Args, "-p InputFile=stream.264 -p OutputFile=decoded.yuv -p RefFile=none");
         Run ("decode " & Item.Name.all, JM & "/bin/ldecod_static", Args);
      end if;
   end Encode_JM;

   --  The MD5 of pictures as videolib gives them. Data has samples of From_Luma and From_Chroma bits, in two bytes
   --  each when Wide.
   function Picture_Digest
     (Item : AVC.Case_Info; Data : Bytes; From_Luma, From_Chroma : Positive; Wide : Boolean) return String
   is
      use Interfaces;
      Depth   : constant Positive := Positive'Max (Item.Luma_Depth, Item.Chroma_Depth);
      Context : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
      Next    : Offset := Data'First;
      Value   : Unsigned_16;
   begin
      for F in 1 .. AVC.Frames loop
         for P in 1 .. AVC.Plane_Count (Item.Source) loop
            declare
               Count  : constant Offset := Offset (AVC.Plane_Size (Item.Source, P));
               Result : Bytes (1 .. (if Depth > 8 then 2 * Count else Count));
            begin
               for I in 0 .. Count - 1 loop
                  Value := Unsigned_16 (Data (Next));
                  if Wide then
                     Value := Value + 256 * Unsigned_16 (Data (Next + 1));
                  end if;
                  Next := Next + (if Wide then 2 else 1);
                  Value := Shift_Left (Value, Depth - (if P = 1 then From_Luma else From_Chroma));
                  if Depth > 8 then
                     Result (2 * I + 1) := Ada.Streams.Stream_Element (Value and 255);
                     Result (2 * I + 2) := Ada.Streams.Stream_Element (Shift_Right (Value, 8));
                  else
                     Result (I + 1) := Ada.Streams.Stream_Element (Value);
                  end if;
               end loop;
               GNAT.MD5.Update (Context, Result);
            end;
         end loop;
      end loop;
      if Next /= Data'Last + 1 then
         Ada.Text_IO.Put_Line ("make_avc_samples: wrong number of pictures in " & Item.Name.all);
         Failures := Failures + 1;
      end if;
      return GNAT.MD5.Digest (Context);
   end Picture_Digest;

   procedure Make (Item : AVC.Case_Info) is
      Source : constant Bytes := AVC.Raw_Frames (Item.Source, Item.Woven);
      Wide   : constant Boolean := Item.Luma_Depth > 8 or else Item.Chroma_Depth > 8;
   begin
      Videolib_Tool_Support.Write_Bytes (Work & "/source.yuv", Source);
      if Item.By in AVC.X264 | AVC.X264_Lossless then
         Encode_X264 (Item);
      else
         Encode_JM (Item);
      end if;
      Ada.Directories.Copy_File (Work & "/stream.264", Target & "/" & Item.Name.all);
      declare
         Digest : constant String :=
           Picture_Digest (Item, Read_File (Work & "/decoded.yuv"), Item.Luma_Depth, Item.Chroma_Depth, Wide);
      begin
         Ada.Text_IO.Put_Line ("  pictures " & Digest
                               & (if Digest = Item.Pictures.all then "" else "  (differs from the case table)"));
         if Item.By in AVC.X264_Lossless | AVC.JM_Lossless
           and then Picture_Digest (Item, Source, 8, 8, Wide => False) /= Digest
         then
            Ada.Text_IO.Put_Line ("make_avc_samples: the source and the decoded pictures differ: " & Item.Name.all);
            Failures := Failures + 1;
         end if;
      end;
   end Make;
begin
   if JM = "" then
      Ada.Text_IO.Put_Line ("usage: make_avc_samples --check | <folder of JM 19.1>");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   if not Check then
      Ada.Directories.Create_Path (Target);
      Ada.Directories.Create_Path (Work);
   end if;
   for Item of AVC.Cases loop
      if not Check then
         Make (Item);
      end if;
      if not Ada.Directories.Exists (Target & "/" & Item.Name.all) then
         Ada.Text_IO.Put_Line ("make_avc_samples: missing " & Item.Name.all);
         Failures := Failures + 1;
      else
         declare
            Data   : constant Bytes := Read_File (Target & "/" & Item.Name.all);
            Digest : constant String := GNAT.SHA256.Digest (Data);
         begin
            Ada.Text_IO.Put_Line (Item.Name.all & " " & Image (Data'Length) & " " & Digest
                                  & (if Digest = Item.Digest.all then "" else "  (differs from the case table)"));
            if Check and then Digest /= Item.Digest.all then
               Failures := Failures + 1;
            end if;
         end;
      end if;
   end loop;
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Make_AVC_Samples;
