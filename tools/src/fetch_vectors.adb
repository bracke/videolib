with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Project_Tools.Processes;
with Videolib_Fixtures.External;
with Videolib_Tool_Support;

--  Fetch the external conformance corpora at their pinned commits (docs/TESTING.md).
--
--     alr --chdir=tools exec -- ./bin/fetch_vectors [--verify]
--
--  Clones the VP8 corpus with git into tests/fixtures/external (a directory git ignores), without line-end
--  conversion (the digests are of the committed bytes), and checks out the pinned commit; downloads each VP9,
--  MP4 and AVC conformance file that is missing or differs with curl. Every file is then verified against the
--  digests in Videolib_Fixtures.External. A git corpus already present is only verified.
--  --verify never fetches. The exit status is nonzero when a corpus cannot be fetched or a file is missing or differs.
procedure Fetch_Vectors is
   use Ada.Strings.Unbounded;
   package Processes renames Project_Tools.Processes;
   package External renames Videolib_Fixtures.External;
   function A (Value : String) return Unbounded_String renames Processes.Argument;

   Root     : constant String := Videolib_Tool_Support.Root;
   Base     : constant String := Root & "/tests/fixtures/external";
   Verify   : constant Boolean :=
     Ada.Command_Line.Argument_Count = 1 and then Ada.Command_Line.Argument (1) = "--verify";
   Failures : Natural := 0;

   procedure Corpus (Name, Repository, Commit : String; Files : External.Corpus_Files) is
      Target : constant String := Base & "/" & Name;
   begin
      if not Ada.Directories.Exists (Target) then
         if Verify then
            Ada.Text_IO.Put_Line ("fetch_vectors: " & Name & " is missing");
            Failures := Failures + 1;
            return;
         end if;
         Ada.Directories.Create_Path (Base);
         declare
            Git : constant String := Processes.Locate_Command ("git");
         begin
            if Processes.Run_Status
                 ("clone " & Name, Base, Git,
                  Processes.Arguments ([A ("clone"), A ("--quiet"), A ("--config"), A ("core.autocrlf=false"),
                                        A (Repository), A (Name)])) /= 0
              or else Processes.Run_Status
                ("check out " & Commit, Target, Git,
                 Processes.Arguments ([A ("-c"), A ("advice.detachedHead=false"), A ("checkout"), A ("--quiet"),
                                       A (Commit)])) /= 0
            then
               Ada.Text_IO.Put_Line ("fetch_vectors: could not fetch " & Name & " from " & Repository);
               Failures := Failures + 1;
               return;
            end if;
         end;
      end if;
      declare
         Bad : constant String := External.Mismatches (Target, Files);
      begin
         if Bad = "" then
            Ada.Text_IO.Put_Line ("fetch_vectors: " & Name & " verified ("
                                  & Videolib_Tool_Support.Image (Long_Long_Integer (Files'Length)) & " files)");
         else
            Ada.Text_IO.Put_Line ("fetch_vectors: " & Name & " differs from the pinned corpus: " & Bad);
            Failures := Failures + 1;
         end if;
      end;
   end Corpus;

   --  A corpus served as individual files: download every file that is missing or differs, in batches of one
   --  curl run each, then verify the whole directory.
   procedure Downloaded_Corpus (Name, Base_URL : String; Files : External.Corpus_Files) is
      Target : constant String := Base & "/" & Name;
      Batch  : constant := 40;
      Wanted : Processes.Argument_Vectors.Vector;
      Count  : Natural := 0;
      Fetched : Natural := 0;

      procedure Fetch_Batch is
      begin
         if Count = 0 then
            return;
         end if;
         if Processes.Run_Status ("download " & Name, Target, Processes.Locate_Command ("curl"), Wanted) /= 0 then
            Ada.Text_IO.Put_Line ("fetch_vectors: could not download part of " & Name & " from " & Base_URL);
            Failures := Failures + 1;
         end if;
         Fetched := Fetched + Count;
         Wanted.Clear;
         Count := 0;
      end Fetch_Batch;
   begin
      if not Verify then
         Ada.Directories.Create_Path (Target);
         for F of Files loop
            if not External.Matches (Target, F) then
               if Count = 0 then
                  Wanted.Append (A ("--fail"));
                  Wanted.Append (A ("--silent"));
                  Wanted.Append (A ("--show-error"));
                  Wanted.Append (A ("--location"));
                  Wanted.Append (A ("--retry"));
                  Wanted.Append (A ("5"));
                  Wanted.Append (A ("--retry-all-errors"));
               end if;
               Wanted.Append (A ("--output"));
               Wanted.Append (A (F.Name.all));
               Wanted.Append (A (Base_URL & F.Name.all));
               Count := Count + 1;
               if Count = Batch then
                  Fetch_Batch;
               end if;
            end if;
         end loop;
         Fetch_Batch;
         if Fetched > 0 then
            Ada.Text_IO.Put_Line ("fetch_vectors: " & Name & ": downloaded "
                                  & Videolib_Tool_Support.Image (Long_Long_Integer (Fetched)) & " files");
         end if;
      elsif not Ada.Directories.Exists (Target) then
         Ada.Text_IO.Put_Line ("fetch_vectors: " & Name & " is missing");
         Failures := Failures + 1;
         return;
      end if;
      declare
         Bad : constant String := External.Mismatches (Target, Files);
      begin
         if Bad = "" then
            Ada.Text_IO.Put_Line ("fetch_vectors: " & Name & " verified ("
                                  & Videolib_Tool_Support.Image (Long_Long_Integer (Files'Length)) & " files)");
         else
            Ada.Text_IO.Put_Line ("fetch_vectors: " & Name & " differs from the pinned corpus: " & Bad);
            Failures := Failures + 1;
         end if;
      end;
   end Downloaded_Corpus;
begin
   Corpus (External.VP8_Directory, External.VP8_Repository, External.VP8_Commit, External.VP8_Files);
   Downloaded_Corpus (External.VP9_Directory, External.VP9_Base_URL, External.VP9_Files);
   Downloaded_Corpus (External.MP4_Directory, External.MP4_Media_URL, External.MP4_Media_Files);
   Downloaded_Corpus (External.MP4_Directory, External.MP4_Dump_URL, External.MP4_Dump_Files);
   Downloaded_Corpus (External.AVC_Directory, External.AVC_Base_URL, External.AVC_Files);
   Downloaded_Corpus (External.AVC_Directory, External.AVC_High_Base_URL, External.AVC_High_Files);
   Downloaded_Corpus (External.MPEG4_Directory, External.MPEG4_Base_URL, External.MPEG4_Files);
   Downloaded_Corpus (External.MPEG4_Directory, External.Microsoft_Base_URL, External.Microsoft_Files);
   Downloaded_Corpus (External.MPEG2_Directory, External.MPEG1_Base_URL, External.MPEG1_Files);
   Downloaded_Corpus (External.MPEG2_Directory, External.MPEG2_Base_URL, External.MPEG2_Files);
   Downloaded_Corpus (External.Streams_Directory, External.MPEG_TS_Base_URL, External.Transport_Files);
   Downloaded_Corpus (External.Streams_Directory, External.MPEG2_Base_URL, External.Recording_Files);
   Downloaded_Corpus (External.DTS_Directory, External.DTS_Base_URL, External.DTS_Files);
   Downloaded_Corpus (External.DTS_Directory, External.DTS_HD_Base_URL, External.DTS_HD_Files);
   Downloaded_Corpus (External.MLP_Directory, External.MLP_Base_URL, External.MLP_Files);
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Fetch_Vectors;
