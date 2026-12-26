with Ada.Command_Line;
with Ada.Text_IO;
with AUnit;
with AUnit.Options;
with AUnit.Reporter.Text;
with AUnit.Run;
with Videolib.Testing.Name_Filters;
with Videolib.Testing.Suite;

--  AUnit's plain runner reports success however many assertions failed; the outcome is carried in the exit
--  status here so alr test fails with it.
--
--  Arguments select test routines: a routine runs when its name ("case : routine", as the report prints it)
--  contains one of them, ignoring case, for example `videolib_tests M3-02 M1-`. With no arguments the whole
--  suite runs. Arguments that select nothing are a failure, so that a mistyped name cannot pass.
--  `videolib_tests --part K/N` runs the K-th of N parts, for processes that share the suite between them.
procedure Videolib_Tests is
   use type AUnit.Status;

   function Run is new AUnit.Run.Test_Runner_With_Status (Videolib.Testing.Suite.All_Tests);
   Reporter : AUnit.Reporter.Text.Text_Reporter;
   Filter   : aliased Videolib.Testing.Name_Filters.Substring_Filter :=
     Videolib.Testing.Name_Filters.From_Command_Line;
   Options  : constant AUnit.Options.AUnit_Options :=
     (AUnit.Options.Default_Options with delta Filter => Filter'Unchecked_Access);
begin
   if Run (Reporter, Options) /= AUnit.Success then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   elsif not Videolib.Testing.Name_Filters.Selected_Any then
      Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, "videolib_tests: no test routine matches the arguments");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Videolib_Tests;
