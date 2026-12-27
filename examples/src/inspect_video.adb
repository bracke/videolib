with Ada.Command_Line;
with Ada.Streams;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Videolib;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Readers;
with Videolib.Timestamps;
with Videolib.Tracks;

--  A headless example: open a video file, print its bounded metadata, then read packets and decode native
--  frames of the default video track, printing one line per frame.
--
--     inspect_video FILE [MAX_FRAMES]
--     inspect_video --self-test        build a small YUV4MPEG2 stream in memory and inspect that
procedure Inspect_Video is
   use Videolib;
   use Ada.Text_IO;
   use type Ada.Streams.Stream_Element_Offset;

   Max_Frames : Natural := 10;
   Reader     : Videolib.Readers.Reader;
   Status     : Status_Code;

   --  A 4x2 4:2:0 stream of three frames whose luma is the frame number times 40.
   function Self_Test_Stream return Byte_Array is
      Header : constant String := "YUV4MPEG2 W4 H2 F25:1 Ip A1:1 C420jpeg" & ASCII.LF;
      Frame  : constant String := "FRAME" & ASCII.LF;
      Result : Byte_Array (1 .. Header'Length + 3 * (Frame'Length + 12));
      Next   : Byte_Offset := 1;
      procedure Put (Text : String) is
      begin
         for C of Text loop
            Result (Next) := Character'Pos (C);
            Next := Next + 1;
         end loop;
      end Put;
   begin
      Put (Header);
      for F in 0 .. 2 loop
         Put (Frame);
         for I in 1 .. 8 loop
            Result (Next) := Byte (F * 40);
            Next := Next + 1;
         end loop;
         for I in 1 .. 4 loop
            Result (Next) := 128;
            Next := Next + 1;
         end loop;
      end loop;
      return Result;
   end Self_Test_Stream;

   function Time_Image (T : Videolib.Timestamps.Timestamp; Base : Videolib.Timestamps.Time_Base) return String is
      Ns : Tick;
      S  : Status_Code;
   begin
      if not T.Known then
         return "unknown";
      end if;
      Videolib.Timestamps.Rescale (T.Value, Base, Videolib.Timestamps.Nanoseconds, Ns, S);
      return (if S = Ok then Tick'Image (Ns / 1_000_000) & " ms" else "out of range");
   end Time_Image;

   procedure Print_Diagnostics (List : Videolib.Diagnostics.Diagnostic_List) is
   begin
      for D of List.Items (1 .. List.Count) loop
         Put_Line ("diagnostic: " & Videolib.Diagnostics.Code_Image (D.Code) & ": "
                   & Videolib.Diagnostics.Detail_Text (D));
      end loop;
   end Print_Diagnostics;

   procedure Print_Info (Info : Videolib.Metadata.Media_Info) is
      use Ada.Strings.Unbounded;
   begin
      Put_Line ("container: " & Container_Image (Info.Container) & "  brand: " & To_String (Info.Brand)
                & "  seekable: " & Info.Seekable'Image);
      for T of Info.Tracks loop
         Put ("track" & T.Id'Image & ": " & Videolib.Tracks.Kind_Image (T.Kind) & " " & Codec_Image (T.Codec)
              & " (" & To_String (T.Codec_Tag) & ")");
         if T.Video.Size_Known then
            Put ("" & T.Video.Coded_Width'Image & " x" & T.Video.Coded_Height'Image);
         end if;
         if T.Video.Rate_Known then
            Put (" at" & T.Video.Frame_Rate.Numerator'Image & " /" & T.Video.Frame_Rate.Denominator'Image & " fps");
         end if;
         Put_Line ("  support: " & Status_Image (T.Support));
      end loop;
      Print_Diagnostics (Info.Diagnostics);
   end Print_Info;

   procedure Decode is
      Decoder : Videolib.Decoders.Decoder;
      Packet  : Videolib.Packets.Packet;
      Frame   : Videolib.Frames.Frame;
      Video   : constant Track_Id := Videolib.Readers.Selected_Video (Reader);
      Info    : constant Videolib.Metadata.Media_Info := Videolib.Readers.Inspect (Reader);
      Found   : Boolean;
      Track   : constant Videolib.Tracks.Track_Info := Videolib.Metadata.Find_Track (Info, Video, Found);
      Count   : Natural := 0;

      procedure Take is
      begin
         loop
            Videolib.Decoders.Receive (Decoder, Frame, Status);
            exit when Status /= Ok;
            declare
               F : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Frame);
            begin
               Put_Line ("frame" & Count'Image & ": " & Videolib.Pixel_Formats.Format_Image (F.Layout.Format)
                         & F.Layout.Width'Image & " x" & F.Layout.Height'Image & "  pts "
                         & Time_Image (F.PTS, F.Time_Base) & "  first luma"
                         & Videolib.Frames.Sample (Frame, 1, 0, 0)'Image);
            end;
            Videolib.Frames.Release (Frame);
            Count := Count + 1;
         end loop;
      end Take;
   begin
      if not Found then
         Put_Line ("no supported video track");
         return;
      end if;
      Videolib.Decoders.Configure (Decoder, Track, Videolib.Readers.Container (Reader),
                                   Videolib.Limits.Default_Limits, Status);
      if Status /= Ok then
         Put_Line ("decoder: " & Status_Image (Status));
         return;
      end if;
      while Count < Max_Frames loop
         Videolib.Readers.Next_Packet (Reader, Packet, Status);
         exit when Status /= Ok;
         loop
            Videolib.Decoders.Submit (Decoder, Packet, Status);
            Take;
            exit when Status /= Need_Output;
         end loop;
      end loop;
      Videolib.Decoders.Drain (Decoder, Status);
      Take;
      Put_Line ("frames:" & Count'Image & "  final status: " & Status_Image (Status));
   end Decode;

begin
   if Ada.Command_Line.Argument_Count = 0 then
      Put_Line ("usage: inspect_video FILE [MAX_FRAMES] | inspect_video --self-test");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   if Ada.Command_Line.Argument (1) = "--self-test" then
      Videolib.Readers.Open_Memory (Reader, Self_Test_Stream, Videolib.Readers.Default_Options,
                                    Videolib.Limits.Default_Limits, Status);
   else
      if Ada.Command_Line.Argument_Count >= 2 then
         Max_Frames := Natural'Value (Ada.Command_Line.Argument (2));
      end if;
      Videolib.Readers.Open_File (Reader, Ada.Command_Line.Argument (1), Videolib.Readers.Default_Options,
                                  Videolib.Limits.Default_Limits, Status);
   end if;
   if Status /= Ok then
      Put_Line ("open: " & Status_Image (Status));
      Print_Diagnostics (Videolib.Readers.Diagnostics (Reader));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   Print_Info (Videolib.Readers.Inspect (Reader));
   Decode;
   if Status not in Ok | End_Of_Stream then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Inspect_Video;
