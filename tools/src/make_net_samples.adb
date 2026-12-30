with Ada.Command_Line;
with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Containers.Indefinite_Vectors;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Streams.Stream_IO;
with Ada.Text_IO;
with GNAT.SHA256;
with GNAT.Sockets;
with Project_Tools.Processes;
with Videolib_Fixtures.Net_Samples;
with Videolib_Tool_Support;

--  The M34-01 samples of streamed video. This has FFmpeg write them into tests/fixtures/net/, and prints the digest of
--  each folder for the table of Videolib_Fixtures.Net_Samples. With --check it only verifies the committed files. It
--  is run by hand when the samples change, never by the tests; check_all runs only --check.
procedure Make_Net_Samples is
   use type Ada.Directories.File_Kind;
   package Processes renames Project_Tools.Processes;
   package Samples renames Videolib_Fixtures.Net_Samples;

   Target   : constant String := Videolib_Tool_Support.Root & "/" & Samples.Directory;
   Check    : constant Boolean :=
     Ada.Command_Line.Argument_Count = 1 and then Ada.Command_Line.Argument (1) = "--check";
   Failures : Natural := 0;

   package Name_Sets is new Ada.Containers.Indefinite_Ordered_Sets (String);

   function Digest_Of (Folder : String) return String is
      Names   : Name_Sets.Set;
      Context : GNAT.SHA256.Context := GNAT.SHA256.Initial_Context;
      Buffer  : Ada.Streams.Stream_Element_Array (1 .. 65_536);
      Last    : Ada.Streams.Stream_Element_Offset;

      procedure Note (Item : Ada.Directories.Directory_Entry_Type) is
      begin
         if Ada.Directories.Kind (Item) = Ada.Directories.Ordinary_File then
            Names.Include (Ada.Directories.Simple_Name (Item));
         end if;
      end Note;
   begin
      Ada.Directories.Search (Folder, "", Process => Note'Access);
      for Name of Names loop
         GNAT.SHA256.Update (Context, Name & ASCII.LF);
         declare
            File : Ada.Streams.Stream_IO.File_Type;
         begin
            Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Folder & "/" & Name);
            while not Ada.Streams.Stream_IO.End_Of_File (File) loop
               Ada.Streams.Stream_IO.Read (File, Buffer, Last);
               GNAT.SHA256.Update (Context, Buffer (1 .. Last));
            end loop;
            Ada.Streams.Stream_IO.Close (File);
         end;
      end loop;
      return GNAT.SHA256.Digest (Context);
   end Digest_Of;

   --  Run FFmpeg inside a folder of Target; the arguments are separated by single spaces, and "~" stands for a
   --  space inside one.
   procedure Run (Folder, Arguments : String) is
      Args  : Processes.Argument_Vectors.Vector;
      First : Positive := Arguments'First;

      procedure Add (Value : String) is
         Clean : String := Value;
      begin
         for C of Clean loop
            C := (if C = '~' then ' ' else C);
         end loop;
         Args.Append (Processes.Argument (Clean));
      end Add;
   begin
      for Word of Processes.Argument_Vectors.Vector'
        [Processes.Argument ("-nostdin"), Processes.Argument ("-loglevel"), Processes.Argument ("error"),
         Processes.Argument ("-y"), Processes.Argument ("-bitexact")]
      loop
         Args.Append (Word);
      end loop;
      for K in Arguments'Range loop
         if Arguments (K) = ' ' then
            Add (Arguments (First .. K - 1));
            First := K + 1;
         end if;
      end loop;
      Add (Arguments (First .. Arguments'Last));
      Ada.Directories.Create_Path (Target & "/" & Folder);
      if Processes.Run_Status
           ("make " & Folder, Target & "/" & Folder, Processes.Locate_Command ("ffmpeg"), Args) /= 0
      then
         Ada.Text_IO.Put_Line ("make_net_samples: FFmpeg failed in " & Folder);
         Failures := Failures + 1;
      end if;
   end Run;

   package Packet_Vectors is new Ada.Containers.Indefinite_Vectors
     (Positive, Ada.Streams.Stream_Element_Array, Ada.Streams."=");

   --  Have FFmpeg send one medium of a file in the folder "rtp" as RTP packets, and write them to Name.rtp, each behind
   --  its length in two bytes (RFC 4571), with their description in Name.sdp. The packets are small, so that pictures
   --  need several.
   procedure Capture (Name, Arguments : String) is
      use GNAT.Sockets;
      use type Ada.Streams.Stream_Element_Offset;
      Port    : constant := 41_000;
      Sockets : array (0 .. 1) of Socket_Type;
      Packets : Packet_Vectors.Vector;

      task Receiver is
         entry Finish;
      end Receiver;

      task body Receiver is
         Buffer : Ada.Streams.Stream_Element_Array (1 .. 65_536);
         Last   : Ada.Streams.Stream_Element_Offset;
         Done   : Boolean := False;
      begin
         loop
            begin
               Receive_Socket (Sockets (0), Buffer, Last);
               Packets.Append (Buffer (1 .. Last));
            exception
               when Socket_Error =>
                  --  Nothing for a while.
                  exit when Done;
                  select
                     accept Finish;
                     Done := True;
                  else
                     null;
                  end select;
            end;
         end loop;
      end Receiver;
   begin
      for K in Sockets'Range loop
         Create_Socket (Sockets (K), Family_Inet, Socket_Datagram);
         Set_Socket_Option (Sockets (K), Socket_Level, (Receive_Buffer, 1_048_576));
         Set_Socket_Option (Sockets (K), Socket_Level, (Receive_Timeout, 0.3));
         Bind_Socket (Sockets (K), (Family_Inet, Inet_Addr ("127.0.0.1"), Port_Type (Port + K)));
      end loop;
      Run ("rtp", "-readrate 8 " & Arguments & " -f rtp -sdp_file " & Name & ".sdp rtp://127.0.0.1:41000?pkt_size=400");
      Receiver.Finish;
      while not Receiver'Terminated loop
         delay 0.01;
      end loop;
      for S of Sockets loop
         Close_Socket (S);
      end loop;
      declare
         File : Ada.Streams.Stream_IO.File_Type;
      begin
         Ada.Streams.Stream_IO.Create (File, Ada.Streams.Stream_IO.Out_File, Target & "/rtp/" & Name & ".rtp");
         for P of Packets loop
            Ada.Streams.Stream_IO.Write
              (File, [Ada.Streams.Stream_Element (P'Length / 256), Ada.Streams.Stream_Element (P'Length mod 256)]);
            Ada.Streams.Stream_IO.Write (File, P);
         end loop;
         Ada.Streams.Stream_IO.Close (File);
      end;
   exception
      when Error : others =>
         Ada.Text_IO.Put_Line ("make_net_samples: " & Name & ": " & Ada.Exceptions.Exception_Message (Error));
         Failures := Failures + 1;
         abort Receiver;
   end Capture;

   procedure Make is
      Tone     : constant String := " -f lavfi -i sine=f=440:r=24000:d=8";
      H264     : constant String :=
        " -c:v libx264 -preset slow -g 20 -keyint_min 20 -sc_threshold 0 -bf 2 -flags:v +bitexact -threads 1"
        & " -pix_fmt yuv420p -c:a aac -b:a 24k -flags:a +bitexact -shortest";
      VP8      : constant String :=
        " -c:v libvpx -b:v 40k -g 20 -keyint_min 20 -auto-alt-ref 0 -threads 1 -flags +bitexact -f webm -dash 1 ";
      Three    : constant String :=
        "-i ../files/low.mp4 -i ../files/high.mp4 -map 0:v -map 1:v -map 0:a -c copy -copypriorss 1";
      DASH     : constant String :=
        Three & " -f dash -adaptation_sets id=0,streams=v~id=1,streams=a -seg_duration 2";
   begin
      Run ("files", "-f lavfi -i testsrc2=s=64x36:r=10:d=8" & Tone & H264 & " -b:v 30k low.mp4");
      Run ("files", "-f lavfi -i testsrc2=s=128x72:r=10:d=8" & Tone & H264 & " -b:v 90k high.mp4");
      Run ("hls_ts", "-i ../files/low.mp4 -c copy -f hls -hls_time 2 -hls_playlist_type vod"
           & " -hls_segment_filename %d.ts index.m3u8");
      Run ("hls_split", Three & " -f hls -hls_time 2 -hls_playlist_type vod -hls_segment_type fmp4"
           & " -master_pl_name index.m3u8 -var_stream_map"
           & " v:0,agroup:a~v:1,agroup:a~a:0,agroup:a,language:en,default:yes"
           & " -hls_segment_filename %v_%d.m4s %v.m3u8");
      Run ("dash_template", DASH & " -use_timeline 0 index.mpd");
      Run ("dash_timeline", DASH & " -use_timeline 1 index.mpd");
      Run ("dash_list", DASH & " -single_file 1 -global_sidx 1 -use_timeline 0 index.mpd");
      Run ("dash_webm", "-f lavfi -i testsrc2=s=64x36:r=10:d=8" & VP8 & "low.webm");
      Run ("dash_webm", "-f lavfi -i testsrc2=s=128x72:r=10:d=8" & VP8 & "high.webm");
      Run ("dash_webm", "-f lavfi -i sine=f=440:r=48000:d=8 -c:a libopus -b:a 16k -flags +bitexact -f webm -dash 1"
           & " sound.webm");
      Run ("dash_webm", "-f webm_dash_manifest -i low.webm -f webm_dash_manifest -i high.webm -f webm_dash_manifest"
           & " -i sound.webm -map 0 -map 1 -map 2 -c copy -f webm_dash_manifest"
           & " -adaptation_sets id=0,streams=0,1~id=1,streams=2 index.mpd");
      Run ("rtp", "-f lavfi -i testsrc2=s=64x48:r=25:d=4 -f lavfi -i sine=f=440:r=48000:d=4 -c:v mpeg2video -g 10 -bf 2"
           & " -b:v 60k -c:a mp2 -b:a 48k -flags +bitexact -threads 1 mpeg2.mkv");
      Run ("rtp", "-f lavfi -i testsrc2=s=64x48:r=10:d=4 -f lavfi -i sine=f=440:r=32000:d=4 -c:v mpeg4 -g 10 -b:v 40k"
           & " -c:a libmp3lame -b:a 32k -flags +bitexact -threads 1 mpeg4.mkv");
      Run ("rtp", "-i mpeg4.mkv -map 0 -c:v copy -c:a pcm_mulaw -ar 8000 mulaw.mov");
      Run ("rtp", "-i mpeg4.mkv -map 0 -c:v copy -c:a pcm_alaw -ar 8000 alaw.mov");
      Capture ("h264", "-i ../files/low.mp4 -map 0:v -c copy");
      Capture ("aac", "-i ../files/low.mp4 -map 0:a -c copy -copypriorss 1");
      Capture ("latm", "-i ../files/low.mp4 -map 0:a -c copy -copypriorss 1 -rtpflags latm");
      Capture ("mpeg2", "-i mpeg2.mkv -map 0:v -c copy");
      Capture ("mp2", "-i mpeg2.mkv -map 0:a -c copy -copypriorss 1");
      Capture ("mpeg4", "-i mpeg4.mkv -map 0:v -c copy");
      Capture ("mp3", "-i mpeg4.mkv -map 0:a -c copy -copypriorss 1");
      Capture ("mulaw", "-i mulaw.mov -map 0:a -c copy -copypriorss 1");
      Capture ("alaw", "-i alaw.mov -map 0:a -c copy -copypriorss 1");
   end Make;
begin
   if not Check then
      Make;
   end if;
   for Item of Samples.Folders loop
      declare
         Digest : constant String :=
           (if Ada.Directories.Exists (Target & "/" & Item.Name.all) then Digest_Of (Target & "/" & Item.Name.all)
            else "missing");
      begin
         Ada.Text_IO.Put_Line
           (Item.Name.all & " " & Digest
            & (if Digest = Item.Digest.all then "" else "  (differs from the table)"));
         if Check and then Digest /= Item.Digest.all then
            Failures := Failures + 1;
         end if;
      end;
   end loop;
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Make_Net_Samples;
