with Ada.Strings.Fixed;
with Ada.Text_IO;

package body Videolib_Machine_Load is

   --  The number in field Index, from 1, of a text with blanks between its fields; -1 when there is none.
   function Field (Text : String; Index : Positive) return Long_Long_Integer is
      From : Positive := Text'First;
      Stop : Natural;
      Left : Natural := Index;
   begin
      loop
         while From <= Text'Last and then Text (From) = ' ' loop
            From := From + 1;
         end loop;
         if From > Text'Last then
            return -1;
         end if;
         Stop := From;
         while Stop < Text'Last and then Text (Stop + 1) /= ' ' loop
            Stop := Stop + 1;
         end loop;
         Left := Left - 1;
         if Left = 0 then
            return
              (if Stop - From < 18 and then (for all C of Text (From .. Stop) => C in '0' .. '9')
               then Long_Long_Integer'Value (Text (From .. Stop)) else -1);
         end if;
         From := Stop + 1;
      end loop;
   end Field;

   function Parse (Machine, Program : String) return Snapshot is
      Result : Snapshot;
      --  The name of the program may hold blanks and brackets; it ends at the last bracket.
      Name_End : constant Natural := Ada.Strings.Fixed.Index (Program, ")", Ada.Strings.Backward);
      Value    : Long_Long_Integer;
   begin
      if Ada.Strings.Fixed.Head (Machine, 4) /= "cpu " or else Name_End = 0 then
         return (others => <>);
      end if;
      --  user, nice, system, idle, iowait, irq, softirq and steal; guests are in user already.
      for K in 1 .. 8 loop
         Value := Field (Machine (Machine'First + 4 .. Machine'Last), K);
         if Value < 0 then
            return (others => <>);
         end if;
         Result.Total := Result.Total + Value;
         if K not in 4 | 5 then
            Result.Busy := Result.Busy + Value;
         end if;
      end loop;
      --  utime and stime, fields 14 and 15 of the line, count every task of the program.
      for K in 12 .. 13 loop
         Value := Field (Program (Name_End + 1 .. Program'Last), K);
         if Value < 0 then
            return (others => <>);
         end if;
         Result.Own := Result.Own + Value;
      end loop;
      Result.Known := True;
      return Result;
   end Parse;

   function First_Line (Path : String) return String is
      File : Ada.Text_IO.File_Type;
   begin
      Ada.Text_IO.Open (File, Ada.Text_IO.In_File, Path);
      return Line : constant String := Ada.Text_IO.Get_Line (File) do
         Ada.Text_IO.Close (File);
      end return;
   exception
      when Ada.Text_IO.Name_Error | Ada.Text_IO.Use_Error | Ada.Text_IO.Device_Error | Ada.Text_IO.End_Error =>
         if Ada.Text_IO.Is_Open (File) then
            Ada.Text_IO.Close (File);
         end if;
         return "";
   end First_Line;

   function Now return Snapshot is (Parse (First_Line ("/proc/stat"), First_Line ("/proc/self/stat")));

   function Used_By_Others (From, To : Snapshot; Processors : Positive) return Long_Float is
      Total : constant Long_Long_Integer := To.Total - From.Total;
      Used  : constant Long_Long_Integer := (To.Busy - From.Busy) - (To.Own - From.Own);
   begin
      if not From.Known or else not To.Known or else Total <= 0 or else Used <= 0 then
         return 0.0;
      end if;
      return Long_Float (Used) / Long_Float (Total) * Long_Float (Processors);
   end Used_By_Others;

end Videolib_Machine_Load;
