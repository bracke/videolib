with Ada.Command_Line;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Text_IO;
with Project_Tools.Processes;
with Videolib;
with Videolib.Frames;
with Videolib.Pixel_Formats;
with Videolib.Rendering;
with Videolib_Fixtures.Encoded;
with Videolib_Fixtures.FFV1;
with Videolib_Tool_Support;

--  Has FFmpeg decode what the encoders of videolib make of the pictures of Videolib_Fixtures.Encoded (M36-01, M36-02),
--  and of the scene in H.264, VP8 and VP9 (M37-01), which must give the same samples as in videolib.
--  FFV1 and raw video must give the source, GIF the same pixels as in videolib, Motion JPEG samples that differ by 2 at
--  most, which is what two inverse transforms may differ by. Prints the digests for the table of that package. Run by
--  hand when the encoders change; neither the tests nor check_all need FFmpeg.
procedure Confirm_Encoders is
   use Videolib;
   use type Byte;
   use type Byte_Offset;
   package Encoded renames Videolib_Fixtures.Encoded;
   package FFV1 renames Videolib_Fixtures.FFV1;
   package Processes renames Project_Tools.Processes;
   use type Videolib.Pixel_Formats.Plane_Number;
   use type FFV1.Layout;
   use type Encoded.Way;

   Tests    : constant String := Videolib_Tool_Support.Root & "/tests/";
   Folder   : constant String := Tests & "obj/confirm_encoders";
   Failures : Natural := 0;
   Checked  : Natural := 0;
   Left_Out : Natural := 0;

   package Byte_Vectors is new Ada.Containers.Vectors (Natural, Byte);

   procedure Fail (Message : String) is
   begin
      Ada.Text_IO.Put_Line ("confirm_encoders: " & Message);
      Failures := Failures + 1;
   end Fail;

   --  What FFmpeg decodes, in one of its pixel formats.
   function By_FFmpeg (Path, Format : String) return Byte_Array is
      Args : Processes.Argument_Vectors.Vector;
      Raw  : constant String := Folder & "/decoded.raw";

      procedure Add (Value : String) is
      begin
         Args.Append (Processes.Argument (Value));
      end Add;
   begin
      Add ("-nostdin"); Add ("-loglevel"); Add ("error"); Add ("-xerror"); Add ("-y"); Add ("-i"); Add (Path);
      Add ("-fps_mode"); Add ("passthrough"); Add ("-f"); Add ("rawvideo"); Add ("-pix_fmt"); Add (Format); Add (Raw);
      if Processes.Run_Status ("decode " & Path, Folder, Processes.Locate_Command ("ffmpeg"), Args) /= 0 then
         Fail ("FFmpeg refuses " & Path);
         return [1 .. 0 => 0];
      end if;
      return Encoded.Contents (Raw);
   end By_FFmpeg;

   --  Compare; of every Group-th byte nothing is asked (0: of all something).
   procedure Compare (Name : String; Got, Want : Byte_Array; Most : Natural := 0; Group : Byte_Offset := 0) is
      Worst : Natural := 0;
   begin
      Checked := Checked + 1;
      if Got'Length /= Want'Length or else Want'Length = 0 then
         Fail (Name & ": FFmpeg gives" & Got'Length'Image & " bytes, not" & Want'Length'Image);
         return;
      end if;
      for K in 0 .. Byte_Offset (Want'Length) - 1 loop
         if Group = 0 or else K mod Group /= Group - 1 then
            Worst := Natural'Max (Worst, abs (Integer (Got (Got'First + K)) - Integer (Want (Want'First + K))));
         end if;
      end loop;
      if Worst > Most then
         Fail (Name & ": samples differ by up to" & Worst'Image);
      end if;
   end Compare;

   --  What videolib decodes: planes of 8 bits, or RGBA.
   function By_Videolib (Path : String; As_RGBA : Boolean) return Byte_Array is
      All_Bytes : Byte_Vectors.Vector;
      Status    : Status_Code;

      procedure Each (Picture : Videolib.Frames.Frame) is
         I : constant Videolib.Frames.Frame_Info := Picture.Info;
      begin
         if As_RGBA then
            declare
               Pixels : Byte_Array (1 .. 4 * Byte_Offset (I.Visible_Width * I.Visible_Height)) := [others => 0];
               Report : Videolib.Rendering.Render_Report;
               Now    : Status_Code;
            begin
               Videolib.Rendering.Render_To (Picture, Pixels, 4 * Byte_Count (I.Visible_Width), Report, Now);
               if Now /= Ok then
                  Fail (Path & ": rendering " & Now'Image);
               end if;
               for B of Pixels loop
                  All_Bytes.Append (B);
               end loop;
            end;
         else
            for P in 1 .. Videolib.Pixel_Formats.Plane_Count (I.Layout.Format) loop
               for Y in 0 .. (if P = 1 then I.Visible_Height else (I.Visible_Height + 1) / 2) - 1 loop
                  for X in 0 .. (if P = 1 then I.Visible_Width else (I.Visible_Width + 1) / 2) - 1 loop
                     All_Bytes.Append (Byte (Videolib.Frames.Sample (Picture, P, X, Y)));
                  end loop;
               end loop;
            end loop;
         end if;
      end Each;
   begin
      Encoded.Decode (Encoded.Contents (Path), Each'Access, Status);
      if Status /= Ok then
         Fail (Path & ": videolib says " & Status'Image);
      end if;
      return Result : Byte_Array (1 .. Byte_Offset (All_Bytes.Length)) do
         for K in Result'Range loop
            Result (K) := All_Bytes (Natural (K) - 1);
         end loop;
      end return;
   end By_Videolib;

   --  The samples of the scene without the lines of text of Y4M.
   function Scene_Samples (Scene : Byte_Array) return Byte_Array is
      Size   : constant Byte_Offset := Encoded.Scene_Width * Encoded.Scene_Height * 3 / 2;
      From   : Byte_Offset := Scene'First;
      Result : Byte_Array (1 .. Encoded.Scene_Frames * Size);
   begin
      while Scene (From) /= 10 loop
         From := From + 1;
      end loop;
      for K in 0 .. Byte_Offset (Encoded.Scene_Frames) - 1 loop
         From := From + 1;
         while Scene (From) /= 10 loop
            From := From + 1;
         end loop;
         Result (K * Size + 1 .. (K + 1) * Size) := Scene (From + 1 .. From + Size);
         From := From + Size;
      end loop;
      return Result;
   end Scene_Samples;

   Cases    : constant FFV1.Case_List := FFV1.Cases;
   Digest   : String (1 .. 32);
   Pictures : Natural;
   Stored   : Boolean;
   Status   : Status_Code;
begin
   Ada.Directories.Create_Path (Folder);
   for Number of Encoded.Layout_Cases loop
      declare
         Item : FFV1.Case_Info renames Cases (Number);
         All_Digests : String (1 .. 32 * 4);
      begin
         for Kind in Encoded.Way loop
            declare
               Path : constant String := Folder & "/" & Kind'Image & "_" & Item.Name.all;
            begin
               Encoded.Encode
                 (Encoded.Contents (Tests & "fixtures/ffv1/" & Item.Name.all), Encoded.Settings_Of (Kind), Matroska,
                  Path, Digest, Pictures, Stored, Status);
               All_Digests (32 * Encoded.Way'Pos (Kind) + 1 .. 32 * Encoded.Way'Pos (Kind) + 32) := Digest;
               if Status /= Ok or else Pictures /= Item.Frames then
                  Fail (Path & ": " & Status'Image & Pictures'Image);
               elsif Stored then
                  Compare
                    (Path, By_FFmpeg (Path, FFV1.Pixel_Format_Name (Item.Kind)), FFV1.Raw_Frames (Item),
                     Group => (if Item.Kind = FFV1.RGB then 4 else 0));
               elsif Kind = Encoded.Raw then
                  Left_Out := Left_Out + 1;
               else
                  Fail (Path & ": Matroska does not take it");
               end if;
            end;
         end loop;
         Ada.Text_IO.Put_Line ("digest " & Item.Name.all & " " & Encoded.Together (All_Digests));
      end;
   end loop;

   declare
      Scene   : constant Byte_Array := Encoded.Scene;
      Samples : constant Byte_Array := Scene_Samples (Scene);
   begin
      for Item of Encoded.Scene_Cases loop
         declare
            Path : constant String := Folder & "/" & Item.Name.all;
         begin
            Encoded.Encode (Scene, Item.Settings, Item.Container, Path, Digest, Pictures, Stored, Status);
            if Status /= Ok or else not Stored or else Pictures /= Encoded.Scene_Frames then
               Fail (Path & ": " & Status'Image & Pictures'Image);
            else
               case Item.Settings.Codec is
                  when MJPEG         =>
                     Compare (Path, By_FFmpeg (Path, "yuvj420p"), By_Videolib (Path, As_RGBA => False), Most => 2);
                  when GIF_Animation =>
                     Compare (Path, By_FFmpeg (Path, "rgba"), By_Videolib (Path, As_RGBA => True));
                  when others        => Compare (Path, By_FFmpeg (Path, "yuv420p"), Samples);
               end case;
            end if;
            Ada.Text_IO.Put_Line ("digest " & Item.Name.all & " " & Digest);
         end;
      end loop;
   end;
   for Item of Encoded.Lossy_Cases loop
      declare
         Path : constant String := Folder & "/" & Item.Name.all;
      begin
         Encoded.Encode (Encoded.Scene, Item.Settings, Item.Container, Path, Digest, Pictures, Stored, Status);
         if Status /= Ok or else not Stored or else Pictures /= Encoded.Scene_Frames then
            Fail (Path & ": " & Status'Image & Pictures'Image);
         else
            Compare (Path, By_FFmpeg (Path, "yuv420p"), By_Videolib (Path, As_RGBA => False));
         end if;
      end;
   end loop;
   Ada.Text_IO.Put_Line
     ("confirm_encoders:" & Checked'Image & " files compared with FFmpeg," & Left_Out'Image
      & " raw layouts that Matroska has no name for," & Failures'Image & " failures");
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Confirm_Encoders;
