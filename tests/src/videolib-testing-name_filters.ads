with AUnit.Test_Filters;
with AUnit.Tests;

--  Selects test routines whose "case : routine" name contains one of the command-line arguments.
package Videolib.Testing.Name_Filters is

   type Pattern_Access is access constant String;

   type Pattern_List is array (Positive range <>) of Pattern_Access;

   type Substring_Filter (Count : Natural) is new AUnit.Test_Filters.Test_Filter with record
      Patterns : Pattern_List (1 .. Count);
   end record;

   overriding function Is_Active (Filter : Substring_Filter; T : AUnit.Tests.Test'Class) return Boolean;

   function From_Command_Line return Substring_Filter;

   --  Whether any routine was selected.
   function Selected_Any return Boolean;

end Videolib.Testing.Name_Filters;
