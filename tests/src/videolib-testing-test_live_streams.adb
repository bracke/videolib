with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Numerics.Discrete_Random;
with Ada.Real_Time;
with Ada.Streams;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with AUnit.Assertions;
with Interfaces;
with Videolib.Testing.Build_Options;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Network.Rules;
with Videolib.Testing.Network_Media;
with Videolib.Testing.Network_Servers;

package body Videolib.Testing.Test_Live_Streams is

   use Ada.Strings.Unbounded;
   use AUnit.Assertions;
   use Videolib.Testing.Network_Media;
   use type Ada.Real_Time.Time;
   use type Ada.Real_Time.Time_Span;
   use type Ada.Streams.Stream_Element_Offset;
   use type Net.Event_Kind;

   type Server_Access is access all Network_Servers.Server;

   Top : constant String := Lines ("#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:2");

   --  A playlist of a live stream that repeats the four segments of hls_ts for ever, each time as a new recording.
   function Window (First, Count : Natural; Ended : Boolean := False) return String is
      Result : Unbounded_String :=
        +(Top & Lines ("#EXT-X-MEDIA-SEQUENCE:" & Image (First),
                       "#EXT-X-DISCONTINUITY-SEQUENCE:" & Image ((First + 3) / 4)));
   begin
      for K in First .. First + Count - 1 loop
         if K mod 4 = 0 then
            Append (Result, "#EXT-X-DISCONTINUITY" & ASCII.LF);
         end if;
         Append (Result, Lines ("#EXTINF:2,", "hls_ts/" & Image (K mod 4) & ".ts?" & Image (K)));
      end loop;
      return To_String (Result) & (if Ended then "#EXT-X-ENDLIST" else "");
   end Window;

   --  Serve the segments under all the names that Window gives.
   procedure Serve_Window (Server : in out Network_Servers.Server; Last : Natural) is
      Pieces : array (0 .. 3) of Network_Servers.Bytes_Access;
   begin
      for K in Pieces'Range loop
         Pieces (K) := File_Bytes (Folder & "hls_ts/" & Image (K) & ".ts");
      end loop;
      for K in 0 .. Last loop
         Server.Put ("/hls_ts/" & Image (K mod 4) & ".ts?" & Image (K), (Content => Pieces (K mod 4), others => <>));
      end loop;
   end Serve_Window;

   --  Count the events that were not taken yet.
   type Event_Counts is array (Net.Event_Kind) of Natural;

   function Taken (Stream : in out Net.Stream) return Event_Counts is
      Result : Event_Counts := [others => 0];
      One    : Net.Event;
      Found  : Boolean;
   begin
      loop
         Net.Take_Event (Stream, One, Found);
         exit when not Found;
         Result (One.Kind) := Result (One.Kind) + 1;
      end loop;
      return Result;
   end Taken;

   --  Pictures that follow each other without a gap from First on.
   procedure Check_Pictures (Got : Result_Set; Wanted : Result_Set; First, Count : Natural; What : String) is
      Start : constant Tick := Got.Pictures (1).Time;
   begin
      Assert (Got.Status = End_Of_Stream and then Got.Damaged = 0, What & " ends: " & Got.Status'Image);
      Assert (Natural (Got.Pictures.Length) = Count, What & ": pictures" & Got.Pictures.Length'Image);
      for K in 1 .. Count loop
         Assert (Got.Pictures (K).Digest = Wanted.Pictures ((First + K - 1) mod 80 + 1).Digest,
                 What & ": picture" & K'Image);
         Assert (abs (Got.Pictures (K).Time - Start - Tick (K - 1) * (Second / 10)) < Second / 20,
                 What & ": time of picture" & K'Image & Tick'Image (Got.Pictures (K).Time - Start));
      end loop;
   end Check_Pictures;

   procedure Live_Playlist (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : aliased Network_Servers.Server;
      Wanted : constant Result_Set := Of_File ("files/low.mp4");

      --  Adds a segment now and then.
      task type Growing (Server : Server_Access);
      task body Growing is
      begin
         for K in 6 .. 9 loop
            delay 0.7;
            Server.Put_Text ("/live.m3u8", Window (K - 4, 5, Ended => K = 9));
         end loop;
      end Growing;

      Stream : aliased Net.Stream;
      Reader : Videolib.Readers.Reader;
      Got    : Result_Set;
      Info   : Net.Stream_State;
   begin
      Server.Start;
      Serve_Window (Server, 9);
      Server.Put_Text ("/live.m3u8", Window (0, 6));
      declare
         Feeder : Growing (Server'Unchecked_Access) with Unreferenced;
      begin
         Open (Stream, Reader, Server.Address ("/live.m3u8"));
         Assert (Net.State (Stream).Is_Live, "it is known to be live");
         --  Three target lengths before the end: segment 3, whose first picture is the file's 61st.
         Collect (Reader, Got);
         end;
      Check_Pictures (Got, Wanted, 60, 140, "the live playlist");
      Assert (Got.Pictures (1).Time in 5_900_000_000 .. 6_200_000_000, "begins at" & Got.Pictures (1).Time'Image);
      Info := Net.State (Stream);
      Assert (not Info.Is_Live and then Info.Segments = 7, "loaded" & Info.Segments'Image);
      Assert (Taken (Stream) (Net.Waiting_For_Data) > 0, "it waited");
      Videolib.Readers.Close (Reader);
   end Live_Playlist;

   --  The reader was slow, or the network was: the list has gone on without us.
   procedure Missed_Segments (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : Network_Servers.Server;
      Wanted : constant Result_Set := Of_File ("files/low.mp4");
      Stream : aliased Net.Stream;
      Reader : Videolib.Readers.Reader;
      Got    : Result_Set;
   begin
      Server.Start;
      Serve_Window (Server, 20);
      Server.Remove ("/hls_ts/3.ts?15");
      Server.Put_Text ("/live.m3u8", Window (0, 4));
      Open (Stream, Reader, Server.Address ("/live.m3u8"));
      delay 0.5;
      --  Segments 4 to 11 are never seen, and 15 cannot be had.
      Server.Put_Text ("/live.m3u8", Window (12, 6, Ended => False));
      delay 3.0;
      Server.Put_Text ("/live.m3u8", Window (13, 6, Ended => True));
      Collect (Reader, Got);
      Assert (Got.Status = End_Of_Stream, "ends: " & Got.Status'Image);
      Assert (Got.Pictures (1).Digest = Wanted.Pictures (21).Digest, "begins three targets before the end");
      Assert (Got.Pictures.Last_Element.Digest = Wanted.Pictures (60).Digest, "the last picture is that of segment 18");
      for K in 2 .. Got.Pictures.Last_Index loop
         Assert (Got.Pictures (K).Time > Got.Pictures (K - 1).Time, "times go on at picture" & K'Image);
      end loop;
      --  Segments 1 to 3, then 12, 13, 14, 16, 17 and 18.
      Assert (Natural (Got.Pictures.Length) = 180, "pictures:" & Got.Pictures.Length'Image);
      Assert (Got.Pictures.Last_Element.Time in 37_700_000_000 .. 38_200_000_000,
              "the time counts what was missed:" & Got.Pictures.Last_Element.Time'Image);
      declare
         Seen : constant Event_Counts := Taken (Stream);
      begin
         Assert (Seen (Net.Segments_Skipped) = 2 and then Seen (Net.Transfer_Failed) = 3,
                 "events:" & Seen (Net.Segments_Skipped)'Image & Seen (Net.Transfer_Failed)'Image);
      end;
      Videolib.Readers.Close (Reader);
   end Missed_Segments;

   function Text_Of (Name : String) return String is
      Data   : constant Network_Servers.Bytes_Access := File_Bytes (Name);
      Result : String (1 .. Data'Length);
   begin
      for K in Result'Range loop
         Result (K) := Character'Val (Data (Byte_Offset (K)));
      end loop;
      return Result;
   end Text_Of;

   function Changed (Text, Old, Fresh : String) return String is
      Place : constant Natural := Ada.Strings.Fixed.Index (Text, Old);
   begin
      Assert (Place > 0, "the manifest has " & Old);
      return Text (Text'First .. Place - 1) & Fresh & Text (Place + Old'Length .. Text'Last);
   end Changed;

   --  A time of day as manifests write it.
   function Date (Time : Ada.Calendar.Time) return String is
      Result : String := Ada.Calendar.Formatting.Image (Time, Include_Time_Fraction => True);
   begin
      Result (Result'First + 10) := 'T';
      return Result & "Z";
   end Date;

   procedure Live_Manifest (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Ada.Calendar.Time;
      Server : Network_Servers.Server;
      Wanted : constant Result_Set := Of_File ("files/low.mp4");
      Stream : aliased Net.Stream;
      Reader : Videolib.Readers.Reader;
      Got    : Result_Set;
      Began  : Ada.Calendar.Time;
      Text   : Unbounded_String;
   begin
      Server.Start;
      Serve (Server, "dash_template");
      Serve (Server, "dash_timeline");
      --  Segments by their numbers: each is there once its time has come. The clock of the server is two hours off, as
      --  UTCTiming tells.
      Began := Ada.Calendar.Clock;
      Server.Put_Text ("/time", Date (Began + 7_200.0));
      Server.Put_Text
        ("/dash_template/live.mpd",
         Changed
           (Changed (Text_Of (Folder & "dash_template/index.mpd"), "type=""static""",
                     "type=""dynamic"" availabilityStartTime=""" & Date (Began + 7_200.0 - 4.5)
                     & """ suggestedPresentationDelay=""PT3S"""),
            "<Period", "<UTCTiming schemeIdUri=""urn:mpeg:dash:utc:http-iso:2014"" value=""/time""/><Period"));
      Open (Stream, Reader, Server.Address ("/dash_template/live.mpd"), Low_Only);
      Assert (Net.State (Stream).Is_Live, "it is known to be live");
      Collect (Reader, Got);
      Assert (Ada.Calendar.Clock - Began > 3.0, "the last segments came in time");
      Check_Pictures (Got, Wanted, 0, 80, "the live manifest");
      Videolib.Readers.Close (Reader);

      --  A timeline that grows with every manifest, until the presentation ends.
      Text := +Changed
        (Text_Of (Folder & "dash_timeline/index.mpd"), "type=""static""",
         "type=""dynamic"" availabilityStartTime=""" & Date (Ada.Calendar.Clock - 60.0)
         & """ minimumUpdatePeriod=""PT1S"" suggestedPresentationDelay=""PT60S""");
      Text := +Changed (To_String (Text), "mediaPresentationDuration=""PT8.0S""", "");
      declare
         Pictures : constant String := Changed (To_String (Text), "r=""3""", "r=""1""");
         Sounds   : constant String := Changed (Pictures, "<S d=""47104"" />", "");
      begin
         Server.Put_Text
           ("/dash_timeline/live.mpd",
            Changed (Changed (Sounds, "<S d=""48128"" />", ""), "<S d=""48128"" />", "<S d=""48128"" />"));
      end;
      Open (Stream, Reader, Server.Address ("/dash_timeline/live.mpd"), Low_Only);
      delay 1.5;
      Server.Put_Text ("/dash_timeline/live.mpd", Text_Of (Folder & "dash_timeline/index.mpd"));
      Collect (Reader, Got);
      Check_Pictures (Got, Wanted, 0, 80, "the growing timeline");
      Assert (Got.Sound.Last_Element.Digest = Wanted.Sound.Last_Element.Digest, "with its sound");
      Videolib.Readers.Close (Reader);
   end Live_Manifest;

   --  Open a stream and read it to its end; the status of whichever fails first.
   procedure Run
     (Address : String; Status : out Status_Code; Pictures : out Natural; Events : out Event_Counts;
      Set     : Videolib.Network.Rules.Rule_Set := Quick; Options : Net.Stream_Options := Net.Default_Options)
   is
      Stream : aliased Net.Stream;
      Reader : Videolib.Readers.Reader;
      Packet : Videolib.Packets.Packet;
      Limit  : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (30);
   begin
      Pictures := 0;
      Events := [others => 0];
      Net.Open (Stream, Address, Set, Status, Options);
      if Status /= Ok then
         return;
      end if;
      Videolib.Readers.Open_Feed (Reader, Stream, With_Sound, Videolib.Limits.Default_Limits, Status);
      while Status in Ok | Need_Input loop
         Videolib.Readers.Next_Packet (Reader, Packet, Status);
         if Status = Need_Input then
            Assert (Ada.Real_Time.Clock < Limit, Address & " hangs after" & Pictures'Image & " pictures: "
                    & Net.State (Stream)'Image);
            delay 0.002;
         elsif Status = Ok
           and then Videolib.Packets.Info (Packet).Track = Videolib.Readers.Selected_Video (Reader)
         then
            Pictures := Pictures + 1;
         end if;
      end loop;
      Events := Taken (Stream);
      Videolib.Readers.Close (Reader);
   end Run;

   procedure Breaking (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server   : Network_Servers.Server;
      S        : Status_Code;
      Pictures : Natural;
      Events   : Event_Counts;
      Plain    : Network_Servers.Bytes_Access;
      Began    : Ada.Real_Time.Time;

      procedure Spoil (What : Network_Servers.Resource) is
      begin
         Server.Put ("/hls_ts/2.ts", What);
      end Spoil;
   begin
      Server.Start;
      Serve (Server, "hls_ts");
      Plain := File_Bytes (Folder & "hls_ts/2.ts");
      Run (Server.Address ("/hls_ts/index.m3u8"), S, Pictures, Events);
      Assert (S = End_Of_Stream and then Pictures = 80 and then Events (Net.Transfer_Failed) = 0, "the good one");

      --  Broken off, but the rest can be had.
      Spoil ((Content => Plain, Break_After => 5_000, Breaks => 1, others => <>));
      Run (Server.Address ("/hls_ts/index.m3u8"), S, Pictures, Events);
      Assert (S = End_Of_Stream and then Pictures = 80, "resumed: " & S'Image & Pictures'Image);

      --  Gone: what comes before it plays.
      Server.Remove ("/hls_ts/2.ts");
      Run (Server.Address ("/hls_ts/index.m3u8"), S, Pictures, Events);
      Assert (S = Unreadable and then Pictures = 40, "a missing segment: " & S'Image & Pictures'Image);
      Assert (Events (Net.Transfer_Failed) = 3 and then Events (Net.Stream_Failed) = 1, "its events");

      --  Silent.
      Spoil ((Content => Plain, Stall_After => 1_000, others => <>));
      Began := Ada.Real_Time.Clock;
      Run (Server.Address ("/hls_ts/index.m3u8"), S, Pictures, Events);
      Assert (S = Timed_Out and then Pictures = 40, "a silent segment: " & S'Image & Pictures'Image);
      Assert (Ada.Real_Time.Clock - Began < Ada.Real_Time.Seconds (15), "in time");

      --  Something else: a page, nothing, too much.
      Spoil ((Content => File_Bytes (Folder & "hls_ts/index.m3u8"), others => <>));
      Run (Server.Address ("/hls_ts/index.m3u8"), S, Pictures, Events);
      Assert (S in Unknown_Format | Malformed | Truncated and then Pictures = 40, "a page: " & S'Image);
      Spoil ((Content => Plain, others => <>));
      Run (Server.Address ("/hls_ts/index.m3u8"), S, Pictures, Events,
           (Max_Segment => 8_000, Retries => 1, others => <>));
      Assert (S = Over_Limit, "a segment beyond the limit: " & S'Image);
   end Breaking;

   procedure Refused (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server   : Network_Servers.Server;
      S        : Status_Code;
      Pictures : Natural;
      Events   : Event_Counts;
      Own_Host : constant Videolib.Network.Rules.Rule_Set :=
        (Allow_Other_Hosts => False, Stall_Limit => 1, Retries => 1, others => <>);

      --  The same server under another name.
      function Elsewhere (Path : String) return String is
         Here : constant String := Server.Address (Path);
      begin
         return "http://localhost" & Here (Ada.Strings.Fixed.Index (Here, ":", Ada.Strings.Backward) .. Here'Last);
      end Elsewhere;

      procedure Expect (Path, Text : String; Wanted : Status_Code; Set : Videolib.Network.Rules.Rule_Set := Quick) is
      begin
         Server.Put_Text (Path, Text);
         Run (Server.Address (Path), S, Pictures, Events, Set);
         Assert (S = Wanted, Path & ": " & S'Image & ", not " & Wanted'Image);
      end Expect;

      Four : constant String := Lines ("#EXTINF:2,", "hls_ts/0.ts", "#EXT-X-ENDLIST");
   begin
      Server.Start;
      Serve (Server, "hls_ts");
      Expect ("/good.m3u8", Top & Four, End_Of_Stream, Own_Host);
      Expect ("/other.m3u8", Top & Lines ("#EXTINF:2,", Elsewhere ("/hls_ts/0.ts"), "#EXT-X-ENDLIST"), Invalid_Argument,
              Own_Host);
      Assert (Server.Hits ("/hls_ts/0.ts") = 1, "nothing was asked there");
      Expect ("/key.m3u8", Top & "#EXT-X-KEY:METHOD=AES-128,URI=""" & Elsewhere ("/k") & """" & ASCII.LF & Four,
              Invalid_Argument, Own_Host);
      Expect ("/file.m3u8", Top & Lines ("#EXTINF:2,", "file:///etc/passwd", "#EXT-X-ENDLIST"), Invalid_Argument);
      Server.Put ("/hls_ts/0.ts", (Code => 302, Location => +Elsewhere ("/hls_ts/1.ts"), others => <>));
      Expect ("/redirect.m3u8", Top & Four, Invalid_Argument, Own_Host);
      Assert (Server.Hits ("/hls_ts/1.ts") = 0 and then Server.Hits ("/k") = 0, "still nothing was asked there");
      Expect ("/redirected.m3u8", Top & Four, End_Of_Stream);
      Serve (Server, "hls_ts");
      --  A list of lists that leads to itself, and lists without end.
      Expect ("/loop.m3u8", Lines ("#EXTM3U", "#EXT-X-STREAM-INF:BANDWIDTH=1", "loop.m3u8"), Malformed);
      Expect ("/long.m3u8", Top & [1 .. 200_000 => ASCII.LF], Over_Limit, (Max_Document => 100_000, others => <>));
      Expect ("/empty.m3u8", Top & "#EXT-X-ENDLIST", Malformed);
      Expect ("/nothing.m3u8", "", Unknown_Format);
      Expect ("/protected.m3u8",
              Top & "#EXT-X-KEY:METHOD=SAMPLE-AES,URI=""k"",KEYFORMAT=""com.apple.streamingkeydelivery""" & ASCII.LF
              & Four, Protected_Content);
      Expect ("/protected.mpd",
              Changed (Text_Of (Folder & "dash_template/index.mpd"), "<SegmentTemplate",
                       "<ContentProtection schemeIdUri=""urn:mpeg:dash:mp4protection:2011"" value=""cenc""/>"
                       & "<SegmentTemplate"), Unreadable);
      Run ("http://127.0.0.1:1/x.m3u8", S, Pictures, Events);
      Assert (S = Io_Error, "nobody listens: " & S'Image);
   end Refused;

   --  A live playlist that never changes again ends; one may leave a stream at any time.
   procedure Giving_Up (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server   : Network_Servers.Server;
      S        : Status_Code;
      Pictures : Natural;
      Events   : Event_Counts;
      Began    : Ada.Real_Time.Time;
      Stream   : aliased Net.Stream;
      Token    : Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
      Patient  : constant Videolib.Network.Rules.Rule_Set := (Stall_Limit => 20, others => <>);

      function Spent return Duration is (Ada.Real_Time.To_Duration (Ada.Real_Time.Clock - Began));
   begin
      Server.Start;
      Serve (Server, "hls_ts");
      Serve_Window (Server, 8);
      Server.Put_Text
        ("/dead.m3u8", Lines ("#EXTM3U", "#EXT-X-TARGETDURATION:1", "#EXTINF:1,", "hls_ts/0.ts"));
      Began := Ada.Real_Time.Clock;
      Run (Server.Address ("/dead.m3u8"), S, Pictures, Events);
      Assert (S = Timed_Out and then Pictures = 20, "a dead stream: " & S'Image & Pictures'Image);
      Assert (Spent in 8.0 .. 20.0, "it is given up after" & Spent'Image);

      Server.Put ("/hls_ts/0.ts",
                  (Content => File_Bytes (Folder & "hls_ts/0.ts"), Stall_After => 1_000, others => <>));
      Began := Ada.Real_Time.Clock;
      Net.Open (Stream, Server.Address ("/hls_ts/index.m3u8"), Patient, S, (Open_Limit => 1, others => <>));
      Assert (S = Timed_Out and then Spent < 3.0, "opening is bounded: " & S'Image & Spent'Image);
      declare
         task Canceller;
         task body Canceller is
         begin
            delay 0.3;
            Videolib.Limits.Cancel (Token);
         end Canceller;
      begin
         Began := Ada.Real_Time.Clock;
         Net.Open (Stream, Server.Address ("/hls_ts/index.m3u8"), Patient, S, Token => Token);
         Assert (S = Cancelled and then Spent < 2.0, "opening is cancelled: " & S'Image & Spent'Image);
      end;
      Token := Videolib.Limits.New_Token;
      Serve (Server, "hls_ts");
      Server.Put ("/hls_ts/2.ts",
                  (Content => File_Bytes (Folder & "hls_ts/2.ts"), Stall_After => 1_000, others => <>));
      Net.Open (Stream, Server.Address ("/hls_ts/index.m3u8"), Patient, S, Token => Token);
      Assert (S = Ok, "opens: " & S'Image);
      delay 0.3;
      Began := Ada.Real_Time.Clock;
      Net.Close (Stream);
      Net.Close (Stream);
      Assert (Spent < 8.0, "closing does not wait for the server:" & Spent'Image);
   end Giving_Up;

   --  Damaged segments, playlists' neighbours of every container.
   procedure Damaged (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package Bytes_Random is new Ada.Numerics.Discrete_Random (Interfaces.Unsigned_8);
      Random : Bytes_Random.Generator;
      Server : Network_Servers.Server;

      function Any (Most : Byte_Offset) return Byte_Offset is
        ((Byte_Offset (Bytes_Random.Random (Random)) * 65_536 + Byte_Offset (Bytes_Random.Random (Random)) * 256
          + Byte_Offset (Bytes_Random.Random (Random))) mod Most);

      procedure Try (Name, Index, Victim : String; Runs : Positive) is
         Plain    : constant Network_Servers.Bytes_Access := File_Bytes (Folder & Name & "/" & Victim);
         S        : Status_Code;
         Pictures : Natural;
         Events   : Event_Counts;
      begin
         Serve (Server, Name);
         for K in 1 .. Runs loop
            declare
               Data : Byte_Array := Plain.all;
               Last : constant Byte_Offset := (if K mod 5 = 0 then Any (Data'Last) + 1 else Data'Last);
            begin
               for Hit in 1 .. 1 + K mod 7 loop
                  --  Mostly near the start, where the structure is.
                  Data (1 + Any (if K mod 2 = 0 then Data'Last else Byte_Offset'Min (400, Data'Last))) :=
                    Ada.Streams.Stream_Element (Bytes_Random.Random (Random));
               end loop;
               Server.Put ("/" & Name & "/" & Victim, (Content => Held (Data (1 .. Last)), others => <>));
            end;
            Run (Server.Address ("/" & Name & "/" & Index), S, Pictures, Events);
            Assert (S not in Ok | Invalid_State | Invalid_Argument, Victim & " run" & K'Image & ": " & S'Image);
         end loop;
      end Try;
   begin
      Bytes_Random.Reset (Random, 34);
      Server.Start;
      Try ("hls_ts", "index.m3u8", "1.ts", 25);
      Try ("hls_split", "index.m3u8", "init_1.mp4", 40);
      Try ("hls_split", "index.m3u8", "1_1.m4s", 40);
      Try ("hls_split", "index.m3u8", "2_0.m4s", 20);
      Try ("dash_webm", "index.mpd", "high.webm", 40);
   end Damaged;

   --  An hour of a live stream, as fast as it can be had.
   procedure One_Hour (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Hour     : constant := 1_800;
      Size     : constant := 400;
      Server   : Network_Servers.Server;
      Stream   : aliased Net.Stream;
      Reader   : Videolib.Readers.Reader;
      Packet   : Videolib.Packets.Packet;
      S        : Status_Code;
      Pictures : Natural := 0;
      Sounds   : Natural := 0;
      First    : Natural := 0;
      Early    : Natural_64 := 0;
      Late     : Natural_64;
      Last     : Tick := Tick'First;
      Limit    : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (1_200);
   begin
      Server.Start;
      Serve_Window (Server, Hour + Size);
      Server.Put_Text ("/live.m3u8", Changed (Window (0, Size), Top, Top & Lines ("#EXT-X-START:TIME-OFFSET=0")));
      Open (Stream, Reader, Server.Address ("/live.m3u8"), (Ahead_Bytes => 4_000_000, others => <>));
      loop
         Videolib.Readers.Next_Packet (Reader, Packet, S);
         if S = Need_Input then
            Assert (Ada.Real_Time.Clock < Limit, "it goes on, after" & Pictures'Image & " pictures");
            delay 0.005;
         else
            exit when S /= Ok;
            if Videolib.Packets.Info (Packet).Track = Videolib.Readers.Selected_Video (Reader) then
               Pictures := Pictures + 1;
               Assert (Videolib.Packets.Info (Packet).DTS.Value > Last, "time goes on at picture" & Pictures'Image);
               Last := Videolib.Packets.Info (Packet).DTS.Value;
               --  The window moves on with us.
               if Pictures / 20 > First + Size / 2 and then First + Size < Hour then
                  First := Pictures / 20 - 20;
                  Server.Put_Text
                    ("/live.m3u8", Window (First, Natural'Min (Size, Hour - First), First + Size >= Hour));
               end if;
               if Pictures = 6_000 then
                  Early := Memory_Used;
               end if;
               Assert (Net.State (Stream).Loaded_Bytes < 5_000_000, "no more than allowed is loaded");
            else
               Sounds := Sounds + 1;
            end if;
         end if;
      end loop;
      Late := Memory_Used;
      Assert (S = End_Of_Stream, "ends: " & S'Image);
      Assert (Pictures = Hour * 20, "an hour of pictures:" & Pictures'Image);
      Assert (Sounds in 84_000 .. 85_100, "and of sound:" & Sounds'Image);
      Assert (Last in 3_598 * Second .. 3_602 * Second, "the time at the end:" & Last'Image);
      Assert (Late <= Early + 24 * 1024 * 1024, "the memory stays:" & Early'Image & " then" & Late'Image);
      Videolib.Readers.Close (Reader);
   end One_Hour;

   --  A session waits while the network does, and goes on.
   procedure In_A_Session (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server  : Network_Servers.Server;
      Wanted  : constant Result_Set := Of_File ("files/low.mp4");
      Stream  : aliased Net.Stream;
      Session : Videolib.Playback.Session;
      Frame   : Videolib.Frames.Frame;
      Count   : Natural := 0;
      S       : Status_Code;
      Limit   : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (40);
   begin
      Server.Start;
      Serve (Server, "hls_ts");
      --  The third segment takes 2 seconds, and everything before it is played in 1.
      Server.Put ("/hls_ts/2.ts",
                  (Content => File_Bytes (Folder & "hls_ts/2.ts"), Pause => 0.13, Piece => 1_000, others => <>));
      Net.Open (Stream, Server.Address ("/hls_ts/index.m3u8"), Quick, S);
      Assert (S = Ok, "opens: " & S'Image);
      Videolib.Playback.Open_Feed (Session, Stream, S, (Mode => Videolib.Playback.Asynchronous, others => <>));
      Assert (S = Ok, "the session opens: " & S'Image);
      Videolib.Playback.Set_Rate (Session, 4, 1, S);
      Videolib.Playback.Play (Session, S);
      Assert (S = Ok, "plays: " & S'Image);
      loop
         Videolib.Playback.Poll (Session, Frame, S);
         if S = Ok then
            Count := Count + 1;
         elsif S = Need_Output then
            declare
               Event : Videolib.Playback.Event;
            begin
               loop
                  Videolib.Playback.Next_Event (Session, Event, S);
                  exit when S /= Ok;
               end loop;
            end;
         else
            exit when S /= Would_Block;
            Assert (Ada.Real_Time.Clock < Limit, "it goes on after" & Count'Image & " pictures");
            delay 0.002;
         end if;
      end loop;
      Assert (S = End_Of_Stream and then Count = Natural (Wanted.Pictures.Length),
              "ends: " & S'Image & Count'Image);
      Videolib.Playback.Close (Session);
   end In_A_Session;

   overriding function Name (T : Test_Case) return AUnit.Message_String is
     (AUnit.Format ("live streams"));

   overriding procedure Register_Tests (T : in out Test_Case) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Damaged'Access, "M34-02 damaged segments end in a status");
      if not Build_Options.With_AVC then
         return;   --  the streams served are H.264
      end if;
      Register_Routine (T, Live_Playlist'Access, "M34-01 a live playlist plays while it grows");
      Register_Routine (T, Missed_Segments'Access, "M34-02 segments of a live stream that are gone are skipped");
      Register_Routine (T, Live_Manifest'Access, "M34-01 live manifests play while time goes on");
      Register_Routine (T, In_A_Session'Access, "M34-01 a session plays a stream and waits when the network does");
      Register_Routine (T, Breaking'Access, "M34-02 segments that break off, are missing or never end");
      Register_Routine (T, Refused'Access, "M34-02 forbidden hosts, endless lists and protected streams are refused");
      Register_Routine (T, Giving_Up'Access, "M34-02 dead streams end, and waiting can be ended");
      Register_Routine (T, One_Hour'Access, "M34-03 an hour of a live stream needs no more memory than its start");
   end Register_Tests;

end Videolib.Testing.Test_Live_Streams;
