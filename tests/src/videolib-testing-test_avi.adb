with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with Interfaces;
with Jpeglib.Decoding;
with Jpeglib.Encoding;
with Jpeglib.Images;
with Jpeglib.Results;
with Jpeglib.Streams;
with Videolib.Capabilities;
with Videolib.Colour;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Readers;
with Videolib.Sources;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Support;
with Videolib_Fixtures;
with Videolib_Fixtures.AVI;
with Videolib_Fixtures.AVI_Set;
with Videolib_Fixtures.JPEG;

package body Videolib.Testing.Test_AVI is

   use Videolib.Testing.Support;
   use Videolib.Pixel_Formats;
   use Videolib_Fixtures.AVI;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element_Array;
   use type Interfaces.Unsigned_64;
   use type Videolib.Capabilities.Support_Level;
   use type Videolib.Colour.Colour_Range;
   use type Videolib.Colour.Matrix_Coefficients;
   use type Videolib.Timestamps.Time_Base;
   use type Videolib.Tracks.Track_Kind;
   use type Ada.Containers.Count_Type;
   use type Videolib.Timestamps.Timestamp;
   use type Videolib.Diagnostics.Diagnostic_Code;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M4 AVI and MJPEG"));

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;

   package Frame_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Frames.Frame, Videolib.Frames."=");

   package Packet_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Packets.Packet, Videolib.Packets."=");

   function Has (List : Videolib.Diagnostics.Diagnostic_List; Code : Videolib.Diagnostics.Diagnostic_Code)
      return Boolean renames Videolib.Diagnostics.Contains;

   --  Open bytes, decode the selected video track to the end and keep every frame.
   procedure Decode_File
     (Data   : Byte_Array;
      Frames : out Frame_Vectors.Vector;
      Status : out Status_Code;
      Bounds : Videolib.Limits.Limit_Set := Defaults)
   is
      R     : Videolib.Readers.Reader;
      D     : Videolib.Decoders.Decoder;
      P     : Videolib.Packets.Packet;
      F     : Videolib.Frames.Frame;
      Found : Boolean;
      Track : Videolib.Tracks.Track_Info;
   begin
      Frames.Clear;
      Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options, Bounds, Status);
      if Status /= Ok then
         return;
      end if;
      Track := Videolib.Metadata.Find_Track (Videolib.Readers.Inspect (R), Videolib.Readers.Selected_Video (R), Found);
      if not Found then
         Status := Unsupported_Codec;
         return;
      end if;
      Videolib.Decoders.Configure (D, Track, AVI, Bounds, Status, Workers => 1);
      if Status /= Ok then
         return;
      end if;
      loop
         Videolib.Readers.Next_Packet (R, P, Status);
         exit when Status /= Ok;
         Videolib.Decoders.Submit (D, P, Status);
         exit when Status /= Ok;
         Videolib.Decoders.Receive (D, F, Status);
         exit when Status /= Ok;
         Frames.Append (F);
      end loop;
      if Status = End_Of_Stream then
         Status := Ok;
      end if;
   end Decode_File;

   --  Every packet of the selected tracks.
   procedure Read_Packets
     (Data    : Byte_Array;
      Packets : out Packet_Vectors.Vector;
      Status  : out Status_Code;
      Options : Videolib.Readers.Reader_Options := Videolib.Readers.Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Defaults)
   is
      R : Videolib.Readers.Reader;
      P : Videolib.Packets.Packet;
   begin
      Packets.Clear;
      Videolib.Readers.Open_Memory (R, Data, Options, Bounds, Status);
      if Status /= Ok then
         return;
      end if;
      loop
         Videolib.Readers.Next_Packet (R, P, Status);
         exit when Status /= Ok;
         Packets.Append (P);
      end loop;
      if Status = End_Of_Stream then
         Status := Ok;
      end if;
   end Read_Packets;

   function Sample (F : Videolib.Frames.Frame; Plane : Positive; X, Y : Natural) return Natural is
     (Videolib.Frames.Sample (F, Plane_Number (Plane), X, Y));

   function Pattern (Plane : Positive; X, Y : Natural; Frame : Natural; Width : Positive) return Natural is
     (Videolib_Fixtures.Sample (Videolib_Fixtures.Gradient, Plane, X, Y, Frame, Width));

   --  Decode a picture with jpeglib directly and compare every sample of a frame with it.
   procedure Compare_With_Jpeglib (F : Videolib.Frames.Frame; Picture : Byte_Array; Label : String) is
      Info  : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (F);
      Fmt   : constant Pixel_Format := Info.Layout.Format;
      Deep  : constant Boolean := Info.Layout.Bit_Depth > 8;
      Store : constant Jpeglib.Streams.Byte_Array_Access := new Jpeglib.Streams.Byte_Array (1 .. Picture'Length);
      Input : aliased Jpeglib.Streams.Memory_Source;
      Dec   : Jpeglib.Decoding.Decoder;
      Step  : Jpeglib.Results.Result;
      W     : constant Natural := Info.Visible_Width;
      H     : constant Natural := Info.Visible_Height;
   begin
      for I in Picture'Range loop
         Store (Positive (I - Picture'First + 1)) := Jpeglib.Byte (Picture (I));
      end loop;
      Jpeglib.Streams.Open (Input, Jpeglib.Streams.Const_Byte_Array_Access (Store));
      Jpeglib.Decoding.Initialize
        (Dec, Input'Access,
         (Output_Format        => Jpeglib.Images.RGB_24,
          Raw_Output_Precision => (if Deep then 12 else 8),
          Raw_Precision        => (if Deep then Jpeglib.Decoding.Preserve_Source_Precision
                                   else Jpeglib.Decoding.Scale_To_Output_Precision),
          Raw_Byte_Order       => Jpeglib.Decoding.Least_Significant_Byte_First,
          others               => <>));
      Step := Jpeglib.Decoding.Read_Header (Dec);
      Check (Jpeglib.Results.Succeeded (Step), Label & ": reference header");
      if Fmt = RGB_24 then
         declare
            Pixels : constant Jpeglib.Streams.Byte_Array_Access := new Jpeglib.Streams.Byte_Array (1 .. W * H * 3);
            View   : Jpeglib.Images.Mutable_Image_View :=
              (Descriptor => (Width => Jpeglib.Image_Width (W), Height => Jpeglib.Image_Height (H),
                              Format => Jpeglib.Images.RGB_24, Stride => Jpeglib.Row_Stride (W * 3),
                              Accessible_Bytes => Jpeglib.Byte_Count (W * H * 3)),
               Storage    => Pixels);
         begin
            Step := Jpeglib.Decoding.Decode_Image (Dec, View);
            Check (Jpeglib.Results.Succeeded (Step), Label & ": reference decode");
            for Y in 0 .. H - 1 loop
               for X in 0 .. W * 3 - 1 loop
                  if Sample (F, 1, X, Y) /= Natural (Pixels (Y * W * 3 + X + 1)) then
                     Check (False, Label & ": RGB sample differs from jpeglib's");
                     return;
                  end if;
               end loop;
            end loop;
         end;
      else
         declare
            N     : constant Positive := Positive (Plane_Count (Fmt));
            Per   : constant Positive := (if Deep then 2 else 1);
            Views : Jpeglib.Decoding.Raw_Component_View_Array (1 .. Jpeglib.Component_Index (N));
         begin
            for C in 1 .. N loop
               declare
                  PL : constant Plane_Layout := Info.Layout.Planes (Plane_Number (C));
               begin
                  Views (Jpeglib.Component_Index (C)) :=
                    (Width => PL.Width, Height => PL.Height, Stride => Jpeglib.Row_Stride (PL.Width * Per),
                     Accessible_Bytes => Jpeglib.Byte_Count (PL.Width * PL.Height * Per),
                     Storage => new Jpeglib.Streams.Byte_Array (1 .. PL.Width * PL.Height * Per));
               end;
            end loop;
            Step := Jpeglib.Decoding.Decode_Raw_Components (Dec, Views);
            Check (Jpeglib.Results.Succeeded (Step), Label & ": reference decode");
            for C in 1 .. N loop
               declare
                  PL : constant Plane_Layout := Info.Layout.Planes (Plane_Number (C));
                  V  : Jpeglib.Streams.Byte_Array renames Views (Jpeglib.Component_Index (C)).Storage.all;
               begin
                  for Y in 0 .. PL.Height - 1 loop
                     for X in 0 .. PL.Width - 1 loop
                        declare
                           At_I : constant Positive := (Y * PL.Width + X) * Per + 1;
                           Want : constant Natural :=
                             (if Deep then Natural (V (At_I)) + 256 * Natural (V (At_I + 1)) else Natural (V (At_I)));
                        begin
                           if Sample (F, C, X, Y) /= Want then
                              Check (False, Label & ": sample differs from jpeglib's in plane" & Positive'Image (C));
                              return;
                           end if;
                        end;
                     end loop;
                  end loop;
               end;
            end loop;
         end;
      end if;
      Jpeglib.Decoding.Finalize (Dec);
   end Compare_With_Jpeglib;

   ------------------------------------------------------------------------------------------------------------
   --  M4-01

   procedure Raw_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Frames : Frame_Vectors.Vector;
      S      : Status_Code;
   begin
      --  BI_RGB 24-bit bottom-up with padded rows.
      Decode_File (Videolib_Fixtures.AVI_Set.RGB24_Bottom_Up, Frames, S);
      Check_Status (S, Ok, "rgb24 decode");
      Check_Equal (Long_Long_Integer (Frames.Length), 3, "rgb24 frames");
      for K in 1 .. Natural (Frames.Length) loop
         declare
            F : constant Videolib.Frames.Frame := Frames (K);
            I : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (F);
         begin
            Check (I.Layout.Format = BGR_24, "rgb24 native format");
            Check (I.PTS.Known and then I.PTS.Value = Tick (K - 1) and then I.Time_Base = (1, 10), "rgb24 times");
            for Y in 0 .. 2 loop
               for X in 0 .. 4 loop
                  Check (Sample (F, 1, 3 * X, Y) = Pattern (3, X, Y, K - 1, 5)
                         and then Sample (F, 1, 3 * X + 1, Y) = Pattern (2, X, Y, K - 1, 5)
                         and then Sample (F, 1, 3 * X + 2, Y) = Pattern (1, X, Y, K - 1, 5), "rgb24 pixels");
               end loop;
            end loop;
         end;
      end loop;

      --  BI_RGB 32-bit top-down.
      Decode_File (Videolib_Fixtures.AVI_Set.RGB32_Top_Down, Frames, S);
      Check_Status (S, Ok, "rgb32 decode");
      Check_Equal (Long_Long_Integer (Frames.Length), 2, "rgb32 frames");
      for K in 1 .. Natural (Frames.Length) loop
         declare
            F : constant Videolib.Frames.Frame := Frames (K);
            I : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (F);
         begin
            Check (I.Layout.Format = BGRX_32, "rgb32 native format");
            Check (I.Time_Base = Videolib.Timestamps.Make (1001, 30000) and then I.PTS.Value = Tick (K - 1),
                   "rgb32 times");
            for Y in 0 .. 1 loop
               for X in 0 .. 3 loop
                  Check (Sample (F, 1, 4 * X, Y) = Pattern (3, X, Y, K - 1, 4)
                         and then Sample (F, 1, 4 * X + 2, Y) = Pattern (1, X, Y, K - 1, 4), "rgb32 pixels");
               end loop;
            end loop;
         end;
      end loop;

      --  YUY2.
      Decode_File (Videolib_Fixtures.AVI_Set.YUY2_No_Index, Frames, S);
      Check_Status (S, Ok, "yuy2 decode");
      Check_Equal (Long_Long_Integer (Frames.Length), 3, "yuy2 frames");
      for K in 1 .. Natural (Frames.Length) loop
         declare
            F : constant Videolib.Frames.Frame := Frames (K);
         begin
            Check (Videolib.Frames.Info (F).Layout.Format = YUYV_422, "yuy2 native format");
            for Y in 0 .. 3 loop
               for X in 0 .. 3 loop
                  Check (Sample (F, 1, 4 * X, Y) = Pattern (1, 2 * X, Y, K - 1, 8)
                         and then Sample (F, 1, 4 * X + 1, Y) = Pattern (2, X, Y, K - 1, 4)
                         and then Sample (F, 1, 4 * X + 2, Y) = Pattern (1, 2 * X + 1, Y, K - 1, 8)
                         and then Sample (F, 1, 4 * X + 3, Y) = Pattern (3, X, Y, K - 1, 4), "yuy2 pixels");
               end loop;
            end loop;
         end;
      end loop;

      --  Y800.
      declare
         Chunks : Chunk_Vectors.Vector;
      begin
         for F in 0 .. 1 loop
            declare
               B : Videolib_Fixtures.Builder;
            begin
               for Y in 0 .. 1 loop
                  for X in 0 .. 3 loop
                     Videolib_Fixtures.U8 (B, Pattern (1, X, Y, F, 4));
                  end loop;
               end loop;
               Chunks.Append (Chunk'(Stream => 0, Data => B, Key => True));
            end;
         end loop;
         Decode_File (Build_Bytes ([1 => (Kind => Video, Compression => "Y800", Bit_Count => 8, Width => 4,
                                          Height => 2, others => <>)],
                                   Chunks, (Index => Relative_Idx1, others => <>)),
                      Frames, S);
         Check_Status (S, Ok, "y800 decode");
         Check_Equal (Long_Long_Integer (Frames.Length), 2, "y800 frames");
         for K in 1 .. Natural (Frames.Length) loop
            Check (Videolib.Frames.Info (Frames (K)).Layout.Format = Gray_8, "y800 native format");
            for Y in 0 .. 1 loop
               for X in 0 .. 3 loop
                  Check (Sample (Frames (K), 1, X, Y) = Pattern (1, X, Y, K - 1, 4), "y800 pixels");
               end loop;
            end loop;
         end loop;
      end;

      --  I420 and YV12: the planes come out as Y, U, V either way.
      for Swap in Boolean loop
         Decode_File (Videolib_Fixtures.AVI_Set.Planar_420 (Swap), Frames, S);
         Check_Status (S, Ok, "4:2:0 decode");
         Check_Equal (Long_Long_Integer (Frames.Length), 2, "4:2:0 frames");
         for K in 1 .. Natural (Frames.Length) loop
            declare
               F : constant Videolib.Frames.Frame := Frames (K);
            begin
               Check (Videolib.Frames.Info (F).Layout.Format = YUV420_8, "4:2:0 native format");
               for P in 1 .. 3 loop
                  declare
                     PW : constant Positive := (if P = 1 then 5 else 3);
                     PH : constant Positive := (if P = 1 then 3 else 2);
                  begin
                     for Y in 0 .. PH - 1 loop
                        for X in 0 .. PW - 1 loop
                           Check (Sample (F, P, X, Y) = Pattern (P, X, Y, K - 1, PW),
                                  (if Swap then "yv12" else "i420") & " plane" & Positive'Image (P));
                        end loop;
                     end loop;
                  end;
               end loop;
            end;
         end loop;
      end loop;
   end Raw_Pictures;

   procedure Tracks_And_Times (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Ada.Strings.Unbounded;
      Data    : constant Byte_Array := Videolib_Fixtures.AVI_Set.MJPEG_With_Audio;
      R       : Videolib.Readers.Reader;
      S       : Status_Code;
      Info    : Videolib.Metadata.Media_Info;
      Packets : Packet_Vectors.Vector;
      Options : Videolib.Readers.Reader_Options := Videolib.Readers.Default_Options;
      Video_Ticks : constant array (1 .. 4) of Tick := [2, 3, 5, 6];
      V, A    : Natural := 0;
      Frames  : Frame_Vectors.Vector;
   begin
      Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options, Defaults, S);
      Check_Status (S, Ok, "open");
      Info := Videolib.Readers.Inspect (R);
      Check (Info.Container = AVI and then Info.Tracks.Length = 2, "two tracks");
      declare
         Video : constant Videolib.Tracks.Track_Info := Info.Tracks (1);
         Audio : constant Videolib.Tracks.Track_Info := Info.Tracks (2);
      begin
         Check (Video.Kind = Videolib.Tracks.Video_Track and then Video.Codec = MJPEG and then Video.Support = Ok,
                "video track playable");
         Check (Video.Video.Coded_Width = 32 and then Video.Video.Coded_Height = 16, "video size");
         Check (Video.Video.Aspect_Known and then Video.Video.Sample_Aspect = (8, 9), "vprp 16:9 over 32x16");
         Check (To_String (Video.Name) = "camera", "strn name");
         Check (Video.Time_Base = (1, 25) and then Video.Start.Known and then Video.Start.Value = 2, "dwStart");
         Check (Video.Count_Known and then Video.Packet_Count = 4, "indexed video packets");
         Check (Audio.Kind = Videolib.Tracks.Audio_Track and then Audio.Codec = PCM_Audio, "audio track");
         Check (Audio.Audio.Sample_Rate = 11_025 and then Audio.Audio.Channels = 1
                and then Audio.Audio.Bits_Per_Sample = 8, "audio format");
         Check (Audio.Time_Base = (1, 11_025), "audio time base");
      end;
      Check (Videolib.Readers.Selected (R).Length = 1, "default selection is the video track");

      Options.Include_Audio := True;
      Read_Packets (Data, Packets, S, Options);
      Check_Status (S, Ok, "packets");
      Check_Equal (Long_Long_Integer (Packets.Length), 8, "four pictures and four audio chunks");
      for P of Packets loop
         declare
            I : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
         begin
            if I.Track = 1 then
               V := V + 1;
               Check (I.PTS.Known and then I.PTS.Value = Video_Ticks (V) and then I.DTS = I.PTS,
                      "video PTS skips the dropped frame");
               Check (I.Keyframe and then I.Random_Access, "MJPEG is intra");
            else
               Check (Videolib.Packets.Size (P) = 441, "odd audio chunk payload");
               Check (I.PTS.Value = Tick (441 * A) and then I.Duration.Value = 441, "audio sample times");
               A := A + 1;
            end if;
         end;
      end loop;
      Check (V = 4 and then A = 4, "both tracks delivered");

      Decode_File (Data, Frames, S);
      Check_Status (S, Ok, "decode MJPEG");
      Check_Equal (Long_Long_Integer (Frames.Length), 4, "four frames");
      for K in 1 .. Natural (Frames.Length) loop
         declare
            I : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Frames (K));
         begin
            Check (I.Layout.Format = YUV420_8, "native 4:2:0");
            Check (I.PTS.Value = Video_Ticks (K), "frame times");
            Check (I.Colour.Sample_Range = Videolib.Colour.Full_Range
                   and then I.Colour.Matrix = Videolib.Colour.BT601_Matrix, "JFIF colour");
            Check (I.Aspect_Known and then I.Sample_Aspect = (8, 9), "frame aspect");
            Compare_With_Jpeglib (Frames (K), Videolib_Fixtures.JPEG.Picture (32, 16, K - 1), "mjpeg 4:2:0");
         end;
      end loop;
   end Tracks_And_Times;

   procedure Metadata_And_Padding (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Ada.Strings.Unbounded;
      R    : Videolib.Readers.Reader;
      S    : Status_Code;
      Info : Videolib.Metadata.Media_Info;
   begin
      Videolib.Readers.Open_Memory (R, Videolib_Fixtures.AVI_Set.RGB24_Bottom_Up, Videolib.Readers.Default_Options,
                                    Defaults, S);
      Check_Status (S, Ok, "open");
      Info := Videolib.Readers.Inspect (R);
      Check (To_String (Info.Title) = "rgb fixture", "INFO title");
      Check (not Info.Tags.Is_Empty and then To_String (Info.Tags (1).Name) = "title", "INFO tag");
      Check (Info.Duration.Known and then Info.Duration.Value = 300_000_000, "duration from dwLength");
      Check (Info.Seekable, "seekable");
      Check (To_String (Info.Brand) = "AVI", "brand");
   end Metadata_And_Padding;

   ------------------------------------------------------------------------------------------------------------
   --  M4-02

   function Damaged (Index : Index_Mode; Damage : Index_Damage) return Byte_Array is
      Chunks : Chunk_Vectors.Vector;
   begin
      for F in 0 .. 3 loop
         Chunks.Append (Chunk'(Stream => 0, Data => DIB_Frame (5, 3, 24, F), Key => True));
      end loop;
      return Build_Bytes
        ([1 => (Kind => Video, RGB => True, Bit_Count => 24, Width => 5, Height => 3, Rate => 10, others => <>)],
         Chunks, (Index => Index, Damage => Damage, others => <>));
   end Damaged;

   procedure Check_Frames (Data : Byte_Array; Count : Natural; Label : String) is
      Frames : Frame_Vectors.Vector;
      S      : Status_Code;
   begin
      Decode_File (Data, Frames, S);
      Check_Status (S, Ok, Label & ": decode");
      Check_Equal (Long_Long_Integer (Frames.Length), Long_Long_Integer (Count), Label & ": frames");
      for K in 1 .. Natural (Frames.Length) loop
         Check (Sample (Frames (K), 1, 2, 0) = Pattern (1, 0, 0, K - 1, 5)
                and then Videolib.Frames.Info (Frames (K)).PTS.Value = Tick (K - 1), Label & ": frame content");
      end loop;
   end Check_Frames;

   function Open_Diagnostics (Data : Byte_Array; Bounds : Videolib.Limits.Limit_Set := Defaults)
      return Videolib.Diagnostics.Diagnostic_List
   is
      R : Videolib.Readers.Reader;
      S : Status_Code;
   begin
      Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options, Bounds, S);
      Check_Status (S, Ok, "open for diagnostics");
      return Videolib.Readers.Inspect (R).Diagnostics;
   end Open_Diagnostics;

   procedure Index_Offsets (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Diagnostics;
      Frames : Frame_Vectors.Vector;
      S      : Status_Code;
   begin
      for Mode in Relative_Idx1 .. OpenDML loop
         declare
            Data  : constant Byte_Array := Damaged (Mode, Intact);
            Diags : constant Diagnostic_List := Open_Diagnostics (Data);
         begin
            Check_Frames (Data, 4, Index_Mode'Image (Mode));
            Check (not Has (Diags, Avi_Index_Fallback_Scan), Index_Mode'Image (Mode) & ": index used");
         end;
      end loop;
      --  OpenDML over two RIFFs.
      Decode_File (Videolib_Fixtures.AVI_Set.MJPEG_Progressive_OpenDML, Frames, S);
      Check_Status (S, Ok, "OpenDML decode");
      Check_Equal (Long_Long_Integer (Frames.Length), 3, "OpenDML frames across RIFF AVIX");
      for K in 1 .. Natural (Frames.Length) loop
         Check (Videolib.Frames.Info (Frames (K)).Layout.Format = YUV422_8, "progressive 4:2:2 native");
         Compare_With_Jpeglib
           (Frames (K),
            Videolib_Fixtures.JPEG.Picture (24, 16, K - 1, Subsampling => Jpeglib.Encoding.Subsampling_422,
                                            Progressive => True),
            "progressive 4:2:2");
      end loop;
      declare
         Diags : constant Diagnostic_List := Open_Diagnostics (Videolib_Fixtures.AVI_Set.MJPEG_Progressive_OpenDML);
      begin
         Check (not Has (Diags, Avi_Index_Fallback_Scan), "OpenDML index used");
      end;
      --  idx1 that misses the AVIX extension is not trusted.
      declare
         Chunks : constant Chunk_Vectors.Vector := Videolib_Fixtures.AVI_Set.Pictures (4);
         Data   : constant Byte_Array :=
           Build_Bytes ([1 => Videolib_Fixtures.AVI_Set.MJPEG_Stream (16, 16)], Chunks,
                        (Index => Relative_Idx1, Split_At => 3, others => <>));
      begin
         Decode_File (Data, Frames, S);
         Check_Status (S, Ok, "idx1 with AVIX");
         Check_Equal (Long_Long_Integer (Frames.Length), 4, "scan finds the AVIX pictures");
         Check (Has (Open_Diagnostics (Data), Avi_Index_Invalid), "idx1 refused for AVIX");
      end;
   end Index_Offsets;

   procedure Broken_Indexes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Diagnostics;
      type Case_Row is record
         Index  : Index_Mode;
         Damage : Index_Damage;
         Code   : Diagnostic_Code;
      end record;
      Cases : constant array (1 .. 4) of Case_Row :=
        [(Relative_Idx1, Entry_Outside_Movi, Avi_Index_Invalid),
         (Relative_Idx1, Decreasing_Offsets, Avi_Index_Invalid),
         (OpenDML, Cyclic_Super_Index, Avi_Index_Cycle),
         (OpenDML, Field_Index, Avi_Field_Pair_Unsupported)];
   begin
      for C of Cases loop
         declare
            Data  : constant Byte_Array := Damaged (C.Index, C.Damage);
            Diags : constant Diagnostic_List := Open_Diagnostics (Data);
            Label : constant String := Index_Damage'Image (C.Damage);
         begin
            Check (Has (Diags, C.Code), Label & ": diagnosed");
            Check (Has (Diags, Avi_Index_Fallback_Scan), Label & ": falls back to the scan");
            Check_Frames (Data, 4, Label);
         end;
      end loop;
   end Broken_Indexes;

   procedure Bounded_Scan (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      R      : Videolib.Readers.Reader;
      S      : Status_Code;
      P      : Videolib.Packets.Packet;
      Result : Videolib.Readers.Seek_Result;
      Small  : constant Videolib.Limits.Limit_Set := (Defaults with delta Max_Index_Entries => 2);
      Count  : Natural := 0;
   begin
      --  Lazy index over a file without one.
      Videolib.Readers.Open_Memory (R, Videolib_Fixtures.AVI_Set.YUY2_No_Index, Videolib.Readers.Default_Options,
                                    Defaults, S);
      Check_Status (S, Ok, "open unindexed");
      Videolib.Readers.Seek (R, 1, 80_000_000, Videolib.Readers.Previous_Sync, Result, S);
      Check_Status (S, Ok, "seek forward by scanning");
      Check (Result.Sync_Time.Known and then Result.Sync_Time.Value = 80_000_000, "landed on frame 2");
      Videolib.Readers.Next_Packet (R, P, S);
      Check (S = Ok and then Videolib.Packets.Info (P).PTS.Value = 2, "next packet is frame 2");
      Videolib.Readers.Seek (R, 1, 0, Videolib.Readers.Previous_Sync, Result, S);
      Check_Status (S, Ok, "seek back within the lazy index");
      Videolib.Readers.Next_Packet (R, P, S);
      Check (S = Ok and then Videolib.Packets.Info (P).PTS.Value = 0, "next packet is frame 0");
      Videolib.Readers.Close (R);

      --  An index larger than Max_Index_Entries is not loaded; the scan records two entries and goes on.
      Videolib.Readers.Open_Memory (R, Damaged (Relative_Idx1, Intact), Videolib.Readers.Default_Options, Small, S);
      Check_Status (S, Ok, "open with a small index limit");
      Check (Has (Videolib.Readers.Inspect (R).Diagnostics, Videolib.Diagnostics.Index_Limit), "index limit noted");
      loop
         Videolib.Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         Count := Count + 1;
      end loop;
      Check_Status (S, End_Of_Stream, "reads past the recorded entries");
      Check_Equal (Long_Long_Integer (Count), 4, "every packet read");
      Videolib.Readers.Seek (R, 1, 100_000_000, Videolib.Readers.Previous_Sync, Result, S);
      Check_Status (S, Ok, "seek inside the recorded entries");
      Videolib.Readers.Seek (R, 1, 300_000_000, Videolib.Readers.Previous_Sync, Result, S);
      Check_Status (S, Over_Limit, "seek beyond the recorded entries");
      Videolib.Readers.Close (R);

      --  The work limit bounds the scan.
      Videolib.Readers.Open_Memory (R, Videolib_Fixtures.AVI_Set.YUY2_No_Index, Videolib.Readers.Default_Options,
                                    (Defaults with delta Max_Work_Units => 10, Max_Probe_Read_Bytes => 100), S);
      Check_Status (S, Over_Limit, "work limit");
   end Bounded_Scan;

   procedure Indexed_Seeking (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      R      : Videolib.Readers.Reader;
      S      : Status_Code;
      P      : Videolib.Packets.Packet;
      Result : Videolib.Readers.Seek_Result;
   begin
      Videolib.Readers.Open_Memory (R, Videolib_Fixtures.AVI_Set.MJPEG_With_Audio, Videolib.Readers.Default_Options,
                                    Defaults, S);
      Check_Status (S, Ok, "open");
      --  Tick 4 is the dropped frame: the previous picture is tick 3, the next tick 5.
      Videolib.Readers.Seek (R, 1, 160_000_000, Videolib.Readers.Previous_Sync, Result, S);
      Check (S = Ok and then Result.Sync_Time.Value = 120_000_000, "previous sync point");
      Videolib.Readers.Next_Packet (R, P, S);
      Check (S = Ok and then Videolib.Packets.Info (P).PTS.Value = 3, "packet after the seek");
      Videolib.Readers.Seek (R, 1, 160_000_000, Videolib.Readers.Next_Sync, Result, S);
      Check (S = Ok and then Result.Sync_Time.Value = 200_000_000, "next sync point");
      Videolib.Readers.Seek (R, 1, 10_000_000_000, Videolib.Readers.Next_Sync, Result, S);
      Check_Status (S, End_Of_Stream, "beyond the end");
      Videolib.Readers.Seek (R, 1, 0, Videolib.Readers.Previous_Sync, Result, S);
      Check (S = Ok and then Result.Sync_Time.Value = 80_000_000, "before the first picture lands on it");
      Videolib.Readers.Seek (R, 9, 0, Videolib.Readers.Previous_Sync, Result, S);
      Check_Status (S, Invalid_Argument, "unknown track");
   end Indexed_Seeking;

   ------------------------------------------------------------------------------------------------------------
   --  M4-03

   procedure Picture_Variants (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Jpeglib.Encoding;
      type Variant is record
         Kind        : Videolib_Fixtures.JPEG.Picture_Kind;
         Subsampling : Chroma_Subsampling;
         Progressive : Boolean;
         Format      : Pixel_Format;
      end record;
      Variants : constant array (1 .. 8) of Variant :=
        [(Videolib_Fixtures.JPEG.Colour_Picture, Subsampling_420, False, YUV420_8),
         (Videolib_Fixtures.JPEG.Colour_Picture, Subsampling_422, False, YUV422_8),
         (Videolib_Fixtures.JPEG.Colour_Picture, Subsampling_444, False, YUV444_8),
         (Videolib_Fixtures.JPEG.Colour_Picture, Subsampling_420, True, YUV420_8),
         (Videolib_Fixtures.JPEG.Colour_Picture, Subsampling_444, True, YUV444_8),
         (Videolib_Fixtures.JPEG.Gray_Picture, Subsampling_444, False, Gray_8),
         (Videolib_Fixtures.JPEG.Twelve_Bit_Picture, Subsampling_444, False, YUV444_16),
         (Videolib_Fixtures.JPEG.Colour_Picture, Subsampling_411, False, RGB_24)];
      Frames : Frame_Vectors.Vector;
      S      : Status_Code;
   begin
      for V of Variants loop
         declare
            Label : constant String :=
              Videolib_Fixtures.JPEG.Picture_Kind'Image (V.Kind) & " " & Chroma_Subsampling'Image (V.Subsampling)
              & (if V.Progressive then " progressive" else " baseline");
            Data  : constant Byte_Array :=
              Build_Bytes ([1 => Videolib_Fixtures.AVI_Set.MJPEG_Stream (20, 12)],
                           Videolib_Fixtures.AVI_Set.Pictures (2, V.Kind, V.Subsampling, V.Progressive, 20, 12),
                           (Index => Relative_Idx1, others => <>));
         begin
            Decode_File (Data, Frames, S);
            Check_Status (S, Ok, Label);
            Check_Equal (Long_Long_Integer (Frames.Length), 2, Label & ": frames");
            for K in 1 .. Natural (Frames.Length) loop
               Check (Videolib.Frames.Info (Frames (K)).Layout.Format = V.Format, Label & ": format");
               if V.Format = YUV444_16 then
                  Check (Videolib.Frames.Info (Frames (K)).Layout.Bit_Depth = 12, Label & ": depth");
               end if;
               Compare_With_Jpeglib
                 (Frames (K),
                  Videolib_Fixtures.JPEG.Picture (20, 12, K - 1, V.Kind, V.Subsampling, V.Progressive), Label);
            end loop;
         end;
      end loop;
   end Picture_Variants;

   procedure Omitted_Tables (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Frames : Frame_Vectors.Vector;
      S      : Status_Code;
   begin
      Decode_File (Videolib_Fixtures.AVI_Set.MJPEG_Without_Tables, Frames, S);
      Check_Status (S, Ok, "baseline without DHT");
      Check_Equal (Long_Long_Integer (Frames.Length), 3, "frames");
      for K in 1 .. Natural (Frames.Length) loop
         --  The Annex K tables reproduce the encoder's: the frame equals the original picture's decode.
         Compare_With_Jpeglib (Frames (K), Videolib_Fixtures.JPEG.Picture (16, 16, K - 1), "Annex K tables");
      end loop;
      declare
         Chunks : Chunk_Vectors.Vector;
         Data   : Byte_Array (1 .. 0);
         pragma Unreferenced (Data);
      begin
         Chunks.Append
           (Chunk'(Stream => 0,
                   Data   => From (Videolib_Fixtures.JPEG.Without_Tables
                                     (Videolib_Fixtures.JPEG.Picture (16, 16, 0, Progressive => True))),
                   Key    => True));
         Expect_Refusal : declare
            R     : Videolib.Readers.Reader;
            D     : Videolib.Decoders.Decoder;
            P     : Videolib.Packets.Packet;
            Found : Boolean;
         begin
            Videolib.Readers.Open_Memory
              (R, Build_Bytes ([1 => Videolib_Fixtures.AVI_Set.MJPEG_Stream (16, 16)], Chunks,
                               (Index => Relative_Idx1, others => <>)),
               Videolib.Readers.Default_Options, Defaults, S);
            Check_Status (S, Ok, "open");
            Videolib.Decoders.Configure
              (D, Videolib.Metadata.Find_Track (Videolib.Readers.Inspect (R), 1, Found), AVI, Defaults, S,
               Workers => 1);
            Check_Status (S, Ok, "configure");
            Videolib.Readers.Next_Packet (R, P, S);
            Check_Status (S, Ok, "packet");
            Videolib.Decoders.Submit (D, P, S);
            Check_Status (S, Unsupported_Feature, "progressive without DHT refused");
            Check (Has (Videolib.Decoders.Diagnostics (D), Videolib.Diagnostics.Jpeg_Missing_Huffman_Tables),
                   "missing tables diagnosed");
         end Expect_Refusal;
      end;
   end Omitted_Tables;

   --  Submit one picture to an MJPEG decoder for a Width x Height track.
   procedure Submit_One
     (Picture : Byte_Array;
      Width   : Positive;
      Height  : Positive;
      Status  : out Status_Code;
      Code    : Videolib.Diagnostics.Diagnostic_Code;
      Label   : String)
   is
      Chunks : Chunk_Vectors.Vector;
      R      : Videolib.Readers.Reader;
      D      : Videolib.Decoders.Decoder;
      P      : Videolib.Packets.Packet;
      Found  : Boolean;
   begin
      Chunks.Append (Chunk'(Stream => 0, Data => From (Picture), Key => True));
      Videolib.Readers.Open_Memory
        (R, Build_Bytes ([1 => Videolib_Fixtures.AVI_Set.MJPEG_Stream (Width, Height)], Chunks,
                         (Index => Relative_Idx1, others => <>)),
         Videolib.Readers.Default_Options, Defaults, Status);
      Check_Status (Status, Ok, Label & ": open");
      Videolib.Decoders.Configure
        (D, Videolib.Metadata.Find_Track (Videolib.Readers.Inspect (R), 1, Found), AVI, Defaults, Status, Workers => 1);
      Check_Status (Status, Ok, Label & ": configure");
      Videolib.Readers.Next_Packet (R, P, Status);
      Check_Status (Status, Ok, Label & ": packet");
      Videolib.Decoders.Submit (D, P, Status);
      if Code /= Videolib.Diagnostics.No_Diagnostic then
         Check (Has (Videolib.Decoders.Diagnostics (D), Code), Label & ": diagnosed");
      end if;
   end Submit_One;

   procedure Refused_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Diagnostics;
      Picture : constant Byte_Array := Videolib_Fixtures.JPEG.Picture (16, 16, 0);
      S       : Status_Code;
   begin
      Submit_One (Picture (Picture'First .. Picture'First + Picture'Length * 3 / 4), 16, 16, S, Jpeg_Decode_Failed,
                  "truncated");
      Check_Status (S, Truncated, "truncated picture");
      Submit_One (Picture (Picture'First .. Picture'First + 100), 16, 16, S, Jpeg_Decode_Failed, "header only");
      Check (S in Truncated | Malformed, "picture cut in its header");
      Submit_One (Videolib_Fixtures.JPEG.With_AVI1 (Picture, 1), 16, 16, S, Avi_Field_Pair_Unsupported,
                  "AVI1 polarity");
      Check_Status (S, Unsupported_Feature, "field polarity");
      Submit_One (Videolib_Fixtures.JPEG.With_AVI1 (Picture, 0) & Picture, 16, 16, S, Avi_Field_Pair_Unsupported,
                  "two pictures");
      Check_Status (S, Unsupported_Feature, "field pair");
      Submit_One (Videolib_Fixtures.JPEG.Picture (16, 8, 0), 16, 16, S, Jpeg_Geometry_Changed, "geometry");
      Check_Status (S, Unsupported_Feature, "picture of another size");
      Submit_One (Byte_Array'(1 .. 64 => 16#5A#), 16, 16, S, Jpeg_Decode_Failed, "not JPEG");
      Check_Status (S, Malformed, "not a JPEG picture");
      --  AVI1 polarity 0 marks a whole frame and decodes.
      Submit_One (Videolib_Fixtures.JPEG.With_AVI1 (Picture, 0), 16, 16, S, No_Diagnostic, "AVI1 frame");
      Check_Status (S, Ok, "AVI1 progressive frame");
   end Refused_Pictures;

   ------------------------------------------------------------------------------------------------------------
   --  M4-04

   procedure Beyond_Four_GiB (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Gib : constant Interfaces.Unsigned_64 := 2 ** 30;
      Tight : constant Videolib.Limits.Limit_Set := (Defaults with delta Max_Session_Memory => 4 * 1024 * 1024);
   begin
      for Mode in Index_Mode range No_Index .. OpenDML loop
         if Mode /= Absolute_Idx1 then
            declare
               File : aliased constant Sparse_File :=
                 Build ([1 => (Kind => Video, RGB => True, Bit_Count => 24, Width => 5, Height => 3, Rate => 10,
                               others => <>)],
                        [for F in 1 .. 4 => Chunk'(Stream => 0, Data => DIB_Frame (5, 3, 24, F - 1), Key => True)],
                        (Index => Mode, Split_At => 3, Gap_In_First => 3 * Gib, Gap_In_Extension => 2 * Gib,
                         others => <>));
               Adapter : aliased Sparse_Adapter (File'Access);
               Source  : aliased Videolib.Sources.Source;
               R       : Videolib.Readers.Reader;
               P       : Videolib.Packets.Packet;
               S       : Status_Code;
               Count   : Natural := 0;
               Last_Offset : Byte_Count := 0;
               Result  : Videolib.Readers.Seek_Result;
               Label   : constant String := Index_Mode'Image (Mode);
            begin
               Check (File.Size > 5 * Gib, Label & ": logical file beyond 4 GiB");
               Videolib.Sources.Open_Adapter
                 (Source, Adapter'Access,
                  (Seekable => True, Size_Known => True, Size => Byte_Count (File.Size), Live => False), Tight, S);
               Check_Status (S, Ok, Label & ": source");
               Videolib.Readers.Open (R, Source, Videolib.Readers.Default_Options, Tight, S);
               Check_Status (S, Ok, Label & ": open");
               loop
                  Videolib.Readers.Next_Packet (R, P, S);
                  exit when S /= Ok;
                  Count := Count + 1;
                  Last_Offset := Videolib.Packets.Info (P).Source_Offset;
                  Check (Videolib.Packets.Info (P).PTS.Value = Tick (Count - 1), Label & ": packet time");
                  Check (Videolib.Packets.Payload (P) = Videolib_Fixtures.To_Array (DIB_Frame (5, 3, 24, Count - 1)),
                         Label & ": payload");
               end loop;
               Check_Status (S, End_Of_Stream, Label & ": end");
               Check_Equal (Long_Long_Integer (Count), 4, Label & ": packets");
               Check (Last_Offset > Byte_Count (5 * Gib), Label & ": offset beyond 4 GiB");
               Videolib.Readers.Seek (R, 1, 200_000_000, Videolib.Readers.Previous_Sync, Result, S);
               Check_Status (S, Ok, Label & ": seek into the extension");
               Videolib.Readers.Next_Packet (R, P, S);
               Check (S = Ok and then Videolib.Packets.Info (P).Source_Offset > Byte_Count (5 * Gib),
                      Label & ": packet after the seek");
               Check (Adapter.Served < 1024 * 1024, Label & ": only headers and payloads read");
               Videolib.Readers.Close (R);
            end;
         end if;
      end loop;
      --  Packet limits apply to large chunks.
      declare
         Frames : Frame_Vectors.Vector;
         S      : Status_Code;
      begin
         Decode_File (Videolib_Fixtures.AVI_Set.RGB24_Bottom_Up, Frames, S,
                      (Defaults with delta Max_Packet_Bytes => 16));
         Check_Status (S, Over_Limit, "packet limit");
      end;
   end Beyond_Four_GiB;

   procedure Capability_Truth (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Capabilities;
   begin
      Check (Container_Support (AVI) = Verified, "AVI verified");
      Check (Binding_Support (AVI, MJPEG) = Verified and then Binding_Support (AVI, Raw_Video) = Verified,
             "AVI bindings verified");
      Check ((Binding_Support (AVI, AVC) = Verified) = Build_Options.Patented, "AVC in AVI claimed only when built in");
   end Capability_Truth;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Raw_Pictures'Access, "M4-01 raw DIB bottom-up/top-down, YUY2, I420, YV12 pixels and times");
      Register_Routine (T, Tracks_And_Times'Access, "M4-01 MJPEG with audio: tracks, dropped frame, times, pixels");
      Register_Routine (T, Metadata_And_Padding'Access, "M4-01 odd RIFF padding, INFO metadata and duration");
      Register_Routine (T, Index_Offsets'Access, "M4-02 idx1 relative/absolute and OpenDML offsets");
      Register_Routine (T, Broken_Indexes'Access, "M4-02 malformed and cyclic indexes fall back to a verified scan");
      Register_Routine (T, Bounded_Scan'Access, "M4-02 lazy scan index, index and work limits");
      Register_Routine (T, Indexed_Seeking'Access, "M4-02 seeking on the index");
      Register_Routine (T, Picture_Variants'Access, "M4-03 baseline, progressive, gray, 12-bit and 4:1:1 MJPEG");
      Register_Routine (T, Omitted_Tables'Access, "M4-03 omitted Huffman tables: Annex K or explicit refusal");
      Register_Routine (T, Refused_Pictures'Access, "M4-03 truncated pictures and unsupported fields are explicit");
      Register_Routine (T, Beyond_Four_GiB'Access, "M4-04 logical AVI beyond 4 GiB through a sparse adapter");
      Register_Routine (T, Capability_Truth'Access, "M4-03 capability table claims the verified AVI bindings");
   end Register_Tests;

end Videolib.Testing.Test_AVI;
