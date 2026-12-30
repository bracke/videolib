with Ada.Command_Line;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Text_IO;
with GNAT.MD5;
with GNAT.SHA256;
with Project_Tools.Processes;
with Videolib.Decoders;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Readers;
with Videolib_Fixtures.Coded;
with Videolib_Tool_Support;

--  The files of Videolib_Fixtures.Coded (the offline oracle of owner decision 2026-12-25, docs/TESTING.md).
--  With the path of an FFmpeg that writes MPEG-4's reversible codes, or "none" to leave those files out, this writes
--  the source of each case as raw video, has FFmpeg encode it into tests/fixtures/coded/, decodes the file with
--  videolib and with FFmpeg, compares the pictures as the case demands, and prints the file's SHA-256, the MD5 of
--  videolib's pictures and the largest difference, for the case table. Names after the path choose cases.
--  With --check it only verifies the committed files against their digests. It is run by hand when the cases change,
--  never by the tests; check_all runs only --check.
procedure Make_Coded_Samples is
   use type Ada.Streams.Stream_Element_Offset;
   use type Videolib.Byte_Count;
   use type Videolib.Status_Code;
   package Processes renames Project_Tools.Processes;
   package Coded renames Videolib_Fixtures.Coded;
   use type Coded.Group;
   use type Coded.Maker;
   subtype Bytes is Ada.Streams.Stream_Element_Array;
   subtype Offset is Ada.Streams.Stream_Element_Offset;

   Target    : constant String := Videolib_Tool_Support.Root & "/" & Coded.Directory;
   First     : constant String :=
     (if Ada.Command_Line.Argument_Count > 0 then Ada.Command_Line.Argument (1) else "");
   Check     : constant Boolean := First = "--check";
   Work      : constant String := Videolib_Tool_Support.Root & "/obj/coded_samples";
   Failures  : Natural := 0;

   procedure Fail (Message : String) is
   begin
      Ada.Text_IO.Put_Line ("make_coded_samples: " & Message);
      Failures := Failures + 1;
   end Fail;

   function Read_File (Path : String) return Bytes is
      File   : Ada.Streams.Stream_IO.File_Type;
      Result : Bytes (1 .. Offset (Ada.Directories.Size (Path)));
      Last   : Offset;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Path);
      Ada.Streams.Stream_IO.Read (File, Result, Last);
      Ada.Streams.Stream_IO.Close (File);
      return Result (1 .. Last);
   end Read_File;

   function Image (N : Natural) return String is (Videolib_Tool_Support.Image (Long_Long_Integer (N)));

   procedure Run (Label, Command, Options : String) is
      Args : Processes.Argument_Vectors.Vector;
      From : Positive := Options'First;
   begin
      for I in Options'Range loop
         if Options (I) = ' ' or else I = Options'Last then
            declare
               Word : constant String := Options (From .. (if Options (I) = ' ' then I - 1 else I));
            begin
               if Word /= "" then
                  Args.Append (Processes.Argument (Word));
               end if;
            end;
            From := I + 1;
         end if;
      end loop;
      if Processes.Run_Status (Label, Work, Command, Args, Quiet => True) /= 0 then
         Fail ("could not " & Label);
      end if;
   end Run;

   --  The bytes of a picture.
   function Picture_Size (Item : Coded.Case_Info) return Offset is
     ((if Item.Kind = Coded.Full_Studio
       then 2 * Offset (Item.Width * Item.Height) * (if Coded.Has_Alpha (Item) then 4 else 3)
       else (if Item.Kind in Coded.Deep_Group then 2 else 1)
      * Offset (Item.Width * Item.Height + 2 * ((Item.Width + 1) / 2)
              * (if Item.Tall_Chroma then Item.Height else (Item.Height + 1) / 2))));

   --  The format of the source, or that of FFmpeg's pictures.
   function Format (Item : Coded.Case_Info; Decoded : Boolean := False) return String is
     (if Item.Kind = Coded.Full_Studio then
        (if Coded.Has_Alpha (Item) then "yuva444p" else "yuv444p") & (if Decoded then "12le" else "10le")
      else (if Item.Tall_Chroma then "yuv422p" else "yuv420p")
           & (if Item.Kind in Coded.Deep_Group then "10le" else ""));

   --  Decode a file with videolib. Last is the end of its pictures in Result.
   procedure Decode (Path : String; Result : out Bytes; Last : out Offset) is
      Reader  : Videolib.Readers.Reader;
      Decoder : Videolib.Decoders.Decoder;
      Packet  : Videolib.Packets.Packet;
      Status  : Videolib.Status_Code;

      procedure Take is
         Frame : Videolib.Frames.Frame;
         S     : Videolib.Status_Code;

         procedure Add (Data : Bytes; Layout : Videolib.Pixel_Formats.Plane_Layout) is
         begin
            for Row in 0 .. Layout.Height - 1 loop
               declare
                  From  : constant Offset :=
                    Data'First + Offset (Videolib.Byte_Count (Row) * Layout.Stride);
                  Count : constant Offset := Offset (Layout.Row_Bytes);
               begin
                  if Last + Count > Result'Last then
                     Fail ("too many pictures in " & Path);
                     return;
                  end if;
                  Result (Last + 1 .. Last + Count) := Data (From .. From + Count - 1);
                  Last := Last + Count;
               end;
            end loop;
         end Add;
      begin
         loop
            Videolib.Decoders.Receive (Decoder, Frame, S);
            exit when S /= Videolib.Ok;
            for P in 1 .. Videolib.Pixel_Formats.Plane_Count (Videolib.Frames.Info (Frame).Layout.Format) loop
               Videolib.Frames.Read_Plane (Frame, P, Add'Access);
            end loop;
         end loop;
      end Take;
   begin
      Result := [others => 0];
      Last := Result'First - 1;
      Videolib.Readers.Open_File
        (Reader, Path, Videolib.Readers.Default_Options, Videolib.Limits.Default_Limits, Status);
      if Status = Videolib.Ok then
         Videolib.Decoders.Configure
           (Decoder, Videolib.Readers.Inspect (Reader).Tracks.First_Element, Videolib.Readers.Container (Reader),
            Videolib.Limits.Default_Limits, Status);
      end if;
      while Status = Videolib.Ok loop
         Videolib.Readers.Next_Packet (Reader, Packet, Status);
         exit when Status /= Videolib.Ok;
         Videolib.Decoders.Submit (Decoder, Packet, Status);
         Take;
      end loop;
      if Status = Videolib.End_Of_Stream then
         Videolib.Decoders.Drain (Decoder, Status);
         Take;
      end if;
      if Status /= Videolib.Ok then
         Fail (Path & ": " & Status'Image);
      end if;
   end Decode;

   function Error (Left, Right : Bytes) return Long_Long_Integer is
      Sum : Long_Long_Integer := 0;
   begin
      for I in 0 .. Left'Length - 1 loop
         Sum := Sum + (Long_Long_Integer (Left (Left'First + Offset (I)))
                       - Long_Long_Integer (Right (Right'First + Offset (I)))) ** 2;
      end loop;
      return Sum;
   end Error;

   --  The largest difference of pictures whose samples have 16 bits, in steps of FFmpeg's.
   function Deep_Difference (Item : Coded.Case_Info; Mine, Theirs : Bytes) return Natural is
      --  Pictures with 16 bits of transparency have 16 bits everywhere; FFmpeg's have 12.
      Deeper  : constant Positive :=
        (if Ada.Strings.Fixed.Index (Item.Options.all, "alpha_bits 16") > 0 then 16 else 1);
      Samples : constant Offset := Offset (Item.Width * Item.Height);
      Result  : Natural := 0;

      function Word (Data : Bytes; I : Offset) return Natural is
        (Natural (Data (Data'First + 2 * I)) + 256 * Natural (Data (Data'First + 2 * I + 1)));
   begin
      for I in 0 .. Offset (Theirs'Length) / 2 - 1 loop
         declare
            Alpha : constant Boolean := Coded.Has_Alpha (Item) and then I mod (4 * Samples) >= 3 * Samples;
            Value : constant Long_Float :=
              Long_Float (Word (Mine, I))
              * (if Deeper = 1 then 1.0 elsif Alpha then 4_095.0 / 65_535.0 else 1.0 / 16.0);
         begin
            Result := Natural'Max (Result, abs (Natural (Long_Float'Rounding (Value)) - Word (Theirs, I)));
         end;
      end loop;
      return Result;
   end Deep_Difference;

   procedure Make (Item : Coded.Case_Info) is
      Source : constant Bytes := Coded.Raw_Frames (Item);
      Path   : constant String := Target & "/" & Item.Name.all;
      Size   : constant Offset := Picture_Size (Item) * Offset (Item.Frames);
      Mine   : Bytes (1 .. Size);
      One    : constant Offset := Picture_Size (Item);
      Last   : Offset;
      Shared : Offset;
      Peak   : Natural := 0;
   begin
      Videolib_Tool_Support.Write_Bytes (Work & "/source.yuv", Source);
      Run ("encode " & Item.Name.all,
           (if Item.By = Coded.FFmpeg_Reversible then First else Processes.Locate_Command ("ffmpeg")),
           "-hide_banner -loglevel error -y -f rawvideo -pix_fmt " & Format (Item) & " -s " & Image (Item.Width) & "x"
           & Image (Item.Height) & " -r 25 -i source.yuv -threads 1 " & Item.Options.all
           & " -flags:v +bitexact -fflags +bitexact " & Path);
      Run ("decode " & Item.Name.all, Processes.Locate_Command ("ffmpeg"),
           "-hide_banner -loglevel error -y -flags:v +bitexact -idct simple -i " & Path
           & " -fps_mode passthrough -pix_fmt " & Format (Item, Decoded => True) & " -f rawvideo decoded.yuv");
      Decode (Path, Mine, Last);
      declare
         Theirs : constant Bytes := Read_File (Work & "/decoded.yuv");
      begin
         --  FFmpeg loses the B picture of a last packet that holds two pictures, the one before the last.
         if Last /= Size or else Offset (Theirs'Length) not in Size - One | Size then
            Fail (Item.Name.all & ":" & Offset'Image (Last / One) & " pictures, FFmpeg has"
                  & Offset'Image (Theirs'Length / One));
            return;
         end if;
         Shared := (if Theirs'Length = Size then Size else Size - 2 * One);
         if Item.Kind in Coded.Deep_Studio | Coded.Full_Studio then
            Peak := Deep_Difference (Item, Mine, Theirs);
         else
            for I in Theirs'Range loop
               Peak := Natural'Max
                 (Peak, abs (Integer (Mine (if I <= Shared then I else I + One)) - Integer (Theirs (I))));
            end loop;
         end if;
         if Shared < Size
           and then Error (Mine (Shared + 1 .. Shared + One), Source (Shared + 1 .. Shared + One))
                    > 2 * Error (Mine (1 .. One), Source (1 .. One)) + Long_Long_Integer (One) * 8
         then
            Fail (Item.Name.all & ": the picture that FFmpeg lost is far from the source");
         end if;
         if Item.By = Coded.Source_Closer then
            if Error (Mine, Source) > Error (Theirs, Source) then
               Fail (Item.Name.all & ": FFmpeg's pictures are nearer to the source");
            end if;
         elsif Peak > Item.Allowed then
            Fail (Item.Name.all & ": a sample differs by" & Peak'Image);
         end if;
         Ada.Text_IO.Put_Line ("  pictures " & GNAT.MD5.Digest (Mine) & " difference" & Peak'Image
                               & (if GNAT.MD5.Digest (Mine) = Item.Pictures.all then ""
                                  else "  (differs from the case table)"));
      end;
   end Make;

   --  Whether a case is to be made.
   function Chosen (Item : Coded.Case_Info) return Boolean is
     ((Item.By /= Coded.FFmpeg_Reversible or else First /= "none")
      and then (Ada.Command_Line.Argument_Count = 1
                or else (for some I in 2 .. Ada.Command_Line.Argument_Count =>
                           Ada.Command_Line.Argument (I) = Item.Name.all)));
begin
   if First = "" then
      Ada.Text_IO.Put_Line ("usage: make_coded_samples --check | <ffmpeg with reversible codes> | none [names]");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   if not Check then
      Ada.Directories.Create_Path (Target);
      Ada.Directories.Create_Path (Work);
   end if;
   for Item of Coded.Cases loop
      if not Check and then Chosen (Item) then
         Make (Item);
      end if;
      if not Ada.Directories.Exists (Target & "/" & Item.Name.all) then
         Fail ("missing " & Item.Name.all);
      else
         declare
            Data   : constant Bytes := Read_File (Target & "/" & Item.Name.all);
            Digest : constant String := GNAT.SHA256.Digest (Data);
         begin
            Ada.Text_IO.Put_Line (Item.Name.all & " " & Image (Data'Length) & " " & Digest
                                  & (if Digest = Item.Digest.all then "" else "  (differs from the case table)"));
            if Check and then Digest /= Item.Digest.all then
               Failures := Failures + 1;
            end if;
         end;
      end if;
   end loop;
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Make_Coded_Samples;
