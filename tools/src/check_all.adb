with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with GNAT.OS_Lib;
with Project_Tools.Files;
with Project_Tools.Lanes;
with Project_Tools.Processes;
with Videolib_Checks;
with Videolib_Fixtures.External;
with Videolib_Fixtures.Layers;
with Videolib_Tool_Support;

--  The videolib quality gate. Run from anywhere inside the repository:
--
--     alr --chdir=tools exec -- ./bin/check_all [--release] [--fresh] [--only WORD ...]
--
--  --only runs just the lanes whose label contains one of the words, such as an acceptance ID ("M0-03") or
--  "fuzz". The test suite, fuzz, proof and GNATdoc lanes are skipped while their inputs are those they last
--  passed with (recorded under obj/gate-stamps); --fresh and --release run them anyway. Independent lanes
--  run side by side.
--
--  Every lane runs a direct command (no shell) or an in-process Ada check and is named by the acceptance ID
--  it evidences. Lanes of milestones that are not complete are reported PENDING; with --release a pending
--  lane is a failure, and the expensive lanes (coverage) run, so a release pass is never printed while a
--  requirement is skipped. The exit status is nonzero when any lane fails.
procedure Check_All is
   use Ada.Strings.Unbounded;
   package Processes renames Project_Tools.Processes;
   use type Processes.Argument_Items;
   function A (Value : String) return Unbounded_String renames Processes.Argument;

   Release  : constant Boolean := Processes.Has_Argument ("--release");
   Root     : constant String := Videolib_Tool_Support.Root;
   Alr      : constant String := Processes.Locate_Command ("alr");
   Failures : Natural := 0;
   Pending  : Natural := 0;

   --  The milestones whose acceptance criteria are implemented and evidenced by named tests or lanes.
   Completed : constant String :=
     "M0 M1 M2 M3 M4 M5 M6 M7 M8 M9 M10 M11 M12 M13 M14 M15 M16 M17 M18 M22 M23 M24 M25 M26 M27 M28 M29 M30"
     & " M31 M32 M33 M34 M35 M36 M37 M38 M39 M40";

   --  The remaining milestones of the first release (M20 and M21 are post-0.1 tracks; M14 and
   --  M23 to M40 follow it too, see docs/ROADMAP.md).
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

   --  Runs alr with Items in Dir as a lane, unless --only leaves the lane out.
   procedure Alr_Lane (Lane, Dir : String; Items : Processes.Argument_Items) is
   begin
      if Project_Tools.Lanes.Selected (Lane) then
         Report (Lane, Run (Lane, Dir, Alr, Items));
      end if;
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

   function Wanted (Lane : String) return Boolean renames Project_Tools.Lanes.Selected;

   --  Where a lane records the fingerprint of the inputs it last passed with.
   Stamps : constant String := Root & "/obj/gate-stamps/";

   function Paths (Items : Processes.Argument_Items) return Project_Tools.Files.Path_List is
     (Project_Tools.Files.Path_List (Items));

   --  The library's own code and the code of the crates it builds on.
   function Code_Inputs return Processes.Argument_Items is
     [A (Root & "/src"), A (Root & "/videolib.gpr"), A (Root & "/alire.toml"), A (Root & "/../audiolib/src"),
      A (Root & "/../audiolib/audiolib.gpr"), A (Root & "/../hostkit/src"), A (Root & "/../hostkit/hostkit.gpr"),
      A (Root & "/../imagelib/src"), A (Root & "/../jpeglib/src"), A (Root & "/../giflib/src"),
      A (Root & "/../zlib/src"), A (Root & "/../textrender/src"), A (Root & "/../cryptolib/src")];

   --  The inputs of the test suite: the code, the tests and the fixture list.
   function Test_Print return String is
     (Project_Tools.Lanes.Fingerprint
        (Paths (Code_Inputs & [A (Root & "/tests/src"), A (Root & "/tests/alire.toml"),
                               A (Root & "/tests/fixtures/MANIFEST.md")])));

   --  The inputs of the fuzz lanes: the code, the fuzzer and the fixture list.
   function Fuzz_Print return String is
     (Project_Tools.Lanes.Fingerprint
        (Paths (Code_Inputs & [A (Root & "/tools/src"), A (Root & "/tests/fixtures/MANIFEST.md")])));

   procedure Run_Lanes_In is new Project_Tools.Lanes.Run_Lanes (Report);

   --  A lane for Run_Lanes, run with Program; with a Stamp name it may be skipped while its inputs are unchanged.
   function Lane
     (Label, Program : String; Items : Processes.Argument_Items; Stamp : String := "")
      return Project_Tools.Lanes.Lane_Job is
     (Project_Tools.Lanes.Lane (Label, Program, Items, (if Stamp = "" then "" else Stamps & Stamp)));

   --  Runs the wanted lanes of Items side by side in Dir and reports each; a release run never skips.
   procedure Run_Lanes (Items : Project_Tools.Lanes.Lane_Job_List; Print : String := ""; Dir : String := Root) is
   begin
      Run_Lanes_In (Items, Dir, Print, Always_Run => Release);
   end Run_Lanes;

   --  Whether a lane may be skipped: its inputs, of fingerprint Print, are those it last passed with.
   function Unchanged (Lane, Stamp, Print : String) return Boolean is
     (Project_Tools.Lanes.Unchanged (Lane, Stamps & Stamp, Print, Always_Run => Release));

   --  Records or forgets a lane's pass, so the next run may skip it.
   procedure Remember (Stamp, Print : String; Passed : Boolean) is
   begin
      Project_Tools.Lanes.Remember (Stamps & Stamp, Print, Passed, Always_Run => Release);
   end Remember;

   --  GNATdoc and its libadalang closure build only on Linux (see the CI workflow).
   Is_Linux : constant Boolean := Ada.Directories.Exists ("/proc/self");

   --  M0-01: the pinned toolchain is the one Alire runs.
   procedure Check_Toolchain is
      Status : aliased Integer := -1;
   begin
      if not Wanted ("M0-01 toolchain gnat_native 15.2.1") then
         return;
      end if;
      Ada.Directories.Set_Directory (Root);
      declare
         Output : constant String :=
           Processes.Command_Output
             (Alr, GNAT.OS_Lib.Argument_List'[new String'("-n"), new String'("exec"), new String'("--"),
                                              new String'("gnatls"), new String'("--version")],
              Status => Status'Access);
      begin
         if Wanted ("M0-01 toolchain gnat_native 15.2.1") then
            Report ("M0-01 toolchain gnat_native 15.2.1",
                    Status = 0 and then Ada.Strings.Fixed.Index (Output, "GNATLS 15.2.") > 0);
         end if;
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
                 A ("-XMEDIA_PATENTED_FORMATS=disabled"),
                 A ("-XAUDIOLIB_LIBRARY_KIND=" & Kind), A ("--unchecked-shared-lib-imports"),
                 A ("-cargs:Ada"), A ("-fPIC"), A ("-cargs:C"), A ("-fPIC")]);
      --  httpclient is static whatever the kind (docs/DEPENDENCIES.md): hence the last five.
      --  Elsewhere the shared libraries are not on the loader's path; there the build is the evidence.
      if Is_Linux then
         if Wanted ("M0-01 public API smoke run passes (" & Kind & ")") then
            Report ("M0-01 public API smoke run passes (" & Kind & ")",
                    Run ("smoke " & Kind, Root & "/public_api_smoke",
                         Tree & "/" & Ada.Directories.Simple_Name (Root) & "/public_api_smoke/bin/public_api_smoke",
                         [1 .. 0 => <>]));
         end if;
      end if;
   end Check_Library_Kind;

   --  M40: the library as it is by default, without the formats that patents may cover. The whole suite runs
   --  again, so that everything else is checked without them too.
   procedure Check_Patented_Option is
   begin
      Alr_Lane ("M40-01 library builds with the patented formats (release, static)", Root,
                [A ("-n"), A ("build"), A ("--"), A ("-XVIDEOLIB_BUILD_MODE=release"),
                 A ("-XMEDIA_PATENTED_FORMATS=enabled")]);
      Alr_Lane ("M40-01 test suite builds without the patented formats", Root & "/tests",
                [A ("-n"), A ("build"), A ("--"), A ("-XMEDIA_PATENTED_FORMATS=disabled")]);
      Run_Lanes
        ([Lane ("M40-01 M40-02 M40-03 test suite passes without the patented formats",
                Exe (Root & "/tests/bin/plain/videolib_tests"),
                [1 .. 0 => <>], Stamp => "tests-plain")],
         Print => Test_Print, Dir => Root & "/tests");
   end Check_Patented_Option;

   --  M33: the build option that leaves the graphics card out, in directories of its own, with the tests of what it
   --  touches; and the shaders, which must be what their generator writes.
   procedure Check_Vulkan_Option is
   begin
      Alr_Lane ("M33-02 library builds without the graphics card (release, static)", Root,
                [A ("-n"), A ("build"), A ("--"), A ("-XVIDEOLIB_BUILD_MODE=release"),
                 A ("-XVIDEOLIB_VULKAN=disabled"), A ("-XMEDIA_PATENTED_FORMATS=disabled")]);
      Alr_Lane ("M33-02 library builds without the graphics card, with the patented formats", Root,
                [A ("-n"), A ("build"), A ("--"), A ("-XVIDEOLIB_VULKAN=disabled"),
                 A ("-XMEDIA_PATENTED_FORMATS=enabled")]);
      Alr_Lane ("M33-02 test suite builds without the graphics card", Root & "/tests",
                [A ("-n"), A ("build"), A ("--"), A ("-XVIDEOLIB_VULKAN=disabled")]);
      Run_Lanes
        ([Lane ("M33-02 graphics card tests pass without the graphics card",
                Exe (Root & "/tests/bin/no_vulkan/videolib_tests"), [A ("M33")], Stamp => "tests-no-vulkan"),
          Lane ("M33-02 AVC tests pass without the graphics card",
                Exe (Root & "/tests/bin/no_vulkan/videolib_tests"), [A ("M13")], Stamp => "tests-no-vulkan-avc")],
         Print => Test_Print, Dir => Root & "/tests");
      Run_Lanes
        ([Lane ("M33-04 the shaders are what make_shaders writes", Tool ("make_shaders"),
                [A ("--check"), A (Root & "/src/vulkan/videolib-internal-vulkan-shaders.ads")])]);
   end Check_Vulkan_Option;

   --  M0-01: library, tests, smoke crate and examples build from the pinned closure and their runs pass.
   procedure Check_Builds is
   begin
      Alr_Lane ("M0-01 library builds (validation, static) with zero warnings", Root,
                [A ("-n"), A ("build"), A ("--"), A ("-XVIDEOLIB_BUILD_MODE=validation"),
                 A ("-XMEDIA_PATENTED_FORMATS=disabled")]);
      Alr_Lane ("M0-01 library builds (release, static)", Root,
                [A ("-n"), A ("build"), A ("--"), A ("-XVIDEOLIB_BUILD_MODE=release"),
                 A ("-XMEDIA_PATENTED_FORMATS=disabled")]);
      Check_Library_Kind ("static-pic");
      Check_Library_Kind ("relocatable");
      Alr_Lane ("M0-01 test suite builds", Root & "/tests", [A ("-n"), A ("build")]);
      --  The external conformance corpora are fetched at test time, never committed (docs/TESTING.md).
      Run_Lanes
        ([Lane ("M7-01, M12-01, M13-07 and M15-01 MP4, VP8, AVC and VP9 conformance corpora fetched at their pinned"
                & " versions and verified", Tool ("fetch_vectors"), [1 .. 0 => <>])]);
      Run_Lanes
        ([Lane ("M0-01 test suite passes (a failure exits nonzero)", Exe (Root & "/tests/bin/videolib_tests"),
                [1 .. 0 => <>], Stamp => "tests")],
         Print => Test_Print, Dir => Root & "/tests");
      Check_Patented_Option;
      Check_Vulkan_Option;
      Alr_Lane ("M0-01 public API smoke crate builds", Root & "/public_api_smoke", [A ("-n"), A ("build")]);
      if Wanted ("M0-01 public API smoke run passes") then
         Report ("M0-01 public API smoke run passes",
                 Run ("smoke", Root & "/public_api_smoke", Exe (Root & "/public_api_smoke/bin/public_api_smoke"),
                      [1 .. 0 => <>]));
      end if;
      Alr_Lane ("M0-01 examples build", Root & "/examples", [A ("-n"), A ("build")]);
      if Wanted ("M0-01 headless example reads a generated stream") then
         Report ("M0-01 headless example reads a generated stream",
                 Run ("example", Root & "/examples", Exe (Root & "/examples/bin/inspect_video"), [A ("--self-test")]));
      end if;
      if Wanted ("M10-05 headless playback example presents frames on time in both modes") then
         Report ("M10-05 headless playback example presents frames on time in both modes",
                 Run ("playback example", Root & "/examples", Exe (Root & "/examples/bin/play_video"),
                      [A ("--self-test")]));
      end if;
      if Wanted ("M8-03 render example decodes, renders straight RGBA and checks its pixels") then
         Report ("M8-03 render example decodes, renders straight RGBA and checks its pixels",
                 Run ("render example", Root & "/examples", Exe (Root & "/examples/bin/render_frame"),
                      [A ("--self-test")]));
      end if;
   end Check_Builds;

   --  M0-02: every check rejects its mutations; the tree holds no foreign source or script.
   procedure Check_Tooling is
   begin
      if Wanted ("M0-02 tooling rejects foreign source, missing IDs, unsupported claims, unlicensed fixtures") then
         Report_Findings
           ("M0-02 tooling rejects foreign source, missing IDs, unsupported claims, unlicensed fixtures",
            Videolib_Checks.Self_Test);
      end if;
      if Wanted ("M0-02 no foreign source or scripts in the tree") then
         Report_Findings ("M0-02 no foreign source or scripts in the tree", Videolib_Checks.Foreign_Sources (Root));
      end if;
      declare
         Evidence : Unbounded_String;
      begin
         for Path of Project_Tools.Files.List_Tree (Root & "/tests/src", "*.adb") loop
            Append (Evidence, Project_Tools.Files.Read_Raw_File (To_String (Path)));
         end loop;
         Append (Evidence, Project_Tools.Files.Read_Raw_File (Root & "/tools/src/check_all.adb"));
         if Wanted ("M0-02 every acceptance ID of " & Completed & " is named by a test or lane") then
            Report_Findings
              ("M0-02 every acceptance ID of " & Completed & " is named by a test or lane",
               Videolib_Checks.Missing_Acceptance_IDs
                 (Project_Tools.Files.Read_Raw_File (Root & "/docs/IMPLEMENTATION_PLAN.md"), Completed,
                  To_String (Evidence)));
         end if;
      end;
      if Wanted ("M0-02 every fixture has a licence") then
         Report_Findings ("M0-02 every fixture has a licence",
                          Videolib_Checks.Unlicensed_Fixtures
                            (Project_Tools.Files.Read_Raw_File (Root & "/tests/fixtures/MANIFEST.md")));
      end if;
      if Wanted ("M0-02 fixture manifest matches the generators") then
         Report ("M0-02 fixture manifest matches the generators",
                 Run ("check_fixtures", Root, Tool ("check_fixtures"), [1 .. 0 => <>]));
      end if;
      --  The committed offline-oracle files are verified only: FFmpeg is never run here.
      Run_Lanes
        ([Lane ("M11-01 FFV1 oracle files match their pinned SHA-256", Tool ("make_ffv1_oracle"), [A ("--check")]),
          Lane ("M17-04 interoperability samples match their pinned SHA-256", Tool ("make_interop_samples"),
                [A ("--check")]),
          Lane ("M13-11 committed AVC streams match their pinned SHA-256", Tool ("make_avc_samples"),
                [A ("--check")]),
          Lane ("M23-01 committed files of the later formats match their pinned SHA-256", Tool ("make_coded_samples"),
                [A ("--check")]),
          Lane ("M31-01 committed subtitle files match their pinned SHA-256", Tool ("make_subtitle_samples"),
                [A ("--check")]),
          Lane ("M34-01 committed streams match their pinned SHA-256", Tool ("make_net_samples"), [A ("--check")]),
          Lane ("M22-01 audio interoperability samples and decoder outputs match their pinned SHA-256",
                Tool ("make_audio_samples"), [A ("--check")])]);
   end Check_Tooling;

   --  M0-03: GNATdoc generates the public documentation with no warning in a public specification.
   procedure Check_GNATdoc is
      Docs_Lane  : constant String := "M0-03 GNATdoc public documentation with zero warnings";
      Docs_Print : constant String :=
        Project_Tools.Lanes.Fingerprint (Paths ([A (Root & "/src"), A (Root & "/docs/public_docs.gpr")]));
      Status : aliased Integer := -1;
      Bad    : Natural := 0;
   begin
      if not Is_Linux then
         Ada.Text_IO.Put_Line ("SKIP    M0-03 GNATdoc public documentation (runs on the Linux lane)");
         return;
      elsif not Wanted (Docs_Lane) or else Unchanged (Docs_Lane, "gnatdoc", Docs_Print) then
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
      declare
         Passed : constant Boolean :=
           Status = 0 and then Bad = 0 and then Ada.Directories.Exists (Root & "/obj/docs/html/index.html");
      begin
         Report (Docs_Lane, Passed);
         Remember ("gnatdoc", Docs_Print, Passed);
      end;
   end Check_GNATdoc;

   --  M0-03: no advertised support without verification; public documentation complete.
   procedure Check_Documentation is
      Missing : Videolib_Checks.Findings;
   begin
      if Wanted ("M0-03 the support matrix claims exactly the verified capabilities") then
         Report_Findings ("M0-03 the support matrix claims exactly the verified capabilities",
                          Videolib_Checks.Unsupported_Claims
                            (Project_Tools.Files.Read_Raw_File (Root & "/docs/FORMAT_SUPPORT.md")));
      end if;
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
      if Wanted ("M0-03 every public declaration has a GNATdoc comment and every package a @summary") then
         Report_Findings ("M0-03 every public declaration has a GNATdoc comment and every package a @summary",
                          Missing);
      end if;
      Check_GNATdoc;
      if Wanted ("M0-03 docs/ERRORS.md lists every status and diagnostic code") then
         Report_Findings ("M0-03 docs/ERRORS.md lists every status and diagnostic code",
                          Videolib_Checks.Unlisted_Codes
                            (Project_Tools.Files.Read_Raw_File (Root & "/docs/ERRORS.md")));
      end if;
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
      if Wanted ("M0-03 the documentation set exists") then
         Report ("M0-03 the documentation set exists", Missing.Is_Empty);
      end if;
   end Check_Documentation;

   --  M0-04: every crate of the resolved closure is reviewed in docs/DEPENDENCIES.md.
   procedure Check_Dependencies is
      Status : aliased Integer := -1;
      Missing : Videolib_Checks.Findings;
   begin
      if not Wanted ("M0-04 every crate of the dependency closure is reviewed") then
         return;
      end if;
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
      if Wanted ("M0-04 every crate of the dependency closure is reviewed") then
         Report_Findings ("M0-04 every crate of the dependency closure is reviewed", Missing);
      end if;
   end Check_Dependencies;

   --  M1-04 and M18-04: mutated inputs never raise and stay within the fuzz limits, with and without decoding
   --  workers; the fuzz lanes run side by side.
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
      if Wanted ("M18-04 every build mode keeps -gnata -gnato -gnatVa and no source suppresses checks") then
         Report_Findings ("M18-04 every build mode keeps -gnata -gnato -gnatVa and no source suppresses checks",
                          Weakened);
      end if;
      Run_Lanes
        ([Lane ("M18-04 serial and parallel decodes agree again (repeated M18-01 run)",
                Exe (Root & "/tests/bin/videolib_tests"), [A ("M18-01")], Stamp => "parallel-tests")],
         Print => Test_Print, Dir => Root & "/tests");
      Run_Lanes
        ([Lane ("M18-04 fuzz with three decoding workers: mutated fixtures never raise", Tool ("fuzz_video"),
                [A ("--iterations"), A ((if Release then "200" else "20")), A ("--workers"), A ("3")],
                Stamp => "fuzz-workers"),
          Lane ("M18-04 VP9 fuzz with three decoding workers: mutated conformance streams never raise",
                Tool ("fuzz_video"),
                [A ("--iterations"), A ((if Release then "200" else "20")), A ("--workers"), A ("3"), A ("--vp9"),
                 A (Root & "/tests/fixtures/external/" & Videolib_Fixtures.External.VP9_Directory)],
                Stamp => "fuzz-vp9-workers"),
          Lane ("M1-04 and M22-04 fuzz smoke: mutated fixtures and audio samples never raise, audio decoded",
                Tool ("fuzz_video"), [A ("--iterations"), A ((if Release then "400" else "40"))], Stamp => "fuzz"),
          Lane ("M15-04 VP9 fuzz: mutated conformance streams never raise", Tool ("fuzz_video"),
                [A ("--iterations"), A ((if Release then "400" else "40")), A ("--vp9"),
                 A (Root & "/tests/fixtures/external/" & Videolib_Fixtures.External.VP9_Directory)],
                Stamp => "fuzz-vp9"),
          Lane ("M29-03 Windows Media fuzz: mutated VC-1, ASF and RCV files never raise", Tool ("fuzz_video"),
                [A ("--iterations"), A ((if Release then "200" else "20")), A ("--windows"),
                 A (Root & "/tests/fixtures/external/" & Videolib_Fixtures.External.Windows_Directory)],
                Stamp => "fuzz-windows"),
          Lane ("M30-03 production format fuzz: mutated ProRes and MXF files never raise", Tool ("fuzz_video"),
                [A ("--iterations"), A ((if Release then "100" else "10")), A ("--production"),
                 A (Root & "/tests/fixtures/external/" & Videolib_Fixtures.External.Studio_Directory)],
                Stamp => "fuzz-production"),
          Lane ("M39-03 fuzz with all views: mutated H.264 streams with views and layers never raise",
                Tool ("fuzz_video"),
                [A ("--iterations"), A ((if Release then "400" else "40")), A ("--layers"),
                 A (Root & "/tests/fixtures/external/" & Videolib_Fixtures.Layers.Directory)],
                Stamp => "fuzz-layers")],
         Print => Fuzz_Print);
   end Check_Optimizations;

   --  M18-03: the benchmark record and the datasets it names.
   procedure Check_Benchmarks is
   begin
      Run_Lanes
        ([Lane ("M18-03 benchmark record: medians of at least five runs per pinned dataset, decode and end-to-end"
                & " separate, every missed target marked", Tool ("benchmark_video"), [A ("--check-record")]),
          Lane ("M18-03 benchmark datasets present match their pinned SHA-256"
                & (if Release then " (all present)" else ""), Tool ("make_benchmark_samples"),
                [A ((if Release then "--require" else "--check"))])]);
   end Check_Benchmarks;

   --  M1-04: the proof scope of docs/SPARK.md proves (absence of run-time errors and the contracts).
   procedure Check_Proof is
   begin
      --  Alone: the proof takes the memory the side-by-side lanes would share.
      Run_Lanes
        ([Lane ("M1-04 SPARK proof of the checked-arithmetic and EBML integer units", Alr,
                [A ("-n"), A ("exec"), A ("--"), A ("gnatprove"), A ("-P"), A ("videolib.gpr"), A ("-j4"),
                 A ("--level=2"), A ("--checks-as-errors=on"), A ("--warnings=error"),
                 A ("-u"), A ("videolib-internal-checked.adb"), A ("-u"), A ("videolib-internal-ebml.adb")],
                Stamp => "proof")],
         Print => Project_Tools.Lanes.Fingerprint (Paths ([A (Root & "/src"), A (Root & "/videolib.gpr")])));
   end Check_Proof;

   procedure Check_Coverage is
   begin
      if Release then
         if Wanted ("M0-01 library line coverage at or above the recorded minimum") then
            Report ("M0-01 library line coverage at or above the recorded minimum",
                    Run ("coverage", Root, Tool ("check_coverage"), [1 .. 0 => <>]));
         end if;
      else
         Ada.Text_IO.Put_Line ("SKIP    library line coverage (runs with --release)");
      end if;
   end Check_Coverage;

begin
   if Root = "" then
      Ada.Text_IO.Put_Line ("check_all: run inside the videolib repository");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   elsif Release and then Project_Tools.Lanes.Filtered then
      Ada.Text_IO.Put_Line ("check_all: a release run checks every lane; leave out --only");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   Check_Toolchain;
   Check_Builds;
   Check_Tooling;
   Check_Documentation;
   Check_Dependencies;
   if Wanted ("M0-03 support check tool agrees") then
      Report ("M0-03 support check tool agrees", Run ("check_support", Root, Tool ("check_support"), [1 .. 0 => <>]));
   end if;
   Check_Proof;
   Check_Optimizations;
   Check_Benchmarks;
   Check_Coverage;
   for Milestone of Open_Milestones loop
      Ada.Text_IO.Put_Line ("PENDING " & To_String (Milestone));
      Pending := Pending + 1;
   end loop;
   Ada.Text_IO.Put_Line ("check_all:" & Failures'Image & " failed," & Pending'Image & " pending"
                         & (if Project_Tools.Lanes.Filtered then ", only the lanes named by --only ran" else ""));
   if Failures > 0 or else (Release and then Pending > 0) then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Check_All;
