with Ada.Command_Line;
with Ada.Strings.Fixed;
with Ada.Text_IO;
with Videolib;
with Videolib.Frames;
with Videolib.Network.RTSP_Streams;
with Videolib.Network.Rules;
with Videolib.Network.Streams;
with Videolib.Playback;

--  Plays video from the network without a window or a sound device, and prints what comes.
--
--     play_stream ADDRESS [SECONDS]
--
--  ADDRESS leads to a playlist (HLS, .m3u8), a manifest (DASH, .mpd), or a camera or server that speaks RTSP
--  (rtsp://). A GUI would draw Videolib.Rendering's output where this counts a picture; the simplest way there is
--  Videolib.Players.Play_Feed, which also plays the sound.
procedure Play_Stream is
   use Ada.Text_IO;
   use Videolib;

   --  Every address is allowed. A program that opens addresses of others names the hosts it trusts here.
   Rules : constant Videolib.Network.Rules.Rule_Set := (others => <>);

   Web     : aliased Videolib.Network.Streams.Stream;
   Camera  : aliased Videolib.Network.RTSP_Streams.Stream;
   Session : Videolib.Playback.Session;
   Status  : Status_Code;

   procedure Run (Seconds : Natural) is
      Frame    : Videolib.Frames.Frame;
      Event    : Videolib.Playback.Event;
      Pictures : Natural := 0;
      Got      : Status_Code;
   begin
      for T of Videolib.Playback.Media (Session).Tracks loop
         Put_Line ("track" & T.Id'Image & ": " & T.Kind'Image & " " & T.Codec'Image);
      end loop;
      Videolib.Playback.Play (Session, Status);
      loop
         Videolib.Playback.Poll (Session, Frame, Got);
         if Got = Ok then
            Pictures := Pictures + 1;
            if Pictures = 1 then
               Put_Line ("pictures of" & Videolib.Frames.Info (Frame).Visible_Width'Image & " x"
                         & Videolib.Frames.Info (Frame).Visible_Height'Image);
            end if;
         elsif Got in Would_Block | Need_Output then
            loop
               Videolib.Playback.Next_Event (Session, Event, Got);
               exit when Got /= Ok;
            end loop;
            delay 0.002;
         else
            Put_Line ("ends: " & Status_Image (Got));
            exit;
         end if;
         exit when Videolib.Playback.Position (Session).Known
           and then Videolib.Playback.Position (Session).Value > Tick (Seconds) * 1_000_000_000;
      end loop;
      Put_Line (Ada.Strings.Fixed.Trim (Pictures'Image, Ada.Strings.Both) & " pictures shown");
   end Run;
begin
   if Ada.Command_Line.Argument_Count not in 1 .. 2 then
      Put_Line ("usage: play_stream ADDRESS [SECONDS]");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   declare
      Address : constant String := Ada.Command_Line.Argument (1);
   begin
      if Ada.Strings.Fixed.Head (Address, 5) = "rtsp:" then
         Videolib.Network.RTSP_Streams.Open (Camera, Address, Rules, Status);
         if Status = Ok then
            Videolib.Playback.Open_Feed
              (Session, Camera, Status, (Mode => Videolib.Playback.Asynchronous, others => <>));
         end if;
      else
         Videolib.Network.Streams.Open (Web, Address, Rules, Status);
         if Status = Ok then
            Videolib.Playback.Open_Feed (Session, Web, Status, (Mode => Videolib.Playback.Asynchronous, others => <>));
         end if;
      end if;
   end;
   if Status = Ok then
      Run (if Ada.Command_Line.Argument_Count = 2 then Natural'Value (Ada.Command_Line.Argument (2)) else 10);
      Videolib.Playback.Close (Session);
   else
      Put_Line ("play_stream: " & Status_Image (Status));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Play_Stream;
