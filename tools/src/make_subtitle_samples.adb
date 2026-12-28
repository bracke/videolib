with Ada.Command_Line;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Text_IO;
with GNAT.SHA256;
with Project_Tools.Processes;
with Videolib_Fixtures.Coded;
with Videolib_Fixtures.Fonts;
with Videolib_Fixtures.Subtitles;
with Videolib_Tool_Support;

--  The files of Videolib_Fixtures.Subtitles (the offline oracle of owner decision 2026-12-25, docs/TESTING.md).
--  With --make this writes the sources and the test font into a work folder, has FFmpeg make the files of
--  tests/fixtures/subtitles/ from them, among them strips of pictures that libass and FFmpeg have drawn, and prints
--  each file's SHA-256 for the case table. Names after it choose files. With --check it only verifies the committed
--  files against their digests. It is run by hand when the cases change, never by the tests; check_all runs only
--  --check.
procedure Make_Subtitle_Samples is
   use type Ada.Streams.Stream_Element_Offset;
   package Processes renames Project_Tools.Processes;
   package Samples renames Videolib_Fixtures.Subtitles;
   use type Samples.Maker;
   subtype Bytes is Ada.Streams.Stream_Element_Array;
   subtype Offset is Ada.Streams.Stream_Element_Offset;

   Target   : constant String := Videolib_Tool_Support.Root & "/" & Samples.Directory;
   First    : constant String := (if Ada.Command_Line.Argument_Count > 0 then Ada.Command_Line.Argument (1) else "");
   Check    : constant Boolean := First = "--check";
   Work     : constant String := Videolib_Tool_Support.Root & "/obj/subtitle_samples";
   Failures : Natural := 0;

   procedure Fail (Message : String) is
   begin
      Ada.Text_IO.Put_Line ("make_subtitle_samples: " & Message);
      Failures := Failures + 1;
   end Fail;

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

   function To_Bytes (Text : String) return Bytes is
     [for I in 1 .. Offset (Text'Length) => Character'Pos (Text (Text'First + Integer (I) - 1))];

   procedure FFmpeg (Label, Options : String) is
      Args : Processes.Argument_Vectors.Vector;
      From : Positive := Options'First;
   begin
      for I in Options'Range loop
         if Options (I) = ' ' or else I = Options'Last then
            declare
               Word : constant String := Options (From .. (if Options (I) = ' ' then I - 1 else I));
            begin
               if Word /= "" then
                  Args.Append (Processes.Argument (Word));
               end if;
            end;
            From := I + 1;
         end if;
      end loop;
      if Processes.Run_Status (Label, Work, Processes.Locate_Command ("ffmpeg"), Args, Quiet => True) /= 0 then
         Fail ("could not " & Label);
      end if;
   end FFmpeg;

   Common : constant String := "-hide_banner -loglevel error -y ";
   Size   : constant String := Image (Samples.Width) & "x" & Image (Samples.Height);
   Colour : constant String := "color=0x606060:s=" & Size;

   --  Draw the pictures one by one and put them below one another.
   procedure Draw (Item : Samples.Case_Info) is
      One   : constant Offset := 3 * Samples.Width * Samples.Height;
      Strip : Bytes (1 .. One * Item.Times'Length);
   begin
      for I in Item.Times'Range loop
         if Item.By = Samples.Drawn_Text then
            FFmpeg ("draw " & Item.Name.all,
                    Common & "-f lavfi -i " & Colour & ":r=1000,format=gbrp -vf setpts=PTS+" & Image (Item.Times (I))
                    & "/1000/TB,"
                    & (if Item.Source.all = "plain.srt"
                       then "subtitles=plain.srt:fontsdir=fonts:force_style=FontName=" & Videolib_Fixtures.Fonts.Family
                       else "ass=" & Item.Source.all & ":fontsdir=fonts:shaping=complex") & " -frames:v 1"
                    & " -pix_fmt rgb24 -f rawvideo one.raw");
         else
            FFmpeg ("draw " & Item.Name.all,
                    Common & "-f lavfi -i " & Colour & ":r=10:d=7,format=gbrp"
                    --  The times of a transport stream count from its beginning.
                    & (if Item.Source.all = "dvb.ts" then "" else " -copyts") & " -canvas_size " & Size
                    & " -i " & Target & "/" & Item.Source.all & " -filter_complex"
                    & " [0:v][1:s:0]overlay=format=gbrp:eof_action=pass,select=gte(t\," & Image (Item.Times (I))
                    & "/1000) -frames:v 1 -pix_fmt rgb24 -f rawvideo one.raw");
         end if;
         declare
            Data : constant Bytes := Read_File (Work & "/one.raw");
         begin
            if Data'Length /= One then
               Fail (Item.Name.all & ": no picture at" & Item.Times (I)'Image);
               return;
            end if;
            Strip (One * Offset (I - Item.Times'First) + 1 .. One * Offset (I - Item.Times'First + 1)) := Data;
         end;
      end loop;
      Videolib_Tool_Support.Write_Bytes (Work & "/strip.raw", Strip);
      FFmpeg ("pack " & Item.Name.all,
              Common & "-f rawvideo -pix_fmt rgb24 -s " & Image (Samples.Width) & "x"
              & Image (Samples.Height * Item.Times'Length) & " -i strip.raw -frames:v 1 -pred mixed"
              & " -compression_level 100 -fflags +bitexact -flags +bitexact " & Target & "/" & Item.Name.all);
   end Draw;

   procedure Make (Item : Samples.Case_Info) is
   begin
      if Item.By = Samples.Muxed then
         FFmpeg ("write " & Item.Name.all,
                 Common & "-copyts " & (if Item.Source.all = "blu_ray.sup" then "-fix_sub_duration " else "")
                 & "-i " & Item.Source.all & " " & Item.Options.all & " " & Target & "/"
                 & Item.Name.all);
      else
         Draw (Item);
      end if;
   end Make;

   procedure Write_Sources is
   begin
      Ada.Directories.Create_Path (Target);
      Ada.Directories.Create_Path (Work & "/fonts");
      Videolib_Tool_Support.Write_Bytes (Work & "/effects.ass", To_Bytes (Samples.Effects));
      Videolib_Tool_Support.Write_Bytes (Work & "/old.ssa", To_Bytes (Samples.Old_Script));
      Videolib_Tool_Support.Write_Bytes (Work & "/dialogue.ass", To_Bytes (Samples.Dialogue));
      Videolib_Tool_Support.Write_Bytes (Work & "/plain.srt", To_Bytes (Samples.Plain));
      Videolib_Tool_Support.Write_Bytes (Work & "/captions.scc", To_Bytes (Samples.Captions));
      Videolib_Tool_Support.Write_Bytes (Work & "/blu_ray.sup", Samples.Blu_Ray);
      Videolib_Tool_Support.Write_Bytes
        (Work & "/captions.m2v",
         Samples.With_Caption
           (Read_File (Videolib_Tool_Support.Root & "/" & Videolib_Fixtures.Coded.Directory & "/es_mpeg2.m2v")));
      FFmpeg ("write the grey pictures",
              Common & "-f lavfi -i color=0x606060:s=" & Size & ":r=5:d=5,format=yuv420p grey.y4m");
      for Bold in Boolean loop
         declare
            Name : constant String := (if Bold then "shapes_bold.ttf" else "shapes.ttf");
         begin
            Videolib_Tool_Support.Write_Bytes (Work & "/" & Name, Videolib_Fixtures.Fonts.Font (Bold));
            Videolib_Tool_Support.Write_Bytes (Work & "/fonts/" & Name, Videolib_Fixtures.Fonts.Font (Bold));
         end;
      end loop;
   end Write_Sources;

   --  Whether a case is to be made.
   function Chosen (Item : Samples.Case_Info) return Boolean is
     (Ada.Command_Line.Argument_Count = 1
      or else (for some I in 2 .. Ada.Command_Line.Argument_Count => Ada.Command_Line.Argument (I) = Item.Name.all));
begin
   if First not in "--check" | "--make" then
      Ada.Text_IO.Put_Line ("usage: make_subtitle_samples --check | --make [names]");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   if not Check then
      Write_Sources;
   end if;
   for Item of Samples.Cases loop
      if not Check and then Chosen (Item) then
         Make (Item);
      end if;
      if not Ada.Directories.Exists (Target & "/" & Item.Name.all) then
         Fail ("missing " & Item.Name.all);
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
end Make_Subtitle_Samples;
