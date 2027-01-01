with Ada.Streams;
with Ada.Strings.Unbounded;
with AUnit.Assertions;
with CryptoLib.Ciphers;
with CryptoLib.Errors;
with Interfaces;
with Videolib.Testing.Build_Options;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Readers;
with Videolib.Testing.Network_Media;
with Videolib.Testing.Network_Servers;

package body Videolib.Testing.Test_Network_Streams is

   use Ada.Strings.Unbounded;
   use AUnit.Assertions;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Streams.Stream_Element_Offset;
   use type CryptoLib.Errors.Status;
   use type Interfaces.Unsigned_64;
   use Videolib.Testing.Network_Media;
   use type Net.Event_Kind;

   procedure Same_As_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : Network_Servers.Server;
      Low    : constant Result_Set := Of_File ("files/low.mp4");
      High   : constant Result_Set := Of_File ("files/high.mp4");
   begin
      Assert (Natural (Low.Pictures.Length) = 80 and then Low.Pictures (1).Width = 64
              and then High.Pictures (1).Width = 128 and then Low.Loudness > 0.05, "the files are as expected");
      Server.Start;
      Serve (Server, "hls_ts");
      Serve (Server, "hls_split");
      Serve (Server, "dash_template");
      Serve (Server, "dash_timeline");
      Serve (Server, "dash_list");
      Compare (Of_Stream (Server.Address ("/hls_ts/index.m3u8")), Low, "HLS with transport streams");
      Compare (Of_Stream (Server.Address ("/hls_split/index.m3u8"), Low_Only), Low, "HLS with MP4 and its own sound");
      Compare (Of_Stream (Server.Address ("/hls_split/index.m3u8"), High_Only), High, "HLS, the better quality");
      --  By its equal lengths, FFmpeg's fifth segment of sound begins behind the end.
      Compare (Of_Stream (Server.Address ("/dash_template/index.mpd"), Low_Only), Low, "DASH with a template",
               Missing_Sound => 1);
      Compare (Of_Stream (Server.Address ("/dash_timeline/index.mpd"), High_Only), High, "DASH with a timeline");
      Compare (Of_Stream (Server.Address ("/dash_list/index.mpd"), Low_Only), Low, "DASH with a list of ranges");
   end Same_As_Files;

   procedure Same_As_WebM (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : Network_Servers.Server;
      Got    : Result_Set;
      Wanted : Result_Set;
   begin
      Server.Start;
      Serve (Server, "dash_webm");
      Got := Of_Stream (Server.Address ("/dash_webm/index.mpd"), Low_Only);
      Wanted := Of_File ("dash_webm/low.webm");
      --  Its sound is Opus.
      Assert ((if Build_Options.Patented then Natural (Got.Sound.Length) = 401 and then Got.Loudness > 0.05
               else Got.Sound.Is_Empty),
              "all sound:" & Got.Sound.Length'Image);
      Wanted.Sound := Got.Sound;
      Wanted.Loudness := Got.Loudness;
      Compare (Got, Wanted, "DASH with WebM");
   end Same_As_WebM;

   Top : constant String := Lines ("#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:2");

   --  The segment of a transport stream, encrypted as a whole.
   function Encrypted (Plain, Key, Vector : Byte_Array) return Network_Servers.Bytes_Access is
      Padding : constant Byte_Offset := 16 - Plain'Length mod 16;
      Fill    : constant Byte_Array (1 .. Padding) := [others => Ada.Streams.Stream_Element (Padding)];
      Whole   : constant Byte_Array := Plain & Fill;
      Result  : Byte_Array (Whole'Range);
   begin
      Assert (CryptoLib.Ciphers.Encrypt_CBC_Raw ("aes128-cbc", Key, Vector, Whole, Result) = CryptoLib.Errors.Ok,
              "encrypts");
      return Held (Result);
   end Encrypted;

   procedure Encrypted_Segments (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : Network_Servers.Server;
      Key    : constant Byte_Array (1 .. 16) := [for K in 1 .. 16 => Ada.Streams.Stream_Element (K * 13)];
      Other  : constant Byte_Array (1 .. 16) := [for K in 1 .. 16 => Ada.Streams.Stream_Element (K * 7 + 1)];
      Vector : Byte_Array (1 .. 16) := [others => 0];
      List   : Unbounded_String := To_Unbounded_String (Top & Lines ("#EXT-X-MEDIA-SEQUENCE:7"));
   begin
      Server.Start;
      Server.Put ("/one.key", (Content => Held (Key), others => <>));
      Server.Put ("/two.key", (Content => Held (Other), others => <>));
      for K in 0 .. 3 loop
         --  The first two by their sequence numbers, the third with a vector of its own, the last in the clear.
         case K is
            when 0 => Append (List, "#EXT-X-KEY:METHOD=AES-128,URI=""one.key""" & ASCII.LF);
            when 2 => Append (List, "#EXT-X-KEY:METHOD=AES-128,URI=""two.key"",IV=0x000000000000000000000000000000FF"
                              & ASCII.LF);
            when 3 => Append (List, "#EXT-X-KEY:METHOD=NONE" & ASCII.LF);
            when others => null;
         end case;
         Vector (16) := (if K = 2 then 255 else Ada.Streams.Stream_Element (7 + K));
         declare
            Plain : constant Network_Servers.Bytes_Access := File_Bytes (Folder & "hls_ts/" & Image (K) & ".ts");
         begin
            Server.Put
              ("/" & Image (K),
               (Content =>
                  (if K = 3 then Plain else Encrypted (Plain.all, (if K = 2 then Other else Key), Vector)),
                others  => <>));
         end;
         Append (List, Lines ("#EXTINF:2,", Image (K)));
      end loop;
      Append (List, "#EXT-X-ENDLIST");
      Server.Put_Text ("/index.m3u8", To_String (List));
      Compare (Of_Stream (Server.Address ("/index.m3u8")), Of_File ("files/low.mp4"), "encrypted segments");
      Assert (Server.Hits ("/one.key") = 1 and then Server.Hits ("/two.key") = 1, "each key is fetched once");
      --  A wrong key, and none.
      Server.Put ("/one.key", (Content => Held (Other), others => <>));
      declare
         Stream : Net.Stream;
         S      : Status_Code;
      begin
         Net.Open (Stream, Server.Address ("/index.m3u8"), Quick, S);
         Assert (S in Malformed | Unknown_Format | Truncated, "a wrong key: " & S'Image);
         Server.Put ("/one.key", (Content => Held (Other (1 .. 15)), others => <>));
         Net.Open (Stream, Server.Address ("/index.m3u8"), Quick, S);
         Assert (S = Malformed, "a short key: " & S'Image);
         Server.Remove ("/one.key");
         Net.Open (Stream, Server.Address ("/index.m3u8"), Quick, S);
         Assert (S = Unreadable, "no key: " & S'Image);
      end;
   end Encrypted_Segments;

   --  The pictures of a second recording follow those of the first, though its clock starts anew.
   procedure Joined_Recordings (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : Network_Servers.Server;
      List   : Unbounded_String := To_Unbounded_String (Top);
      Got    : Result_Set;
      Wanted : constant Result_Set := Of_File ("files/low.mp4");
      Better : constant Result_Set := Of_File ("files/high.mp4");
   begin
      Server.Start;
      Serve (Server, "hls_ts");
      Serve (Server, "hls_split");
      for K in 0 .. 3 loop
         Append (List, Lines ("#EXTINF:2,", "hls_ts/" & Image (K) & ".ts"));
      end loop;
      Append (List, "#EXT-X-DISCONTINUITY" & ASCII.LF);
      for K in 0 .. 3 loop
         Append (List, Lines ("#EXTINF:2,", "hls_ts/" & Image (K) & ".ts"));
      end loop;
      --  Another coding and another container; it has no sound.
      Append (List, "#EXT-X-DISCONTINUITY" & ASCII.LF & "#EXT-X-MAP:URI=""hls_split/init_1.mp4""" & ASCII.LF);
      for K in 0 .. 3 loop
         Append (List, Lines ("#EXTINF:2,", "hls_split/1_" & Image (K) & ".m4s"));
      end loop;
      Append (List, "#EXT-X-ENDLIST");
      Server.Put_Text ("/index.m3u8", To_String (List));
      Got := Of_Stream (Server.Address ("/index.m3u8"));
      Assert (Got.Status = End_Of_Stream and then Got.Damaged = 0, "ends: " & Got.Status'Image);
      Assert (Natural (Got.Pictures.Length) = 240, "pictures:" & Got.Pictures.Length'Image);
      for K in 1 .. 240 loop
         declare
            Source : constant Unit :=
              (if K > 160 then Better.Pictures (K - 160) else Wanted.Pictures ((K - 1) mod 80 + 1));
         begin
            Assert (Got.Pictures (K).Digest = Source.Digest and then Got.Pictures (K).Width = Source.Width,
                    "picture" & K'Image);
            Assert (abs (Got.Pictures (K).Time - Tick (K - 1) * (Second / 10)) < Second / 10,
                    "time of picture" & K'Image & Got.Pictures (K).Time'Image);
            Assert (K = 1 or else abs (Got.Pictures (K).Time - Got.Pictures (K - 1).Time - Second / 10) < Second / 20,
                    "distance before picture" & K'Image);
         end;
      end loop;
      Assert (Natural (Got.Sound.Length) in 370 .. 378, "sound of both:" & Got.Sound.Length'Image);
   end Joined_Recordings;

   --  Sound as bare frames, whose time stands in an ID3 tag.
   procedure Bare_Sound (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server  : Network_Servers.Server;
      Reader  : Videolib.Readers.Reader;
      Packet  : Videolib.Packets.Packet;
      S       : Status_Code;
      List    : Unbounded_String := To_Unbounded_String (Top & Lines ("#EXT-X-PLAYLIST-TYPE:VOD"));
      Bytes   : constant Fillable := new Byte_Array (1 .. 100_000);
      Last    : Byte_Offset := 0;
      Count   : Natural := 0;
      Segment : Natural := 0;
      --  The first packet's time in units of 90 kHz: 7.5 seconds before the clock starts anew, too far from the
      --  pictures' clock to be the same one.
      Origin  : constant := 2 ** 33 - 675_000;

      procedure Put (Data : Byte_Array) is
      begin
         Bytes (Last + 1 .. Last + Data'Length) := Data;
         Last := Last + Data'Length;
      end Put;

      procedure Begin_Segment is
         Owner : constant String := "com.apple.streaming.transportStreamTimestamp";
         Time  : Interfaces.Unsigned_64 :=
           (Origin + Interfaces.Unsigned_64 (Count) * 1024 * 90_000 / 24_000) mod 2 ** 33;
         Tag   : Byte_Array (1 .. 20 + Owner'Length + 9) := [others => 0];
      begin
         Last := 0;
         Tag (1 .. 4) := [16#49#, 16#44#, 16#33#, 4];
         Tag (10) := Owner'Length + 19;
         Tag (11 .. 14) := [Character'Pos ('P'), Character'Pos ('R'), Character'Pos ('I'), Character'Pos ('V')];
         Tag (18) := Owner'Length + 9;
         for K in Owner'Range loop
            Tag (20 + Byte_Offset (K)) := Character'Pos (Owner (K));
         end loop;
         for K in reverse Tag'Last - 7 .. Tag'Last loop
            Tag (K) := Ada.Streams.Stream_Element (Time and 255);
            Time := Interfaces.Shift_Right (Time, 8);
         end loop;
         Put (Tag);
      end Begin_Segment;

      procedure End_Segment is
      begin
         Server.Put ("/" & Image (Segment) & ".aac", (Content => Held (Bytes (1 .. Last)), others => <>));
         Append (List, Lines ("#EXTINF:2,", Image (Segment) & ".aac"));
         Segment := Segment + 1;
      end End_Segment;
   begin
      Server.Start;
      Serve (Server, "hls_split");
      Videolib.Readers.Open_File (Reader, Folder & "files/low.mp4", With_Sound, Videolib.Limits.Default_Limits, S);
      Begin_Segment;
      loop
         Videolib.Readers.Next_Packet (Reader, Packet, S);
         exit when S /= Ok;
         if Videolib.Packets.Info (Packet).Track /= Videolib.Readers.Selected_Video (Reader) then
            if Count > 0 and then Count mod 47 = 0 then
               End_Segment;
               Begin_Segment;
            end if;
            declare
               Data : constant Byte_Array := Videolib.Packets.Payload (Packet);
               Size : constant Byte_Offset := Data'Length + 7;
            begin
               --  ADTS: AAC LC, 24 kHz, one channel.
               Put ([16#FF#, 16#F1#, 16#58#, 16#40# or Ada.Streams.Stream_Element (Size / 2 ** 11),
                     Ada.Streams.Stream_Element (Size / 8 mod 256),
                     Ada.Streams.Stream_Element (Size mod 8 * 32) or 16#1F#, 16#FC#] & Data);
            end;
            Count := Count + 1;
         end if;
      end loop;
      End_Segment;
      Videolib.Readers.Close (Reader);
      Append (List, "#EXT-X-ENDLIST");
      Server.Put_Text ("/sound.m3u8", To_String (List));
      Server.Put_Text
        ("/index.m3u8",
         Lines ("#EXTM3U", "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=""a"",NAME=""x"",LANGUAGE=""da"",URI=""sound.m3u8""",
                "#EXT-X-STREAM-INF:BANDWIDTH=60000,CODECS=""avc1.64000a,mp4a.40.2"",AUDIO=""a""",
                "hls_split/0.m3u8"));
      --  The clock of the sound has nothing to do with that of the pictures, so its start is that of the segment.
      Compare (Of_Stream (Server.Address ("/index.m3u8")), Of_File ("files/low.mp4"), "bare sound",
               Slack => 45_000_000);
   end Bare_Sound;

   procedure Seeking (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : Network_Servers.Server;
      Wanted : constant Result_Set := Of_File ("files/low.mp4");

      procedure Try (Address : String) is
         Stream : aliased Net.Stream;
         Reader : Videolib.Readers.Reader;
         Result : Videolib.Readers.Seek_Result;
         Got    : Result_Set;
         S      : Status_Code;

         procedure Go (Target : Tick; Mode : Videolib.Readers.Seek_Mode; First : Natural; Most : Natural) is
            What : constant String := Address & " to" & Target'Image & " " & Mode'Image;
         begin
            Videolib.Readers.Seek (Reader, Videolib.Readers.Selected_Video (Reader), Target, Mode, Result, S);
            if First = 0 then
               Assert (S = End_Of_Stream, What & ": " & S'Image);
               return;
            end if;
            Assert (S = Ok, What & ": " & S'Image);
            Collect (Reader, Got, Most);
            Assert (Got.Pictures (1).Digest = Wanted.Pictures (First).Digest,
                    What & " begins with another picture, at" & Got.Pictures (1).Time'Image);
            Assert (abs (Got.Pictures (1).Time - Wanted.Pictures (First).Time) < Second / 10, What & ": time");
            Assert (Most < 80 or else Natural (Got.Pictures.Length) = 81 - First,
                    What & ": pictures" & Got.Pictures.Length'Image);
            for K in 1 .. Got.Pictures.Last_Index loop
               Assert (Got.Pictures (K).Digest = Wanted.Pictures (First + K - 1).Digest, What & ": picture" & K'Image);
            end loop;
            if Most >= 80 then
               --  Sound from a little before the point, up to the end.
               Assert (Got.Sound (1).Time - Got.Pictures (1).Time in -Second * 3 / 10 .. 0,
                       What & ": sound begins at" & Got.Sound (1).Time'Image);
               Assert (Got.Sound.Last_Element.Digest
                         = Wanted.Sound (Wanted.Sound.Last_Index - (if Got.Sound.Last_Element.Digest
                                                                       = Wanted.Sound.Last_Element.Digest then 0
                                                                    else 1)).Digest,
                       What & ": sound to the end");
            end if;
         end Go;
      begin
         Open (Stream, Reader, Address, Low_Only);
         Go (5 * Second, Videolib.Readers.Previous_Sync, 41, 100);
         Go (1 * Second, Videolib.Readers.Previous_Sync, 1, 100);
         Go (0, Videolib.Readers.Previous_Sync, 1, 5);
         Go (3 * Second, Videolib.Readers.Next_Sync, 41, 5);
         Go (7 * Second, Videolib.Readers.Next_Sync, 0, 5);
         Go (100 * Second, Videolib.Readers.Previous_Sync, 61, 100);
         Go (0, Videolib.Readers.Previous_Sync, 1, 100);
         Videolib.Readers.Close (Reader);
      end Try;
   begin
      Server.Start;
      for Name of Unbounded_List'[+"hls_ts", +"hls_split", +"dash_template", +"dash_timeline", +"dash_list"] loop
         Serve (Server, To_String (Name));
         Try (Server.Address
                ("/" & To_String (Name) & "/index" & (if Element (Name, 1) = 'h' then ".m3u8" else ".mpd")));
      end loop;
   end Seeking;

   --  The number of pictures as wide as Width, and that all follow each other.
   procedure Check_Line (Got : Result_Set; What : String; Narrow, Wide : out Natural) is
   begin
      Narrow := 0;
      Wide := 0;
      Assert (Got.Status = End_Of_Stream and then Got.Damaged = 0, What & " ends: " & Got.Status'Image);
      Assert (Natural (Got.Pictures.Length) = 80, What & ": pictures" & Got.Pictures.Length'Image);
      for K in 1 .. 80 loop
         Assert (abs (Got.Pictures (K).Time - Tick (K - 1) * (Second / 10)) < 2_000_000,
                 What & ": time of picture" & K'Image & Got.Pictures (K).Time'Image);
         if Got.Pictures (K).Width = 64 then
            Narrow := Narrow + 1;
         else
            Wide := Wide + 1;
         end if;
      end loop;
   end Check_Line;

   procedure Qualities (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : Network_Servers.Server;

      procedure Try (Address : String) is
         Stream  : aliased Net.Stream;
         Reader  : Videolib.Readers.Reader;
         Options : Net.Stream_Options := (Ahead => 3 * Second, First_Bandwidth => 1_000, others => <>);
         Got     : Result_Set;
         Narrow  : Natural;
         Wide    : Natural;
         Change  : Net.Event;
         Found   : Boolean;
         Changes : Natural := 0;
      begin
         --  It begins low and rises once the throughput is known.
         Open (Stream, Reader, Address, Options);
         Assert (Natural (Net.Qualities (Stream).Length) = 2 and then Net.Qualities (Stream) (1).Width = 64
                 and then Net.Qualities (Stream) (2).Width = 128
                 and then Net.Qualities (Stream) (1).Bandwidth < Net.Qualities (Stream) (2).Bandwidth,
                 Address & ": the qualities are listed");
         Collect (Reader, Got);
         Check_Line (Got, Address & " rising", Narrow, Wide);
         Assert (Narrow > 0 and then Wide > 0 and then Narrow mod 20 = 0,
                 Address & ": narrow" & Narrow'Image & " wide" & Wide'Image);
         loop
            Net.Take_Event (Stream, Change, Found);
            exit when not Found;
            if Change.Kind = Net.Quality_Changed then
               Changes := Changes + 1;
               Assert (Change.Detail = 2, "the event names the quality");
            end if;
         end loop;
         Assert (Changes = 1, Address & ": changes" & Changes'Image);
         Assert (Net.State (Stream).Current = 2 and then Net.State (Stream).Throughput > 0
                 and then not Net.State (Stream).Is_Live, "the state tells");
         Videolib.Readers.Close (Reader);

         --  The caller's choice holds.
         Options := (Ahead => Second, others => <>);
         Open (Stream, Reader, Address, High_Only);
         Net.Choose (Stream, 1);
         Videolib.Readers.Close (Reader);
         Options.Adapt := False;
         Options.First_Bandwidth := 1_000;
         Got := Of_Stream (Address, Options);
         Check_Line (Got, Address & " without changes", Narrow, Wide);
         Assert (Wide = 0, Address & ": nothing changes by itself");
         Got := Of_Stream (Address, Low_Only);
         Check_Line (Got, Address & " with a bound", Narrow, Wide);
         Assert (Wide = 0, Address & ": the bound holds");
      end Try;
   begin
      Server.Start;
      Serve (Server, "hls_split");
      Serve (Server, "dash_timeline");
      Serve (Server, "dash_webm");
      Try (Server.Address ("/hls_split/index.m3u8"));
      Try (Server.Address ("/dash_timeline/index.mpd"));
      Try (Server.Address ("/dash_webm/index.mpd"));
   end Qualities;

   --  When the network becomes slow, the quality goes down before the picture stops.
   procedure Falling_Quality (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : Network_Servers.Server;
      Got    : Result_Set;
      Narrow : Natural;
      Wide   : Natural;
   begin
      Server.Start;
      Serve (Server, "hls_split");
      for K in 0 .. 3 loop
         --  About 80 kbit/s: enough for the low quality only.
         Server.Put ("/hls_split/1_" & Image (K) & ".m4s",
                     (Content => File_Bytes (Folder & "hls_split/1_" & Image (K) & ".m4s"), Pause => 0.1,
                      Piece   => 1_000, others => <>));
      end loop;
      Got := Of_Stream (Server.Address ("/hls_split/index.m3u8"),
                        (First_Bandwidth => 10_000_000, Ahead => 12 * Second, others => <>));
      Check_Line (Got, "falling", Narrow, Wide);
      Assert (Got.Pictures (1).Width = 128 and then Narrow > 0, "narrow" & Narrow'Image & " wide" & Wide'Image);
   end Falling_Quality;

   overriding function Name (T : Test_Case) return AUnit.Message_String is
     (AUnit.Format ("network streams"));

   overriding procedure Register_Tests (T : in out Test_Case) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Same_As_WebM'Access, "M34-01 DASH with WebM gives the pictures and sound of the files");
      if not Build_Options.Patented then
         return;   --  the streams served are H.264
      end if;
      Register_Routine (T, Same_As_Files'Access, "M34-01 HLS and DASH give the pictures and sound of the files");
      Register_Routine (T, Encrypted_Segments'Access, "M34-01 segments encrypted with AES-128 play");
      Register_Routine (T, Joined_Recordings'Access, "M34-01 recordings joined by a discontinuity follow each other");
      Register_Routine (T, Bare_Sound'Access, "M34-01 sound of its own as bare AAC frames plays");
      Register_Routine (T, Seeking'Access, "M34-01 seeks in HLS and DASH reach the pictures of the file");
      Register_Routine (T, Qualities'Access, "M34-01 the quality rises without a gap, and the caller may choose it");
      Register_Routine (T, Falling_Quality'Access, "M34-02 the quality falls when the network is slow");
   end Register_Tests;

end Videolib.Testing.Test_Network_Streams;
