with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with GNAT.OS_Lib;
with Project_Tools.Files;
with Project_Tools.Gcov;
with Project_Tools.Processes;
with System.Multiprocessors;
with Videolib_Tool_Support;

--  Line coverage of the library by the test suite, built in coverage mode (gcov instrumentation, -O0).
--
--     alr --chdir=tools exec -- ./bin/check_coverage [--minimum BASIS_POINTS]
--
--  Builds tests with VIDEOLIB_BUILD_MODE=coverage, removes old counters, runs the suite, runs gcov over
--  the library's objects and requires the given minimum (default 9000 basis points, 90 %, the release target)
--  of the executable lines under src/. docs/TESTING.md records the current figure.
--
--  The suite runs in parts, several at a time: instrumented code is slow and a few routines take minutes. Each
--  process adds its counts to the counter files when it ends (libgcov locks them), so the result is that of
--  one run of the whole suite.
procedure Check_Coverage is
   use Ada.Strings.Unbounded;
   package Processes renames Project_Tools.Processes;
   function A (Value : String) return Unbounded_String renames Processes.Argument;

   Root    : constant String := Videolib_Tool_Support.Root;
   Objects : constant String := Root & "/obj/coverage/static/patented";
   Minimum : Natural := 9_000;
   Errors  : Natural := 0;
   Status  : Integer;
   Suffix  : constant GNAT.OS_Lib.String_Access := GNAT.OS_Lib.Get_Executable_Suffix;

   --  Run every part of the suite, leaving a quarter of the processors free, and report the parts that fail.
   function Suite_Passes return Boolean is
      use type GNAT.OS_Lib.Process_Id;
      Parts   : constant := 64;
      Jobs    : constant Positive :=
        Positive'Max (1, Natural (System.Multiprocessors.Number_Of_CPUs) * 3 / 4);
      Program : constant String := Root & "/tests/bin/coverage/videolib_tests" & Suffix.all;
      Caller  : constant String := Ada.Directories.Current_Directory;
      Running : array (1 .. Parts) of GNAT.OS_Lib.Process_Id := [others => GNAT.OS_Lib.Invalid_Pid];
      Next    : Positive := 1;
      Active  : Natural := 0;
      Passed  : Boolean := True;
      Tests   : Natural := 0;

      function Log_Name (Part : Positive) return String is
        (Objects & "/part" & Videolib_Tool_Support.Image (Long_Long_Integer (Part)) & ".log");

      --  The routines a part ran, from its report.
      function Count_Of (Part : Positive) return Natural is
         Label : constant String := "Total Tests Run:";
         File  : Ada.Text_IO.File_Type;
         Count : Natural := 0;
      begin
         Ada.Text_IO.Open (File, Ada.Text_IO.In_File, Log_Name (Part));
         while not Ada.Text_IO.End_Of_File (File) loop
            declare
               Line : constant String := Ada.Text_IO.Get_Line (File);
            begin
               if Line'Length > Label'Length and then Line (Line'First .. Line'First + Label'Length - 1) = Label then
                  Count := Natural'Value (Line (Line'First + Label'Length .. Line'Last));
               end if;
            end;
         end loop;
         Ada.Text_IO.Close (File);
         return Count;
      end Count_Of;

      procedure Start is
         Args : GNAT.OS_Lib.Argument_List :=
           [new String'("--part"),
            new String'(Videolib_Tool_Support.Image (Long_Long_Integer (Next)) & "/"
                        & Videolib_Tool_Support.Image (Parts))];
      begin
         Running (Next) := GNAT.OS_Lib.Non_Blocking_Spawn (Program, Args, Log_Name (Next));
         if Running (Next) = GNAT.OS_Lib.Invalid_Pid then
            Ada.Text_IO.Put_Line ("check_coverage: cannot start " & Program);
            Passed := False;
         else
            Active := Active + 1;
         end if;
         for Arg of Args loop
            GNAT.OS_Lib.Free (Arg);
         end loop;
         Next := Next + 1;
      end Start;

      procedure Finish_One is
         Ended   : GNAT.OS_Lib.Process_Id;
         Success : Boolean;
      begin
         GNAT.OS_Lib.Wait_Process (Ended, Success);
         if Ended = GNAT.OS_Lib.Invalid_Pid then
            raise Program_Error with "a part of the suite is lost";
         end if;
         Active := Active - 1;
         for Part in Running'Range loop
            if Running (Part) = Ended then
               Running (Part) := GNAT.OS_Lib.Invalid_Pid;
               if Success then
                  Tests := Tests + Count_Of (Part);
               else
                  Ada.Text_IO.Put_Line ("check_coverage: failures in " & Log_Name (Part));
                  Passed := False;
               end if;
            end if;
         end loop;
      end Finish_One;
   begin
      Ada.Directories.Set_Directory (Root & "/tests");
      while Next <= Parts or else Active > 0 loop
         if Next <= Parts and then Active < Jobs then
            Start;
         else
            Finish_One;
         end if;
      end loop;
      Ada.Directories.Set_Directory (Caller);
      Ada.Text_IO.Put_Line ("check_coverage:" & Tests'Image & " test routines passed");
      return Passed and then Tests > 0;
   end Suite_Passes;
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
   if not Suite_Passes then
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
