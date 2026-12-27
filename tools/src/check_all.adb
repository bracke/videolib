with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with GNAT.OS_Lib;
with Project_Tools.Files;
with Project_Tools.Processes;
with Videolib_Checks;
with Videolib_Fixtures.External;
with Videolib_Tool_Support;

--  The videolib quality gate. Run from anywhere inside the repository:
--
--     alr --chdir=tools exec -- ./bin/check_all [--release]
--
--  Every lane runs a direct command (no shell) or an in-process Ada check and is named by the acceptance ID
--  it evidences. Lanes of milestones that are not complete are reported PENDING; with --release a pending
--  lane is a failure, and the expensive lanes (coverage) run, so a release pass is never printed while a
--  requirement is skipped. The exit status is nonzero when any lane fails.
procedure Check_All is
   use Ada.Strings.Unbounded;
   package Processes renames Project_Tools.Processes;
   function A (Value : String) return Unbounded_String renames Processes.Argument;

   Release  : constant Boolean := Processes.Has_Argument ("--release");
   Root     : constant String := Videolib_Tool_Support.Root;
   Alr      : constant String := Processes.Locate_Command ("alr");
   Failures : Natural := 0;
   Pending  : Natural := 0;

   --  The milestones whose acceptance criteria are implemented and evidenced by named tests or lanes.
   Completed : constant String := "M0 M1 M2 M3 M4 M5 M6 M7 M8 M9 M10 M11 M12 M13 M15 M16 M17 M18 M22";

   --  The remaining milestones of the first release (M20 and M21 are post-0.1 tracks; M14 is dropped by the
   --  owner, see docs/ROADMAP.md).
   Open_Milestones : constant array (Positive range <>) of Unbounded_String :=
     [1 => A ("M19 release qualification")];

   procedure Report (Lane : String; Passed : Boolean) is
   begin
      Ada.Text_IO.Put_Line ((if Passed then "PASS    " else "FAIL    ") & Lane);
      if not Passed then
         Failures := Failures + 1;
      end if;
   end Report;

   procedure Report_Findings (Lane : String; Items : Videolib_Checks.Findings) is
      Shown : Natural := 0;
   begin
      for Item of Items loop
         Shown := Shown + 1;
         exit when Shown > 20;
         Ada.Text_IO.Put_Line ("  " & Item);
      end loop;
      Report (Lane, Items.Is_Empty);
   end Report_Findings;

   function Run (Label, Dir, Program : String; Items : Processes.Argument_Items) return Boolean is
     (Processes.Run_Status (Label, Dir, Program, Processes.Arguments (Items), Quiet => True) = 0);

   procedure Alr_Lane (Lane, Dir : String; Items : Processes.Argument_Items) is
   begin
      Report (Lane, Run (Lane, Dir, Alr, Items));
   end Alr_Lane;

   --  An executable path with the platform's suffix (".exe" on Windows).
   function Exe (Path : String) return String is
      Suffix : GNAT.OS_Lib.String_Access := GNAT.OS_Lib.Get_Executable_Suffix;
      Result : constant String := Path & Suffix.all;
   begin
      GNAT.OS_Lib.Free (Suffix);
      return Result;
   end Exe;

   function Tool (Name : String) return String is (Exe (Root & "/tools/bin/" & Name));

   --  GNATdoc and its libadalang closure build only on Linux (see the CI workflow).
   Is_Linux : constant Boolean := Ada.Directories.Exists ("/proc/self");

   --  M0-01: the pinned toolchain is the one Alire runs.
   procedure Check_Toolchain is
      Status : aliased Integer := -1;
   begin
      Ada.Directories.Set_Directory (Root);
      declare
         Output : constant String :=
           Processes.Command_Output
             (Alr, GNAT.OS_Lib.Argument_List'[new String'("-n"), new String'("exec"), new String'("--"),
                                              new String'("gnatls"), new String'("--version")],
              Status => Status'Access);
      begin
         Report ("M0-01 toolchain gnat_native 15.2.1",
                 Status = 0 and then Ada.Strings.Fixed.Index (Output, "GNATLS 15.2.") > 0);
      end;
   end Check_Toolchain;

   --  M0-01: the whole closure builds in another library kind and the public API smoke consumer links with it.
   --  The build tree is relocated under obj/kinds: several sibling crates use one directory for every kind, and
   --  switching it in place would rebuild them under other users of those checkouts.
   procedure Check_Library_Kind (Kind : String) is
      Tree : constant String := Root & "/obj/kinds/" & Kind;
   begin
      Alr_Lane ("M0-01 library and smoke crate build (validation, " & Kind & ")", Root & "/public_api_smoke",
                [A ("-n"), A ("build"), A ("--"), A ("--relocate-build-tree=" & Tree),
                 A ("--root-dir=" & Ada.Directories.Containing_Directory (Root)),
                 A ("-XLIBRARY_TYPE=" & Kind), A ("-XVIDEOLIB_LIBRARY_KIND=" & Kind),
                 A ("-XAUDIOLIB_LIBRARY_KIND=" & Kind)]);
      --  Elsewhere the shared libraries are not on the loader's path; there the build is the evidence.
      if Is_Linux then
         Report ("M0-01 public API smoke run passes (" & Kind & ")",
                 Run ("smoke " & Kind, Root & "/public_api_smoke",
                      Tree & "/" & Ada.Directories.Simple_Name (Root) & "/public_api_smoke/bin/public_api_smoke",
                      [1 .. 0 => <>]));
      end if;
   end Check_Library_Kind;

   --  M13: the build option that leaves the AVC decoder out, in directories of its own. The whole suite runs
   --  again, so that everything else is checked without it too.
   procedure Check_AVC_Option is
   begin
      Alr_Lane ("M13-01 library builds without the AVC decoder (release, static)", Root,
                [A ("-n"), A ("build"), A ("--"), A ("-XVIDEOLIB_BUILD_MODE=release"), A ("-XVIDEOLIB_AVC=disabled")]);
      Alr_Lane ("M13-01 test suite builds without the AVC decoder", Root & "/tests",
                [A ("-n"), A ("build"), A ("--"), A ("-XVIDEOLIB_AVC=disabled")]);
      Report ("M13-01 test suite passes without the AVC decoder",
              Run ("no AVC tests", Root & "/tests", Exe (Root & "/tests/bin/no_avc/videolib_tests"), [1 .. 0 => <>]));
   end Check_AVC_Option;

   --  M0-01: library, tests, smoke crate and examples build from the pinned closure and their runs pass.
   procedure Check_Builds is
   begin
      Alr_Lane ("M0-01 library builds (validation, static) with zero warnings", Root,
                [A ("-n"), A ("build"), A ("--"), A ("-XVIDEOLIB_BUILD_MODE=validation")]);
      Alr_Lane ("M0-01 library builds (release, static)", Root,
                [A ("-n"), A ("build"), A ("--"), A ("-XVIDEOLIB_BUILD_MODE=release")]);
      Check_Library_Kind ("static-pic");
      Check_Library_Kind ("relocatable");
      Alr_Lane ("M0-01 test suite builds", Root & "/tests", [A ("-n"), A ("build")]);
      --  The external conformance corpora are fetched at test time, never committed (docs/TESTING.md).
      Report ("M7-01, M12-01, M13-07 and M15-01 MP4, VP8, AVC and VP9 conformance corpora fetched at their pinned"
              & " versions and verified",
              Run ("fetch_vectors", Root, Tool ("fetch_vectors"), [1 .. 0 => <>]));
      Report ("M0-01 test suite passes (a failure exits nonzero)",
              Run ("tests", Root & "/tests", Exe (Root & "/tests/bin/videolib_tests"), [1 .. 0 => <>]));
      Check_AVC_Option;
      Alr_Lane ("M0-01 public API smoke crate builds", Root & "/public_api_smoke", [A ("-n"), A ("build")]);
      Report ("M0-01 public API smoke run passes",
              Run ("smoke", Root & "/public_api_smoke", Exe (Root & "/public_api_smoke/bin/public_api_smoke"),
                   [1 .. 0 => <>]));
      Alr_Lane ("M0-01 examples build", Root & "/examples", [A ("-n"), A ("build")]);
      Report ("M0-01 headless example reads a generated stream",
              Run ("example", Root & "/examples", Exe (Root & "/examples/bin/inspect_video"), [A ("--self-test")]));
      Report ("M10-05 headless playback example presents frames on time in both modes",
              Run ("playback example", Root & "/examples", Exe (Root & "/examples/bin/play_video"),
                   [A ("--self-test")]));
      Report ("M8-03 render example decodes, renders straight RGBA and checks its pixels",
              Run ("render example", Root & "/examples", Exe (Root & "/examples/bin/render_frame"),
                   [A ("--self-test")]));
   end Check_Builds;

   --  M0-02: every check rejects its mutations; the tree holds no foreign source or script.
   procedure Check_Tooling is
   begin
      Report_Findings
        ("M0-02 tooling rejects foreign source, missing IDs, unsupported claims, unlicensed fixtures",
         Videolib_Checks.Self_Test);
      Report_Findings ("M0-02 no foreign source or scripts in the tree", Videolib_Checks.Foreign_Sources (Root));
      declare
         Evidence : Unbounded_String;
      begin
         for Path of Project_Tools.Files.List_Tree (Root & "/tests/src", "*.adb") loop
            Append (Evidence, Project_Tools.Files.Read_Raw_File (To_String (Path)));
         end loop;
         Append (Evidence, Project_Tools.Files.Read_Raw_File (Root & "/tools/src/check_all.adb"));
         Report_Findings
           ("M0-02 every acceptance ID of " & Completed & " is named by a test or lane",
            Videolib_Checks.Missing_Acceptance_IDs
              (Project_Tools.Files.Read_Raw_File (Root & "/docs/IMPLEMENTATION_PLAN.md"), Completed,
               To_String (Evidence)));
      end;
      Report_Findings ("M0-02 every fixture has a licence",
                       Videolib_Checks.Unlicensed_Fixtures
                         (Project_Tools.Files.Read_Raw_File (Root & "/tests/fixtures/MANIFEST.md")));
      Report ("M0-02 fixture manifest matches the generators",
              Run ("check_fixtures", Root, Tool ("check_fixtures"), [1 .. 0 => <>]));
      --  The committed offline-oracle files are verified only: FFmpeg is never run here.
      Report ("M11-01 FFV1 oracle files match their pinned SHA-256",
              Run ("FFV1 oracle", Root, Tool ("make_ffv1_oracle"), [A ("--check")]));
      Report ("M17-04 interoperability samples match their pinned SHA-256",
              Run ("interoperability samples", Root, Tool ("make_interop_samples"), [A ("--check")]));
      Report ("M22-01 audio interoperability samples and decoder outputs match their pinned SHA-256",
              Run ("audio samples", Root, Tool ("make_audio_samples"), [A ("--check")]));
   end Check_Tooling;

   --  M0-03: GNATdoc generates the public documentation with no warning in a public specification.
   procedure Check_GNATdoc is
      Status : aliased Integer := -1;
      Bad    : Natural := 0;
   begin
      if not Is_Linux then
         Ada.Text_IO.Put_Line ("SKIP    M0-03 GNATdoc public documentation (runs on the Linux lane)");
         return;
      end if;
      Project_Tools.Files.Delete_Tree (Root & "/obj/docs/html");
      Ada.Directories.Create_Path (Root & "/obj/docs");
      Ada.Directories.Set_Directory (Root);
      declare
         Output : constant String :=
           Processes.Command_Output
             (Alr, GNAT.OS_Lib.Argument_List'
                [new String'("-n"), new String'("exec"), new String'("--"), new String'("gnatdoc"),
                 new String'("-P"), new String'("docs/public_docs.gpr"), new String'("--style"),
                 new String'("leading"), new String'("--generate"), new String'("public"),
                 new String'("--backend"), new String'("html"), new String'("--warnings"),
                 new String'("-O"), new String'("obj/docs/html")],
              Status => Status'Access, Err_To_Out => True);
         First : Positive := Output'First;
      begin
         while First <= Output'Last loop
            declare
               Last : Natural := Ada.Strings.Fixed.Index (Output (First .. Output'Last), [ASCII.LF]);
            begin
               if Last = 0 then
                  Last := Output'Last + 1;
               end if;
               declare
                  Line : constant String := Output (First .. Last - 1);
               begin
                  if Ada.Strings.Fixed.Index (Line, "videolib") > 0
                    and then Ada.Strings.Fixed.Index (Line, "videolib-internal") = 0
                    and then Ada.Strings.Fixed.Index (Line, ".ads:") > 0
                    and then not (Line'Length > 0 and then Line (Line'First) = '<')
                  then
                     Bad := Bad + 1;
                     if Bad <= 20 then
                        Ada.Text_IO.Put_Line ("  gnatdoc: " & Line);
                     end if;
                  end if;
               end;
               First := Last + 1;
            end;
         end loop;
      end;
      Report ("M0-03 GNATdoc public documentation with zero warnings",
              Status = 0 and then Bad = 0 and then Ada.Directories.Exists (Root & "/obj/docs/html/index.html"));
   end Check_GNATdoc;

   --  M0-03: no advertised support without verification; public documentation complete.
   procedure Check_Documentation is
      Missing : Videolib_Checks.Findings;
   begin
      Report_Findings ("M0-03 the support matrix claims exactly the verified capabilities",
                       Videolib_Checks.Unsupported_Claims
                         (Project_Tools.Files.Read_Raw_File (Root & "/docs/FORMAT_SUPPORT.md")));
      for Spec of Project_Tools.Files.List_Tree (Root & "/src", "videolib*.ads") loop
         declare
            Name : constant String := Ada.Directories.Simple_Name (To_String (Spec));
         begin
            if Ada.Strings.Fixed.Index (Name, "videolib-internal") /= Name'First then
               Missing.Append_Vector
                 (Videolib_Checks.Undocumented (Project_Tools.Files.Read_Raw_File (To_String (Spec)), Name));
            end if;
         end;
      end loop;
      Report_Findings ("M0-03 every public declaration has a GNATdoc comment and every package a @summary",
                       Missing);
      Check_GNATdoc;
      Report_Findings ("M0-03 docs/ERRORS.md lists every status and diagnostic code",
                       Videolib_Checks.Unlisted_Codes
                         (Project_Tools.Files.Read_Raw_File (Root & "/docs/ERRORS.md")));
      for Doc of Processes.Argument_Items'
                 [A ("README.md"), A ("NOTICE.md"), A ("AGENTS.md"), A ("CHANGELOG.md"), A ("docs/SPECIFICATION.md"),
                  A ("docs/IMPLEMENTATION_PLAN.md"), A ("docs/ARCHITECTURE.md"), A ("docs/API.md"),
                  A ("docs/QUICKSTART.md"), A ("docs/FORMAT_SUPPORT.md"), A ("docs/STANDARDS.md"),
                  A ("docs/DEPENDENCIES.md"), A ("docs/SECURITY.md"), A ("docs/ERRORS.md"),
                  A ("docs/CONFORMANCE.md"), A ("docs/TESTING.md"), A ("docs/SPARK.md"), A ("docs/BENCHMARKS.md"),
                  A ("docs/ROADMAP.md"), A ("docs/RELEASE_REPORT.md")]
      loop
         if not Project_Tools.Files.File_Exists (Root & "/" & To_String (Doc)) then
            Missing.Append ("missing " & To_String (Doc));
         end if;
      end loop;
      Report ("M0-03 the documentation set exists", Missing.Is_Empty);
   end Check_Documentation;

   --  M0-04: every crate of the resolved closure is reviewed in docs/DEPENDENCIES.md.
   procedure Check_Dependencies is
      Status : aliased Integer := -1;
      Missing : Videolib_Checks.Findings;
   begin
      Ada.Directories.Set_Directory (Root);
      declare
         Output : constant String :=
           Processes.Command_Output
             (Alr, GNAT.OS_Lib.Argument_List'[new String'("-n"), new String'("show"), new String'("--tree")],
              Status => Status'Access);
         Doc    : constant String := Project_Tools.Files.Read_Raw_File (Root & "/docs/DEPENDENCIES.md");
         Tree   : constant Natural := Ada.Strings.Fixed.Index (Output, "Dependencies (tree):");
         First  : Positive := (if Tree = 0 then Output'Last + 1 else Tree);
      begin
         while First <= Output'Last loop
            declare
               Last : Natural := Ada.Strings.Fixed.Index (Output (First .. Output'Last), [ASCII.LF]);
            begin
               if Last = 0 then
                  Last := Output'Last + 1;
               end if;
               declare
                  Line  : constant String := Output (First .. Last - 1);
                  Start : Natural := Line'First;
                  Equal : constant Natural := Ada.Strings.Fixed.Index (Line, "=");
               begin
                  while Start <= Line'Last and then Line (Start) in ' ' | '|' | '+' | '-' loop
                     Start := Start + 1;
                  end loop;
                  if Equal > Start then
                     declare
                        Crate : constant String := Line (Start .. Equal - 1);
                     begin
                        if Ada.Strings.Fixed.Index (Doc, "`" & Crate & "`") = 0 and then not Missing.Contains (Crate)
                        then
                           Missing.Append (Crate);
                        end if;
                     end;
                  end if;
               end;
               First := Last + 1;
            end;
         end loop;
         if Status /= 0 or else Tree = 0 then
            Missing.Append ("alr show --tree failed");
         end if;
      end;
      Report_Findings ("M0-04 every crate of the dependency closure is reviewed", Missing);
   end Check_Dependencies;

   --  M18-04: the optimizations keep every check: the library project compiles every mode with assertions,
   --  overflow and validity checks and nothing suppresses them, and the parallel paths are exercised again.
   procedure Check_Optimizations is
      Weakened : Videolib_Checks.Findings :=
        Videolib_Checks.Weakened_Project (Project_Tools.Files.Read_Raw_File (Root & "/videolib.gpr"));
   begin
      for Path of Project_Tools.Files.List_Tree (Root & "/src", "*.ad?") loop
         Weakened.Append_Vector
           (Videolib_Checks.Weakened_Source (Project_Tools.Files.Read_Raw_File (To_String (Path)),
                                             Ada.Directories.Simple_Name (To_String (Path))));
      end loop;
      Report_Findings ("M18-04 every build mode keeps -gnata -gnato -gnatVa and no source suppresses checks",
                       Weakened);
      Report ("M18-04 serial and parallel decodes agree again (repeated M18-01 run)",
              Run ("parallel tests", Root & "/tests", Exe (Root & "/tests/bin/videolib_tests"), [A ("M18-01")]));
      Report ("M18-04 fuzz with three decoding workers: mutated fixtures never raise",
              Run ("fuzz workers", Root, Tool ("fuzz_video"),
                   [A ("--iterations"), A ((if Release then "200" else "20")), A ("--workers"), A ("3")]));
      Report ("M18-04 VP9 fuzz with three decoding workers: mutated conformance streams never raise",
              Run ("fuzz VP9 workers", Root, Tool ("fuzz_video"),
                   [A ("--iterations"), A ((if Release then "200" else "20")), A ("--workers"), A ("3"), A ("--vp9"),
                    A (Root & "/tests/fixtures/external/" & Videolib_Fixtures.External.VP9_Directory)]));
   end Check_Optimizations;

   --  M18-03: the benchmark record and the datasets it names.
   procedure Check_Benchmarks is
   begin
      Report ("M18-03 benchmark record: medians of at least five runs per pinned dataset, decode and end-to-end"
              & " separate, every missed target marked",
              Run ("benchmark record", Root, Tool ("benchmark_video"), [A ("--check-record")]));
      Report ("M18-03 benchmark datasets present match their pinned SHA-256"
              & (if Release then " (all present)" else ""),
              Run ("benchmark datasets", Root, Tool ("make_benchmark_samples"),
                   [A ((if Release then "--require" else "--check"))]));
   end Check_Benchmarks;

   --  M1-04: the proof scope of docs/SPARK.md proves (absence of run-time errors and the contracts).
   procedure Check_Proof is
   begin
      Report ("M1-04 SPARK proof of the checked-arithmetic and EBML integer units",
              Run ("gnatprove", Root, Alr,
                   [A ("-n"), A ("exec"), A ("--"), A ("gnatprove"), A ("-P"), A ("videolib.gpr"), A ("-j4"),
                    A ("--level=2"), A ("--checks-as-errors=on"), A ("--warnings=error"),
                    A ("-u"), A ("videolib-internal-checked.adb"), A ("-u"), A ("videolib-internal-ebml.adb")]));
   end Check_Proof;

   --  M1-04: mutated inputs never raise and stay within the fuzz limits.
   procedure Check_Fuzz is
   begin
      Report ("M1-04 and M22-04 fuzz smoke: mutated fixtures and audio samples never raise, audio decoded",
              Run ("fuzz", Root, Tool ("fuzz_video"),
                   [A ("--iterations"), A ((if Release then "400" else "40"))]));
      Report ("M15-04 VP9 fuzz: mutated conformance streams never raise",
              Run ("fuzz VP9", Root, Tool ("fuzz_video"),
                   [A ("--iterations"), A ((if Release then "400" else "40")), A ("--vp9"),
                    A (Root & "/tests/fixtures/external/" & Videolib_Fixtures.External.VP9_Directory)]));
   end Check_Fuzz;

   procedure Check_Coverage is
   begin
      if Release then
         Report ("M0-01 library line coverage at or above the recorded minimum",
                 Run ("coverage", Root, Tool ("check_coverage"), [1 .. 0 => <>]));
      else
         Ada.Text_IO.Put_Line ("SKIP    library line coverage (runs with --release)");
      end if;
   end Check_Coverage;

begin
   if Root = "" then
      Ada.Text_IO.Put_Line ("check_all: run inside the videolib repository");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   Check_Toolchain;
   Check_Builds;
   Check_Tooling;
   Check_Documentation;
   Check_Dependencies;
   Report ("M0-03 support check tool agrees", Run ("check_support", Root, Tool ("check_support"), [1 .. 0 => <>]));
   Check_Proof;
   Check_Fuzz;
   Check_Optimizations;
   Check_Benchmarks;
   Check_Coverage;
   for Milestone of Open_Milestones loop
      Ada.Text_IO.Put_Line ("PENDING " & To_String (Milestone));
      Pending := Pending + 1;
   end loop;
   Ada.Text_IO.Put_Line ("check_all:" & Failures'Image & " failed," & Pending'Image & " pending");
   if Failures > 0 or else (Release and then Pending > 0) then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Check_All;
