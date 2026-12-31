with Ada.Containers.Vectors;
with Ada.Real_Time;
with Ada.Streams;
with Audiolib.Buffers;
with AUnit.Assertions;
with Videolib.Audio;
with Videolib.Decoders;
with Videolib.Elementary_Streams;
with Videolib.Feeds;
with Videolib.Frames;
with Videolib.Internal.Network.Block_Ciphers;
with Videolib.Internal.Network.File_Indexes;
with Videolib.Internal.Network.Playlists;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Playback;
with Videolib.Players;
with Videolib.Readers;
with Videolib.Sound_Frames;
with Videolib.Sources;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Network_Media;
with Videolib.Testing.Network_Servers;
with Videolib.Timestamps;

package body Videolib.Testing.Test_Feeds is

   use AUnit.Assertions;
   use Videolib.Testing.Network_Media;
   use type Ada.Containers.Count_Type;
   use type Ada.Real_Time.Time;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Streams.Stream_Element_Offset;
   use type Videolib.Feeds.Sync_Choice;
   use type Videolib.Players.Player_State;
   package File_Indexes renames Videolib.Internal.Network.File_Indexes;

   Movie : constant String := (if Build_Options.With_AVC then "files/low.mp4" else "rtp/mpeg4.mkv");

   package Packet_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Packets.Packet, Videolib.Packets."=");

   --  The packets of a file, handed out from memory.
   --  @field Hesitate Answer Need_Input before every such packet; 0 for never.
   type Memory_Feed is limited new Videolib.Feeds.Packet_Feed with record
      Info     : Videolib.Metadata.Media_Info;
      Packets  : Packet_Vectors.Vector;
      Next     : Positive := 1;
      Hesitate : Natural := 0;
      Waited   : Boolean := False;
      Failure  : Status_Code := Ok;
   end record;

   overriding procedure Describe
     (Feed : in out Memory_Feed; Info : out Videolib.Metadata.Media_Info; Status : out Status_Code);
   overriding procedure Next_Packet
     (Feed : in out Memory_Feed; Packet : out Videolib.Packets.Packet; Status : out Status_Code);
   overriding procedure Seek
     (Feed   : in out Memory_Feed; Track : Track_Id; Target : Tick; Choice : Videolib.Feeds.Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp; Status : out Status_Code);

   overriding procedure Describe
     (Feed : in out Memory_Feed; Info : out Videolib.Metadata.Media_Info; Status : out Status_Code) is
   begin
      Info := Feed.Info;
      Status := Feed.Failure;
   end Describe;

   overriding procedure Next_Packet
     (Feed : in out Memory_Feed; Packet : out Videolib.Packets.Packet; Status : out Status_Code) is
   begin
      Packet := Videolib.Packets.Null_Packet;
      if Feed.Next > Feed.Packets.Last_Index then
         Status := End_Of_Stream;
      elsif Feed.Hesitate > 0 and then Feed.Next mod Feed.Hesitate = 0 and then not Feed.Waited then
         Feed.Waited := True;
         Status := Need_Input;
      else
         Feed.Waited := False;
         Packet := Feed.Packets (Feed.Next);
         Feed.Next := Feed.Next + 1;
         Status := Ok;
      end if;
   end Next_Packet;

   overriding procedure Seek
     (Feed   : in out Memory_Feed; Track : Track_Id; Target : Tick; Choice : Videolib.Feeds.Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp; Status : out Status_Code) is
   begin
      Landed := Videolib.Timestamps.Unknown;
      Status := End_Of_Stream;
      for K in 1 .. Feed.Packets.Last_Index loop
         declare
            Info : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Feed.Packets (K));
         begin
            if Info.Track = Track and then Info.Random_Access then
               exit when Choice = Videolib.Feeds.At_Or_Before and then Info.PTS.Value > Target and then Status = Ok;
               if Choice = Videolib.Feeds.At_Or_Before or else Info.PTS.Value >= Target then
                  Landed := Info.PTS;
                  Feed.Next := K;
                  Status := Ok;
                  exit when Choice = Videolib.Feeds.At_Or_After;
               end if;
            end if;
         end;
      end loop;
   end Seek;

   --  Append the packets of a file, moved by Shift seconds.
   procedure Load (Feed : in out Memory_Feed; Name : String; Shift : Tick := 0) is
      Reader : Videolib.Readers.Reader;
      Packet : Videolib.Packets.Packet;
      Info   : Videolib.Metadata.Media_Info;
      First  : Boolean := Shift > 0;
      S      : Status_Code;
   begin
      Videolib.Readers.Open_File (Reader, Folder & Name, With_Sound, Videolib.Limits.Default_Limits, S);
      Assert (S = Ok, Name & " opens: " & S'Image);
      Info := Videolib.Readers.Inspect (Reader);
      if Shift = 0 then
         Feed.Info := Info;
      end if;
      loop
         Videolib.Readers.Next_Packet (Reader, Packet, S);
         exit when S /= Ok;
         declare
            Item : Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);

            procedure Move (Time : in out Videolib.Timestamps.Timestamp) is
            begin
               if Time.Known then
                  Time.Value := Time.Value
                    + Shift * Tick (Item.Time_Base.Denominator) / Tick (Item.Time_Base.Numerator);
               end if;
            end Move;
         begin
            Move (Item.PTS);
            Move (Item.DTS);
            Videolib.Packets.Set_Info (Packet, Item);
            if First and then Item.Track = Videolib.Readers.Selected_Video (Reader) then
               First := False;
               for T of Info.Tracks loop
                  if T.Id = Item.Track then
                     declare
                        Setup : Byte_Array (1 .. Byte_Offset (T.Codec_Private.Length));
                     begin
                        for K in Setup'Range loop
                           Setup (K) := T.Codec_Private.Element (Natural (K) - 1);
                        end loop;
                        Videolib.Packets.Set_New_Headers (Packet, Setup, S);
                        Assert (S = Ok, "the headers are attached: " & S'Image);
                     end;
                  end if;
               end loop;
            end if;
         end;
         Feed.Packets.Append (Packet);
      end loop;
      Assert (S = End_Of_Stream, Name & " ends: " & S'Image);
      Videolib.Readers.Close (Reader);
   end Load;

   procedure Like_A_File (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Feed   : aliased Memory_Feed;
      Reader : Videolib.Readers.Reader;
      Wanted : constant Result_Set := Of_File (Movie);
      Got    : Result_Set;
      Landed : Videolib.Readers.Seek_Result;
      S      : Status_Code;
   begin
      Load (Feed, Movie);
      Feed.Hesitate := 3;
      Videolib.Readers.Open_Feed (Reader, Feed, With_Sound, Videolib.Limits.Default_Limits, S);
      Assert (S = Ok, "opens: " & S'Image);
      Collect (Reader, Got);
      Compare (Got, Wanted, "a feed of a file's packets");
      Videolib.Readers.Seek
        (Reader, Videolib.Readers.Selected_Video (Reader), 0, Videolib.Readers.Previous_Sync, Landed, S);
      Assert (S = Ok and then Landed.Sync_Time.Known, "seeks: " & S'Image);
      Collect (Reader, Got);
      Assert (Got.Pictures.Length = Wanted.Pictures.Length, "everything comes again");
      Videolib.Readers.Close (Reader);
   end Like_A_File;

   procedure Changing_Headers (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Feed   : aliased Memory_Feed;
      Reader : Videolib.Readers.Reader;
      Got    : Result_Set;
      Low, High : Result_Set;
      S      : Status_Code;
   begin
      if not Build_Options.With_AVC then
         return;
      end if;
      Low := Of_File ("files/low.mp4");
      High := Of_File ("files/high.mp4");
      Load (Feed, "files/low.mp4");
      Load (Feed, "files/high.mp4", 8);
      Videolib.Readers.Open_Feed (Reader, Feed, With_Sound, Videolib.Limits.Default_Limits, S);
      Assert (S = Ok, "opens: " & S'Image);
      Collect (Reader, Got);
      Assert (Got.Status = End_Of_Stream and then Got.Pictures.Length = Low.Pictures.Length + High.Pictures.Length,
              "all pictures of both:" & Got.Pictures.Length'Image & " " & Got.Status'Image);
      for K in 1 .. Low.Pictures.Last_Index loop
         Assert (Got.Pictures (K).Digest = Low.Pictures (K).Digest, "small picture" & K'Image);
      end loop;
      for K in 1 .. High.Pictures.Last_Index loop
         Assert (Got.Pictures (Low.Pictures.Last_Index + K).Digest = High.Pictures (K).Digest
                 and then Got.Pictures (Low.Pictures.Last_Index + K).Width = 128, "large picture" & K'Image);
      end loop;
      Videolib.Readers.Close (Reader);
   end Changing_Headers;

   --  Headers of another rate are refused, and the sound of the old kind goes on.
   procedure Refused_Headers (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Feed    : aliased Memory_Feed;
      Sound   : Videolib.Audio.Audio_Decoder;
      Samples : Audiolib.Buffers.Buffer;
      Other   : Videolib.Packets.Packet;
      Before, Start : Tick := 0;
      S       : Status_Code;
      Tried   : Natural := 0;
   begin
      --  The file with AAC sound has H.264 pictures.
      if not Build_Options.With_AVC then
         return;
      end if;
      Load (Feed, "files/low.mp4");
      for Track of Feed.Info.Tracks loop
         if Track.Codec = AAC then
            Sound.Configure (Track, S);
            Assert (S = Ok, "the sound is set up: " & S'Image);
            for P of Feed.Packets loop
               if Videolib.Packets.Info (P).Track = Track.Id and then Tried < 6 then
                  Tried := Tried + 1;
                  if Tried = 4 then
                     --  AAC LC, two channels, 32000 samples a second.
                     Other := P;
                     Videolib.Packets.Set_New_Headers (Other, [16#12#, 16#90#], S);
                     Assert (S = Ok, "other headers");
                     Sound.Decode (Other, Samples, Start, S);
                     Assert (S in Unsupported_Feature | Malformed, "another rate: " & S'Image);
                  end if;
                  Sound.Decode (P, Samples, Start, S);
                  Assert (S = Ok, "packet" & Tried'Image & " after other headers: " & S'Image);
                  Assert (Tried <= 4 or else (Samples.Frames > 0 and then Start > Before), "its sound and time");
                  Before := Start;
               end if;
            end loop;
         end if;
      end loop;
      Assert (Tried = 6, "there was sound");
   end Refused_Headers;

   procedure Bad_Feeds (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Check (Feed : aliased in out Memory_Feed; Wanted : Status_Code; What : String) is
         Reader : Videolib.Readers.Reader;
         S      : Status_Code;
      begin
         Videolib.Readers.Open_Feed (Reader, Feed, With_Sound, Videolib.Limits.Default_Limits, S);
         Assert (S = Wanted, What & " gives " & S'Image);
         Videolib.Readers.Close (Reader);
      end Check;

      Feed   : aliased Memory_Feed;
      Whole  : Videolib.Metadata.Media_Info;
      Reader : Videolib.Readers.Reader;
      Landed : Videolib.Readers.Seek_Result;
      S      : Status_Code;
   begin
      Check (Feed, Unsupported_Codec, "a feed without tracks");
      Load (Feed, Movie);
      Whole := Feed.Info;
      Feed.Failure := Need_Input;
      Check (Feed, Need_Input, "a feed that doesn't know yet");
      Feed.Failure := Io_Error;
      Check (Feed, Io_Error, "a feed that fails");
      Feed.Failure := Ok;
      Feed.Info.Tracks (1).Id := No_Track;
      Check (Feed, Malformed, "a track without an identifier");
      Feed.Info := Whole;
      Feed.Info.Tracks (2).Id := Whole.Tracks (1).Id;
      Check (Feed, Malformed, "two tracks with one identifier");
      Feed.Info := Whole;
      Feed.Info.Seekable := False;
      Videolib.Readers.Open_Feed (Reader, Feed, With_Sound, Videolib.Limits.Default_Limits, S);
      Assert (S = Ok, "opens: " & S'Image);
      Videolib.Readers.Seek
        (Reader, Videolib.Readers.Selected_Video (Reader), 0, Videolib.Readers.Previous_Sync, Landed, S);
      Assert (S = Not_Seekable, "a feed that can't seek: " & S'Image);
      Videolib.Readers.Close (Reader);
   end Bad_Feeds;

   procedure Sessions (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Wanted : constant Result_Set := Of_File (Movie);

      --  Play to the end at four times the speed, and count the pictures.
      procedure Run (Session : in out Videolib.Playback.Session; What : String) is
         Frame : Videolib.Frames.Frame;
         Event : Videolib.Playback.Event;
         Count : Natural := 0;
         S     : Status_Code;
         Limit : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (30);
      begin
         Videolib.Playback.Set_Rate (Session, 4, 1, S);
         Videolib.Playback.Play (Session, S);
         Assert (S = Ok, What & " plays: " & S'Image);
         loop
            Videolib.Playback.Poll (Session, Frame, S);
            if S = Ok then
               Count := Count + 1;
            elsif S = Need_Output then
               loop
                  Videolib.Playback.Next_Event (Session, Event, S);
                  exit when S /= Ok;
               end loop;
            else
               exit when S /= Would_Block;
               Assert (Ada.Real_Time.Clock < Limit, What & " goes on after" & Count'Image & " pictures");
               delay 0.001;
            end if;
         end loop;
         Assert (S = End_Of_Stream and then Count = Wanted.Pictures.Last_Index,
                 What & " ends: " & S'Image & Count'Image);
         Videolib.Playback.Close (Session);
      end Run;
   begin
      for Mode in Videolib.Playback.Execution_Mode loop
         declare
            Feed    : aliased Memory_Feed;
            Source  : aliased Videolib.Sources.Source;
            Session : Videolib.Playback.Session;
            S       : Status_Code;
         begin
            Load (Feed, Movie);
            Feed.Hesitate := 5;
            Videolib.Playback.Open_Feed (Session, Feed, S, (Mode => Mode, others => <>));
            Assert (S = Ok, Mode'Image & " session of a feed: " & S'Image);
            Run (Session, Mode'Image & " session of a feed");
            Videolib.Sources.Open_File (Source, Folder & Movie, Videolib.Limits.Default_Limits, S);
            Assert (S = Ok, "the source opens: " & S'Image);
            Videolib.Playback.Open_Source (Session, Source, S, (Mode => Mode, others => <>));
            Assert (S = Ok, Mode'Image & " session of a source: " & S'Image);
            Run (Session, Mode'Image & " session of a source");
         end;
      end loop;
   end Sessions;

   procedure Players (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Feed   : aliased Memory_Feed;
      Player : Videolib.Players.Player;
      Frame  : Videolib.Frames.Frame;
      S      : Status_Code;
      Limit  : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (20);
   begin
      Load (Feed, Movie);
      Feed.Hesitate := 7;
      Videolib.Players.Play_Feed (Player, Feed, S, Sound => False);
      Assert (S = Ok, "plays: " & S'Image);
      while Videolib.Players.Position (Player) < Second / 2 loop
         Assert (Ada.Real_Time.Clock < Limit, "time goes on at" & Videolib.Players.Position (Player)'Image);
         delay 0.005;
      end loop;
      Videolib.Players.Current_Frame (Player, Frame);
      Assert (not Videolib.Frames.Is_Null (Frame), "there is a picture");
      Videolib.Players.Seek (Player, Tick (Long_Long_Integer'(3)) * Second);
      while Videolib.Players.Position (Player) < 3 * Second
        or else Videolib.Players.State (Player) = Videolib.Players.Playing
      loop
         Assert (Ada.Real_Time.Clock < Limit, "it ends:" & Videolib.Players.Failure (Player)'Image
                 & Videolib.Players.Position (Player)'Image);
         delay 0.005;
      end loop;
      Assert (Videolib.Players.Failure (Player) = Ok, "nothing failed");
      Videolib.Players.Stop (Player);
   end Players;

   --  A stream cut out of bytes of any division is that of the file.
   procedure Elementary (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Reader : Videolib.Readers.Reader;
      Packet : Videolib.Packets.Packet;
      Bytes  : constant Fillable := new Byte_Array (1 .. 200_000);
      Last   : Byte_Offset := 0;
      Wanted : Natural := 0;
      S      : Status_Code;
      Cutter : Videolib.Elementary_Streams.Cutter;
      Found  : Boolean;
   begin
      Videolib.Readers.Open_File
        (Reader, Folder & "rtp/mpeg2.mkv", (others => <>), Videolib.Limits.Default_Limits, S);
      Assert (S = Ok, "the file opens: " & S'Image);
      loop
         Videolib.Readers.Next_Packet (Reader, Packet, S);
         exit when S /= Ok;
         Wanted := Wanted + 1;
         declare
            Data : constant Byte_Array := Videolib.Packets.Payload (Packet);
         begin
            Bytes (Last + 1 .. Last + Data'Length) := Data;
            Last := Last + Data'Length;
         end;
      end loop;
      Videolib.Readers.Close (Reader);
      for Step of Byte_Array'[1, 7, 188, 255] loop
         for Loss in Boolean loop
            declare
               First   : Byte_Offset := 1;
               Stop    : Byte_Offset;
               Count   : Natural := 0;
               Breaks  : Natural := 0;
               Decoder : Videolib.Decoders.Decoder;
               Frame   : Videolib.Frames.Frame;
               Shown   : Natural := 0;
               Set_Up  : Boolean := False;

               procedure Take (Final : Boolean) is
               begin
                  loop
                     Videolib.Elementary_Streams.Take (Cutter, Final, Packet, Found, S);
                     Assert (S = Ok, "cuts: " & S'Image);
                     exit when not Found;
                     Count := Count + 1;
                     Breaks := Breaks + Boolean'Pos (Videolib.Packets.Info (Packet).Discontinuity);
                     Assert (Videolib.Packets.Info (Packet).PTS.Known or else Breaks > 0,
                             "every picture has a time:" & Loss'Image
                             & Count'Image & Step'Image);
                     if not Set_Up then
                        Assert (Videolib.Elementary_Streams.Is_Known (Cutter), "the stream is known");
                        Videolib.Decoders.Configure
                          (Decoder, Videolib.Elementary_Streams.Description (Cutter), MPEG_TS,
                           Videolib.Limits.Default_Limits, S, Workers => 1);
                        Assert (S = Ok, "decodes: " & S'Image);
                        Set_Up := True;
                     end if;
                     Videolib.Decoders.Submit (Decoder, Packet, S);
                     Assert (S = Ok, "a picture is taken: " & S'Image);
                     loop
                        Videolib.Decoders.Receive (Decoder, Frame, S);
                        exit when S /= Ok;
                        Shown := Shown + 1;
                     end loop;
                  end loop;
               end Take;
            begin
               Videolib.Elementary_Streams.Start (Cutter, Videolib.Elementary_Streams.MPEG_Video, 1);
               Videolib.Elementary_Streams.Mark (Cutter, 90_000);
               while First <= Last loop
                  Stop := Byte_Offset'Min (Last, First + Byte_Offset (Step) - 1);
                  if Loss and then First <= Last / 2 and then Stop >= Last / 2 then
                     Videolib.Elementary_Streams.Interrupt (Cutter);
                     Videolib.Elementary_Streams.Mark (Cutter, 360_000);
                  else
                     Videolib.Elementary_Streams.Feed (Cutter, Bytes (First .. Stop), S);
                     Assert (S = Ok, "takes bytes: " & S'Image);
                  end if;
                  Take (False);
                  First := Stop + 1;
               end loop;
               Take (True);
               if Loss then
                  Assert (Breaks = 1 and then Count < Wanted and then Count > Wanted / 2,
                          "goes on after a loss:" & Count'Image & Breaks'Image);
               else
                  Assert (Count = Wanted and then Breaks = 0 and then Shown >= Wanted - 1,
                          "pictures" & Count'Image & " of" & Wanted'Image & Shown'Image);
               end if;
               Videolib.Elementary_Streams.Clear (Cutter);
            end;
         end loop;
      end loop;
   end Elementary;

   procedure Sound_Headers (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Sound_Frames;
      Header : Frame_Info;
      Rest   : constant Byte_Array (1 .. 20) := [others => 0];
   begin
      --  ADTS: AAC-LC, 44100 Hz, stereo, 371 bytes.
      Header := Read ([16#FF#, 16#F1#, 16#50#, 16#80#, 16#2E#, 16#7F#, 16#FC#] & Rest);
      Assert (Header.Valid and then Header.Codec = AAC and then Header.Bytes = 371 and then Header.Header = 7
              and then Header.Rate = 44_100 and then Header.Channels = 2 and then Header.Samples = 1_024
              and then Header.Setup = Byte_Array'[16#12#, 16#10#], "ADTS");
      --  Layer III, MPEG-1, 128 kbit/s, 44100 Hz.
      Header := Read ([16#FF#, 16#FB#, 16#90#, 16#00#] & Rest);
      Assert (Header.Valid and then Header.Codec = MP3 and then Header.Bytes = 417 and then Header.Samples = 1_152
              and then Header.Rate = 44_100 and then Header.Header = 0, "MP3" & Header.Bytes'Image);
      Assert (not Read (Rest).Valid and then not Read (Rest (1 .. 0)).Valid
              and then not Read (Byte_Array'[16#FF#, 16#F1#]).Valid, "no header");
      Assert (Codec_Tag (AAC) = "A_AAC" and then Codec_Tag (VP9) = "", "the names of the codecs");
      for A in Ada.Streams.Stream_Element range 224 .. 255 loop
         for B in Ada.Streams.Stream_Element loop
            Header := Read ([16#FF#, A, B, 16#80#, 16#2E#, 16#7F#] & Rest);
            Assert (not Header.Valid or else (Header.Bytes > Header.Header and then Header.Rate > 0
                                              and then Header.Samples > 0), "a header makes sense");
         end loop;
      end loop;
   end Sound_Headers;

   --  NIST SP 800-38A, F.2.2, and FIPS 197, C.1.
   procedure Ciphers (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Internal.Network;
      Schedule : Block_Ciphers.Key_Schedule;
      Vector   : Playlists.Vector_16 := [for K in 1 .. 16 => Ada.Streams.Stream_Element (K - 1)];
      Data     : Byte_Array :=
        [16#76#, 16#49#, 16#AB#, 16#AC#, 16#81#, 16#19#, 16#B2#, 16#46#,
         16#CE#, 16#E9#, 16#8E#, 16#9B#, 16#12#, 16#E9#, 16#19#, 16#7D#,
         16#50#, 16#86#, 16#CB#, 16#9B#, 16#50#, 16#72#, 16#19#, 16#EE#,
         16#95#, 16#DB#, 16#11#, 16#3A#, 16#91#, 16#76#, 16#78#, 16#B2#];
      One      : Byte_Array :=
        [16#69#, 16#C4#, 16#E0#, 16#D8#, 16#6A#, 16#7B#, 16#04#, 16#30#,
         16#D8#, 16#CD#, 16#B7#, 16#80#, 16#70#, 16#B4#, 16#C5#, 16#5A#];
   begin
      Block_Ciphers.Prepare
        (Schedule, [16#2B#, 16#7E#, 16#15#, 16#16#, 16#28#, 16#AE#, 16#D2#, 16#A6#,
                    16#AB#, 16#F7#, 16#15#, 16#88#, 16#09#, 16#CF#, 16#4F#, 16#3C#]);
      Block_Ciphers.Decrypt (Schedule, Vector, Data);
      Assert (Data = Byte_Array'
                [16#6B#, 16#C1#, 16#BE#, 16#E2#, 16#2E#, 16#40#, 16#9F#, 16#96#,
                 16#E9#, 16#3D#, 16#7E#, 16#11#, 16#73#, 16#93#, 16#17#, 16#2A#,
                 16#AE#, 16#2D#, 16#8A#, 16#57#, 16#1E#, 16#03#, 16#AC#, 16#9C#,
                 16#9E#, 16#B7#, 16#6F#, 16#AC#, 16#45#, 16#AF#, 16#8E#, 16#51#], "chained blocks");
      Block_Ciphers.Prepare (Schedule, [for K in 1 .. 16 => Ada.Streams.Stream_Element (K - 1)]);
      Vector := [others => 0];
      Block_Ciphers.Decrypt (Schedule, Vector, One);
      Assert (One = Byte_Array'[for K in Byte_Offset range 1 .. 16 => Ada.Streams.Stream_Element ((K - 1) * 17)],
              "a single block");
   end Ciphers;

   --  Whatever is cut off or changed, reading an index gives a status, and pieces inside sensible bounds.
   procedure Indexes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Scale  : Natural_64;
      Pieces : File_Indexes.Piece_Vectors.Vector;
      Start, Need : Byte_Count;
      S      : Status_Code;
      --  Two pieces of 1000 and 500 bytes, 2 and 1 seconds long.
      Plain  : constant Byte_Array (1 .. 56) :=
        [0, 0, 0, 56, 115, 105, 100, 120, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 3, 232, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2,
         0, 0, 3, 232, 0, 0, 7, 208, 144, 0, 0, 0, 0, 0, 1, 244, 0, 0, 3, 232, 144, 0, 0, 0];
      Whole  : constant Network_Servers.Bytes_Access := File_Bytes (Folder & "dash_webm/low.webm");
      Copy   : constant Fillable := new Byte_Array'(Whole.all);
   begin
      File_Indexes.Read_Boxes (Plain, 100, Scale, Pieces, Start, Need, S);
      Assert (S = Ok and then Scale = 1_000 and then Pieces.Length = 2 and then Start = 100, "an index: " & S'Image);
      Assert (Pieces (1).First = 156 and then Pieces (1).Count = 1_000 and then Pieces (1).Length = 2_000
              and then Pieces (2).First = 1_156 and then Pieces (2).Time = 2_000 and then not Pieces (2).Nested,
              "its pieces");
      for Last in Plain'First - 1 .. Plain'Last - 1 loop
         File_Indexes.Read_Boxes (Plain (Plain'First .. Last), 0, Scale, Pieces, Start, Need, S);
         Assert (S = Need_Input and then Need > Byte_Count (Last - Plain'First + 1), "cut at" & Last'Image & S'Image);
      end loop;
      for K in Plain'Range loop
         for Value of Byte_Array'[0, 1, 127, 128, 255] loop
            declare
               Bad : Byte_Array := Plain;
            begin
               Bad (K) := Value;
               File_Indexes.Read_Boxes (Bad, 0, Scale, Pieces, Start, Need, S);
               Assert (S in Ok | Need_Input | Unknown_Format | Malformed | Over_Limit, "changed: " & S'Image);
            end;
         end loop;
      end loop;
      for K in Copy'First .. Byte_Offset'Min (Copy'Last, 400) loop
         Copy (K) := Copy (K) xor 16#55#;
         File_Indexes.Read_Cues (Copy (1 .. 400), Copy (Copy'Last - 400 .. Copy'Last), Scale, Pieces, S);
         Assert (S in Ok | Unknown_Format | Malformed | Over_Limit, "changed WebM: " & S'Image);
         File_Indexes.Set_Free (Copy.all);
         Copy.all := Whole.all;
      end loop;
   end Indexes;

   --  Segments of one recording tell on their common clock where each begins.
   procedure Origins (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Times : array (0 .. 1) of Tick;
   begin
      if not Build_Options.With_AVC then
         return;
      end if;
      for K in Times'Range loop
         declare
            Reader : Videolib.Readers.Reader;
            S      : Status_Code;
         begin
            Videolib.Readers.Open_File
              (Reader, Folder & "hls_ts/" & Image (K) & ".ts", With_Sound, Videolib.Limits.Default_Limits, S);
            Assert (S = Ok, "a segment opens: " & S'Image);
            Assert (Videolib.Readers.Inspect (Reader).Origin.Known, "its origin is known");
            Times (K) := Videolib.Readers.Inspect (Reader).Origin.Value;
            Videolib.Readers.Close (Reader);
         end;
      end loop;
      Assert (abs (Times (1) - Times (0) - 2 * Second) < Second / 5, "two seconds apart:"
              & Times (0)'Image & Times (1)'Image);
   end Origins;

   overriding function Name (T : Test_Case) return AUnit.Message_String is (AUnit.Format ("feeds"));

   overriding procedure Register_Tests (T : in out Test_Case) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Like_A_File'Access, "M34-01 packets of a program are read like a file");
      Register_Routine (T, Changing_Headers'Access, "M34-01 the coding of a feed changes on the way");
      Register_Routine (T, Refused_Headers'Access, "M34-02 sound goes on after headers of another rate");
      Register_Routine (T, Bad_Feeds'Access, "M34-02 feeds that describe nonsense are refused");
      Register_Routine (T, Sessions'Access, "M34-01 sessions play feeds and sources, and wait for them");
      Register_Routine (T, Players'Access, "M34-01 a player plays a feed and seeks in it");
      Register_Routine (T, Elementary'Access, "M34-01 pictures are cut out of plain bytes");
      Register_Routine (T, Sound_Headers'Access, "M34-01 headers of sound frames");
      Register_Routine (T, Ciphers'Access, "M34-01 published examples of the cipher");
      Register_Routine (T, Indexes'Access, "M34-02 damaged segment indexes end in a status");
      Register_Routine (T, Origins'Access, "M34-01 segments tell where they begin");
   end Register_Tests;

end Videolib.Testing.Test_Feeds;
