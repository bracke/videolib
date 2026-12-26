with Ada.Command_Line;
with Ada.Streams;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Imagelib;
with Imagelib.Encoding;
with Videolib;
with Videolib.Decoders;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Readers;
with Videolib.Rendering;
with Videolib.Tracks;

--  A headless example: decode the first frame of the default video track and render it to straight RGBA,
--  fitted into MAX_SIDE x MAX_SIDE (no enlargement), then write it as PNG through imagelib. Writing the file
--  is the caller's choice: videolib itself never writes files.
--
--     render_frame FILE OUT.png [MAX_SIDE]
--     render_frame --self-test [OUT.png]   render a 4x2 YUV4MPEG2 frame built in memory and check its pixels
procedure Render_Frame is
   use Videolib;
   use Ada.Text_IO;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;

   Reader  : Videolib.Readers.Reader;
   Decoder : Videolib.Decoders.Decoder;
   Status  : Status_Code;
   Packet  : Videolib.Packets.Packet;
   Frame   : Videolib.Frames.Frame;
   Image   : Imagelib.Image;
   Report  : Videolib.Rendering.Render_Report;
   Options : Videolib.Rendering.Render_Options := Videolib.Rendering.Default_Options;
   Self    : Boolean := False;
   Output  : Ada.Strings.Unbounded.Unbounded_String;

   --  A 4x2 4:2:0 full-range frame: luma 0 on the left half, 255 on the right; neutral chroma.
   function Self_Test_Stream return Byte_Array is
      Header : constant String :=
        "YUV4MPEG2 W4 H2 F25:1 Ip A1:1 C420jpeg XCOLORRANGE=FULL" & ASCII.LF & "FRAME" & ASCII.LF;
      Result : Byte_Array (1 .. Header'Length + 12);
   begin
      for I in Header'Range loop
         Result (Byte_Offset (I - Header'First + 1)) := Character'Pos (Header (I));
      end loop;
      Result (Header'Length + 1 .. Header'Length + 8) := [0, 0, 255, 255, 0, 0, 255, 255];
      Result (Header'Length + 9 .. Result'Last) := [128, 128, 128, 128];
      return Result;
   end Self_Test_Stream;

   procedure Fail (Text : String) is
   begin
      Put_Line ("render_frame: " & Text & " (" & Status_Image (Status) & ")");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end Fail;

   procedure Write_PNG (Path : String) is
      package IO renames Ada.Streams.Stream_IO;
      File : IO.File_Type;
   begin
      IO.Create (File, IO.Out_File, Path);
      IO.Write (File, Imagelib.Encoding.To_PNG (Image));
      IO.Close (File);
      Put_Line ("wrote " & Path);
   end Write_PNG;
begin
   if Ada.Command_Line.Argument_Count = 0 then
      Put_Line ("usage: render_frame FILE OUT.png [MAX_SIDE] | render_frame --self-test [OUT.png]");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   Self := Ada.Command_Line.Argument (1) = "--self-test";
   if Self then
      Videolib.Readers.Open_Memory (Reader, Self_Test_Stream, Videolib.Readers.Default_Options,
                                    Videolib.Limits.Default_Limits, Status);
      if Ada.Command_Line.Argument_Count >= 2 then
         Output := Ada.Strings.Unbounded.To_Unbounded_String (Ada.Command_Line.Argument (2));
      end if;
   else
      if Ada.Command_Line.Argument_Count < 2 then
         Put_Line ("usage: render_frame FILE OUT.png [MAX_SIDE]");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
      Output := Ada.Strings.Unbounded.To_Unbounded_String (Ada.Command_Line.Argument (2));
      Options.Mode := Videolib.Rendering.Fit_Within;
      Options.Width := (if Ada.Command_Line.Argument_Count >= 3 then Natural'Value (Ada.Command_Line.Argument (3))
                        else 256);
      Options.Height := Options.Width;
      Videolib.Readers.Open_File (Reader, Ada.Command_Line.Argument (1), Videolib.Readers.Default_Options,
                                  Videolib.Limits.Default_Limits, Status);
   end if;
   if Status /= Ok then
      Fail ("open");
      return;
   end if;
   declare
      Found : Boolean;
      Track : constant Videolib.Tracks.Track_Info :=
        Videolib.Metadata.Find_Track (Videolib.Readers.Inspect (Reader), Videolib.Readers.Selected_Video (Reader),
                                      Found);
   begin
      if not Found then
         Status := Unsupported_Codec;
         Fail ("no decodable video track");
         return;
      end if;
      --  One worker: a single frame is wanted, as soon as its packet is decoded.
      Videolib.Decoders.Configure (Decoder, Track, Videolib.Readers.Inspect (Reader).Container,
                                   Videolib.Limits.Default_Limits, Status, Workers => 1);
   end;
   loop
      exit when Status /= Ok;
      Videolib.Readers.Next_Packet (Reader, Packet, Status);
      exit when Status /= Ok;
      Videolib.Decoders.Submit (Decoder, Packet, Status);
      exit when Status /= Ok;
      Videolib.Decoders.Receive (Decoder, Frame, Status);
      exit when Status /= Need_Input;
      Status := Ok;
   end loop;
   if Status /= Ok then
      Fail ("no frame decoded");
      return;
   end if;
   Videolib.Rendering.Render (Frame, Image, Report, Status, Options);
   if Status /= Ok then
      Fail ("render");
      return;
   end if;
   Put_Line ("rendered" & Image.Width'Image & " x" & Image.Height'Image & " straight RGBA");
   if Self then
      declare
         Left  : constant Natural := Natural (Image.Pixels.Element (0));
         Right : constant Natural := Natural (Image.Pixels.Element (4 * 3));
      begin
         if Image.Width /= 4 or else Image.Height /= 2 or else Left /= 0 or else Right /= 255
           or else Image.Pixels.Element (3) /= 255
         then
            Status := Malformed;
            Fail ("self-test pixels differ");
            return;
         end if;
         Put_Line ("self-test: black left, white right, opaque");
      end;
   end if;
   if Ada.Strings.Unbounded.Length (Output) > 0 then
      Write_PNG (Ada.Strings.Unbounded.To_String (Output));
   end if;
end Render_Frame;
