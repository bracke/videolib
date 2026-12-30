with Ada.Command_Line;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with GNAT.SHA256;
with Project_Tools.Processes;
with Videolib_Fixtures.Audio_Interop;
with Videolib_Fixtures.Interop;
with Videolib_Tool_Support;

--  The M22 audio interoperability samples (the offline oracle of owner decision 2026-12-25, docs/TESTING.md).
--  For each case of Videolib_Fixtures.Audio_Interop this writes the case's signal as raw audio and the
--  YUV420P frames of Videolib_Fixtures.Interop as raw video, has FFmpeg encode and multiplex them into
--  tests/fixtures/interop/audio/, and, for Opus, Vorbis and AAC, has libopus, libvorbis or FFmpeg decode the
--  track to 32-bit float (FFmpeg removes the codec delay and the end padding). It prints each file's SHA-256 for the
--  case table. With --check it only verifies the committed files against their digests. It is run by hand
--  when the cases change, never by the tests; check_all runs only --check.
procedure Make_Audio_Samples is
   use Ada.Strings.Unbounded;
   package Processes renames Project_Tools.Processes;
   package Audio renames Videolib_Fixtures.Audio_Interop;
   package Interop renames Videolib_Fixtures.Interop;
   use type Audio.Oracle_Kind;
   use type Audio.Encoding;
   use type Audio.Container;
   function A (Value : String) return Unbounded_String renames Processes.Argument;

   Target   : constant String := Videolib_Tool_Support.Root & "/" & Audio.Directory;
   Check    : constant Boolean :=
     Ada.Command_Line.Argument_Count = 1 and then Ada.Command_Line.Argument (1) = "--check";
   Failures : Natural := 0;

   function Digest_Of (Path : String) return String is
      File    : Ada.Streams.Stream_IO.File_Type;
      Context : GNAT.SHA256.Context := GNAT.SHA256.Initial_Context;
      Buffer  : Ada.Streams.Stream_Element_Array (1 .. 65_536);
      Last    : Ada.Streams.Stream_Element_Offset;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Path);
      while not Ada.Streams.Stream_IO.End_Of_File (File) loop
         Ada.Streams.Stream_IO.Read (File, Buffer, Last);
         GNAT.SHA256.Update (Context, Buffer (1 .. Last));
      end loop;
      Ada.Streams.Stream_IO.Close (File);
      return GNAT.SHA256.Digest (Context);
   end Digest_Of;

   function Image (N : Natural) return String is
     (Videolib_Tool_Support.Image (Long_Long_Integer (N)));

   procedure Run (What : String; Args : Processes.Argument_Vectors.Vector) is
   begin
      if Processes.Run_Status (What, Target, Processes.Locate_Command ("ffmpeg"), Args) /= 0 then
         Ada.Text_IO.Put_Line ("make_audio_samples: FFmpeg could not " & What);
         Failures := Failures + 1;
      end if;
   end Run;

   procedure Encode (Item : Audio.Case_Info) is
      Video  : constant String := Target & "/input_video.raw";
      Sound  : constant String := Target & "/input_audio.raw";
      Output : constant String := Target & "/" & Item.Name.all;
      Args   : Processes.Argument_Vectors.Vector;

      procedure Add (Value : String) is
      begin
         Args.Append (A (Value));
      end Add;
   begin
      Videolib_Tool_Support.Write_Bytes (Video, Interop.Raw_Frames (Interop.YUV420P));
      Videolib_Tool_Support.Write_Bytes (Sound, Audio.Raw_Audio (Item));
      Add ("-hide_banner"); Add ("-loglevel"); Add ("error"); Add ("-y");
      Add ("-f"); Add ("rawvideo"); Add ("-pix_fmt"); Add ("yuv420p");
      Add ("-s"); Add (Image (Interop.Width) & "x" & Image (Interop.Height)); Add ("-r"); Add ("10");
      Add ("-i"); Add (Video);
      if Item.Audio = Audio.DTS_Express_Codec then
         Add ("-f"); Add ("dts");
         Add ("-i"); Add (Videolib_Tool_Support.Root & "/" & Audio.Directory & "/" & Audio.Express_Source);
      else
         Add ("-f"); Add ("s16le"); Add ("-ar"); Add (Image (Item.Rate)); Add ("-ac"); Add (Image (Item.Channels));
         if Item.Channels = 6 then
            Add ("-ch_layout"); Add ("5.1");
         end if;
         Add ("-i"); Add (Sound);
      end if;
      Add ("-map"); Add ("0:v"); Add ("-map"); Add ("1:a"); Add ("-threads"); Add ("1");
      case Item.Box is
         when Audio.Matroska_File =>
            Add ("-c:v"); Add ("rawvideo");
         when Audio.WebM_File =>
            Add ("-c:v"); Add ("libvpx"); Add ("-b:v"); Add ("400k"); Add ("-deadline"); Add ("good");
            Add ("-cpu-used"); Add ("0"); Add ("-auto-alt-ref"); Add ("0"); Add ("-lag-in-frames"); Add ("0");
            Add ("-g"); Add ("2");
         when Audio.AVI_File =>
            Add ("-c:v"); Add ("rawvideo"); Add ("-pix_fmt"); Add ("yuyv422");
         when Audio.MOV_File =>
            Add ("-c:v"); Add ("rawvideo"); Add ("-pix_fmt"); Add ("rgb24");
         when Audio.MP4_File =>
            Add ("-c:v"); Add ("mjpeg"); Add ("-pix_fmt"); Add ("yuvj420p"); Add ("-q:v"); Add ("2");
         when Audio.GP3_File =>
            Add ("-c:v"); Add ("mpeg4"); Add ("-q:v"); Add ("3");
         when Audio.MPEG_File =>
            --  MPEG-2 knows no 10 pictures a second.
            Add ("-r"); Add ("25"); Add ("-c:v"); Add ("mpeg2video"); Add ("-q:v"); Add ("3");
            if Item.Box = Audio.LATM_File then
               Add ("-mpegts_flags"); Add ("+latm");
            elsif Item.Box = Audio.M2TS_File then
               Add ("-mpegts_m2ts_mode"); Add ("1");
            end if;
         when Audio.Ogg_File =>
            Add ("-c:v"); Add ("libtheora"); Add ("-q:v"); Add ("7");
         when Audio.FLV_File | Audio.New_FLV_File =>
            Add ("-c:v"); Add ("flv"); Add ("-q:v"); Add ("3");
         when Audio.ASF_File =>
            Add ("-c:v"); Add ("wmv1"); Add ("-q:v"); Add ("3");
      end case;
      Add ("-c:a");
      --  The FFmpeg 9.1 at hand has its own Opus encoder only.
      Add (if Item.Audio = Audio.Opus_Codec and then Item.Box = Audio.New_FLV_File then "opus"
           else Audio.Encoder_Name (Item.Audio));
      case Item.Audio is
         when Audio.Opus_Codec =>
            Add ("-b:a"); Add (if Item.Channels = 6 then "192k" else "96k");
            if Item.Box = Audio.New_FLV_File then
               Add ("-strict:a"); Add ("-2");
            else
               Add ("-application"); Add ("audio");
            end if;
            if Item.Channels = 6 then
               Add ("-mapping_family"); Add ("1");
            end if;
         when Audio.Vorbis_Codec =>
            Add ("-q:a"); Add ("4");
         when Audio.AAC_Encoding =>
            if Item.Audio = Audio.AAC_Main_Codec then
               Add ("-profile:a"); Add ("aac_main"); Add ("-aac_pred"); Add ("1");
            elsif Item.Audio = Audio.AAC_LTP_Codec then
               Add ("-profile:a"); Add ("aac_ltp"); Add ("-aac_ltp"); Add ("1"); Add ("-strict"); Add ("-2");
            end if;
            if Item.Audio in Audio.HE_AAC_Encoding then
               Add ("-profile:a"); Add (if Item.Audio = Audio.HE_AAC_Codec then "aac_he" else "aac_he_v2");
               if Item.Box in Audio.MOV_File | Audio.AVI_File then
                  --  The configuration does not tell of band replication.
                  Add ("-signaling"); Add ("implicit");
               end if;
               Add ("-b:a"); Add (if Item.Channels = 6 then "160k" elsif Item.Channels = 1 then "32k"
                                  elsif Item.Audio = Audio.HE_AAC_V2_Codec then "32k" else "64k");
            else
               Add ("-b:a"); Add (if Item.Channels = 6 then "256k" else "128k");
               Add ("-aac_pns"); Add ("0");
            end if;
         when Audio.AC3_Codec | Audio.EAC3_Codec =>
            Add ("-b:a"); Add (if Item.Channels = 6 then "448k" else "192k");
         when Audio.DTS_Codec =>
            --  For the sound alone: it would change how QuickTime names raw video.
            Add ("-strict:a"); Add ("-2");
            Add ("-b:a"); Add (if Item.Channels = 6 then "768k" else "384k");
         when Audio.DTS_Express_Codec | Audio.MLP_Codec =>
            Add ("-strict:a"); Add ("-2");
         when Audio.TrueHD_Codec =>
            --  For the MP4 writer too.
            Add ("-strict"); Add ("-2");
         when Audio.MP3_Codec | Audio.MP2_Codec =>
            Add ("-b:a"); Add (if Item.Rate < 32_000 then "48k" elsif Item.Channels = 1 then "96k" else "128k");
         when Audio.WMA_Encoding =>
            Add ("-b:a"); Add (if Item.Channels = 1 then "32k" else "128k");
         when Audio.Speex_Codec =>
            Add ("-cbr_quality"); Add ("8");
         when Audio.AMR_Codec =>
            Add ("-b:a"); Add ("12.2k");
         when Audio.AMR_WB_Codec =>
            Add ("-b:a"); Add ("23.85k");
         when Audio.FLAC_Codec =>
            Add ("-compression_level"); Add ("8");
            Add ("-strict"); Add ("experimental");
         when others =>
            null;
      end case;
      Add ("-fflags"); Add ("+bitexact"); Add ("-flags:v"); Add ("+bitexact"); Add ("-flags:a");
      --  Without a configuration apart, the FDK encoder puts ADTS headers into the packets.
      Add (if Item.Audio in Audio.HE_AAC_Encoding and then Item.Box in Audio.AVI_File | Audio.LATM_File
           then "+bitexact+global_header" else "+bitexact");
      Add ("-f");
      Add (case Item.Box is
              when Audio.Matroska_File => "matroska", when Audio.WebM_File => "webm",
              when Audio.AVI_File => "avi", when Audio.MP4_File => "mp4", when Audio.MOV_File => "mov",
              when Audio.GP3_File => "3gp",
              when Audio.TS_File .. Audio.M2TS_File => "mpegts", when Audio.VOB_File => "vob",
              when Audio.Ogg_File => "ogg", when Audio.FLV_File | Audio.New_FLV_File => "flv",
              when Audio.ASF_File => "asf");
      Add (Output);
      Run ("write " & Item.Name.all, Args);
      Ada.Directories.Delete_File (Video);
      Ada.Directories.Delete_File (Sound);

      --  FFmpeg's window for DTS Express is not that of the specification (docs/TESTING.md): its output is made apart.
      if Item.Oracle = Audio.Decoder_Output and then Item.Audio /= Audio.DTS_Express_Codec then
         Args.Clear;
         Add ("-hide_banner"); Add ("-loglevel"); Add ("error"); Add ("-y");
         Add ("-c:a"); Add (if Item.Audio = Audio.Opus_Codec
                           then (if Item.Box = Audio.New_FLV_File then "opus" else "libopus")
                           elsif Item.Audio in Audio.Companded | Audio.ADPCM_Encoding | Audio.Nellymoser_Codec
                                                | Audio.WMA_Encoding
                           then Audio.Encoder_Name (Item.Audio)
                           elsif Item.Box = Audio.LATM_File then "aac_latm"
                           elsif Item.Audio in Audio.AAC_Encoding then "aac"
                           elsif Item.Audio = Audio.AC3_Codec then "ac3"
                           elsif Item.Audio = Audio.EAC3_Codec then "eac3"
                           elsif Item.Audio = Audio.DTS_Codec then "dca"
                           elsif Item.Audio = Audio.Speex_Codec then "libspeex"
                           elsif Item.Audio = Audio.AMR_Codec then "libopencore_amrnb"
                           elsif Item.Audio = Audio.AMR_WB_Codec then "libopencore_amrwb"
                           elsif Item.Audio = Audio.MP3_Codec then "mp3float"
                           elsif Item.Audio = Audio.MP2_Codec then "mp2float" else "libvorbis");
         if Item.Audio in Audio.HE_AAC_Encoding and then Item.Box in Audio.MP4_File | Audio.MOV_File then
            --  FFmpeg 9.1 also cuts the end of the sound at the end of the edit, which FFmpeg 6.1.1 did not.
            Add ("-ignore_editlist"); Add ("1");
         end if;
         Add ("-i"); Add (Output); Add ("-map"); Add ("0:a"); Add ("-c:a"); Add ("pcm_f32le");
         if Item.Audio in Audio.AAC_Encoding | Audio.AC3_Codec | Audio.EAC3_Codec | Audio.MP3_Codec | Audio.MP2_Codec
           and then ((Item.Box = Audio.Matroska_File and then Item.Audio not in Audio.HE_AAC_Encoding)
                     or else (Item.Audio in Audio.HE_AAC_Encoding
                              and then Item.Box /= Audio.Matroska_File))
         then
            --  FFmpeg 6.1.1 removes a Matroska CodecDelay for Opus only; 9.1 always does.
            Add ("-af"); Add ("atrim=start_sample="
                                & (case Item.Audio is
                                      when Audio.HE_AAC_Codec =>
                                         --  Other containers tell of no delay; the decoder has its own.
                                         (if Item.Box in Audio.MP4_File | Audio.MOV_File then "6020" else "962"),
                                      when Audio.HE_AAC_V2_Codec =>
                                         (if Item.Box in Audio.MP4_File | Audio.MOV_File then "8068" else "962"),
                                      when Audio.AAC_Codec .. Audio.AAC_LTP_Codec => "1024",
                                      when Audio.MP3_Codec => "1105",
                                      when Audio.MP2_Codec => "481",
                                      when others => "256")
                                --  FFmpeg makes two equal channels of one that may have parametric stereo.
                                & (if Item.Audio in Audio.HE_AAC_Encoding and then Item.Channels = 1
                                   then ",pan=mono|c0=c0" else ""));
         end if;
         if Item.Audio = Audio.Speex_Codec then
            --  The delay of the decoder, and in Matroska, which tells it, that of the encoder.
            Add ("-af"); Add ("atrim=start_sample=" & (if Item.Box = Audio.Matroska_File then "223" else "160"));
         end if;
         if Item.Audio in Audio.AMR_Codec | Audio.AMR_WB_Codec and then Item.Box = Audio.Matroska_File then
            Add ("-af"); Add ("atrim=start_sample=" & (if Item.Audio = Audio.AMR_Codec then "50" else "80"));
         end if;
         Add ("-f"); Add ("f32le"); Add (Target & "/" & Audio.Oracle_Name (Item));
         Run ("decode " & Item.Name.all, Args);
      end if;
   end Encode;

   procedure Report (Name, Expected : String) is
      Path : constant String := Target & "/" & Name;
   begin
      if not Ada.Directories.Exists (Path) then
         Ada.Text_IO.Put_Line ("make_audio_samples: missing " & Name);
         Failures := Failures + 1;
         return;
      end if;
      declare
         Digest : constant String := Digest_Of (Path);
      begin
         Ada.Text_IO.Put_Line
           (Name & " " & Image (Natural (Ada.Directories.Size (Path))) & " " & Digest
            & (if Digest = Expected then "" else "  (differs from the case table)"));
         if Check and then Digest /= Expected then
            Failures := Failures + 1;
         end if;
      end;
   end Report;
begin
   Ada.Directories.Create_Path (Target);
   Report (Audio.Express_Source, Audio.Express_Digest);
   for Item of Audio.Cases loop
      if not Check
        and then (Ada.Command_Line.Argument_Count = 0
                  or else (for some I in 1 .. Ada.Command_Line.Argument_Count =>
                             Ada.Command_Line.Argument (I) = Item.Name.all))
      then
         Encode (Item);
      end if;
      Report (Item.Name.all, Item.Digest.all);
      if Item.Oracle = Audio.Decoder_Output then
         Report (Audio.Oracle_Name (Item), Item.Oracle_Digest.all);
      end if;
   end loop;
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Make_Audio_Samples;
