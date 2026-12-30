with Ada.Numerics.Discrete_Random;
with Ada.Strings.Unbounded;
with AUnit.Assertions;
with Videolib.Internal.Network.Manifests;

package body Videolib.Testing.Test_Manifests is

   use Ada.Strings.Unbounded;
   use AUnit.Assertions;
   use Videolib.Internal.Network.Manifests;

   Second : constant := 1_000_000_000;
   Base   : constant String := "https://example.com/v/m.mpd";

   --  Texts are written with ' for the quotes of XML.
   function Quoted (Text : String) return String is
      Result : String := Text;
   begin
      for C of Result loop
         C := (if C = ''' then '"' else C);
      end loop;
      return Result;
   end Quoted;

   function Static (Inside : String) return String is
     ("<?xml version='1.0' encoding='UTF-8'?><MPD xmlns='urn:mpeg:dash:schema:mpd:2011' profiles='p' "
      & "minBufferTime='PT2S' mediaPresentationDuration='PT0H1M0.5S'>" & Inside & "</MPD>");

   function One_Set (Inside : String) return String is
     (Static ("<Period><AdaptationSet mimeType='video/mp4'>" & Inside & "</AdaptationSet></Period>"));

   function One (Segments : String) return String is
     (One_Set (Segments & "<Representation id='r' bandwidth='1000'/>"));

   procedure Read (Text : String; Item : out Manifest) is
      S : Status_Code;
   begin
      Parse (Quoted (Text), Base, Item, S);
      Assert (S = Ok, S'Image & " for " & Text);
   end Read;

   procedure Refused (Text : String; Wanted : Status_Code := Malformed) is
      Item : Manifest;
      S    : Status_Code;
   begin
      Parse (Quoted (Text), Base, Item, S);
      Assert (S = Wanted, S'Image & ", not " & Wanted'Image & ", for " & Text);
   end Refused;

   procedure Check
     (Item     : Representation;
      Position : Natural_64;
      Address  : String;
      Start    : Tick;
      Length   : Tick;
      Limit    : Tick := 60 * Second)
   is
      Found : Boolean;
      Got   : Segment;
   begin
      Find (Item, Position, Limit, Found, Got);
      Assert (Found = (Address /= ""), "segment" & Position'Image & " found: " & Found'Image);
      if Found then
         Assert (To_String (Got.Media.Address) = Address, "address " & To_String (Got.Media.Address));
         Assert (Got.Start = Start and then Got.Length = Length,
                 "times of" & Position'Image & ":" & Got.Start'Image & Got.Length'Image);
      end if;
   end Check;

   procedure Templates (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      M : Manifest;
   begin
      Read (Static
        ("<!-- a remark --><BaseURL>media/</BaseURL><Period id='1'>"
         & "<AdaptationSet contentType='video' id='7' codecs='avc1.64001f'><Role schemeIdUri='urn:mpeg:dash:role:2011' "
         & "value='main'/><SegmentTemplate timescale='90000' duration='360000' startNumber='5' "
         & "initialization='$RepresentationID$/i.mp4' media='$RepresentationID$/$Number%05d$_$Bandwidth$$$.m4s'/>"
         & "<Representation id='hi' bandwidth='2000000' width='1280' height='720' mimeType='video/mp4'/>"
         & "<Representation id='lo' bandwidth='500000' width='640' height='360' mimeType='video/mp4'>"
         & "<SegmentTemplate startNumber='1' endNumber='3'/></Representation></AdaptationSet>"
         & "<AdaptationSet lang='de' mimeType='audio/mp4'><ContentProtection schemeIdUri='x'/>"
         & "<AudioChannelConfiguration schemeIdUri='urn:mpeg:dash:23003:3:audio_channel_configuration:2011' value='6'/>"
         & "<Representation id='a' bandwidth='64000'><BaseURL>a&amp;b.mp4</BaseURL><SegmentBase indexRange='800-999'>"
         & "<Initialization range='0-799'/></SegmentBase></Representation></AdaptationSet></Period>"), M);
      Assert (not M.Is_Live and then M.Periods.Last_Index = 1 and then M.Periods (1).Length = 60_500_000_000,
              "one period");
      declare
         Pictures : constant Content_Set := M.Periods (1).Sets (1);
         Sound    : constant Content_Set := M.Periods (1).Sets (2);
         Hi       : constant Representation := Pictures.Representations (1);
         Lo       : constant Representation := Pictures.Representations (2);
         A        : constant Representation := Sound.Representations (1);
      begin
         Assert (Pictures.Kind = Video and then Pictures.Is_Main and then Hi.Width = 1280
                 and then To_String (Hi.Codecs) = "avc1.64001f", "pictures");
         Assert (To_String (Hi.Initialisation.Address) = "https://example.com/v/media/hi/i.mp4", "initialisation");
         Check (Hi, 0, "https://example.com/v/media/hi/00005_2000000$.m4s", 0, 4 * Second);
         Check (Hi, 14, "https://example.com/v/media/hi/00019_2000000$.m4s", 56 * Second, 4 * Second);
         Check (Hi, 15, "", 0, 0);
         Check (Lo, 2, "https://example.com/v/media/lo/00003_500000$.m4s", 8 * Second, 4 * Second);
         Check (Lo, 3, "", 0, 0);
         Assert (Position_At (Hi, 7_999_999_999) = 1 and then Position_At (Hi, 8 * Second) = 2, "positions");
         Assert (Sound.Kind = Audio and then To_String (Sound.Language) = "de" and then A.Is_Protected
                 and then A.Channels = 6 and then A.Addressing = Single, "sound");
         Assert (To_String (A.Base) = "https://example.com/v/media/a&b.mp4" and then A.Index.First = 800
                 and then A.Index.Count = 200 and then A.Initialisation.Count = 800
                 and then A.Initialisation.Address = A.Base, "a single file");
      end;
   end Templates;

   procedure Timelines (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      M : Manifest;
   begin
      Read (One ("<SegmentTemplate timescale='10' presentationTimeOffset='100' media='$Time$'><SegmentTimeline>"
                 & "<S t='100' d='20' r='2'/><S d='5'/><S t='200' d='40' r='-1'/><S t='300' d='50' r='-1'/>"
                 & "</SegmentTimeline></SegmentTemplate>"), M);
      declare
         R : constant Representation := M.Periods (1).Sets (1).Representations (1);
      begin
         Check (R, 0, "https://example.com/v/100", 0, 2 * Second);
         Check (R, 2, "https://example.com/v/140", 4 * Second, 2 * Second);
         Check (R, 3, "https://example.com/v/160", 6 * Second, Second / 2);
         Check (R, 4, "https://example.com/v/200", 10 * Second, 4 * Second);
         --  The open run has three segments up to the next one, and the last goes on to the end.
         Check (R, 6, "https://example.com/v/280", 18 * Second, 4 * Second);
         Check (R, 7, "https://example.com/v/300", 20 * Second, 5 * Second);
         Check (R, 14, "https://example.com/v/650", 55 * Second, 5 * Second);
         Check (R, 15, "", 0, 0);
         Assert (Position_At (R, 5 * Second) = 2 and then Position_At (R, 8 * Second) = 4
                 and then Position_At (R, 21 * Second) = 7 and then Position_At (R, 0) = 0, "positions");
      end;
      Read (One ("<SegmentList duration='10'><Initialization sourceURL='i'/><SegmentURL media='a' mediaRange='5-9'/>"
                 & "<SegmentURL media='b'/></SegmentList>"), M);
      declare
         R : constant Representation := M.Periods (1).Sets (1).Representations (1);
      begin
         Check (R, 1, "https://example.com/v/b", 10 * Second, 10 * Second);
         Check (R, 2, "", 0, 0);
         Assert (R.List (1).First = 5 and then R.List (1).Count = 5, "a range");
      end;
   end Timelines;

   procedure Live (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      M : Manifest;
      Set : constant String := "<AdaptationSet><SegmentTemplate duration='2' media='$Number$'/>"
        & "<Representation id='r' bandwidth='1' mimeType='video/mp4'/></AdaptationSet></Period>";
   begin
      Read ("<MPD type='dynamic' availabilityStartTime='1970-01-02T00:00:00Z' minimumUpdatePeriod='PT0S' "
            & "timeShiftBufferDepth='PT1M' suggestedPresentationDelay='PT6S' minBufferTime='PT2S' profiles=''>"
            & "<Location>../new.mpd</Location><UTCTiming schemeIdUri='urn:mpeg:dash:utc:http-iso:2014' value='/time'/>"
            & "<Period id='a' start='PT0S'>" & Set & "<Period id='b' start='P1DT1S'>" & Set
            & "<Period id='c'>" & Set & "</MPD>", M);
      Assert (M.Is_Live and then M.Updates and then M.Update_Period = 0 and then M.Epoch = 86_400 * Second
              and then M.Depth = 60 * Second and then M.Suggested_Delay = 6 * Second, "live");
      Assert (To_String (M.Location) = "https://example.com/new.mpd" and then M.Clocks.Last_Index = 1,
              "where and when");
      Assert (M.Periods.Last_Index = 2 and then M.Periods (1).Length = 86_401 * Second
              and then not M.Periods (2).Has_Length, "periods; the announced one is left out");
   end Live;

   procedure Refusals (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Rep : constant String := "<Representation id='r' bandwidth='1'/>";
      M   : Manifest;
   begin
      Refused ("", Unknown_Format);
      Refused ("#EXTM3U", Unknown_Format);
      Refused ("<html></html>", Unknown_Format);
      Refused ("<MPD>");
      Refused ("<MPD></MPX>");
      Refused ("<MPD/><MPD/>");
      Refused ("<MPD a='1' a='2'/>");
      Refused ("<MPD a='&x;'/>");
      Refused ("<MPD type='other'/>");
      Refused (Static (""));
      Refused ("<!DOCTYPE MPD [<!ENTITY a 'b'>]><MPD/>", Unsupported_Feature);
      Refused ("<?xml version='1.0' encoding='UTF-16'?><MPD/>", Unsupported_Feature);
      Refused (Static ("<Period xlink:href='http://ads.example.com/'/>"), Unsupported_Feature);
      Refused (One ("<SegmentTemplate media='$Number$'/>"));
      Refused (One ("<SegmentTemplate duration='1' media='$Time$'/>"));
      Refused (One ("<SegmentTemplate duration='1' media='$Number'/>"));
      Refused (One ("<SegmentTemplate duration='1' media='$Number%d$'/>"));
      Refused (One ("<SegmentTemplate duration='1' timescale='0' media='$Number$'/>"));
      Refused (One ("<SegmentTemplate media='$Time$'><SegmentTimeline><S d='0'/></SegmentTimeline></SegmentTemplate>"));
      Refused (One ("<SegmentTemplate media='$Time$'><SegmentTimeline><S t='9' d='9'/><S t='3' d='1'/>"
                    & "</SegmentTimeline></SegmentTemplate>"));
      Refused (One ("<SegmentTemplate media='$Time$'><SegmentTimeline><S d='9' r='9223372036854775807'/>"
                    & "</SegmentTimeline></SegmentTemplate>"), Over_Limit);
      Refused (One ("<SegmentList duration='1'/>"));
      Refused (One ("<SegmentBase indexRange='9-3'/>"));
      Refused (Static ("<Period duration='P1M'/>"));
      Refused ("<MPD type='dynamic'><Period start='PT0S'/></MPD>");
      --  What only this program does not know is left out, and the rest is played.
      Read (One_Set ("<Representation id='x' bandwidth='1'><EssentialProperty schemeIdUri='urn:new'/></Representation>"
                     & "<Representation id='y' bandwidth='1' dependencyId='x'/>" & Rep), M);
      Assert (M.Periods (1).Sets (1).Representations.Last_Index = 1, "one is left");
      declare
         Deep : Unbounded_String;
      begin
         for K in 1 .. 100 loop
            Append (Deep, "<a>");
         end loop;
         Refused (To_String (Deep), Over_Limit);
      end;
   end Refusals;

   procedure Damage (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package Numbers is new Ada.Numerics.Discrete_Random (Natural);
      Source : Numbers.Generator;
      Whole  : constant String := Quoted (Static
        ("<BaseURL availabilityTimeOffset='1.5'>m/</BaseURL><Period start='PT1S' duration='PT9M'>"
         & "<AdaptationSet lang='de'>"
         & "<SegmentTemplate timescale='90' presentationTimeOffset='77' startNumber='9' media='$Time$_$Number%03d$'>"
         & "<SegmentTimeline><S t='99' d='90' r='3'/><S d='8' r='-1'/><S t='9999' d='7'/></SegmentTimeline>"
         & "</SegmentTemplate><Representation id='a' bandwidth='99'/></AdaptationSet><AdaptationSet>"
         & "<SegmentList duration='10'><SegmentURL mediaRange='1-9'/></SegmentList><Representation id='b' "
         & "bandwidth='7' width='16'/></AdaptationSet></Period><Period>&#x41;<![CDATA[x]]></Period>"));
      M      : Manifest;
      S      : Status_Code;
      Found  : Boolean;
      Got    : Segment;
      Good   : Natural := 0;
   begin
      Numbers.Reset (Source, 35);
      for Turn in 1 .. 30_000 loop
         declare
            Text : String := Whole;
         begin
            for K in 1 .. 1 + Numbers.Random (Source) mod 2 loop
               Text (Text'First + Numbers.Random (Source) mod Text'Length) :=
                 (case Numbers.Random (Source) mod 3 is
                    when 0      => Whole (Whole'First + Numbers.Random (Source) mod Whole'Length),
                    when 1      => Character'Val (48 + Numbers.Random (Source) mod 10),
                    when others => Character'Val (Numbers.Random (Source) mod 256));
            end loop;
            Parse (Text, Base, M, S);
            Assert (S in Ok | Unknown_Format | Malformed | Over_Limit | Unsupported_Feature, S'Image);
            if S = Ok then
               Good := Good + 1;
               for P of M.Periods loop
                  for Set of P.Sets loop
                     for R of Set.Representations loop
                        for K in Natural_64 range 0 .. 6 loop
                           Find (R, K, P.Length, Found, Got);
                        end loop;
                        Find (R, Position_At (R, P.Length), Tick'Last, Found, Got);
                        Find (R, Natural_64'Last, Tick'Last, Found, Got);
                     end loop;
                  end loop;
               end loop;
            end if;
         end;
      end loop;
      Assert (Good > 500, "some are still readable:" & Good'Image);
   end Damage;

   overriding function Name (T : Test_Case) return AUnit.Message_String is
     (AUnit.Format ("manifests"));

   overriding procedure Register_Tests (T : in out Test_Case) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Templates'Access, "M34-01 manifests with templates and single files are read");
      Register_Routine (T, Timelines'Access, "M34-01 manifests with timelines and lists are read");
      Register_Routine (T, Live'Access, "M34-01 live manifests are read");
      Register_Routine (T, Refusals'Access, "M34-02 manifests that break the rules are refused");
      Register_Routine (T, Damage'Access, "M34-02 damaged manifests end in a status");
   end Register_Tests;

end Videolib.Testing.Test_Manifests;
