with Ada.Containers.Indefinite_Vectors;

--  @summary
--  The text checks of the quality gate, as pure functions over file contents.
--  @description
--  Each check returns the offending items, so check_all can report them and its self-test can feed
--  mutated inputs and require that every mutation is rejected (acceptance M0-02).
package Videolib_Checks is

   package String_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, String);
   subtype Findings is String_Vectors.Vector;

   --  Whether a file name has an extension of foreign source or scripts (Python, shell, C, C++, ...).
   function Is_Foreign_Source (Name : String) return Boolean;

   --  The files below Root (skipping build output, tool caches and the fetched corpora under
   --  tests/fixtures/external) that are foreign source or scripts.
   function Foreign_Sources (Root : String) return Findings;

   --  The acceptance IDs ("- M3-02:" lines of the plan) of the milestones Milestones (for example "M1 M2")
   --  that do not occur in Evidence.
   function Missing_Acceptance_IDs (Plan : String; Milestones : String; Evidence : String) return Findings;

   --  The support block the documentation must contain, generated from Videolib.Capabilities.
   function Support_Table return String;

   --  The difference between the documented support block of Doc and Support_Table: empty when equal.
   function Unsupported_Claims (Doc : String) return Findings;

   --  The fixture rows of a manifest without a licence column.
   function Unlicensed_Fixtures (Manifest : String) return Findings;

   --  Public declarations of a specification without a preceding comment, and a missing @summary.
   function Undocumented (Spec : String; Name : String) return Findings;

   --  The status and diagnostic code images that ERRORS.md (Doc) does not list as `image`.
   function Unlisted_Codes (Doc : String) return Findings;

   --  What weakens the run-time checks in the library project (Project, the text of videolib.gpr): a build mode
   --  whose switches do not start from Common_Switches, Common_Switches without -gnata, -gnato or -gnatVa, or
   --  a switch that suppresses checks (-gnatp, -gnato0, -gnatVn).
   function Weakened_Project (Project : String) return Findings;

   --  What weakens the run-time checks in one source (Text, file Name): pragma Suppress or an
   --  Assertion_Policy that ignores assertions.
   function Weakened_Source (Text : String; Name : String) return Findings;

   --  Run every check against mutated inputs; the findings are the mutations a check failed to reject.
   function Self_Test return Findings;

end Videolib_Checks;
