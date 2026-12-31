with Ada.Real_Time;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with AUnit.Assertions;
with Videolib.Testing.Build_Options;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Playback;
with Videolib.Frames;
with Videolib.Readers;
with Videolib.Sources;
with Videolib.Internal.Network.Addresses;
with Videolib.Internal.Network.Fetches;
with Videolib.Network.Files;
with Videolib.Network.Rules;
with Videolib.Testing.Network_Servers;

package body Videolib.Testing.Test_Network_Files is

   use Ada.Strings.Unbounded;
   use AUnit.Assertions;
   use type Ada.Real_Time.Time;
   use type Ada.Real_Time.Time_Span;
   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Streams.Stream_Element_Offset;
   use type Videolib.Packets.Packet_Info;

   Movie : constant String :=
     (if Build_Options.With_AVC then "fixtures/interop/mp4_avc_32x24.mp4" else "fixtures/net/rtp/mpeg4.mkv");

   function Text (Value : String) return Unbounded_String renames To_Unbounded_String;

   --  Bytes to be filled and then served.
   type Fillable is access all Byte_Array;

   function File_Bytes (Path : String) return Network_Servers.Bytes_Access is
      use Ada.Streams.Stream_IO;
      F : File_Type;
   begin
      Open (F, In_File, Path);
      declare
         Data : constant Fillable := new Byte_Array (1 .. Byte_Offset (Size (F)));
         Last : Byte_Offset;
      begin
         Read (F, Data.all, Last);
         Close (F);
         return Network_Servers.Bytes_Access (Data);
      end;
   end File_Bytes;

   --  Bytes that differ from place to place.
   function Pattern (Size : Byte_Offset) return Network_Servers.Bytes_Access is
      Data : constant Fillable := new Byte_Array (1 .. Size);
   begin
      for K in Data'Range loop
         Data (K) := Ada.Streams.Stream_Element ((K * 7 + K / 251) mod 256);
      end loop;
      return Network_Servers.Bytes_Access (Data);
   end Pattern;

   Quick : constant Videolib.Network.Rules.Rule_Set := (Stall_Limit => 1, Connect_Limit => 2, Retries => 2,
        others => <>);

   procedure Resolving (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Base : constant String := "http://a/b/c/d;p?q";

      procedure Check (Reference, Wanted : String) is
         Got : constant String := Videolib.Internal.Network.Addresses.Resolve (Base, Reference);
      begin
         Assert (Got = Wanted, "'" & Reference & "' gives " & Got & ", not " & Wanted);
      end Check;
   begin
      --  RFC 3986, 5.4; fragments are left off.
      Check ("g:h", "g:h");
      Check ("g", "http://a/b/c/g");
      Check ("./g", "http://a/b/c/g");
      Check ("g/", "http://a/b/c/g/");
      Check ("/g", "http://a/g");
      Check ("//g", "http://g");
      Check ("?y", "http://a/b/c/d;p?y");
      Check ("g?y", "http://a/b/c/g?y");
      Check ("#s", "http://a/b/c/d;p?q");
      Check ("g?y#s", "http://a/b/c/g?y");
      Check (";x", "http://a/b/c/;x");
      Check ("", "http://a/b/c/d;p?q");
      Check (".", "http://a/b/c/");
      Check ("./", "http://a/b/c/");
      Check ("..", "http://a/b/");
      Check ("../g", "http://a/b/g");
      Check ("../..", "http://a/");
      Check ("../../g", "http://a/g");
      Check ("../../../g", "http://a/g");
      Check ("/./g", "http://a/g");
      Check ("/../g", "http://a/g");
      Check ("g.", "http://a/b/c/g.");
      Check ("..g", "http://a/b/c/..g");
      Check ("./../g", "http://a/b/g");
      Check ("g/./h", "http://a/b/c/g/h");
      Check ("g/../h", "http://a/b/c/h");
      Check ("g;x=1/../y", "http://a/b/c/y");
      Check ("g?y/../x", "http://a/b/c/g?y/../x");
      Assert (Videolib.Internal.Network.Addresses.Resolve ("https://h", "x") = "https://h/x", "a base without a path");
      Assert (Videolib.Internal.Network.Addresses.Host ("http://U:p@Ex.Org:80/x@y") = "ex.org", "host after a user");
      Assert (Videolib.Internal.Network.Addresses.Host ("http://[::1]:8/") = "::1", "IPv6 host");
      Assert (Videolib.Internal.Network.Addresses.Host ("http://good.org?@bad.org/") = "good.org",
        "query without a path");
   end Resolving;

   procedure Rules_Hold (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Network.Rules;
      Set : Rule_Set;
   begin
      Assert (Allowed (Set, "http://a/x", "http://a/x"), "http");
      Assert (not Allowed (Set, "file:///etc/passwd", "http://a/x"), "file");
      Assert (not Allowed (Set, "ftp://a/x", "http://a/x"), "ftp");
      Assert (not Allowed (Set, "http://user@a/x", "http://a/x"), "a user name");
      Assert (not Allowed (Set, "http://b/x", "https://a/x", "https://a/x"), "from https to http");
      Set.Allow_Downgrade := True;
      Assert (Allowed (Set, "http://b/x", "https://a/x", "https://a/x"), "downgrade allowed");
      Set.Allow_Other_Hosts := False;
      Assert (not Allowed (Set, "http://b/x", "https://a/x"), "another host");
      Assert (Allowed (Set, "http://A/x", "https://a/x"), "the same host");
      Set.Hosts.Append ("*.example.org");
      Set.Hosts.Append ("b");
      Assert (Allowed (Set, "http://b/x", "https://a/x"), "a listed host");
      Assert (Allowed (Set, "https://v.example.org/x", "https://a/x"), "below a listed name");
      Assert (not Allowed (Set, "https://example.org/x", "https://a/x"), "the name itself");
      Assert (not Allowed (Set, "https://badexample.org/x", "https://a/x"), "a longer name");
      Assert (not Allowed (Set, "https://a/x", "https://a/x"), "the origin when not listed");
      Set := (Allow_HTTP => False, others => <>);
      Assert (not Allowed (Set, "http://a/x", "http://a/x"), "http forbidden");
   end Rules_Hold;

   --  Read all packets of two readers and compare them.
   procedure Compare (A, B : in out Videolib.Readers.Reader; Count : out Natural) is
      P, Q   : Videolib.Packets.Packet;
      S, S_B : Status_Code;
   begin
      Count := 0;
      loop
         Videolib.Readers.Next_Packet (A, P, S);
         Videolib.Readers.Next_Packet (B, Q, S_B);
         Assert (S = S_B, "packet" & Count'Image & ": " & S'Image & " and " & S_B'Image);
         exit when S /= Ok;
         Assert (Videolib.Packets.Info (P) = Videolib.Packets.Info (Q), "description of packet" & Count'Image);
         Assert (Videolib.Packets.Payload (P) = Videolib.Packets.Payload (Q), "bytes of packet" & Count'Image);
         Count := Count + 1;
      end loop;
      Assert (S = End_Of_Stream, "ends with " & S'Image);
   end Compare;

   procedure Same_As_File (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : Network_Servers.Server;
      Limits : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;

      procedure Try (Path : String) is
         File   : aliased Videolib.Network.Files.File;
         Source : aliased Videolib.Sources.Source;
         Net, Disk : Videolib.Readers.Reader;
         Found  : Videolib.Readers.Seek_Result;
         S      : Status_Code;
         Count  : Natural;
      begin
         File.Open (Server.Address (Path), Quick, S);
         Assert (S = Ok, Path & " opens: " & S'Image);
         Videolib.Sources.Open_Adapter (Source, File'Access, File.Capabilities, Limits, S);
         Assert (S = Ok, "source: " & S'Image);
         Videolib.Readers.Open (Net, Source, Videolib.Readers.Default_Options, Limits, S);
         Assert (S = Ok, Path & " is read: " & S'Image);
         Videolib.Readers.Open_File (Disk, Movie, Videolib.Readers.Default_Options, Limits, S);
         Assert (S = Ok, "disk: " & S'Image);
         Compare (Net, Disk, Count);
         Assert (Count > 1, "packets:" & Count'Image);
         if File.Capabilities.Seekable then
            Videolib.Readers.Seek (Net, Videolib.Readers.Selected_Video (Net), 0, Videolib.Readers.Previous_Sync,
                                   Found, S);
            Assert (S = Ok, "seek: " & S'Image);
            Videolib.Readers.Seek (Disk, Videolib.Readers.Selected_Video (Disk), 0, Videolib.Readers.Previous_Sync,
                                   Found, S);
            Compare (Net, Disk, Count);
         end if;
         Videolib.Readers.Close (Net);
         Videolib.Sources.Close (Source, S);
         File.Close;
      end Try;
   begin
      Server.Start;
      Server.Put ("/plain.mp4", (Content => File_Bytes (Movie), others => <>));
      Server.Put ("/broken.mp4", (Content => File_Bytes (Movie), Break_After => 700, Breaks => 2, others => <>));
      Server.Put ("/moved", (Code => 302, Location => Text ("plain.mp4"), others => <>));
      Try ("/plain.mp4");
      Try ("/broken.mp4");
      Try ("/moved");
      Server.Stop;
   end Same_As_File;

   procedure Played (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server  : Network_Servers.Server;
      File    : aliased Videolib.Network.Files.File;
      Source  : aliased Videolib.Sources.Source;
      Session : Videolib.Playback.Session;
      Frame   : Videolib.Frames.Frame;
      S       : Status_Code;
      Count   : Natural := 0;
      Late    : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (30);
   begin
      Server.Start;
      Server.Put ("/m.mp4", (Content => File_Bytes (Movie), others => <>));
      File.Open (Server.Address ("/m.mp4"), Quick, S);
      Assert (S = Ok, "opens: " & S'Image);
      Videolib.Sources.Open_Adapter (Source, File'Access, File.Capabilities, Videolib.Limits.Default_Limits, S);
      Videolib.Playback.Open_Source
        (Session, Source, S, (Mode => Videolib.Playback.Asynchronous, others => <>));
      Assert (S = Ok, "session: " & S'Image);
      Videolib.Playback.Play (Session, S);
      loop
         Videolib.Playback.Poll (Session, Frame, S);
         exit when S = End_Of_Stream;
         Assert (S in Ok | Would_Block, "poll: " & S'Image);
         Count := Count + (if S = Ok then 1 else 0);
         Assert (Ada.Real_Time.Clock < Late, "it never ends");
         delay 0.002;
      end loop;
      Assert (Count > 1, "pictures:" & Count'Image);
      Videolib.Playback.Close (Session);
      Videolib.Sources.Close (Source, S);
      Assert (S = Ok, "the source is free again: " & S'Image);
   end Played;

   procedure Cache_Works (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : Network_Servers.Server;
      File   : Videolib.Network.Files.File;
      Data   : constant Network_Servers.Bytes_Access := Pattern (3_000_000);
      S      : Status_Code;

      procedure Check (Offset : Byte_Count; Count : Byte_Offset) is
         Buffer : Byte_Array (1 .. Count);
         Next   : Byte_Offset := 1;
         Last   : Byte_Offset;
      begin
         while Next <= Count loop
            File.Read (Offset + Byte_Count (Next - 1), Buffer (Next .. Count), Last, S);
            Assert (S = Ok and then Last >= Next, "read at" & Offset'Image & ": " & S'Image);
            Next := Last + 1;
         end loop;
         Assert (Buffer = Data (Byte_Offset (Offset) + 1 .. Byte_Offset (Offset) + Count), "bytes at" & Offset'Image);
      end Check;

      Before : Natural;
   begin
      Server.Start;
      Server.Put ("/d", (Content => Data, others => <>));
      File.Open (Server.Address ("/d"), Quick, S, Cache => 4 * 65_536);
      Assert (S = Ok, "opens: " & S'Image);
      Check (0, 1000);
      Check (1000, 100_000);
      Assert (File.Requests = 1, "reading on needs one request, not" & File.Requests'Image);
      Before := File.Requests;
      Check (500, 60_000);
      Assert (File.Requests = Before, "what is in the cache is not asked for again");
      Check (2_900_000, 100_000);
      Assert (File.Requests = Before + 1, "a jump asks once");
      Check (0, 200);
      Check (1_500_000, 300_000);
      Check (65_530, 20);
      File.Close;
   end Cache_Works;

   --  What servers that misbehave lead to, and that nothing waits for ever.
   procedure Hostile (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : Network_Servers.Server;
      Data   : constant Network_Servers.Bytes_Access := Pattern (200_000);

      procedure Try
        (Path    : String;
         Wanted  : Status_Code;
         Seconds : Positive := 15;
         Set     : Videolib.Network.Rules.Rule_Set := Quick)
      is
         Item   : Videolib.Internal.Network.Fetches.Fetch;
         Buffer : Byte_Array (1 .. 8_192);
         Last   : Byte_Offset;
         S      : Status_Code;
         Total  : Byte_Offset := 0;
         Start  : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
      begin
         Videolib.Internal.Network.Fetches.Open (Item, Server.Address (Path), Set, S);
         while S = Ok loop
            Videolib.Internal.Network.Fetches.Read (Item, Buffer, Last, S);
            exit when S = Ok and then Last < 1;
            if S = Ok then
               Assert (Buffer (1 .. Last) = Data (Total + 1 .. Total + Last), Path & ": wrong bytes");
               Total := Total + Last;
            end if;
         end loop;
         Assert (S = Wanted, Path & " gives " & S'Image & ", not " & Wanted'Image & " after" & Total'Image);
         Assert (S /= Ok or else Total = Data'Length, Path & ": bytes" & Total'Image);
         Assert (Ada.Real_Time.Clock - Start < Ada.Real_Time.Seconds (Seconds), Path & " takes too long");
      end Try;
   begin
      Server.Start;
      Server.Put ("/good", (Content => Data, others => <>));
      Server.Put ("/chunked", (Content => Data, Chunked => True, Ranges => False, others => <>));
      Server.Put ("/breaks", (Content => Data, Break_After => 60_000, Breaks => 2, others => <>));
      Server.Put ("/always", (Content => Data, Break_After => 100, Breaks => 1_000, others => <>));
      Server.Put ("/no-ranges", (Content => Data, Ranges => False, Break_After => 60_000, Breaks => 1, others => <>));
      Server.Put ("/replaced", (Content => Data, Break_After => 60_000, Breaks => 1, Next_Tag => Text ("""two"""),
                                others => <>));
      Server.Put ("/stalls", (Content => Data, Ranges => False, Stall_After => 5_000, others => <>));
      Server.Put ("/crawls", (Content => Data, Ranges => False, Pause => 0.2, Piece => 10, others => <>));
      Server.Put ("/circle", (Code => 302, Location => Text ("/circle"), others => <>));
      Server.Put ("/file", (Code => 302, Location => Text ("file:///etc/passwd"), others => <>));
      Server.Put ("/elsewhere", (Code => 307, Location => Text ("http://localhost:1/x"), others => <>));
      Server.Put ("/error", (Code => 500, others => <>));
      Try ("/good", Ok);
      Try ("/chunked", Ok);
      Try ("/breaks", Ok);
      Try ("/always", Truncated);
      Try ("/no-ranges", Truncated);
      Try ("/replaced", Integrity_Error);
      Try ("/stalls", Timed_Out);
      Try ("/crawls", Timed_Out);
      Try ("/circle", Over_Limit);
      Assert (Server.Hits ("/circle") = Quick.Max_Redirects + 1, "redirects:" & Server.Hits ("/circle")'Image);
      Try ("/file", Invalid_Argument);
      Try ("/elsewhere", Invalid_Argument, Set => (Quick with delta Allow_Other_Hosts => False));
      Try ("/missing", Unreadable);
      Try ("/error", Io_Error);
      --  A caller that takes its time is not a slow server.
      declare
         Item   : Videolib.Internal.Network.Fetches.Fetch;
         Buffer : Byte_Array (1 .. 100);
         Last   : Byte_Offset;
         S      : Status_Code;
      begin
         Videolib.Internal.Network.Fetches.Open (Item, Server.Address ("/good"), Quick, S);
         Assert (S = Ok, "/good opens: " & S'Image);
         for Turn in 1 .. 3 loop
            Videolib.Internal.Network.Fetches.Read (Item, Buffer, Last, S);
            Assert (S = Ok and then Last >= 1, "read" & Turn'Image & " of a slow caller: " & S'Image);
            delay 1.2;
         end loop;
      end;
      Server.Stop;
   end Hostile;

   procedure Cancelling (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Server : Network_Servers.Server;
      Item   : Videolib.Internal.Network.Fetches.Fetch;
      Token  : constant Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
      Buffer : Byte_Array (1 .. 100);
      Last   : Byte_Offset;
      S      : Status_Code;
   begin
      Server.Start;
      Server.Put ("/good", (Content => Pattern (200_000), others => <>));
      Videolib.Internal.Network.Fetches.Open (Item, Server.Address ("/good"), Quick, S, Token => Token);
      Assert (S = Ok, "opens");
      Videolib.Limits.Cancel (Token);
      Videolib.Internal.Network.Fetches.Read (Item, Buffer, Last, S);
      Assert (S = Cancelled and then Last < Buffer'First, "read: " & S'Image);
      Videolib.Internal.Network.Fetches.Open (Item, Server.Address ("/good"), Quick, S, Token => Token);
      Assert (S = Cancelled, "open: " & S'Image);
   end Cancelling;

   overriding function Name (T : Test_Case) return AUnit.Message_String is
     (AUnit.Format ("network files"));

   overriding procedure Register_Tests (T : in out Test_Case) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Resolving'Access, "M34-01 references resolve as RFC 3986 says");
      Register_Routine (T, Same_As_File'Access, "M34-01 a file over HTTP gives the packets of the file");
      Register_Routine (T, Played'Access, "M34-01 a file over HTTP plays");
      Register_Routine (T, Cache_Works'Access, "M34-01 the cache holds what was read");
      Register_Routine (T, Rules_Hold'Access, "M34-02 the rules on addresses hold");
      Register_Routine (T, Hostile'Access, "M34-02 servers that misbehave end in a status, in time");
      Register_Routine (T, Cancelling'Access, "M34-02 a cancelled transfer ends");
   end Register_Tests;

end Videolib.Testing.Test_Network_Files;
