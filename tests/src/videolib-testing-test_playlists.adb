with Ada.Characters.Latin_1;
with Ada.Numerics.Discrete_Random;
with Ada.Streams;
with Ada.Strings.Unbounded;
with AUnit.Assertions;
with Videolib.Internal.Network.Playlists;

package body Videolib.Testing.Test_Playlists is

   use Ada.Strings.Unbounded;
   use AUnit.Assertions;
   use Videolib.Internal.Network.Playlists;
   use type Ada.Streams.Stream_Element_Array;

   LF : constant String := [Ada.Characters.Latin_1.LF];

   Base : constant String := "https://example.com/a/list.m3u8";

   --  Lines are given with "|" between them.
   function Lines (Text : String) return String is
      Result : String := Text;
   begin
      for C of Result loop
         if C = '|' then
            C := Ada.Characters.Latin_1.LF;
         end if;
      end loop;
      return "#EXTM3U" & LF & Result & LF;
   end Lines;

   procedure Read (Text : String; Item : out Playlist) is
      S : Status_Code;
   begin
      Parse (Lines (Text), Base, Item, S);
      Assert (S = Ok, S'Image & " for " & Text);
   end Read;

   procedure Refused (Text : String; Wanted : Status_Code := Malformed) is
      Item : Playlist;
      S    : Status_Code;
   begin
      Parse (Lines (Text), Base, Item, S);
      Assert (S = Wanted, S'Image & ", not " & Wanted'Image & ", for " & Text);
   end Refused;

   procedure Media_Lists (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      P : Playlist;
   begin
      --  RFC 8216, 8.1.
      Read ("#EXT-X-TARGETDURATION:10|#EXT-X-VERSION:3|#EXTINF:9.009,|http://media.example.com/first.ts"
            & "|#EXTINF:9.009,|http://media.example.com/second.ts|#EXTINF:3.003,|http://media.example.com/third.ts"
            & "|#EXT-X-ENDLIST", P);
      Assert (not P.Is_Master and then P.Ended and then P.Segments.Last_Index = 3, "three segments");
      Assert (P.Length = 21_021_000_000 and then P.Target = 10_000_000_000, "length" & P.Length'Image);
      Assert (P.Segments (3).Start = 18_018_000_000 and then P.Segments (3).Sequence = 2, "the third");
      --  8.3, with keys that change.
      Read ("#EXT-X-VERSION:3|#EXT-X-MEDIA-SEQUENCE:7794|#EXT-X-TARGETDURATION:15"
            & "|#EXT-X-KEY:METHOD=AES-128,URI=""https://priv.example.com/key.php?r=52"""
            & "|#EXTINF:2.833,|fileSequence52-A.ts"
            & "|#EXTINF:15.0,|fileSequence52-B.ts|#EXT-X-KEY:METHOD=AES-128,URI=""../k"",IV=0x1A2b|#EXTINF:14,|c.ts"
            & "|#EXT-X-KEY:METHOD=NONE|#EXTINF:1,|d.ts", P);
      Assert (not P.Ended and then P.Segments (1).Sequence = 7794, "it goes on");
      Assert (P.Segments (2).Encryption = Whole_Segment and then not P.Segments (2).Vector_Given
              and then To_String (P.Segments (2).Key) = "https://priv.example.com/key.php?r=52", "the key applies on");
      Assert (To_String (P.Segments (3).Key) = "https://example.com/k" and then P.Segments (3).Vector_Given
              and then P.Segments (3).Vector = Vector_16'[15 => 16#1A#, 16 => 16#2B#, others => 0], "the second key");
      Assert (P.Segments (4).Encryption = Clear, "no key");
      Assert (Vector_Of (7794) = Vector_16'[15 => 16#1E#, 16 => 16#72#, others => 0], "vector of a number");
      --  Ranges, initialisation, discontinuities and dates.
      Read ("#EXT-X-TARGETDURATION:4|#EXT-X-VERSION:7|#EXT-X-DISCONTINUITY-SEQUENCE:5|#EXT-X-PLAYLIST-TYPE:VOD"
            & "|#EXT-X-MAP:URI=""m.mp4"",BYTERANGE=""700@0""|#EXT-X-BYTERANGE:1000@700|#EXTINF:4,|m.mp4"
            & "|#EXT-X-BYTERANGE:500|#EXTINF:.5,|m.mp4|#EXT-X-DISCONTINUITY"
            & "|#EXT-X-PROGRAM-DATE-TIME:2010-02-19T14:54:23.031+08:00|#EXTINF:1,title, more|n.mp4"
            & "|#EXTINF:1|o.mp4|# a comment|#EXT-X-UNKNOWN:X=1|#EXT-X-ENDLIST", P);
      Assert (P.Fixed and then P.Segments (2).Media.First = 1700 and then P.Segments (2).Media.Count = 500, "ranges");
      Assert (P.Segments (1).Initialisation.Count = 700
              and then To_String (P.Segments (4).Initialisation.Address) = "https://example.com/a/m.mp4", "the map");
      Assert (P.Segments (2).Duration = 500_000_000 and then P.Segments (2).Discontinuity = 5
              and then P.Segments (3).Discontinuity = 6, "discontinuity");
      Assert (not P.Segments (2).Date_Known and then P.Segments (3).Date = 1_266_562_463_031_000_000
              and then P.Segments (4).Date = 1_266_562_464_031_000_000, "dates" & P.Segments (3).Date'Image);
      Assert (P.Segments (3).Media.Count = 0, "the whole of it");
      Read ("#EXT-X-TARGETDURATION:4|#EXT-X-START:TIME-OFFSET=-2.5,PRECISE=YES"
            & "|#EXT-X-KEY:METHOD=SAMPLE-AES,URI=""skd://x"",KEYFORMAT=""com.apple.streamingkeydelivery"""
            & "|#EXTINF:1,|a", P);
      Assert (P.Start_Given and then P.Start_At = -2_500_000_000 and then P.Start_Exact, "where to start");
      Assert (P.Segments (1).Encryption = Not_Supported, "a protection system");
      --  One that comes after segments with a usable key takes its place.
      Read ("#EXT-X-TARGETDURATION:4|#EXT-X-KEY:METHOD=AES-128,URI=""k""|#EXTINF:1,|a"
            & "|#EXT-X-KEY:METHOD=SAMPLE-AES,URI=""skd://x"",KEYFORMAT=""com.apple.streamingkeydelivery"""
            & "|#EXTINF:1,|b", P);
      Assert (P.Segments (1).Encryption = Whole_Segment and then P.Segments (2).Encryption = Not_Supported,
              "a protection system after a key: " & P.Segments (2).Encryption'Image);
      --  Lines that end with CR LF.
      declare
         CR : constant String := [Ada.Characters.Latin_1.CR];
         S  : Status_Code;
      begin
         Parse ("#EXTM3U" & CR & LF & "#EXT-X-TARGETDURATION:1" & CR & LF & "#EXTINF:1," & CR & LF & "x" & CR & LF,
                Base, P, S);
         Assert (S = Ok and then To_String (P.Segments (1).Media.Address) = "https://example.com/a/x", "CR LF");
      end;
   end Media_Lists;

   procedure Master_Lists (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      P : Playlist;
   begin
      --  RFC 8216, 8.6, with a few attributes more.
      Read ("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=""aac"",NAME=""English"",DEFAULT=YES,AUTOSELECT=YES,LANGUAGE=""en"","
            & "URI=""main/english-audio.m3u8"",CHANNELS=""6/JOC"""
            & "|#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=""aac"",NAME=""Commentary"",DEFAULT=NO,AUTOSELECT=NO"
            & "|#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=""s"",NAME=""a, b"",FORCED=YES,URI=""s.m3u8"""
            & "|#EXT-X-STREAM-INF:BANDWIDTH=1280000,CODECS=""avc1.4d401e,mp4a.40.2"",AUDIO=""aac"",RESOLUTION=640x360,"
            & "FRAME-RATE=29.970,AVERAGE-BANDWIDTH=1000000,SUBTITLES=""s""|low/video-only.m3u8"
            & "|#EXT-X-STREAM-INF:BANDWIDTH=65000,CODECS=""mp4a.40.5"",AUDIO=""aac""|main/english-audio.m3u8"
            & "|#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=86000,URI=""low/iframe.m3u8""|#EXT-X-INDEPENDENT-SEGMENTS", P);
      Assert (P.Is_Master and then P.Independent and then P.Variants.Last_Index = 2, "two variants");
      Assert (To_String (P.Variants (1).Address) = "https://example.com/a/low/video-only.m3u8"
              and then P.Variants (1).Width = 640 and then P.Variants (1).Height = 360
              and then P.Variants (1).Frame_Rate = 29_970 and then P.Variants (1).Average = 1_000_000
              and then To_String (P.Variants (1).Codecs) = "avc1.4d401e,mp4a.40.2", "the first");
      Assert (P.Renditions.Last_Index = 3 and then P.Renditions (1).Default and then P.Renditions (1).Channels = 6
              and then To_String (P.Renditions (2).Address) = "" and then P.Renditions (3).Forced
              and then To_String (P.Renditions (3).Name) = "a, b", "renditions");
   end Master_Lists;

   procedure Refusals (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Item : Playlist;
      S    : Status_Code;
      Head : constant String := "#EXT-X-TARGETDURATION:4|";
   begin
      Parse ("", Base, Item, S);
      Assert (S = Unknown_Format, "nothing: " & S'Image);
      Parse ("<html>" & LF, Base, Item, S);
      Assert (S = Unknown_Format, "a page: " & S'Image);
      Refused ("");
      Refused ("#EXTINF:1,|a");
      Refused (Head & "a");
      Refused (Head & "#EXTINF:x,|a");
      Refused (Head & "#EXTINF:-1,|a");
      Refused (Head & "#EXTINF:99999999999,|a");
      Refused (Head & "#EXT-X-VERSION:3|#EXT-X-VERSION:3|#EXTINF:1,|a");
      Refused (Head & "#EXT-X-VERSION:99|#EXTINF:1,|a", Unsupported_Feature);
      Refused (Head & "#EXT-X-TARGETDURATION:4|#EXTINF:1,|a");
      Refused (Head & "#EXT-X-BYTERANGE:5|#EXTINF:1,|a");
      Refused (Head & "#EXT-X-BYTERANGE:5@0|#EXTINF:1,|a|#EXT-X-BYTERANGE:5|#EXTINF:1,|b");
      Refused (Head & "#EXT-X-BYTERANGE:9223372036854775807@9|#EXTINF:1,|a");
      Refused (Head & "#EXTINF:1,|a|#EXT-X-MEDIA-SEQUENCE:4");
      Refused (Head & "#EXT-X-KEY:METHOD=AES-128|#EXTINF:1,|a");
      Refused (Head & "#EXT-X-KEY:METHOD=AES-128,URI=""k"",IV=0xXY|#EXTINF:1,|a");
      Refused (Head & "#EXT-X-KEY:METHOD=AES-128,URI=""k"",URI=""l""|#EXTINF:1,|a");
      Refused (Head & "#EXT-X-KEY:METHOD=AES-128,URI=""k|#EXTINF:1,|a");
      Refused (Head & "#EXT-X-MAP:BYTERANGE=""1""|#EXTINF:1,|a");
      Refused (Head & "#EXTINF:1,|a|#EXT-X-STREAM-INF:BANDWIDTH=1|b");
      Refused ("#EXT-X-STREAM-INF:CODECS=""x""|b");
      Refused ("#EXT-X-STREAM-INF:BANDWIDTH=1");
      Refused ("#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=""s"",NAME=""n""");
      Refused (Head & "#EXT-X-MEDIA-SEQUENCE:9223372036854775807|#EXTINF:1,|a|#EXTINF:1,|b", Over_Limit);
      --  The last date that fits is in April 2262: years of segments after the last date that is read.
      declare
         List : Unbounded_String := To_Unbounded_String
           ("#EXT-X-TARGETDURATION:86400|#EXT-X-PROGRAM-DATE-TIME:2200-01-01T00:00:00.000Z");
      begin
         for Year in 1 .. 70 loop
            Append (List, "|#EXTINF:31622400,|a");
         end loop;
         Refused (To_String (List), Over_Limit);
      end;
   end Refusals;

   --  Changed bytes end in a status and nothing else.
   procedure Damage (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package Numbers is new Ada.Numerics.Discrete_Random (Natural);
      Source : Numbers.Generator;
      Whole  : constant String := Lines
        ("#EXT-X-TARGETDURATION:4|#EXT-X-VERSION:7|#EXT-X-MEDIA-SEQUENCE:8|#EXT-X-MAP:URI=""m"",BYTERANGE=""7@0"""
         & "|#EXT-X-KEY:METHOD=AES-128,URI=""k"",IV=0x12|#EXT-X-BYTERANGE:10@7|#EXTINF:4.25,t|m"
         & "|#EXT-X-PROGRAM-DATE-TIME:2010-02-19T14:54:23.031Z|#EXTINF:4,|n|#EXT-X-STREAM-INF:BANDWIDTH=7,"
         & "RESOLUTION=1x2,FRAME-RATE=3.5|x|#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=""g"",NAME=""n""|#EXT-X-START:"
         & "TIME-OFFSET=-1.5");
      Item   : Playlist;
      S      : Status_Code;
   begin
      Numbers.Reset (Source, 34);
      for Turn in 1 .. 30_000 loop
         declare
            Text : String := Whole;
         begin
            for K in 1 .. 1 + Numbers.Random (Source) mod 6 loop
               Text (Text'First + Numbers.Random (Source) mod Text'Length) :=
                 (if Numbers.Random (Source) mod 2 = 0
                  then Whole (Whole'First + Numbers.Random (Source) mod Whole'Length)
                  else Character'Val (Numbers.Random (Source) mod 256));
            end loop;
            Parse (Text (Text'First .. Text'Last - Numbers.Random (Source) mod Text'Length), Base, Item, S);
            Assert (S in Ok | Unknown_Format | Malformed | Over_Limit | Unsupported_Feature, S'Image);
         end;
      end loop;
   end Damage;

   overriding function Name (T : Test_Case) return AUnit.Message_String is
     (AUnit.Format ("playlists"));

   overriding procedure Register_Tests (T : in out Test_Case) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Media_Lists'Access, "M34-01 media playlists of RFC 8216 are read");
      Register_Routine (T, Master_Lists'Access, "M34-01 master playlists of RFC 8216 are read");
      Register_Routine (T, Refusals'Access, "M34-02 playlists that break the rules are refused");
      Register_Routine (T, Damage'Access, "M34-02 damaged playlists end in a status");
   end Register_Tests;

end Videolib.Testing.Test_Playlists;
