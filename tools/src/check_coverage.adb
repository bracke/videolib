with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with GNAT.OS_Lib;
with Project_Tools.Files;
with Project_Tools.Gcov;
with Project_Tools.Processes;
with Videolib_Tool_Support;

--  Line coverage of the library by the test suite, built in coverage mode (gcov instrumentation, -O0).
--
--     alr --chdir=tools exec -- ./bin/check_coverage [--minimum BASIS_POINTS]
--
--  Builds tests with VIDEOLIB_BUILD_MODE=coverage, removes old counters, runs the suite, runs gcov over
--  the library's objects and requires the given minimum (default 6695 basis points, 66.95 %, the figure
--  recorded after M3 and raised with each milestone) of the executable lines under src/. docs/TESTING.md
--  records the current figure.
procedure Check_Coverage is
   use Ada.Strings.Unbounded;
   package Processes renames Project_Tools.Processes;
   function A (Value : String) return Unbounded_String renames Processes.Argument;

   Root    : constant String := Videolib_Tool_Support.Root;
   Objects : constant String := Root & "/obj/coverage/static";
   Minimum : Natural := 6_695;
   Errors  : Natural := 0;
   Status  : Integer;
   Suffix  : constant GNAT.OS_Lib.String_Access := GNAT.OS_Lib.Get_Executable_Suffix;
begin
   if Ada.Command_Line.Argument_Count = 2 and then Ada.Command_Line.Argument (1) = "--minimum" then
      Minimum := Natural'Value (Ada.Command_Line.Argument (2));
   end if;
   Status := Processes.Run_Status
     ("build coverage tests", Root & "/tests", Processes.Locate_Command ("alr"),
      Processes.Arguments ([A ("-n"), A ("build"), A ("--"), A ("-XVIDEOLIB_BUILD_MODE=coverage")]));
   if Status /= 0 then
      Ada.Text_IO.Put_Line ("check_coverage: the coverage build failed");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   for Counter of Project_Tools.Files.List_Tree (Objects, "*.gcda") loop
      Ada.Directories.Delete_File (To_String (Counter));
   end loop;
   Status := Processes.Run_Status
     ("coverage test run", Root & "/tests", Root & "/tests/bin/coverage/videolib_tests" & Suffix.all,
      Processes.No_Arguments, Quiet => True);
   if Status /= 0 then
      Ada.Text_IO.Put_Line ("check_coverage: the test suite failed in coverage mode");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   declare
      Args : Processes.Argument_Vectors.Vector := Processes.Arguments ([A ("-n"), A ("-o"), A (Objects)]);
      Gcov_Status : aliased Integer := -1;
   begin
      for Counter of Project_Tools.Files.List_Tree (Objects, "*.gcda") loop
         Args.Append (Counter);
      end loop;
      declare
         Output  : constant String :=
           Processes.Command_Output (Processes.Locate_Command ("gcov"), Args, Status => Gcov_Status'Access);
         Summary : constant Project_Tools.Gcov.Coverage_Summary :=
           Project_Tools.Gcov.Parse_Lines_Executed_Output (Output, Root & "/src/");
      begin
         Ada.Text_IO.Put_Line ("check_coverage: library line coverage " & Project_Tools.Gcov.Percent_Image (Summary)
                               & " (" & Project_Tools.Gcov.Covered_Lines (Summary)'Image & " of"
                               & Project_Tools.Gcov.Total_Lines (Summary)'Image & " lines)");
         Project_Tools.Gcov.Require_Minimum_Line_Coverage
           (Errors, Summary, Minimum, Minimum_Executable_Lines => 1_000, Purpose => "videolib line coverage");
      end;
   end;
   if Errors > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Check_Coverage;
