with Ada.Command_Line;
with Ada.Strings.Fixed;
with Ada.Text_IO;
with Project_Tools.Files;
with Videolib_Checks;
with Videolib_Tool_Support;

--  Support truth: the support block of docs/FORMAT_SUPPORT.md, between the markers "<!-- support:begin -->"
--  and "<!-- support:end -->", must be exactly what Videolib.Capabilities reports, so the documentation
--  cannot claim more (or less) than the library advertises.
--
--     alr --chdir=tools exec -- ./bin/check_support            compare
--     alr --chdir=tools exec -- ./bin/check_support --write    rewrite the block from the library
procedure Check_Support is
   Path       : constant String := Videolib_Tool_Support.Root & "/docs/FORMAT_SUPPORT.md";
   Begin_Mark : constant String := "<!-- support:begin -->";
   End_Mark   : constant String := "<!-- support:end -->";
begin
   if not Project_Tools.Files.File_Exists (Path) then
      Ada.Text_IO.Put_Line ("check_support: missing " & Path);
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   declare
      Text   : constant String := Project_Tools.Files.Read_Raw_File (Path);
      First  : constant Natural := Ada.Strings.Fixed.Index (Text, Begin_Mark);
      Last   : constant Natural := Ada.Strings.Fixed.Index (Text, End_Mark);
   begin
      if Ada.Command_Line.Argument_Count = 1 and then Ada.Command_Line.Argument (1) = "--write"
        and then First > 0 and then Last > First
      then
         Project_Tools.Files.Write_Raw_File
           (Path, Text (Text'First .. First - 1) & Videolib_Checks.Support_Table
                  & Text (Last + End_Mark'Length .. Text'Last));
         Ada.Text_IO.Put_Line ("check_support: rewrote the support block of " & Path);
         return;
      end if;
      declare
         Claims : constant Videolib_Checks.Findings := Videolib_Checks.Unsupported_Claims (Text);
      begin
         for Claim of Claims loop
            Ada.Text_IO.Put_Line ("  " & Claim);
         end loop;
         if Claims.Is_Empty then
            Ada.Text_IO.Put_Line ("check_support: the documentation matches the capability table");
         else
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   end;
end Check_Support;
