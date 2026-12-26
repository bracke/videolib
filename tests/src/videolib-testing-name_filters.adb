with Ada.Characters.Handling;
with Ada.Command_Line;
with Ada.Containers;
with Ada.Strings.Fixed;
with Ada.Strings.Hash;
with AUnit.Simple_Test_Cases;

package body Videolib.Testing.Name_Filters is

   use type Ada.Containers.Hash_Type;

   Any_Selected : Boolean := False;

   --  The part of the suite to run: 1 of 1 is all of it.
   Part  : Positive := 1;
   Parts : Positive := 1;

   overriding function Is_Active (Filter : Substring_Filter; T : AUnit.Tests.Test'Class) return Boolean is
      use type AUnit.Message_String;
      use Ada.Characters.Handling;
   begin
      if Filter.Count = 0 and then Parts = 1 then
         Any_Selected := True;
         return True;
      elsif T not in AUnit.Simple_Test_Cases.Test_Case'Class then
         return False;
      end if;
      declare
         Item : AUnit.Simple_Test_Cases.Test_Case'Class renames AUnit.Simple_Test_Cases.Test_Case'Class (T);
         Case_Name : constant AUnit.Message_String := AUnit.Simple_Test_Cases.Name (Item);
         Routine   : constant AUnit.Message_String := AUnit.Simple_Test_Cases.Routine_Name (Item);
         Full      : constant String :=
           To_Lower ((if Case_Name = null then "" else Case_Name.all)
                     & (if Routine = null then "" else " : " & Routine.all));
      begin
         if Natural (Ada.Strings.Hash (Full) mod Ada.Containers.Hash_Type (Parts)) /= Part - 1 then
            return False;
         elsif Filter.Count = 0 then
            Any_Selected := True;
            return True;
         end if;
         for Pattern of Filter.Patterns loop
            if Pattern.all = "" or else Ada.Strings.Fixed.Index (Full, To_Lower (Pattern.all)) > 0 then
               Any_Selected := True;
               return True;
            end if;
         end loop;
         return False;
      end;
   end Is_Active;

   function From_Command_Line return Substring_Filter is
      use Ada.Command_Line;
      Skipped : Natural := 0;
   begin
      if Argument_Count >= 2 and then Argument (1) = "--part" then
         declare
            Text  : constant String := Argument (2);
            Slash : constant Natural := Ada.Strings.Fixed.Index (Text, "/");
         begin
            Part := Positive'Value (Text (Text'First .. Slash - 1));
            Parts := Positive'Value (Text (Slash + 1 .. Text'Last));
            if Part > Parts then
               raise Constraint_Error with "--part K/N needs K <= N";
            end if;
         end;
         Skipped := 2;
      end if;
      return Result : Substring_Filter (Argument_Count - Skipped) do
         for Index in Result.Patterns'Range loop
            Result.Patterns (Index) := new String'(Argument (Index + Skipped));
         end loop;
      end return;
   end From_Command_Line;

   --  A part of the suite may hold no routine.
   function Selected_Any return Boolean is (Any_Selected or else Parts > 1);

end Videolib.Testing.Name_Filters;
