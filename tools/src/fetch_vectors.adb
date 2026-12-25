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
--  Clones each corpus with git into tests/fixtures/external (a directory git ignores), checks out the pinned
--  commit and verifies every file against the digests in Videolib_Fixtures.External. A corpus already present
--  is only verified. --verify never fetches. The exit status is nonzero when a corpus cannot be fetched or a
--  file is missing or differs.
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
                  Processes.Arguments ([A ("clone"), A ("--quiet"), A (Repository), A (Name)])) /= 0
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
begin
   Corpus (External.VP8_Directory, External.VP8_Repository, External.VP8_Commit, External.VP8_Files);
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Fetch_Vectors;
