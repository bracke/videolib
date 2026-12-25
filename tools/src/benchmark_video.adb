with Ada.Command_Line;
with Ada.Real_Time;
with Ada.Text_IO;
with Videolib;
with Videolib.Limits;
with Videolib_Fixtures.Catalogue;
with Videolib_Tool_Support;

--  Decode every catalogue fixture repeatedly and report frames per second and input megabytes per second.
--  Numbers are for comparing changes on one machine; docs/BENCHMARKS.md records reference runs.
--
--     alr --chdir=tools exec -- ./bin/benchmark_video [--repeat N]
procedure Benchmark_Video is
   use type Ada.Real_Time.Time;
   use type Videolib.Status_Code;
   Repeat : Positive := 20;
   Failed : Boolean := False;
begin
   if Ada.Command_Line.Argument_Count = 2 and then Ada.Command_Line.Argument (1) = "--repeat" then
      Repeat := Positive'Value (Ada.Command_Line.Argument (2));
   end if;
   Ada.Text_IO.Put_Line ("| Fixture | Frames | Seconds | Frames/s | MB/s |");
   Ada.Text_IO.Put_Line ("|---|---|---|---|---|");
   for Fixture in 1 .. Videolib_Fixtures.Catalogue.Count loop
      declare
         Data   : constant Videolib_Fixtures.Byte_Array := Videolib_Fixtures.Catalogue.Build (Fixture);
         Frames : Natural;
         Total  : Natural := 0;
         Status : Videolib.Status_Code;
         Start  : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
         Spent  : Duration;
      begin
         for Run in 1 .. Repeat loop
            Videolib_Tool_Support.Decode_All (Data, Videolib.Limits.Default_Limits, Frames, Status);
            if Status /= Videolib.End_Of_Stream then
               Ada.Text_IO.Put_Line ("decode of " & Videolib_Fixtures.Catalogue.Name (Fixture) & " ended with "
                                     & Videolib.Status_Image (Status));
               Failed := True;
            end if;
            Total := Total + Frames;
         end loop;
         Spent := Ada.Real_Time.To_Duration (Ada.Real_Time.Clock - Start);
         Spent := Duration'Max (Spent, 0.000_001);
         Ada.Text_IO.Put_Line
           ("| " & Videolib_Fixtures.Catalogue.Name (Fixture) & " |" & Total'Image & " |" & Spent'Image & " |"
            & Natural'Image (Natural (Float (Total) / Float (Spent))) & " |"
            & Natural'Image (Natural (Float (Data'Length) * Float (Repeat) / Float (Spent) / 1.0E6)) & " |");
      end;
   end loop;
   if Failed then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Benchmark_Video;
