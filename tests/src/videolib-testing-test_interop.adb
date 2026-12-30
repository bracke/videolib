with Ada.Directories;
with Ada.Streams;
with Ada.Numerics.Elementary_Functions;
with Ada.Streams.Stream_IO;
with Ada.Unchecked_Deallocation;
with GNAT.MD5;
with GNAT.SHA256;
with Videolib.Capabilities;
with Videolib.Decoders;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Readers;
with Videolib.Tracks;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Support;
with Videolib_Fixtures.Audio_Interop;
with Videolib_Fixtures.Coded;
with Videolib_Fixtures.External;
with Videolib_Fixtures.FFV1;
with Videolib_Fixtures.Interop;

package body Videolib.Testing.Test_Interop is

   use Videolib.Testing.Support;
   use Videolib.Pixel_Formats;
   use type Videolib.Capabilities.Support_Level;
   use type Ada.Streams.Stream_Element_Offset;

   package Readers renames Videolib.Readers;
   package Decoders renames Videolib.Decoders;
   package Frames renames Videolib.Frames;
   package Caps renames Videolib.Capabilities;
   package Interop renames Videolib_Fixtures.Interop;

   use type Interop.Codec;
   use type Interop.Oracle_Kind;

   function Name (T : Test) return AUnit.Message_String is
     (AUnit.Format ("M17 compatibility closure"));

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;

   function Kind_Of (Box : Interop.Container) return Container_Kind is
     (case Box is
         when Interop.Y4M_File => Y4M,
         when Interop.AVI_File => AVI,
         when Interop.FLV_File => FLV,
         when Interop.GIF_File => GIF,
         when Interop.Matroska_File => Matroska,
         when Interop.WebM_File => WebM,
         when Interop.MP4_File => MP4,
         when Interop.MOV_File => QuickTime);

   function Codec_Of (Kind : Interop.Codec) return Codec_Id is
     (case Kind is
         when Interop.Raw => Raw_Video,
         when Interop.MJPEG => MJPEG,
         when Interop.GIF_Codec => GIF_Animation,
         when Interop.VP8_Codec => VP8,
         when Interop.VP9_Codec => VP9,
         when Interop.AVC_Codec => AVC,
         when Interop.Screen_1 | Interop.Screen_2 => Screen_Video);

   type Bytes_Access is access Byte_Array;

   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Bytes_Access);

   function Path (Item : Interop.Case_Info) return String is ("fixtures/interop/" & Item.Name.all);

   function Load (File_Path : String) return Bytes_Access is
      File : Ada.Streams.Stream_IO.File_Type;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, File_Path);
      declare
         Result : constant Bytes_Access := new Byte_Array (1 .. Byte_Offset (Ada.Streams.Stream_IO.Size (File)));
         Last   : Byte_Offset;
      begin
         Ada.Streams.Stream_IO.Read (File, Result.all, Last);
         Ada.Streams.Stream_IO.Close (File);
         pragma Assert (Last = Result'Last);
         return Result;
      end;
   end Load;

   --  MD5 of a decoded I420 picture: Y, then U, then V, rows without padding (FFmpeg's framemd5 of yuv420p).
   function Frame_Digest (F : Frames.Frame) return String is
      Context : GNAT.MD5.Context := GNAT.MD5.Initial_Context;

      procedure Add_Plane (Data : Byte_Array; Layout : Plane_Layout) is
      begin
         for Row in 0 .. Layout.Height - 1 loop
            declare
               From : constant Byte_Offset := Data'First + Byte_Offset (Byte_Count (Row) * Layout.Stride);
            begin
               GNAT.MD5.Update (Context, Data (From .. From + Byte_Offset (Layout.Row_Bytes) - 1));
            end;
         end loop;
      end Add_Plane;
   begin
      for P in 1 .. Plane_Count (Frames.Info (F).Layout.Format) loop
         Frames.Read_Plane (F, P, Add_Plane'Access);
      end loop;
      return GNAT.MD5.Digest (Context);
   end Frame_Digest;

   --  The decoded byte expected at (X, Y) of plane P for an exact case, in the decoder's output format.
   function Expected
     (Item : Interop.Case_Info; Format : Pixel_Format; P : Positive; X, Y, F : Natural) return Natural is
   begin
      case Format is
         when RGBA_32 =>
            --  GIF: the gray palette composed to straight RGBA.
            return (if X mod 4 = 3 then 255 else Interop.Source_Byte (Interop.Gray, 1, X / 4, Y, F));
         when RGB_24 | BGR_24 | RGBX_32 | BGRX_32 =>
            declare
               Size  : constant Positive := (if Format in RGB_24 | BGR_24 then 3 else 4);
               Byte  : constant Natural := X mod Size;
               Pixel : constant Natural := X / Size;
            begin
               if Byte = 3 then
                  return 0;
               elsif Format in RGB_24 | RGBX_32 then
                  return Interop.RGB (1 + Byte, Pixel, Y, F);
               else
                  return Interop.RGB (3 - Byte, Pixel, Y, F);
               end if;
            end;
         when others =>
            return Interop.Source_Byte (Item.Source, P, X, Y, F);
      end case;
   end Expected;

   function Expected_Format (Item : Interop.Case_Info; Got : Pixel_Format) return Boolean is
     (case Item.Source is
         when Interop.YUV420P | Interop.YUVJ420P => Got = YUV420_8,
         when Interop.Gray => (if Item.Kind = Interop.GIF_Codec then Got = RGBA_32 else Got = Gray_8),
         when Interop.BGR24 | Interop.RGB24 => Got in RGB_24 | BGR_24 | RGBX_32 | BGRX_32,
         when Interop.YUYV422 => Got = YUYV_422);

   --  Whether frame F of Item matches its oracle; the first difference is reported.
   function Matches (Frame : Frames.Frame; Item : Interop.Case_Info; F : Natural) return Boolean is
      Info  : constant Frames.Frame_Info := Frames.Info (Frame);
      Label : constant String := Item.Name.all & " frame" & F'Image;
   begin
      if Info.Visible_Width /= Interop.Width or else Info.Visible_Height /= Interop.Height
        or else not Expected_Format (Item, Info.Layout.Format)
      then
         Check (False, Label & ": format or size " & Info.Layout.Format'Image);
         return False;
      end if;
      case Item.Oracle is
         when Interop.Decoder_Digests =>
            if Frame_Digest (Frame) /= Item.Frame_Digests (F + 1).all then
               Check (False, Label & ": differs from FFmpeg's decoded frame");
               return False;
            end if;
         when Interop.Exact | Interop.Lossy =>
            for P in 1 .. Plane_Count (Info.Layout.Format) loop
               declare
                  Plane  : constant Positive := Positive (P);
                  Layout : constant Plane_Layout := Info.Layout.Planes (P);
                  Error  : Long_Float := 0.0;
                  Count  : Natural := 0;
               begin
                  for Y in 0 .. Layout.Height - 1 loop
                     for X in 0 .. Natural (Layout.Row_Bytes) - 1 loop
                        declare
                           Got  : constant Natural := Frames.Sample (Frame, P, X, Y);
                           Want : constant Natural := Expected (Item, Info.Layout.Format, Plane, X, Y, F);
                        begin
                           if Item.Oracle = Interop.Exact and then Got /= Want then
                              Check (False, Label & ": plane" & Plane'Image & " byte (" & X'Image & "," & Y'Image
                                     & ") is" & Got'Image & ", source" & Want'Image);
                              return False;
                           end if;
                           Error := Error + Long_Float (Got - Want) ** 2;
                           Count := Count + 1;
                        end;
                     end loop;
                  end loop;
                  if Item.Oracle = Interop.Lossy and then Error > 0.0 then
                     declare
                        PSNR : constant Float :=
                          10.0 * Ada.Numerics.Elementary_Functions.Log
                            (Float (255.0 * 255.0 * Long_Float (Count) / Error), 10.0);
                     begin
                        if PSNR < Interop.Min_PSNR then
                           Check (False, Label & ": plane" & Plane'Image & " PSNR" & PSNR'Image & " dB");
                           return False;
                        end if;
                     end;
                  end if;
               end;
            end loop;
      end case;
      return True;
   end Matches;

   ------------------------------------------------------------------------------------------------------------
   --  M17-04

   procedure Samples_Decode (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Item of Interop.Cases loop
         declare
            Data : Bytes_Access;
         begin
            if not Ada.Directories.Exists (Path (Item)) then
               Check (False, Item.Name.all & " missing");
            else
               Data := Load (Path (Item));
               if GNAT.SHA256.Digest (Data.all) /= Item.Digest.all then
                  Check (False, Item.Name.all & " differs from its pinned SHA-256");
               else
                  declare
                     R      : Readers.Reader;
                     D      : Decoders.Decoder;
                     P      : Videolib.Packets.Packet;
                     F      : Frames.Frame;
                     S      : Status_Code;
                     Index  : Natural := 0;
                     Good   : Natural := 0;
                     Found  : Boolean;
                     Track  : Videolib.Tracks.Track_Info;

                     procedure Take is
                        Got : Status_Code;
                     begin
                        loop
                           Decoders.Receive (D, F, Got);
                           exit when Got /= Ok;
                           if Matches (F, Item, Index) then
                              Good := Good + 1;
                           end if;
                           Index := Index + 1;
                        end loop;
                     end Take;
                  begin
                     Readers.Open_Memory (R, Data.all, Readers.Default_Options, Defaults, S);
                     if Item.Kind = Interop.AVC_Codec and then not Build_Options.With_AVC then
                        Check_Status (S, Unsupported_Codec, Item.Name.all & ": refused without the AVC decoder");
                        Index := Interop.Frames;
                     else
                        Check_Status (S, Ok, Item.Name.all & ": open");
                     end if;
                     if S = Ok then
                        Check (Readers.Container (R) = Kind_Of (Item.Box), Item.Name.all & ": container");
                        Track := Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
                        Check (Found and then Track.Codec = Codec_Of (Item.Kind) and then Track.Support = Ok,
                               Item.Name.all & ": a supported " & Codec_Of (Item.Kind)'Image & " track");
                        Check (Caps.Binding_Support (Kind_Of (Item.Box), Codec_Of (Item.Kind)) = Caps.Verified,
                               Item.Name.all & ": the binding is verified");
                        if Found then
                           Decoders.Configure (D, Track, Readers.Container (R), Defaults, S, Workers => 1);
                           Check_Status (S, Ok, Item.Name.all & ": configure");
                           while S = Ok loop
                              Readers.Next_Packet (R, P, S);
                              exit when S /= Ok;
                              Decoders.Submit (D, P, S);
                              exit when S /= Ok;
                              Take;
                           end loop;
                           Check_Status (S, End_Of_Stream, Item.Name.all & ": read every packet");
                           Decoders.Drain (D, S);
                           Take;
                           Decoders.Close (D);
                        end if;
                        Check (Index = Interop.Frames and then Good = Interop.Frames,
                               Item.Name.all & ":" & Good'Image & " of" & Index'Image & " frames match the oracle");
                     end if;
                     Readers.Close (R);
                  end;
               end if;
               Free (Data);
            end if;
         end;
      end loop;
   end Samples_Decode;

   --  The required bindings of IMPLEMENTATION_PLAN.md §3.2, apart from AVC (M13), which the owner made an option.
   type Binding is record
      Kind  : Container_Kind;
      Codec : Codec_Id;
   end record;

   Required : constant array (Positive range <>) of Binding :=
     [(Y4M, Raw_Video), (IVF, VP8), (IVF, VP9), (AVI, Raw_Video), (AVI, MJPEG), (GIF, GIF_Animation),
      (Matroska, VP8), (Matroska, VP9), (Matroska, FFV1), (Matroska, MJPEG), (WebM, VP8), (WebM, VP9),
      (AVI, FFV1), (MP4, FFV1), (QuickTime, FFV1),
      (MP4, MJPEG), (QuickTime, MJPEG), (Matroska, MPEG1_Video), (Matroska, MPEG2_Video), (AVI, MPEG1_Video),
      (AVI, MPEG2_Video), (QuickTime, MPEG1_Video), (QuickTime, MPEG2_Video),
      (ASF, WMV1), (ASF, WMV2), (ASF, VC1), (AVI, VC1), (RCV, VC1), (Elementary_Video, VC1), (ASF, WMA),
      (QuickTime, ProRes), (Matroska, ProRes), (QuickTime, VC3), (Matroska, VC3),
      (MXF, ProRes), (MXF, VC3), (MXF, MPEG2_Video), (MXF, FFV1), (MXF, Raw_Video), (MXF, PCM_Audio)];

   --  Verified beyond the required matrix with only this project's generated fixtures: FFmpeg cannot put VP8
   --  in MP4, and no independent VP8-in-MP4 sample with clear terms is known (docs/FORMAT_SUPPORT.md). It has no
   --  encoder for MPEG audio Layer I either; audiolib checks that decoder against the ISO streams. No encoder writes
   --  Microsoft's first MPEG-4 any more: the pictures of the fetched AVI file are put into the other containers. Nor
   --  does it write TrueHD into program streams, as HD DVDs have it, VP6 into Matroska, or VP8 into Flash video.
   --  The packets of the fetched VC-1 streams are put into the containers they do not come in, and those of other
   --  samples into ASF files, by this project's own writers. So are MPEG-4 and VC-1 into MXF, and ProRes and VC-3 into
   --  MP4 and AVI. Videolib.Copying puts VP8, VP9 and ProRes into AVI (M35-01).
   Generated_Only : constant array (Positive range <>) of Binding :=
     [(MP4, VP8), (Matroska, MP1), (MPEG_TS, MP1), (MPEG_PS, MP1), (MPEG_PS, AAC),
      (Matroska, MS_MPEG4_V1), (QuickTime, MS_MPEG4_V1), (MPEG_PS, TrueHD),
      (Matroska, VP6), (FLV, VP8),
      (Matroska, VC1), (MP4, VC1), (MPEG_TS, VC1), (MPEG_PS, VC1), (ASF, MJPEG), (ASF, AVC),
      (MP4, ProRes), (MP4, VC3), (AVI, VC3), (AVI, VP8), (AVI, VP9),
      (AVI, ProRes), (MXF, MPEG4_Part2), (MXF, VC1)];

   type Binding_Set is array (Container_Kind, Codec_Id) of Boolean;

   --  The bindings of the files of Videolib_Fixtures.Coded, which FFmpeg wrote, as those files say themselves.
   function Coded_Bindings return Binding_Set is
      Result : Binding_Set := [others => [others => False]];
   begin
      for Item of Videolib_Fixtures.Coded.Cases loop
         if Item.Kind not in Videolib_Fixtures.Coded.AVC_Group or else Build_Options.With_AVC then
            declare
               Data  : Bytes_Access := Load ("fixtures/coded/" & Item.Name.all);
               R     : Readers.Reader;
               S     : Status_Code;
               Found : Boolean := False;
               Track : Videolib.Tracks.Track_Info;
            begin
               Readers.Open_Memory (R, Data.all, Readers.Default_Options, Defaults, S);
               Check_Status (S, Ok, Item.Name.all & ": open");
               if S = Ok then
                  Track := Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
                  if Found then
                     Result (Readers.Container (R), Track.Codec) := True;
                  end if;
                  Readers.Close (R);
               end if;
               Free (Data);
            end;
         end if;
      end loop;
      return Result;
   end Coded_Bindings;

   --  The container and codec of an audio interop sample.
   function Audio_Binding (Item : Videolib_Fixtures.Audio_Interop.Case_Info) return Binding is
      package A renames Videolib_Fixtures.Audio_Interop;
   begin
      return
        ((case Item.Box is
             when A.Matroska_File => Matroska, when A.WebM_File => WebM, when A.AVI_File => AVI,
             when A.MP4_File | A.GP3_File => MP4, when A.MOV_File => QuickTime,
             when A.TS_File .. A.M2TS_File => MPEG_TS, when A.VOB_File => MPEG_PS,
             when A.Ogg_File => Ogg, when A.FLV_File | A.New_FLV_File => FLV,
             when A.ASF_File => ASF),
         (case Item.Audio is
             when A.PCM_U8 .. A.PCM_Mu_Law => PCM_Audio,
             when A.FLAC_Codec => FLAC, when A.Opus_Codec => Opus, when A.Vorbis_Codec => Vorbis,
             when A.AAC_Encoding => AAC, when A.AC3_Codec => AC3, when A.EAC3_Codec => EAC3,
             when A.DTS_Codec | A.DTS_Express_Codec => DTS,
             when A.TrueHD_Codec => TrueHD,
             when A.MLP_Codec => MLP,
             when A.ALAC_Codec => ALAC, when A.TTA_Codec => TTA, when A.WavPack_Codec => WavPack,
             when A.Speex_Codec => Speex, when A.AMR_Codec => AMR_NB, when A.AMR_WB_Codec => AMR_WB,
             when A.MP3_Codec => MP3, when A.MP2_Codec => MP2,
             when A.ADPCM_Encoding => ADPCM, when A.Nellymoser_Codec => Nellymoser,
             when A.WMA_Encoding => WMA));
   end Audio_Binding;

   --  Whether an independent sample of a binding exists: an interop sample (video or audio, M22), the FFV1
   --  oracle, or the libvpx test vectors (IVF, fetched at test time by the VP8 and VP9 suites).
   function Independent (B : Binding) return Boolean is
     ((for some Item of Interop.Cases => Kind_Of (Item.Box) = B.Kind and then Codec_Of (Item.Kind) = B.Codec)
      or else (for some Item of Videolib_Fixtures.Audio_Interop.Cases => Audio_Binding (Item) = B)
      or else (B.Codec = FFV1
               and then (for some Item of Videolib_Fixtures.FFV1.Cases =>
                           B.Kind = (case Item.Inside is
                                        when Videolib_Fixtures.FFV1.Matroska => Matroska,
                                        when Videolib_Fixtures.FFV1.AVI => AVI,
                                        when Videolib_Fixtures.FFV1.QuickTime => QuickTime,
                                        when Videolib_Fixtures.FFV1.MP4 => MP4)))
      or else (B = (IVF, VP8) and then Videolib_Fixtures.External.VP8_Files'Length > 0)
      or else (B = (IVF, VP9) and then Videolib_Fixtures.External.VP9_Files'Length > 0)
      or else ((B = (AVI, VP3) or else B = (Matroska, VP3)) and then Videolib_Fixtures.External.VP3_Files'Length > 0)
      or else (B = (QuickTime, VP3) and then Videolib_Fixtures.External.QuickTime_VP3_Files'Length > 0)
      or else (B = (AVI, VP6) and then Videolib_Fixtures.External.VP6_Files'Length > 0)
      or else (B = (FLV, VP6) and then Videolib_Fixtures.External.Flash_VP6_Files'Length > 0)
      or else (B in (ASF, VC1) | (AVI, VC1) | (RCV, VC1) | (Elementary_Video, VC1)
               and then Videolib_Fixtures.External.Windows_Streams'Length > 0)
      or else (B = (ASF, WMA_Pro) and then Videolib_Fixtures.External.Windows_Pro_Files'Length > 0)
      or else (B = (ASF, WMA_Lossless) and then Videolib_Fixtures.External.Windows_Lossless_Files'Length > 0)
      or else (B = (ASF, WMA_Voice) and then Videolib_Fixtures.External.Windows_Voice_Files'Length > 0)
      or else (B in (MXF, Raw_Video) | (MXF, PCM_Audio)
               and then Videolib_Fixtures.External.Studio_MXF_Files'Length > 0)
      or else (B = (AVI, MS_MPEG4_V1) and then Videolib_Fixtures.External.Microsoft_Files'Length > 0));

   procedure Matrix_Reconciled (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Coded : constant Binding_Set := Coded_Bindings;
   begin
      for B of Required loop
         Check (Caps.Binding_Support (B.Kind, B.Codec) = Caps.Verified,
                "required binding " & B.Kind'Image & "/" & B.Codec'Image & " verified");
         Check (Independent (B) or else Coded (B.Kind, B.Codec),
                "required binding " & B.Kind'Image & "/" & B.Codec'Image & " has a sample");
      end loop;
      for Kind in Container_Kind loop
         for Codec in Codec_Id loop
            if Caps.Binding_Support (Kind, Codec) = Caps.Verified then
               declare
                  B : constant Binding := (Kind, Codec);
               begin
                  Check (Caps.Verified_Profile (Kind, Codec) /= "",
                         Kind'Image & "/" & Codec'Image & ": a verified profile");
                  Check (Independent (B) or else Coded (Kind, Codec)
                         or else (for some G of Generated_Only => G = B),
                         Kind'Image & "/" & Codec'Image & ": verified without an independent sample");
                  Check (not ((Independent (B) or else Coded (Kind, Codec))
                              and then (for some G of Generated_Only => G = B)),
                         Kind'Image & "/" & Codec'Image & ": listed as generated only but has a sample");
               end;
            end if;
            --  AVC is claimed only in a build with its decoder.
            Check (Codec /= AVC
                   or else Caps.Binding_Support (Kind, Codec) =
                     (if Kind not in AVI | Matroska | MP4 | QuickTime | MPEG_TS | MPEG_PS | Elementary_Video | FLV | ASF
                                      | MXF
                      then (if Kind in Demuxed_Container then Caps.Planned else Caps.Unsupported)
                      elsif Build_Options.With_AVC then Caps.Verified
                      else Caps.Optional),
                   Kind'Image & "/AVC: claimed as this build decodes it");
         end loop;
      end loop;
      Check (Caps.Feature_Support (Caps.Fragmented_MP4) = Caps.Verified, "fragmented MP4 verified");
   end Matrix_Reconciled;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Samples_Decode'Access,
                        "M17-04 independent samples of each required binding decode by their oracles");
      Register_Routine (T, Matrix_Reconciled'Access,
                        "M17-04 required bindings, capability table and independent samples reconciled");
   end Register_Tests;

end Videolib.Testing.Test_Interop;
