with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Text_IO;
with Videolib_Fixtures.Audio_Interop;
with Videolib_Fixtures.AVC;
with Videolib_Fixtures.Catalogue;
with Videolib_Fixtures.Coded;
with Videolib_Fixtures.FFV1;
with Videolib_Fixtures.Interop;
with Videolib_Fixtures.Subtitles;
with Videolib_Tool_Support;

--  Compare tests/fixtures/MANIFEST.md with the fixture generators: every catalogue fixture must be listed
--  with its exact size and digest, and every listed fixture must exist in the catalogue. The committed FFV1
--  oracle files (Videolib_Fixtures.FFV1), interoperability samples (Videolib_Fixtures.Interop), AVC streams
--  (Videolib_Fixtures.AVC), the other coded files (Videolib_Fixtures.Coded) and the subtitle files
--  (Videolib_Fixtures.Subtitles) are listed with the size of the committed file and their pinned SHA-256.
--
--     alr --chdir=tools exec -- ./bin/check_fixtures
procedure Check_Fixtures is
   use type Videolib_Fixtures.Audio_Interop.Oracle_Kind;
   use Videolib_Tool_Support;
   use Ada.Text_IO;
   Errors : Natural := 0;
   Seen   : array (1 .. Videolib_Fixtures.Catalogue.Count) of Boolean := [others => False];
   Cases  : constant Videolib_Fixtures.FFV1.Case_List := Videolib_Fixtures.FFV1.Cases;
   Listed : array (Cases'Range) of Boolean := [others => False];
   Samples : constant Videolib_Fixtures.Interop.Case_List := Videolib_Fixtures.Interop.Cases;
   Sampled : array (Samples'Range) of Boolean := [others => False];
   Streams : constant Videolib_Fixtures.AVC.Case_List := Videolib_Fixtures.AVC.Cases;
   Coded   : array (Streams'Range) of Boolean := [others => False];
   Videos  : constant Videolib_Fixtures.Coded.Case_List := Videolib_Fixtures.Coded.Cases;
   Watched : array (Videos'Range) of Boolean := [others => False];
   Words   : constant Videolib_Fixtures.Subtitles.Case_List := Videolib_Fixtures.Subtitles.Cases;
   Written : array (Words'Range) of Boolean := [others => False];
   Sounds  : constant Videolib_Fixtures.Audio_Interop.Case_List := Videolib_Fixtures.Audio_Interop.Cases;
   Heard   : array (Sounds'Range) of Boolean := [others => False];
   Decoded : array (Sounds'Range) of Boolean :=
     [for I in Sounds'Range => Sounds (I).Oracle /= Videolib_Fixtures.Audio_Interop.Decoder_Output];

   function Size_Of (Name : String) return Natural is
      Path : constant String := Root & "/" & Videolib_Fixtures.Audio_Interop.Directory & "/" & Name;
   begin
      return (if Ada.Directories.Exists (Path) then Natural (Ada.Directories.Size (Path)) else 0);
   end Size_Of;

   --  The audio case of a sample or decoder output file name, or 0.
   function Sound_Case (Name : String; Output : Boolean) return Natural is
   begin
      for I in Sounds'Range loop
         if (if Output then Sounds (I).Oracle = Videolib_Fixtures.Audio_Interop.Decoder_Output
                            and then Videolib_Fixtures.Audio_Interop.Oracle_Name (Sounds (I)) = Name
             else Sounds (I).Name.all = Name)
         then
            return I;
         end if;
      end loop;
      return 0;
   end Sound_Case;

   function Sound_Row (I : Positive; Output : Boolean) return String is
     (if Output
      then Videolib_Fixtures.Audio_Interop.Oracle_Manifest_Row
             (Sounds (I), Size_Of (Videolib_Fixtures.Audio_Interop.Oracle_Name (Sounds (I))))
      else Videolib_Fixtures.Audio_Interop.Manifest_Row (Sounds (I), Size_Of (Sounds (I).Name.all)));

   --  The case of an interoperability sample file name, or 0.
   function Sample_Case (Name : String) return Natural is
   begin
      for I in Samples'Range loop
         if Samples (I).Name.all = Name then
            return I;
         end if;
      end loop;
      return 0;
   end Sample_Case;

   function Sample_Row (I : Positive) return String is
      Path : constant String :=
        Root & "/" & Videolib_Fixtures.Interop.Directory & "/" & Samples (I).Name.all;
   begin
      return Videolib_Fixtures.Interop.Manifest_Row
        (Samples (I), (if Ada.Directories.Exists (Path) then Natural (Ada.Directories.Size (Path)) else 0));
   end Sample_Row;

   --  The case of a committed AVC stream's file name, or 0.
   function Stream_Case (Name : String) return Natural is
   begin
      for I in Streams'Range loop
         if Streams (I).Name.all = Name then
            return I;
         end if;
      end loop;
      return 0;
   end Stream_Case;

   function Stream_Row (I : Positive) return String is
      Path : constant String := Root & "/" & Videolib_Fixtures.AVC.Directory & "/" & Streams (I).Name.all;
   begin
      return Videolib_Fixtures.AVC.Manifest_Row
        (Streams (I), (if Ada.Directories.Exists (Path) then Natural (Ada.Directories.Size (Path)) else 0));
   end Stream_Row;

   --  The case of a committed file of Videolib_Fixtures.Coded, or 0.
   function Video_Case (Name : String) return Natural is
   begin
      for I in Videos'Range loop
         if Videos (I).Name.all = Name then
            return I;
         end if;
      end loop;
      return 0;
   end Video_Case;

   function Video_Row (I : Positive) return String is
      Path : constant String := Root & "/" & Videolib_Fixtures.Coded.Directory & "/" & Videos (I).Name.all;
   begin
      return Videolib_Fixtures.Coded.Manifest_Row
        (Videos (I), (if Ada.Directories.Exists (Path) then Natural (Ada.Directories.Size (Path)) else 0));
   end Video_Row;

   --  The case of a committed subtitle file, or 0.
   function Word_Case (Name : String) return Natural is
   begin
      for I in Words'Range loop
         if Words (I).Name.all = Name then
            return I;
         end if;
      end loop;
      return 0;
   end Word_Case;

   function Word_Row (I : Positive) return String is
      Path : constant String := Root & "/" & Videolib_Fixtures.Subtitles.Directory & "/" & Words (I).Name.all;
   begin
      return Videolib_Fixtures.Subtitles.Manifest_Row
        (Words (I), (if Ada.Directories.Exists (Path) then Natural (Ada.Directories.Size (Path)) else 0));
   end Word_Row;

   --  The case of an FFV1 oracle file name, or 0.
   function Oracle_Case (Name : String) return Natural is
   begin
      for I in Cases'Range loop
         if Cases (I).Name.all = Name then
            return I;
         end if;
      end loop;
      return 0;
   end Oracle_Case;

   function Oracle_Row (I : Positive) return String is
      Path : constant String :=
        Root & "/" & Videolib_Fixtures.FFV1.Directory & "/" & Cases (I).Name.all;
   begin
      return Videolib_Fixtures.FFV1.Manifest_Row
        (Cases (I), (if Ada.Directories.Exists (Path) then Natural (Ada.Directories.Size (Path)) else 0));
   end Oracle_Row;
   File   : File_Type;
begin
   if Root = "" then
      Put_Line (Standard_Error, "check_fixtures: run inside the videolib tree");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   Open (File, In_File, Manifest_Path);
   while not End_Of_File (File) loop
      declare
         Line : constant String := Get_Line (File);
         Bar  : constant Natural :=
           (if Line'Length > 2 then Ada.Strings.Fixed.Index (Line (Line'First + 2 .. Line'Last), " |") else 0);
      begin
         if Bar > 0 and then Line (Line'First .. Line'First + 1) = "| " then
            declare
               Fixture : constant String := Line (Line'First + 2 .. Bar - 1);
               Index   : constant Natural := Videolib_Fixtures.Catalogue.Find (Fixture);
            begin
               if Ada.Strings.Fixed.Index (Fixture, ".") = 0 then
                  null;  --  The table header or separator.
               elsif Index = 0 and then Oracle_Case (Fixture) > 0 then
                  Listed (Oracle_Case (Fixture)) := True;
                  if Line /= Oracle_Row (Oracle_Case (Fixture)) then
                     Put_Line ("manifest row differs from the FFV1 oracle case:");
                     Put_Line ("  listed:    " & Line);
                     Put_Line ("  expected:  " & Oracle_Row (Oracle_Case (Fixture)));
                     Errors := Errors + 1;
                  end if;
               elsif Index = 0 and then Sample_Case (Fixture) > 0 then
                  Sampled (Sample_Case (Fixture)) := True;
                  if Line /= Sample_Row (Sample_Case (Fixture)) then
                     Put_Line ("manifest row differs from the interoperability sample case:");
                     Put_Line ("  listed:    " & Line);
                     Put_Line ("  expected:  " & Sample_Row (Sample_Case (Fixture)));
                     Errors := Errors + 1;
                  end if;
               elsif Index = 0 and then Stream_Case (Fixture) > 0 then
                  Coded (Stream_Case (Fixture)) := True;
                  if Line /= Stream_Row (Stream_Case (Fixture)) then
                     Put_Line ("manifest row differs from the AVC stream case:");
                     Put_Line ("  listed:    " & Line);
                     Put_Line ("  expected:  " & Stream_Row (Stream_Case (Fixture)));
                     Errors := Errors + 1;
                  end if;
               elsif Index = 0 and then Video_Case (Fixture) > 0 then
                  Watched (Video_Case (Fixture)) := True;
                  if Line /= Video_Row (Video_Case (Fixture)) then
                     Put_Line ("manifest row differs from the coded file's case:");
                     Put_Line ("  listed:    " & Line);
                     Put_Line ("  expected:  " & Video_Row (Video_Case (Fixture)));
                     Errors := Errors + 1;
                  end if;
               elsif Index = 0 and then Word_Case (Fixture) > 0 then
                  Written (Word_Case (Fixture)) := True;
                  if Line /= Word_Row (Word_Case (Fixture)) then
                     Put_Line ("manifest row differs from the subtitle file's case:");
                     Put_Line ("  listed:    " & Line);
                     Put_Line ("  expected:  " & Word_Row (Word_Case (Fixture)));
                     Errors := Errors + 1;
                  end if;
               elsif Index = 0 and then (Sound_Case (Fixture, False) > 0 or else Sound_Case (Fixture, True) > 0) then
                  declare
                     Output : constant Boolean := Sound_Case (Fixture, False) = 0;
                     I      : constant Positive := Sound_Case (Fixture, Output);
                  begin
                     if Output then
                        Decoded (I) := True;
                     else
                        Heard (I) := True;
                     end if;
                     if Line /= Sound_Row (I, Output) then
                        Put_Line ("manifest row differs from the audio interoperability case:");
                        Put_Line ("  listed:    " & Line);
                        Put_Line ("  expected:  " & Sound_Row (I, Output));
                        Errors := Errors + 1;
                     end if;
                  end;
               elsif Index = 0 then
                  Put_Line ("not generated by any fixture builder: " & Fixture);
                  Errors := Errors + 1;
               elsif Line /= Manifest_Row (Index) then
                  Put_Line ("manifest row differs from the generator:");
                  Put_Line ("  listed:    " & Line);
                  Put_Line ("  generated: " & Manifest_Row (Index));
                  Errors := Errors + 1;
                  Seen (Index) := True;
               else
                  Seen (Index) := True;
               end if;
            end;
         end if;
      end;
   end loop;
   Close (File);
   for I in Seen'Range loop
      if not Seen (I) then
         Put_Line ("missing from the manifest: " & Manifest_Row (I));
         Errors := Errors + 1;
      end if;
   end loop;
   for I in Listed'Range loop
      if not Listed (I) then
         Put_Line ("missing from the manifest: " & Oracle_Row (I));
         Errors := Errors + 1;
      end if;
   end loop;
   for I in Sampled'Range loop
      if not Sampled (I) then
         Put_Line ("missing from the manifest: " & Sample_Row (I));
         Errors := Errors + 1;
      end if;
   end loop;
   for I in Coded'Range loop
      if not Coded (I) then
         Put_Line ("missing from the manifest: " & Stream_Row (I));
         Errors := Errors + 1;
      end if;
   end loop;
   for I in Watched'Range loop
      if not Watched (I) then
         Put_Line ("missing from the manifest: " & Video_Row (I));
         Errors := Errors + 1;
      end if;
   end loop;
   for I in Written'Range loop
      if not Written (I) then
         Put_Line ("missing from the manifest: " & Word_Row (I));
         Errors := Errors + 1;
      end if;
   end loop;
   for I in Sounds'Range loop
      if not Heard (I) then
         Put_Line ("missing from the manifest: " & Sound_Row (I, False));
         Errors := Errors + 1;
      end if;
      if not Decoded (I) then
         Put_Line ("missing from the manifest: " & Sound_Row (I, True));
         Errors := Errors + 1;
      end if;
   end loop;
   if Errors = 0 then
      Put_Line ("check_fixtures: " & Image (Long_Long_Integer (Seen'Length)) & " fixtures match the manifest");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Check_Fixtures;
