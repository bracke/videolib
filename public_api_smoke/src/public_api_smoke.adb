with Ada.Command_Line;
with Ada.Streams;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Audiolib.Buffers;
with Imagelib;
with Videolib;
with Videolib.Audio;
with Videolib.Capabilities;
with Videolib.Colour;
with Videolib.Decoders;
with Videolib.Encoders;
with Videolib.Diagnostics;
with Videolib.Formats;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Network.Files;
with Videolib.Network.RTSP_Streams;
with Videolib.Network.Rules;
with Videolib.Network.Streams;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Rendering;
with Videolib.Seeking;
with Videolib.Sources;
with Videolib.Subtitles;
with Videolib.Thumbnails;
with Videolib.Timestamps;
with Videolib.Tracks;

--  Uses every public package through its public declarations only, as a client crate would: it must build
--  without access to Videolib.Internal and run to a zero exit status.
procedure Public_API_Smoke is
   use Videolib;
   use type Videolib.Byte_Offset;
   use type Videolib.Capabilities.Support_Level;
   use type Videolib.Pixel_Formats.Pixel_Format;
   use type Videolib.Colour.Colour_Range;
   use type Videolib.Seeking.Position_State;
   Failures : Natural := 0;

   procedure Expect (Condition : Boolean; What : String) is
   begin
      if not Condition then
         Ada.Text_IO.Put_Line ("FAIL " & What);
         Failures := Failures + 1;
      end if;
   end Expect;

   Header : constant String := "YUV4MPEG2 W2 H2 F30000:1001 A1:1 C444" & ASCII.LF & "FRAME" & ASCII.LF;
   Data   : Byte_Array (1 .. Header'Length + 12);
   Info   : Videolib.Metadata.Media_Info;
   Status : Status_Code;
   Reader : Videolib.Readers.Reader;
   Decoder : Videolib.Decoders.Decoder;
   Packet : Videolib.Packets.Packet;
   Frame  : Videolib.Frames.Frame;
   Ns     : Tick;
   Source : aliased Videolib.Sources.Source;
   Layout : Videolib.Pixel_Formats.Frame_Layout;
   Colour : constant Videolib.Colour.Colour_Description := Videolib.Colour.Unspecified;
   Found  : Boolean;
begin
   for I in 1 .. Header'Length loop
      Data (Byte_Offset (I)) := Character'Pos (Header (I));
   end loop;
   for I in Header'Length + 1 .. Data'Length loop
      Data (Byte_Offset (I)) := Byte (I);
   end loop;

   Videolib.Formats.Probe_Memory (Data, Info, Status);
   Expect (Status = Ok and then Info.Container = Y4M, "probe");
   Videolib.Sources.Open_Memory (Source, Data, Videolib.Limits.Default_Limits, Status);
   Videolib.Readers.Open (Reader, Source, Videolib.Readers.Default_Options, Videolib.Limits.Default_Limits, Status);
   Expect (Status = Ok, "open reader on a caller source");
   Videolib.Decoders.Configure
     (Decoder, Videolib.Metadata.Find_Track (Videolib.Readers.Inspect (Reader), 1, Found), Y4M,
      Videolib.Limits.Default_Limits, Status);
   Expect (Found and then Status = Ok, "configure decoder");
   Videolib.Readers.Next_Packet (Reader, Packet, Status);
   Videolib.Decoders.Submit (Decoder, Packet, Status);
   Videolib.Decoders.Receive (Decoder, Frame, Status);
   Expect (Status = Ok and then Videolib.Frames.Info (Frame).Layout.Format = Videolib.Pixel_Formats.YUV444_8,
           "decode a frame");
   declare
      Coder : Videolib.Encoders.Encoder;
      Again : Videolib.Packets.Packet;
   begin
      Videolib.Encoders.Configure
        (Coder, Videolib.Frames.Info (Frame), (Codec => FFV1, others => <>), Videolib.Limits.Default_Limits, Status);
      Expect (Status = Ok, "configure encoder");
      Videolib.Encoders.Submit (Coder, Frame, Status);
      Videolib.Encoders.Receive (Coder, Again, Status);
      Expect (Status = Ok and then Videolib.Packets.Info (Again).Keyframe, "encode a picture");
   end;
   Expect (Videolib.Frames.Sample (Frame, 2, 1, 1) = Header'Length + 8, "sample of plane 2");
   declare
      Image  : Imagelib.Image;
      Report : Videolib.Rendering.Render_Report;
   begin
      Videolib.Rendering.Render (Frame, Image, Report, Status);
      Expect (Status = Ok and then Image.Width = Report.Width
              and then Natural (Image.Pixels.Length) = 4 * Image.Width * Image.Height, "render to RGBA");
   end;
   Videolib.Frames.Release (Frame);
   Videolib.Decoders.Close (Decoder);
   Videolib.Readers.Close (Reader);
   Videolib.Sources.Close (Source, Status);

   declare
      Image  : Imagelib.Image;
      Report : Videolib.Thumbnails.Thumbnail_Report;
   begin
      Videolib.Thumbnails.Extract_Memory (Data, Videolib.Thumbnails.Default_Request, Image, Report, Status);
      Expect (Status = Ok and then Report.Actual.Known and then Image.Width > 0, "thumbnail");
      Videolib.Readers.Open_Memory (Reader, Data, Videolib.Readers.Default_Options, Videolib.Limits.Default_Limits,
                                    Status);
      Videolib.Decoders.Configure
        (Decoder, Videolib.Metadata.Find_Track (Videolib.Readers.Inspect (Reader), 1, Found), Y4M,
         Videolib.Limits.Default_Limits, Status);
      declare
         Nav    : Videolib.Seeking.Navigator;
         Result : Videolib.Readers.Seek_Result;
      begin
         Videolib.Seeking.Seek_Frame (Nav, Reader, Decoder, 0, Videolib.Readers.Exact_At_Or_After, Frame, Result,
                                      Status);
         Expect (Status = Ok and then Videolib.Seeking.State (Nav) = Videolib.Seeking.At_Frame
                 and then Videolib.Seeking.Frame_Time (Frame).Known, "seek a frame");
      end;
      Videolib.Frames.Release (Frame);
      Videolib.Decoders.Close (Decoder);
      Videolib.Readers.Close (Reader);
   end;

   declare
      Session : Videolib.Playback.Session;
      Clock   : aliased Videolib.Playback.Manual_Clock;
      Shown   : Videolib.Frames.Frame;
      Cues    : Videolib.Subtitles.Cue_Track;
      VTT     : constant String :=
        "WEBVTT" & ASCII.LF & ASCII.LF & "00:00.000 --> 00:01.000" & ASCII.LF & "<b>Hi</b>" & ASCII.LF;
      Text    : Byte_Array (1 .. VTT'Length);
   begin
      for I in VTT'Range loop
         Text (Ada.Streams.Stream_Element_Offset (I)) := Character'Pos (VTT (I));
      end loop;
      Videolib.Subtitles.Parse (Text, Videolib.Subtitles.WebVTT, Cues, Status);
      Expect (Status = Ok and then Videolib.Subtitles.Length (Cues) = 1, "subtitles");
      Videolib.Playback.Open_Memory (Session, Data, Status, Time => Clock'Unchecked_Access);
      Videolib.Playback.Set_Subtitles (Session, Cues, Status);
      Videolib.Playback.Play (Session, Status);
      Videolib.Playback.Poll (Session, Shown, Status);
      Expect (Status = Ok and then not Videolib.Frames.Is_Null (Shown), "playback");
      Expect (Natural (Videolib.Playback.Active_Cues (Session).Length) = 1, "active cue");
      Videolib.Playback.Close (Session);
   end;

   Videolib.Timestamps.Rescale (1, Videolib.Timestamps.Make (1001, 30000), Videolib.Timestamps.Nanoseconds, Ns,
                                Status);
   Expect (Status = Ok and then Ns = 33_366_666, "rescale floors by default");
   Videolib.Pixel_Formats.Compute_Layout (Videolib.Pixel_Formats.YUV420_8, 3, 3, 8, 1, Layout, Status);
   Expect (Status = Ok and then Layout.Total_Bytes = 9 + 4 + 4, "layout");
   Expect (Videolib.Capabilities.Container_Support (Y4M) = Videolib.Capabilities.Verified, "capabilities");
   Expect (Videolib.Diagnostics.Empty.Count = 0, "diagnostics");
   Expect (Videolib.Limits.Is_Valid (Videolib.Limits.Default_Limits), "limits");
   Expect (Colour.Sample_Range = Videolib.Colour.Unknown_Range, "colour");
   Expect (Videolib.Tracks.Kind_Image (Videolib.Tracks.Video_Track) = "video_track", "tracks");

   --  Audio decoding through audiolib: a 1 kHz mono 16-bit PCM track and one packet of four samples at 2 ms.
   declare
      Track   : constant Videolib.Tracks.Track_Info :=
        (Videolib.Tracks.Track_Info'(others => <>) with delta
           Id => 2, Kind => Videolib.Tracks.Audio_Track, Codec => PCM_Audio,
           Codec_Tag => Ada.Strings.Unbounded.To_Unbounded_String ("A_PCM/INT/LIT"),
           Audio => (Rate_Known => True, Sample_Rate => 1_000, Channels_Known => True, Channels => 1,
                     Bits_Known => True, Bits_Per_Sample => 16, others => <>));
      Audio   : Videolib.Audio.Audio_Decoder;
      Samples : Audiolib.Buffers.Buffer;
      Start   : Tick;
   begin
      Expect (Videolib.Audio.Decodable (Track) = Ok, "audio track decodable");
      Audio.Configure (Track, Status);
      Expect (Status = Ok, "audio configure");
      Videolib.Packets.Create
        (Packet, (Track => 2, PTS => Videolib.Timestamps.At_Tick (2_000_000), others => <>),
         [16#00#, 16#40#, 16#00#, 16#C0#, 16#00#, 16#00#, 16#FF#, 16#7F#], 64, Status);
      Expect (Status = Ok, "audio packet");
      if Status = Ok and then Audio.Is_Configured then
         Audio.Decode (Packet, Samples, Start, Status);
         Expect (Status = Ok and then Samples.Frames = 4 and then Start = 2_000_000
                 and then Samples.Normalised_Sample (1, 0) = 0.5 and then Samples.Normalised_Sample (1, 1) = -0.5,
                 "audio decode on the timeline");
      end if;
      Expect (Videolib.Capabilities.Feature_Support (Videolib.Capabilities.Audio_Decoding)
              = Videolib.Capabilities.Verified, "audio decoding capability");
   end;

   --  The network: rules that forbid the address, so that nothing is connected to.
   declare
      Rules  : Videolib.Network.Rules.Rule_Set;
      File   : Videolib.Network.Files.File;
      Web    : Videolib.Network.Streams.Stream;
      Camera : Videolib.Network.RTSP_Streams.Stream;
   begin
      Rules.Hosts.Append ("example.org");
      File.Open ("http://localhost/video.mp4", Rules, Status);
      Expect (Status = Invalid_Argument, "a file at a forbidden address");
      Web.Open ("http://localhost/index.m3u8", Rules, Status);
      Expect (Status = Invalid_Argument, "a stream at a forbidden address");
      Camera.Open ("rtsp://localhost/camera", Rules, Status);
      Expect (Status = Invalid_Argument, "a camera at a forbidden address");
   end;
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("public_api_smoke: all public packages usable");
   end if;
end Public_API_Smoke;
