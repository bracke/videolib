with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Videolib;
with Videolib.Copying;
with Videolib.Formats;
with Videolib.Outputs;
with Videolib.Timestamps;

--  Copies, cuts and joins videos without coding them again.
--
--     copy_video TARGET SOURCE [FIRST LAST] [+ SOURCE [FIRST LAST]]...
--
--  The extension of TARGET names the container (mkv, webm, mp4, mov, avi, ts, ivf, y4m). FIRST and LAST are seconds;
--  a piece begins at the last picture at or before FIRST that decoding can start at. With "+", what follows is joined
--  to the end. TARGET appears when it is complete, and one that is there is not replaced.
procedure Copy_Video is
   use Ada.Command_Line;
   use Ada.Text_IO;
   use Videolib;

   Strand  : Videolib.Copying.Strand;
   Strands : Videolib.Copying.Strand_Vectors.Vector;
   Target  : aliased Videolib.Outputs.Output;
   Report  : Videolib.Copying.Copy_Report;
   Status  : Status_Code := Ok;
   Next    : Positive := 2;

   function Seconds (Text : String) return Videolib.Timestamps.Timestamp is
     (Videolib.Timestamps.At_Tick (Tick (Long_Float'Value (Text) * 1.0E9)));

   function Image (Value : Tick) return String is
      Tenths : constant String := Tick'Image (Value / 100_000_000 mod 10);
   begin
      return Tick'Image (Value / 1_000_000_000) & "." & Tenths (Tenths'Last) & " s";
   end Image;
begin
   while Next <= Argument_Count loop
      declare
         Piece : Videolib.Copying.Piece;
      begin
         Piece.Path := Ada.Strings.Unbounded.To_Unbounded_String (Argument (Next));
         Next := Next + 1;
         if Next < Argument_Count and then Argument (Next) /= "+" then
            Piece.First := Seconds (Argument (Next));
            Piece.Last := Seconds (Argument (Next + 1));
            Next := Next + 2;
         end if;
         Strand.Pieces.Append (Piece);
         if Next <= Argument_Count and then Argument (Next) /= "+" then
            Status := Invalid_Argument;
         end if;
         Next := Next + 1;
      end;
   end loop;
   if Strand.Pieces.Is_Empty or else Status /= Ok then
      Put_Line (Standard_Error, "usage: copy_video TARGET SOURCE [FIRST LAST] [+ SOURCE [FIRST LAST]]...");
      Set_Exit_Status (Failure);
      return;
   end if;
   Strands.Append (Strand);
   Videolib.Outputs.Open_File (Target, Argument (1), Status, Replace => False);
   if Status = Ok then
      Videolib.Copying.Copy
        (Strands, Target'Access, Videolib.Formats.Extension_Hint (Ada.Directories.Extension (Argument (1))),
         Report, Status);
   end if;
   for Track of Report.Tracks loop
      Put_Line ("track" & Track.Track'Image & " " & Track.Codec'Image
                & (if Track.Reason = Ok then "" else ": left out, " & Status_Image (Track.Reason)));
   end loop;
   if Status = Ok then
      for Piece of Report.Pieces loop
         Put_Line ("from" & Image (Piece.Start.Value) & " of its file, at" & Image (Piece.Placed.Value));
      end loop;
      Put_Line ("written: " & Argument (1));
   else
      Put_Line (Standard_Error, "failed: " & Status_Image (Status));
      Set_Exit_Status (Failure);
   end if;
exception
   when Constraint_Error =>
      Put_Line (Standard_Error, "FIRST and LAST are seconds, as in 12.5");
      Set_Exit_Status (Failure);
end Copy_Video;
