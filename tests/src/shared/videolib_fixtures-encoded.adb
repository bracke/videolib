with Ada.Directories;
with Ada.Streams.Stream_IO;
with GNAT.MD5;
with Videolib.Decoders;
with Videolib.Limits;
with Videolib.Outputs;
with Videolib.Packets;
with Videolib.Readers;
with Videolib.Writers;
with Videolib_Fixtures.FFV1;

package body Videolib_Fixtures.Encoded is

   use Interfaces;
   use Videolib;
   use type Videolib.Encoders.Encoder_State;
   use type Videolib_Fixtures.FFV1.Container;

   Bounds : constant Videolib.Limits.Limit_Set :=
     (Videolib.Limits.Default_Limits with delta Max_Work_Units => 2 ** 36);

   function Scene return Byte_Array is
      B : Builder;

      function Grain (X, Y, Frame : Natural) return Natural is
         V : Unsigned_32 :=
           Unsigned_32 (X) * 73_856_093 xor Unsigned_32 (Y) * 19_349_663 xor Unsigned_32 (Frame) * 83_492_791;
      begin
         V := (V xor Shift_Right (V, 13)) * 16#5BD1_E995#;
         return Natural (Shift_Right (V, 24) mod 7);
      end Grain;

      --  Whether a point is on the disc of a frame.
      function On_Disc (X, Y, Frame : Natural) return Boolean is
        ((X - 60 - 15 * Frame) ** 2 + (Y - 120) ** 2 < 48 ** 2);
   begin
      Videolib_Fixtures.Text (B, "YUV4MPEG2 W320 H240 F25:1 Ip A1:1 C420jpeg" & ASCII.LF);
      for Frame in 0 .. Scene_Frames - 1 loop
         Videolib_Fixtures.Text (B, "FRAME" & ASCII.LF);
         for Y in 0 .. Scene_Height - 1 loop
            for X in 0 .. Scene_Width - 1 loop
               U8 (B, (if On_Disc (X, Y, Frame) then (if (X + Y - Frame) / 6 mod 2 = 0 then 200 else 70)
                       else 40 + X / 4 + Y / 3) + Grain (X, Y, Frame));
            end loop;
         end loop;
         for Plane in 1 .. 2 loop
            for Y in 0 .. Scene_Height / 2 - 1 loop
               for X in 0 .. Scene_Width / 2 - 1 loop
                  U8 (B, (if On_Disc (2 * X, 2 * Y, Frame) then (if Plane = 1 then 90 else 170)
                          elsif Plane = 1 then 110 + X / 5 else 140 - Y / 4));
               end loop;
            end loop;
         end loop;
      end loop;
      return To_Array (B);
   end Scene;

   function Layout_Cases return Case_Numbers is
      Cases  : constant Videolib_Fixtures.FFV1.Case_List := Videolib_Fixtures.FFV1.Cases;
      Found  : array (Videolib_Fixtures.FFV1.Layout) of Natural := [others => 0];
      Result : Case_Numbers (1 .. Found'Length);
      Last   : Natural := 0;
   begin
      for K in Cases'Range loop
         --  FFmpeg's encoder, which made these files, leaves out the last chroma column of odd pictures in slices.
         if Cases (K).Inside = Videolib_Fixtures.FFV1.Matroska and then Cases (K).Slices = 1
           and then Found (Cases (K).Kind) = 0
         then
            Found (Cases (K).Kind) := K;
         end if;
      end loop;
      for K of Found loop
         if K > 0 then
            Last := Last + 1;
            Result (Last) := K;
         end if;
      end loop;
      return Result (1 .. Last);
   end Layout_Cases;

   function Settings_Of (Item : Way) return Videolib.Encoders.Encoder_Settings is
     (case Item is
         when Rice   => (Codec => Videolib.FFV1, Effort => Videolib.Encoders.Fast, Slices => 4, others => <>),
         when Ranges => (Codec => Videolib.FFV1, Effort => Videolib.Encoders.Normal, others => <>),
         when Large  => (Codec => Videolib.FFV1, Effort => Videolib.Encoders.Best, Slices => 4, Key_Interval => 3,
                         others => <>),
         when Raw    => (Codec => Raw_Video, others => <>));

   --  @DIGESTS@
   --  What confirm_encoders printed.
   type Known_Digest is record
      Name, Digest : Text;
   end record;

   function K (Name, Digest : String) return Known_Digest is (new String'(Name), new String'(Digest));

   Known_Digests : constant array (Positive range <>) of Known_Digest :=
     [K ("ffv1_yuv420_rice_32x24.mkv", "3f379869429337927ef8c5650aade6a8"),
      K ("ffv1_v1_yuv422p_rice_gop2_19x13.mkv", "e44e47371cda475045bcee036c279660"),
      K ("ffv1_v1_yuv444p_custom_large_26x10.mkv", "a5a16596ac8664d0fc3d3b68ba90dff5"),
      K ("ffv1_gray_custom_large_31x19.mkv", "b93680e75b6951a6fc295b185030934f"),
      K ("ffv1_rgb_range_crc_16x16.mkv", "60a6b5388e6fe2689db578bd12ad8034"),
      K ("ffv1_yuv411_range_32x16.mkv", "f9fa8e5931329f8eec488f971a30a383"),
      K ("ffv1_yuv420p10_range_16x16.mkv", "e514dd989fdc81c8e003967231f8f6fa"),
      K ("ffv1_yuva420_range_16x16.mkv", "9eef80c4f540e5a0dcde8a02b249ae7a"),
      K ("ffv1_yuv410p_range_22x14.mkv", "db1e4aabfc4ebabe351c7a1d873ba270"),
      K ("ffv1_v1_yuv440p_range_gop2_19x13.mkv", "5c2676d6e84b30bea31428bef303b594"),
      K ("ffv1_yuv420p9_range_26x10.mkv", "4b2fe0bd623889de9cc7c960ff544374"),
      K ("ffv1_v1_yuv422p10_range_gop2_17x18.mkv", "b83a055b5883eca9a2b8b3ccabedf71a"),
      K ("ffv1_yuv440p10_range_gop3_22x14.mkv", "f0ce3a4c093f0075569e9dda4c826ce2"),
      K ("ffv1_v1_yuv444p12_range_gop2_19x13.mkv", "892fb10efc1ef545cb5f59ac7daca6f7"),
      K ("ffv1_yuv422p14_range_26x10.mkv", "670dfb3d9f098bf8f8beee58f009a306"),
      K ("ffv1_v1_yuv420p16_range_gop2_17x18.mkv", "d38d881f941f4bfc3db0e89670057a6b"),
      K ("ffv1_yuv444p16_range_22x14.mkv", "8e77f67665595133a2973a5ac2b195b5"),
      K ("ffv1_v1_gray9_range_gop2_19x13.mkv", "eb7c12b6ffe2ca9d2b95cf8dfb6fbfd2"),
      K ("ffv1_gray12_range_gop3_26x10.mkv", "c0f9faeca61adbbc859209a3ca9bbdf9"),
      K ("ffv1_v1_gray14_range_gop2_17x18.mkv", "3e20db1362596660eaafdab356dc1087"),
      K ("ffv1_gray16_range_22x14.mkv", "687225d7cacd3e255ff1b7364fd7c987"),
      K ("ffv1_v1_ya8_range_gop2_19x13.mkv", "31ecd826baad79860ae6f06f5af022d0"),
      K ("ffv1_yuva422p_range_26x10.mkv", "709cd5aa3a68e2f9b229c263e1e1ba03"),
      K ("ffv1_v1_yuva444p_range_gop2_17x18.mkv", "899e54b23a9ae736bff9857218bb21f6"),
      K ("ffv1_yuva420p9_range_gop3_22x14.mkv", "3e806e19b6857d3a6d19de771440b1cd"),
      K ("ffv1_v1_yuva422p10_range_gop2_19x13.mkv", "7ed63441ef5655139b676389f101449a"),
      K ("ffv1_yuva444p12_range_26x10.mkv", "5fed588f59e82dc23440bcd575172344"),
      K ("ffv1_v1_yuva420p16_range_gop2_17x18.mkv", "4fbcdfff0241e89511febedc491c8765"),
      K ("ffv1_gbrp9_range_22x14.mkv", "8091bf5562db3ed05148977f81b2905e"),
      K ("ffv1_v1_gbrp10_range_gop2_19x13.mkv", "5daa8419656a00ee51f23bff48c31a33"),
      K ("ffv1_gbrp12_range_gop3_26x10.mkv", "7b159e322edc482bcb87a511c6f20b17"),
      K ("ffv1_v1_gbrp14_range_gop2_17x18.mkv", "94acea1af05197fdf9caa5318ae6bd0e"),
      K ("ffv1_gbrp16_range_22x14.mkv", "7628c5cf946ee2d63d9026932f06297e"),
      K ("ffv1_v1_bgra_range_gop2_19x13.mkv", "01ef187db268317239021150f9615bea"),
      K ("ffv1_gbrap10_range_26x10.mkv", "0f2d3b9008f052cc3e42631a29804e06"),
      K ("ffv1_v1_gbrap12_range_gop2_17x18.mkv", "f223560160b1273c177d6349666e46bc"),
      K ("ffv1_gbrap14_range_gop3_22x14.mkv", "28a58903f7fd679149ae84199f073892"),
      K ("ffv1_v1_gbrap16_range_gop2_19x13.mkv", "6fe3f97b073d3637aac6f89b1ff56adf"),
      K ("ffv1_fast.mkv", "53da9d8e6b45f82f29a52b80367168d8"),
      K ("ffv1_normal.avi", "82d61af2ecbac9c3e5a506bc1e561c18"),
      K ("ffv1_best.mov", "66d6f4411bffe4a9327d373db8e91926"),
      K ("raw.y4m", "c6682bfb9ea7b6b224f22ea4ef9655e6"),
      K ("raw.avi", "c6682bfb9ea7b6b224f22ea4ef9655e6"),
      K ("jpeg_50.avi", "af625cf0e2f3163a4a5d14a2524d1e71"),
      K ("jpeg_90.mov", "8bd80e0087cffd70992e8b0efd176434"),
      K ("jpeg_90_best.mkv", "b8940e94766aa81dc865412bc665e8b9"),
      K ("jpeg_100.mp4", "ca26e577c9418c7cdc4b65b4a64754d8"),
      K ("fast.gif", "c89b5cf9123588147c01a1cdb9ab8364"),
      K ("normal.gif", "257d86e255c190ed2576a5ec5f73095e"),
      K ("best.gif", "6d14a675656c7df024b6fbb65fe1891e"),
      K ("dithered.gif", "1201ee405c836cc866c854f6a4562e60")];

   function Known (Name : String) return Text is
   begin
      for Item of Known_Digests loop
         if Item.Name.all = Name then
            return Item.Digest;
         end if;
      end loop;
      return Known_Digests (1).Name;
   end Known;

   function Layout_Digest (Number : Positive) return String is
     (Known (Videolib_Fixtures.FFV1.Cases (Number).Name.all).all);
   --  @END@

   function Scene_Cases return Scene_Case_Array is
      use Videolib.Encoders;

      function S (Name : String; Settings : Encoder_Settings; Container : Container_Kind) return Scene_Case is
        (new String'(Name), Settings, Container, Known (Name));
   begin
      return
        [S ("ffv1_fast.mkv", (Videolib.FFV1, Effort => Fast, Slices => 9, Key_Interval => 4, others => <>), Matroska),
         S ("ffv1_normal.avi", (Videolib.FFV1, Effort => Normal, Key_Interval => 5, others => <>), AVI),
         S ("ffv1_best.mov", (Videolib.FFV1, Effort => Best, Slices => 9, others => <>), QuickTime),
         S ("raw.y4m", (Raw_Video, others => <>), Y4M),
         S ("raw.avi", (Raw_Video, others => <>), AVI),
         S ("jpeg_50.avi", (MJPEG, Quality => 50, others => <>), AVI),
         S ("jpeg_90.mov", (MJPEG, others => <>), QuickTime),
         S ("jpeg_90_best.mkv", (MJPEG, Effort => Best, others => <>), Matroska),
         S ("jpeg_100.mp4", (MJPEG, Quality => 100, others => <>), MP4),
         S ("fast.gif", (GIF_Animation, Effort => Fast, others => <>), GIF),
         S ("normal.gif", (GIF_Animation, Loops => 1, others => <>), GIF),
         S ("best.gif", (GIF_Animation, Effort => Best, Loops => 3, others => <>), GIF),
         S ("dithered.gif", (GIF_Animation, Dither => True, others => <>), GIF)];
   end Scene_Cases;

   function Lossy_Cases return Scene_Case_Array is
      use Videolib.Encoders;

      function S (Name : String; Settings : Encoder_Settings; Container : Container_Kind) return Scene_Case is
        (new String'(Name), Settings, Container, null);

      H264 : constant Scene_Case_Array :=
        [S ("h264_high.mp4", (AVC, Quality => 75, others => <>), MP4),
         S ("h264_high_best.mkv", (AVC, Quality => 60, Effort => Best, others => <>), Matroska),
         S ("h264_high_fast.ts", (AVC, Quality => 60, Effort => Fast, others => <>), MPEG_TS),
         S ("h264_main.mov", (AVC, Quality => 50, Profile => Main_Profile, Key_Interval => 5, others => <>),
            QuickTime),
         S ("h264_main_in_order.mkv",
            (AVC, Quality => 90, Profile => Main_Profile, Between => False, others => <>), Matroska),
         S ("h264_baseline.avi", (AVC, Quality => 75, Profile => Baseline_Profile, Between => False, others => <>),
            AVI),
         S ("h264_baseline_best.mp4", (AVC, Quality => 30, Profile => Baseline_Profile, Effort => Best, others => <>),
            MP4),
         S ("h264_rate.mp4", (AVC, Bit_Rate => 600_000, Rate_Known => True, others => <>), MP4)];
      Web : constant Scene_Case_Array :=
        [S ("vp8_normal.webm", (VP8, Quality => 75, others => <>), WebM),
         S ("vp8_fast.ivf", (VP8, Quality => 50, Effort => Fast, others => <>), IVF),
         S ("vp8_best.mkv", (VP8, Quality => 90, Effort => Best, Key_Interval => 5, others => <>), Matroska),
         S ("vp8_rate.webm", (VP8, Bit_Rate => 600_000, Rate_Known => True, others => <>), WebM)];
      Later : constant Scene_Case_Array :=
        [S ("vp9_normal.webm", (VP9, Quality => 75, others => <>), WebM),
         S ("vp9_fast.ivf", (VP9, Quality => 50, Effort => Fast, others => <>), IVF),
         S ("vp9_best.mp4", (VP9, Quality => 60, Effort => Best, Key_Interval => 5, others => <>), MP4),
         S ("vp9_in_order.mkv", (VP9, Quality => 90, Between => False, others => <>), Matroska),
         S ("vp9_rate.webm", (VP9, Bit_Rate => 600_000, Rate_Known => True, others => <>), WebM)];
   begin
      return (if Can_Encode (AVC) then H264 & Web & Later else Web);
   end Lossy_Cases;

   function Moving (Width, Height, Frames : Positive; Cut : Natural := 0) return Byte_Array is
      B : Builder;

      function Number (N : Positive) return String is (N'Image (2 .. N'Image'Last));

      function Luma (X, Y, Frame : Natural) return Natural is
         Grain : constant Natural := Natural
           (Shift_Right ((Unsigned_32 (X) * 73_856_093 xor Unsigned_32 (Y) * 19_349_663
                          xor Unsigned_32 (Frame) * 83_492_791) * 16#5BD1_E995#, 28));
      begin
         if Cut > 0 and then Frame >= Cut then
            return 60 + (X * Y / 16 + 2 * Frame) mod 128 + Grain / 4;
         elsif (X + 2 * Frame) mod 40 < 12 and then (Y + Frame) mod 32 < 14 then
            return (if (X + Y) / 3 mod 2 = 0 then 225 else 30);
         else
            return 80 + (X + Y / 2 + Frame / 2) mod 96 + Grain;
         end if;
      end Luma;
   begin
      Videolib_Fixtures.Text
        (B, "YUV4MPEG2 W" & Number (Width) & " H" & Number (Height) & " F25:1 Ip A1:1 C420jpeg" & ASCII.LF);
      for Frame in 0 .. Frames - 1 loop
         Videolib_Fixtures.Text (B, "FRAME" & ASCII.LF);
         for Y in 0 .. Height - 1 loop
            for X in 0 .. Width - 1 loop
               U8 (B, Luma (X, Y, Frame));
            end loop;
         end loop;
         for Plane in 1 .. 2 loop
            for Y in 0 .. (Height + 1) / 2 - 1 loop
               for X in 0 .. (Width + 1) / 2 - 1 loop
                  U8 (B, 100 + (Plane * X + Y + Frame) mod 60);
               end loop;
            end loop;
         end loop;
      end loop;
      return To_Array (B);
   end Moving;

   function Together (Digests : String) return String is (GNAT.MD5.Digest (Digests));

   procedure Decode
     (Source : Byte_Array;
      Each   : not null access procedure (Picture : Videolib.Frames.Frame);
      Status : out Status_Code)
   is
      Reader  : Videolib.Readers.Reader;
      Decoder : Videolib.Decoders.Decoder;
      Packet  : Videolib.Packets.Packet;
      Picture : Videolib.Frames.Frame;

      procedure Take is
      begin
         loop
            Videolib.Decoders.Receive (Decoder, Picture, Status);
            exit when Status /= Ok;
            Each (Picture);
         end loop;
         if Status in Need_Input | End_Of_Stream then
            Status := Ok;
         end if;
      end Take;
   begin
      Videolib.Readers.Open_Memory (Reader, Source, Videolib.Readers.Default_Options, Bounds, Status);
      if Status /= Ok then
         return;
      end if;
      for Track of Videolib.Readers.Inspect (Reader).Tracks loop
         if Track.Id = Videolib.Readers.Selected_Video (Reader) then
            Videolib.Decoders.Configure (Decoder, Track, Videolib.Readers.Container (Reader), Bounds, Status);
         end if;
      end loop;
      while Status = Ok loop
         Videolib.Readers.Next_Packet (Reader, Packet, Status);
         exit when Status /= Ok;
         if Packet.Info.Track = Videolib.Readers.Selected_Video (Reader) then
            loop
               Videolib.Decoders.Submit (Decoder, Packet, Status);
               exit when Status /= Need_Output;
               Take;
               exit when Status /= Ok;
            end loop;
            if Status = Ok then
               Take;
            end if;
         end if;
      end loop;
      if Status = End_Of_Stream then
         Videolib.Decoders.Drain (Decoder, Status);
         if Status = Ok then
            Take;
         end if;
      end if;
   end Decode;

   procedure Encode
     (Source    : Byte_Array;
      Settings  : Videolib.Encoders.Encoder_Settings;
      Container : Container_Kind;
      Target    : String;
      Digest    : out String;
      Pictures  : out Natural;
      Stored    : out Boolean;
      Status    : out Status_Code;
      Workers   : Positive := 4)
   is
      Coder   : Videolib.Encoders.Encoder;
      Output  : aliased Videolib.Outputs.Output;
      Writer  : Videolib.Writers.Writer;
      Id      : Track_Id;
      Context : GNAT.MD5.Context;
      Failure : Status_Code := Ok;

      procedure Keep (Now : Status_Code) is
      begin
         if Failure = Ok then
            Failure := Now;
         end if;
      end Keep;

      procedure Take is
         Packet : Videolib.Packets.Packet;
         Now    : Status_Code;
      begin
         loop
            Videolib.Encoders.Receive (Coder, Packet, Now);
            exit when Now /= Ok;
            GNAT.MD5.Update (Context, Packet.Size'Image & ASCII.LF);
            GNAT.MD5.Update (Context, Videolib.Packets.Payload (Packet));
            if Stored then
               Videolib.Writers.Write (Writer, Packet, Now);
               Keep (Now);
            end if;
         end loop;
         if Now not in Need_Input | End_Of_Stream then
            Keep (Now);
         end if;
      end Take;

      procedure Give (Picture : Videolib.Frames.Frame) is
         Now : Status_Code;
      begin
         if Videolib.Encoders.State (Coder) = Videolib.Encoders.Unconfigured then
            Videolib.Encoders.Configure (Coder, Picture.Info, Settings, Bounds, Now, Workers => Workers);
            Keep (Now);
            if Now /= Ok then
               return;
            end if;
            for B of Videolib.Encoders.Track (Coder).Codec_Private loop
               GNAT.MD5.Update (Context, B'Image);
            end loop;
            Stored :=
              Target /= "" and then Videolib.Writers.Can_Store (Container, Videolib.Encoders.Track (Coder)) = Ok;
            if Stored then
               Videolib.Outputs.Open_File (Output, Target, Now);
               Keep (Now);
               Videolib.Writers.Open (Writer, Output'Unchecked_Access, Container, Now);
               Keep (Now);
               Videolib.Writers.Add_Track (Writer, Videolib.Encoders.Track (Coder), Id, Now);
               Keep (Now);
            end if;
         end if;
         if Failure = Ok then
            loop
               Videolib.Encoders.Submit (Coder, Picture, Now);
               exit when Now /= Need_Output;
               Take;
            end loop;
            Keep (Now);
            Pictures := Pictures + 1;
            Take;
         end if;
      end Give;
   begin
      Pictures := 0;
      Stored := False;
      Digest := [others => '0'];
      Decode (Source, Give'Access, Status);
      Keep (Status);
      if Failure = Ok and then Videolib.Encoders.State (Coder) /= Videolib.Encoders.Unconfigured then
         Videolib.Encoders.Drain (Coder, Status);
         Keep (Status);
         Take;
         if Stored then
            Videolib.Writers.Finish (Writer, Status);
            Keep (Status);
         end if;
         Digest := GNAT.MD5.Digest (Context);
      end if;
      Status := Failure;
   end Encode;

   function Contents (Path : String) return Byte_Array is
      use Ada.Streams.Stream_IO;
      File : File_Type;
      Last : Byte_Offset;
   begin
      return Result : Byte_Array (1 .. Byte_Offset (Ada.Directories.Size (Path))) do
         Open (File, In_File, Path);
         Read (File, Result, Last);
         Close (File);
      end return;
   end Contents;

end Videolib_Fixtures.Encoded;
