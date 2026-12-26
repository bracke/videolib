with AUnit.Test_Filters;
with AUnit.Tests;

--  Selects test routines whose "case : routine" name contains one of the command-line arguments. With
--  "--part K/N" before them, only the K-th of N parts of the suite is considered. A routine's part follows from
--  its name alone, so N processes that run the parts 1/N to N/N run every routine exactly once.
package Videolib.Testing.Name_Filters is

   type Pattern_Access is access constant String;

   type Pattern_List is array (Positive range <>) of Pattern_Access;

   type Substring_Filter (Count : Natural) is new AUnit.Test_Filters.Test_Filter with record
      Patterns : Pattern_List (1 .. Count);
   end record;

   overriding function Is_Active (Filter : Substring_Filter; T : AUnit.Tests.Test'Class) return Boolean;

   function From_Command_Line return Substring_Filter;

   --  Whether any routine was selected, or a part of the suite was asked for, which may be empty.
   function Selected_Any return Boolean;

end Videolib.Testing.Name_Filters;
