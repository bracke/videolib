with Ada.Containers;
with Ada.Real_Time;
with Ada.Strings.Unbounded;
with AUnit.Assertions;
with Videolib.Testing.Build_Options;
with Videolib.Limits;
with Videolib.Network.RTSP_Streams;
with Videolib.Network.Rules;
with Videolib.Packets;
with Videolib.Readers;
with Videolib.Testing.Network_Media;
with Videolib.Testing.RTSP_Servers;

package body Videolib.Testing.Test_RTSP is

   use Ada.Strings.Unbounded;
   use AUnit.Assertions;
   use Videolib.Testing.Network_Media;
   use type Ada.Containers.Count_Type;
   use type Ada.Real_Time.Time;
   use type Ada.Real_Time.Time_Span;
   package RTSP renames Videolib.Network.RTSP_Streams;
   use type RTSP.Transport_Choice;

   --  The first samples that this build decodes, and the file they come from.
   First_Pictures : constant String := (if Build_Options.Patented then "h264" else "mpeg4");
   First_File     : constant String := (if Build_Options.Patented then "files/low.mp4" else "rtp/mpeg4.mkv");
   First_Sound    : constant String := (if Build_Options.Patented then "aac" else "mp3");
   Main           : constant RTSP_Servers.Behaviour :=
     (Pictures => +First_Pictures, Sound => +First_Sound, others => <>);
   Main_Sound     : constant String := First_File;

   type Result_Pair is record
      Got   : Result_Set;
      State : RTSP.Stream_State;
   end record;

   function Of_Server
     (Server : RTSP_Servers.Server; Options : RTSP.Stream_Options := RTSP.Default_Options;
      Most   : Natural := Natural'Last) return Result_Pair
   is
      Stream : aliased RTSP.Stream;
      Reader : Videolib.Readers.Reader;
      S      : Status_Code;
      Result : Result_Pair;
   begin
      RTSP.Open (Stream, Server.Address, Quick, S, Options);
      Assert (S = Ok, "opens: " & S'Image);
      Videolib.Readers.Open_Feed (Reader, Stream, With_Sound, Videolib.Limits.Default_Limits, S);
      Assert (S = Ok, "is read: " & S'Image);
      Collect (Reader, Result.Got, Most);
      Result.State := RTSP.State (Stream);
      Videolib.Readers.Close (Reader);
      return Result;
   end Of_Server;

   --  Pictures and sound are those of the files. In the samples each has a clock of its own, so that the sound may be
   --  off by a frame of its coder. FFmpeg does not send the last units of some samples, which it still collects for a
   --  packet: Unsent of them.
   procedure Compare_All (Got : Result_Set; Pictures, Sound : String; What : String; Same_Packets : Boolean := True;
                          Unsent : Natural := 1) is
      Seen, Wanted : Result_Set;
      Heard        : constant Result_Set := Of_File (Sound);
      Shift        : Tick;
   begin
      Seen := Got;
      Seen.Sound.Clear;
      Seen.Loudness := 0.0;
      Wanted := Of_File (Pictures);
      Wanted.Sound.Clear;
      Wanted.Loudness := 0.0;
      Compare (Seen, Wanted, What);
      if Same_Packets then
         Assert (Got.Sound.Last_Index + Unsent = Heard.Sound.Last_Index,
                 What & ": sound packets" & Got.Sound.Length'Image & " of" & Heard.Sound.Length'Image);
         Shift := Got.Sound (1).Time - Heard.Sound (1).Time;
         Assert (abs Shift < Second / 10, What & ": the sound begins" & Shift'Image & " later");
         for K in 1 .. Got.Sound.Last_Index loop
            Assert (Got.Sound (K).Digest = Heard.Sound (K).Digest,
                    What & ": sound packet" & K'Image & " differs");
            Assert (abs (Got.Sound (K).Time - Heard.Sound (K).Time - Shift) <= 1_100_000,
                    What & ": time of sound" & K'Image & Got.Sound (K).Time'Image);
         end loop;
      else
         Assert (Got.Samples = Heard.Samples, What & ": samples" & Got.Samples'Image & " of" & Heard.Samples'Image);
      end if;
      Assert (abs (Got.Loudness - Heard.Loudness) < 0.01, What & ": the sound decodes alike");
   end Compare_All;

   --  Every picture is one of the file's, at its time. Returns how many there are.
   procedure Check_Subset (Got, Wanted : Result_Set; What : String) is
      Place : Natural := 0;
      Shift : constant Tick := (if Got.Pictures.Is_Empty then 0 else -Wanted.Pictures (1).Time);
   begin
      for P of Got.Pictures loop
         loop
            Place := Place + 1;
            Assert (Place <= Wanted.Pictures.Last_Index, What & ": no such picture:" & P.Time'Image);
            exit when P.Digest = Wanted.Pictures (Place).Digest
              and then abs (P.Time - Wanted.Pictures (Place).Time - Shift) < 2_000_000;
         end loop;
      end loop;
   end Check_Subset;

   ------------------------------------------------------------------------------------------------------------

   procedure Recorded (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Way in RTSP.TCP_Only .. RTSP.UDP_Only loop
         for Told in Boolean loop
            declare
               Server : RTSP_Servers.Server;
               Pair   : Result_Pair;
               What   : constant String := Way'Image & (if Told then "" else " without RTP-Info");
            begin
               Server.Start ((Main with delta With_Info => Told, With_Bye => Told, Asks => Told));
               Pair := Of_Server (Server, (Transport => Way, others => <>));
               Compare_All (Pair.Got, First_File, Main_Sound, What);
               Assert (Pair.State.Over_UDP = (Way = RTSP.UDP_Only) and then Pair.State.Lost = 0
                       and then Pair.State.Received > 100 and then Pair.State.Left_Out = 0
                       and then not Pair.State.Is_Live, What & ": the state is right");
               Server.Stop;
               Assert (Server.Count ("PLAY") = 1 and then Server.Count ("TEARDOWN") <= 1, What & ": asks once");
            end;
         end loop;
      end loop;
   end Recorded;

   procedure Formats (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Check (Pictures, Sound, Picture_File, Sound_File : String; Same : Boolean := True;
                       Unsent : Natural := 0) is
         Server : RTSP_Servers.Server;
      begin
         Server.Start ((Pictures => +Pictures, Sound => +Sound, others => <>));
         Compare_All (Of_Server (Server).Got, Picture_File, Sound_File, Pictures & " with " & Sound, Same, Unsent);
      end Check;
   begin
      if Build_Options.Patented then
         Check (First_Pictures, "latm", First_File, Main_Sound);
      end if;
      Check ("mpeg2", "mp2", "rtp/mpeg2.mkv", "rtp/mpeg2.mkv", Unsent => 1);
      Check ("mpeg4", "mp3", "rtp/mpeg4.mkv", "rtp/mpeg4.mkv", Unsent => 1);
      Check ("mpeg4", "mulaw", "rtp/mpeg4.mkv", "rtp/mulaw.mov", Same => False);
      Check ("mpeg4", "alaw", "rtp/mpeg4.mkv", "rtp/alaw.mov", Same => False);
   end Formats;

   procedure Transports (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : RTSP_Servers.Server;
      Closed : RTSP_Servers.Server;
      Pair   : Result_Pair;
      Stream : RTSP.Stream;
      S      : Status_Code;
   begin
      Server.Start ((Main with delta Takes_TCP => False));
      Pair := Of_Server (Server);
      Compare_All (Pair.Got, First_File, Main_Sound, "a server that sends over UDP only");
      Assert (Pair.State.Over_UDP, "UDP was agreed on");
      RTSP.Open (Stream, Server.Address, Quick, S, (Transport => RTSP.TCP_Only, others => <>));
      Assert (S = Unsupported_Feature, "no way is left: " & S'Image);
      Closed.Start ((Main with delta Takes_UDP => False));
      RTSP.Open (Stream, Closed.Address, Quick, S, (Transport => RTSP.UDP_Only, others => <>));
      Assert (S = Unsupported_Feature, "UDP is refused: " & S'Image);
   end Transports;

   procedure Passwords (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Stream : RTSP.Stream;
      S      : Status_Code;
      Eva    : constant RTSP.Stream_Options := (User => +"eva", Password => +"secret word", others => <>);
   begin
      for Lock in RTSP_Servers.Digest_Lock .. RTSP_Servers.Basic_Lock loop
         declare
            use type RTSP_Servers.Lock_Kind;
            Server : RTSP_Servers.Server;
         begin
            Server.Start ((Main with delta Lock => Lock));
            RTSP.Open (Stream, Server.Address, Quick, S);
            Assert (S = Protected_Content, Lock'Image & " without a password: " & S'Image);
            RTSP.Open (Stream, Server.Address, Quick, S, (Eva with delta Password => +"wrong"));
            Assert (S = Protected_Content, Lock'Image & " with a wrong one: " & S'Image);
            RTSP.Open (Stream, Server.Address, Quick, S, Eva);
            Assert (S = (if Lock = RTSP_Servers.Digest_Lock then Ok else Protected_Content),
                    Lock'Image & " with the right one: " & S'Image);
            RTSP.Open (Stream, Server.Address, Quick, S,
                       (Eva with delta Password => +"wrong", Allow_Plain_Password => True));
            Assert (S = Protected_Content, Lock'Image & " with a wrong one in the open: " & S'Image);
            RTSP.Open (Stream, Server.Address, Quick, S, (Eva with delta Allow_Plain_Password => True));
            Assert (S = Ok, Lock'Image & " with the right one in the open: " & S'Image);
            RTSP.Close (Stream);
         end;
      end loop;
      --  The password is for the server that the caller named: one that it leads to does not get it.
      declare
         Locked, Guide : RTSP_Servers.Server;
      begin
         Locked.Start ((Main with delta Lock => RTSP_Servers.Digest_Lock));
         Guide.Start ((Main with delta Code => 302, Location => +Locked.Address));
         RTSP.Open (Stream, Guide.Address, Quick, S, (Eva with delta Allow_Plain_Password => True));
         Assert (S = Protected_Content, "a password for another server: " & S'Image);
         Assert (Locked.Count ("DESCRIBE") = 1, "the other server was asked" & Locked.Count ("DESCRIBE")'Image);
      end;
   end Passwords;

   procedure Seeks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Wanted : constant Result_Set := Of_File (First_File);
      Every  : constant Tick := (if Build_Options.Patented then 2 * Second else Second);
   begin
      for Way in RTSP.TCP_Only .. RTSP.UDP_Only loop
         declare
            Server : RTSP_Servers.Server;
            Stream : aliased RTSP.Stream;
            Reader : Videolib.Readers.Reader;
            Landed : Videolib.Readers.Seek_Result;
            S      : Status_Code;

            procedure Check (Target, Where : Tick; Mode : Videolib.Readers.Seek_Mode) is
               Got  : Result_Set;
               From : Natural := 0;
               What : constant String := Way'Image & " " & Mode'Image & Target'Image;
            begin
               Videolib.Readers.Seek (Reader, Videolib.Readers.Selected_Video (Reader), Target, Mode, Landed, S);
               Assert (S = Ok, What & " seeks: " & S'Image);
               Collect (Reader, Got);
               Assert (Got.Status = End_Of_Stream, What & " ends: " & Got.Status'Image);
               Assert (not Got.Pictures.Is_Empty and then abs (Got.Pictures (1).Time - Where) < 2_000_000,
                       What & " lands at"
                       & (if Got.Pictures.Is_Empty then " nothing" else Got.Pictures (1).Time'Image));
               for K in 1 .. Wanted.Pictures.Last_Index loop
                  if Wanted.Pictures (K).Time - Wanted.Pictures (1).Time < Where - Second / 1_000 then
                     From := K;
                  end if;
               end loop;
               Assert (Natural (Got.Pictures.Length) = Wanted.Pictures.Last_Index - From,
                       What & ": pictures" & Got.Pictures.Length'Image);
               for K in 1 .. Got.Pictures.Last_Index loop
                  Assert (Got.Pictures (K).Digest = Wanted.Pictures (From + K).Digest, What & ": picture" & K'Image);
               end loop;
               Assert (not Got.Sound.Is_Empty and then abs (Got.Sound (1).Time - Where) < Every + Second / 5,
                       What & ": the sound is there");
            end Check;
         begin
            Server.Start (Main);
            RTSP.Open (Stream, Server.Address, Quick, S, (Transport => Way, others => <>));
            Assert (S = Ok, "opens: " & S'Image);
            Videolib.Readers.Open_Feed (Reader, Stream, With_Sound, Videolib.Limits.Default_Limits, S);
            Assert (S = Ok, "is read: " & S'Image);
            --  Nothing tells where the key pictures are: the client asks for places farther and farther before the
            --  target until one comes in time, which need not be the last one before it.
            Check (3 * Second / 2 + Every, (if Build_Options.Patented then 2 * Second else Second),
                   Videolib.Readers.Previous_Sync);
            Check (Every / 2, 0, Videolib.Readers.Previous_Sync);
            Check (Every / 2, Every, Videolib.Readers.Next_Sync);
            Check (0, 0, Videolib.Readers.Previous_Sync);
            Videolib.Readers.Close (Reader);
         end;
      end loop;
   end Seeks;

   --  Order is restored over UDP, and what is lost harms no picture that is shown.
   procedure Bad_Networks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Wanted : constant Result_Set := Of_File (First_File);
      UDP    : constant RTSP.Stream_Options := (Transport => RTSP.UDP_Only, others => <>);
   begin
      declare
         Server : RTSP_Servers.Server;
         Pair   : Result_Pair;
      begin
         Server.Start ((Main with delta Swap_Every => 7, Repeat_Every => 5));
         Pair := Of_Server (Server, UDP);
         Compare_All (Pair.Got, First_File, Main_Sound, "a network that mixes packets up");
         Assert (Pair.State.Lost = 0 and then Pair.State.Late > 10, "packets came twice, and none was missing");
      end;
      for Every in 10 .. 13 loop
         declare
            Server : RTSP_Servers.Server;
            Pair   : Result_Pair;
         begin
            Server.Start ((Main with delta Lose_Every => 3 * Every, Swap_Every => 7));
            Pair := Of_Server (Server, UDP);
            Assert (Pair.Got.Status = End_Of_Stream, "a network that loses ends: " & Pair.Got.Status'Image);
            Assert (Pair.State.Lost > 0, "packets are missing");
            Check_Subset (Pair.Got, Wanted, "losing every" & Integer'Image (3 * Every));
            Assert (Pair.Got.Pictures.Length >= (if Build_Options.Patented then 10 else 5)
                    and then Pair.Got.Pictures.Length <= Wanted.Pictures.Length,
                    "some pictures are left:" & Pair.Got.Pictures.Length'Image);
         end;
      end loop;
   end Bad_Networks;

   --  A recording is paused at the server when enough is held, and goes on.
   procedure Pausing (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : RTSP_Servers.Server;
      Stream : aliased RTSP.Stream;
      Reader : Videolib.Readers.Reader;
      Got    : Result_Set;
      S      : Status_Code;
   begin
      Server.Start (Main);
      RTSP.Open (Stream, Server.Address, Quick, S, (Ahead => 2 * Second, others => <>));
      Assert (S = Ok, "opens: " & S'Image);
      delay 0.4;
      Assert (Server.Count ("PAUSE") = 1, "the server pauses");
      Assert (RTSP.State (Stream).Loaded in 2 * Second .. 7 * Second,
              "not everything is held:" & RTSP.State (Stream).Loaded'Image);
      --  The session is kept alive meanwhile: it would end after 4 seconds.
      delay 2.3;
      Assert (Server.Count ("GET_PARAMETER") >= 1, "the server hears of the client");
      Videolib.Readers.Open_Feed (Reader, Stream, With_Sound, Videolib.Limits.Default_Limits, S);
      Collect (Reader, Got);
      Compare_All (Got, First_File, Main_Sound, "a recording in parts");
      Assert (Server.Count ("PLAY") > 1, "the server went on");
      Videolib.Readers.Close (Reader);
   end Pausing;

   --  The sound follows the pictures as the sender reports demand.
   procedure Alignment (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : RTSP_Servers.Server;
      Got    : Result_Set;
      Plain  : constant Result_Set := Of_File (Main_Sound);
      Apart  : Tick;
   begin
      Server.Start ((Main with delta Live => True, Rounds => 1, With_Info => False, Sound_Later => 300_000_000));
      Got := Of_Server (Server).Got;
      Apart := Got.Sound.Last_Element.Time - Got.Pictures (1).Time
        - (Plain.Sound.Last_Element.Time - Of_File (First_File).Pictures (1).Time);
      Assert (abs (Apart - 300_000_000) < 60_000_000, "the sound is moved by" & Apart'Image);
   end Alignment;

   procedure Bad_Servers (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      Here_Only : constant Videolib.Network.Rules.Rule_Set := (Quick with delta Allow_Other_Hosts => False);

      --  How opening, or reading until the end, turns out.
      function Outcome (How : RTSP_Servers.Behaviour) return Status_Code is
         Server : RTSP_Servers.Server;
         Stream : aliased RTSP.Stream;
         Reader : Videolib.Readers.Reader;
         Packet : Videolib.Packets.Packet;
         S      : Status_Code;
         Begun  : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
      begin
         Server.Start (How);
         RTSP.Open (Stream, Server.Address, Here_Only, S);
         if S = Ok then
            Videolib.Readers.Open_Feed (Reader, Stream, With_Sound, Videolib.Limits.Default_Limits, S);
            loop
               Videolib.Readers.Next_Packet (Reader, Packet, S);
               exit when S not in Ok | Need_Input;
               Assert (Ada.Real_Time.Clock - Begun < Ada.Real_Time.Seconds (20), "it ends in time");
               if S = Need_Input then
                  delay 0.001;
               end if;
            end loop;
            Videolib.Readers.Close (Reader);
         end if;
         return S;
      end Outcome;

      procedure Check (How : RTSP_Servers.Behaviour; Wanted : Status_Code; What : String) is
         S : constant Status_Code := Outcome (How);
      begin
         Assert (S = Wanted, What & " gives " & S'Image);
      end Check;

      Head : constant String := "v=0" & ASCII.LF & "s=x" & ASCII.LF;
      Good : RTSP_Servers.Server;
   begin
      Check ((Main with delta Mute => True), Timed_Out, "a server that never answers");
      Check ((Main with delta Silent_After => 60), Timed_Out, "a server that falls silent");
      Check ((Main with delta Leave_After => 60), Io_Error, "a server that leaves");
      Check ((Main with delta Code => 404), Unreadable, "nothing there");
      Check ((Main with delta Code => 503), Io_Error, "a server with trouble");
      declare
         --  Windows tries a refused connection again for two seconds, longer than Quick waits.
         S : constant Status_Code := Outcome ((Main with delta Code => 302, Location => +"rtsp://127.0.0.1:1/x"));
      begin
         Assert (S in Io_Error | Timed_Out, "leading to nowhere gives " & S'Image);
      end;
      Check ((Main with delta Code => 302, Location => +"rtsp://elsewhere.example/x"), Invalid_Argument,
             "leading to a forbidden host");
      Check ((Main with delta Code => 302, Location => +"http://127.0.0.1/x"), Invalid_Argument,
             "leading to another protocol");
      Check ((Main with delta Code => 302), Over_Limit, "leading round and round");
      Check ((Main with delta Text => +"rubbish"), Unknown_Format, "no description");
      Check ((Main with delta Text => +Head), Unsupported_Feature, "no media");
      Check ((Main with delta Text => +(Head & "m=video 0 RTP/AVP 98" & ASCII.LF & "a=rtpmap:98 H265/90000"
                                         & ASCII.LF)),
             Unsupported_Codec, "pictures that can't be decoded");
      Good.Start (Main);
      Check ((Main with delta Code => 301, Location => +Good.Address), End_Of_Stream, "a server that moved");
   end Bad_Servers;

   --  Whatever is changed on the way, reading ends in a status, and nothing is raised.
   procedure Spoiled (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      type Pair is array (1 .. 2) of Unbounded_String;
      Samples : constant array (1 .. 5) of Pair :=
        [[+First_Pictures, +First_Sound],
         [+"mpeg4", +(if Build_Options.Patented then "latm" else "mulaw")],
         [+"mpeg2", +"mp2"], [+"mpeg4", +"mp3"], [+"mpeg2", +"alaw"]];
   begin
      for Every in 1 .. 4 loop
         for Sample of Samples loop
            declare
               Server : RTSP_Servers.Server;
               Stream : aliased RTSP.Stream;
               Reader : Videolib.Readers.Reader;
               Packet : Videolib.Packets.Packet;
               S      : Status_Code;
               What   : constant String := To_String (Sample (1) & " " & Sample (2)) & Every'Image;
               Limit  : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (20);
            begin
               Server.Start ((Pictures => Sample (1), Sound => Sample (2), Spoil_Every => Every, others => <>));
               RTSP.Open (Stream, Server.Address, Quick, S);
               if S = Ok then
                  Videolib.Readers.Open_Feed (Reader, Stream, With_Sound, Videolib.Limits.Default_Limits, S);
                  while S in Ok | Need_Input loop
                     Videolib.Readers.Next_Packet (Reader, Packet, S);
                     if S = Need_Input then
                        delay 0.001;
                     end if;
                     Assert (Ada.Real_Time.Clock < Limit, What & " ends in time");
                  end loop;
                  Videolib.Readers.Close (Reader);
               end if;
               Assert (S /= Invalid_State, What & " is foreseen");
            end;
         end loop;
      end loop;
   end Spoiled;

   --  An hour of a camera needs no more memory than its start.
   procedure One_Hour (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : RTSP_Servers.Server;
      Stream : aliased RTSP.Stream;
      Reader : Videolib.Readers.Reader;
      Packet : Videolib.Packets.Packet;
      S      : Status_Code;
      Early, Late : Natural_64 := 0;
      Reached : Tick := 0;
      Last    : Tick := -1;
      Limit   : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (1_200);
      --  The server is silent while it waits for the reader, which may take long on a busy machine.
      Patient : constant Videolib.Network.Rules.Rule_Set := (Quick with delta Stall_Limit => 60);
   begin
      --  450 rounds of 8 seconds, or 900 of 4.
      Server.Start ((Main with delta Live => True, Speed => 200,
                     Rounds => (if Build_Options.Patented then 450 else 900)));
      --  At this speed the usual 30 seconds would be over in 150 ms, and what a busy machine doesn't read in time
      --  would be left out: the server is never more than 300 seconds ahead of the reader, and there is room for 900.
      Server.Wait_At (300 * Second);
      RTSP.Open (Stream, Server.Address, Patient, S, (Ahead => 900 * Second, others => <>));
      Assert (S = Ok, "opens: " & S'Image);
      Assert (RTSP.State (Stream).Is_Live, "it is live");
      Videolib.Readers.Open_Feed (Reader, Stream, With_Sound, Videolib.Limits.Default_Limits, S);
      loop
         Videolib.Readers.Next_Packet (Reader, Packet, S);
         exit when S not in Ok | Need_Input;
         if S = Need_Input then
            delay 0.001;
         else
            declare
               Info : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
            begin
               if Info.Track = Videolib.Readers.Selected_Video (Reader) and then Info.PTS.Known then
                  Reached := Tick'Max (Reached, Info.PTS.Value);
                  Assert (abs (Info.PTS.Value - Tick'Max (Last, 0)) < Second,
                          "the times go on at" & Info.PTS.Value'Image);
                  Last := Info.PTS.Value;
                  Server.Wait_At (Reached + 300 * Second);
                  if Early = 0 and then Reached > 60 * Second then
                     Early := Memory_Used;
                  end if;
               end if;
            end;
         end if;
         Assert (Ada.Real_Time.Clock < Limit, "it goes on at" & Reached'Image);
      end loop;
      Late := Memory_Used;
      Assert (S = End_Of_Stream, "it ends: " & S'Image);
      Assert (Reached > 3_590 * Second, "an hour passed:" & Reached'Image);
      Assert (RTSP.State (Stream).Lost = 0 and then RTSP.State (Stream).Left_Out = 0, "nothing was missing");
      Assert (Late <= Early + 24 * 1024 * 1024, "the memory stays:" & Early'Image & " then" & Late'Image);
      Videolib.Readers.Close (Reader);
   end One_Hour;

   --  Who doesn't read a camera keeps the memory bounded, and goes on with whole pictures.
   procedure Unread (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : RTSP_Servers.Server;
      Stream : aliased RTSP.Stream;
      Reader : Videolib.Readers.Reader;
      Got    : Result_Set;
      S      : Status_Code;
   begin
      Server.Start ((Main with delta Live => True, Speed => 50, Rounds => 20));
      RTSP.Open (Stream, Server.Address, Quick, S, (Ahead => 3 * Second, others => <>));
      Assert (S = Ok, "opens: " & S'Image);
      delay 1.0;
      Assert (RTSP.State (Stream).Loaded <= 4 * Second and then RTSP.State (Stream).Left_Out > 100,
              "pictures are left out");
      Videolib.Readers.Open_Feed (Reader, Stream, With_Sound, Videolib.Limits.Default_Limits, S);
      Collect (Reader, Got);
      Assert (Got.Status = End_Of_Stream and then Got.Damaged = 0, "it goes on: " & Got.Status'Image);
      declare
         Whole : constant Result_Set := Of_File (First_File);
      begin
         for P of Got.Pictures loop
            Assert ((for some W of Whole.Pictures => W.Digest = P.Digest), "only whole pictures at" & P.Time'Image);
         end loop;
      end;
      Videolib.Readers.Close (Reader);
   end Unread;

   overriding function Name (T : Test_Case) return AUnit.Message_String is (AUnit.Format ("RTSP"));

   overriding procedure Register_Tests (T : in out Test_Case) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Recorded'Access, "M34-01 a recording over TCP and UDP is the file it was made from");
      Register_Routine (T, Formats'Access, "M34-01 every kind of payload gives the file's pictures and sound");
      Register_Routine (T, Transports'Access, "M34-01 the way of the packets is agreed on");
      Register_Routine (T, Passwords'Access, "M34-01 names and passwords");
      Register_Routine (T, Seeks'Access, "M34-01 seeking lands on key pictures");
      Register_Routine (T, Pausing'Access, "M34-01 a recording is paused when enough is held");
      Register_Routine (T, Alignment'Access, "M34-01 sound follows the pictures by the sender's reports");
      Register_Routine (T, Bad_Servers'Access, "M34-02 servers that are silent, leave, or lead elsewhere");
      Register_Routine (T, Spoiled'Access, "M34-02 spoiled packets end in a status");
      Register_Routine (T, Bad_Networks'Access, "M34-03 packets that are lost or mixed up");
      Register_Routine (T, One_Hour'Access, "M34-03 an hour of a camera needs no more memory than its start");
      Register_Routine (T, Unread'Access, "M34-03 a camera that nobody reads");
   end Register_Tests;

end Videolib.Testing.Test_RTSP;
