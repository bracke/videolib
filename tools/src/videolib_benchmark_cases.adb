with Interfaces;

package body Videolib_Benchmark_Cases is

   use Interfaces;
   use type Ada.Streams.Stream_Element_Offset;

   function S (Text : String) return Text_Access is (new String'(Text));

   function Name_Of (Codec : Codec_Kind; Content : Content_Kind; Size : Resolution) return String is
     ((case Codec is
          when Raw_Y4M => "raw", when MJPEG_AVI => "mjpeg", when VP8_WebM => "vp8", when VP9_WebM => "vp9",
          when VP9_MP4 => "vp9", when FFV1_Matroska => "ffv1")
      & "_" & (case Content is when Synthetic => "synthetic", when Noisy => "noisy") & "_" & Label (Size)
      & (case Codec is
            when Raw_Y4M => ".y4m", when MJPEG_AVI => ".avi", when VP8_WebM | VP9_WebM => ".webm",
            when VP9_MP4 => ".mp4", when FFV1_Matroska => ".mkv"));

   function C (Codec : Codec_Kind; Content : Content_Kind; Size : Resolution; Digest : String) return Case_Info is
     ((Name => S (Name_Of (Codec, Content, Size)), Codec => Codec, Content => Content, Size => Size,
       Digest => S (Digest)));

   The_Cases : constant Case_List :=
     [C (Raw_Y4M, Synthetic, P480,
         "36988b702c98842bc9869e0032ab5dc7456e0aaebb444f04c7f091139493f4d4"),
      C (MJPEG_AVI, Synthetic, P480,
         "bf05f061ff55c168983ea762a75ac5bad3f5bad4ee682cbaa570bf5d02e7f344"),
      C (MJPEG_AVI, Noisy, P480,
         "d756519ed493cd1ae7dd9906cb72e9939d78df97329e4886e9c8d8ebe30ff10b"),
      C (VP8_WebM, Synthetic, P480,
         "026897db6bd2bfdb276e6ffe4301a16444732d0576363709d42a75e705f9d6c1"),
      C (VP8_WebM, Noisy, P480,
         "18dc5b4cf1f0efc7804950ede2f3c38cc3cdc6ee181b061a56cb991a578052b3"),
      C (VP9_WebM, Synthetic, P480,
         "8542086ed468aac6252103323e8a3603affecaf2f8fe36b0571137dd16064bde"),
      C (VP9_WebM, Noisy, P480,
         "7534305836bbf072e1e9d6d68ad1a0365a6020dadd3a89b432e916f9943e4755"),
      C (FFV1_Matroska, Synthetic, P480,
         "96e980424021c21880cddf065f92f5d20d1b96a1015adcbfb806060b7a0c5800"),
      C (FFV1_Matroska, Noisy, P480,
         "ae668532bf52b1efd552bb7245cf0d8df6e8ba86dc1fdef69ae9dd72dbddd328"),
      C (Raw_Y4M, Synthetic, P720,
         "83768ce130b766d92ed13c5af855000ca4778af02ba71dbccc95831cb419a833"),
      C (MJPEG_AVI, Synthetic, P720,
         "8ddda13507d9fadcd6f877059c07ad33bd098842ef2a763306ca83a4ee96a530"),
      C (MJPEG_AVI, Noisy, P720,
         "167eb365cccd2aebecd25d0bc99afc4db165e33bb47f245b1c137f6035c18db6"),
      C (VP8_WebM, Synthetic, P720,
         "b5e22f3bc1ecd521a38862bdc994f9f6be91d4da245044ef6508946a430cec97"),
      C (VP8_WebM, Noisy, P720,
         "5bced27cc8f37a84c1a23fd2bf9ba35f6bc17beb7ae8bb29b325d47655a9f82c"),
      C (VP9_WebM, Synthetic, P720,
         "26bf24a5b4965b270fd8ea69261ed48ef40096455b06aa1ec6d1c40bf532ee58"),
      C (VP9_WebM, Noisy, P720,
         "1b52169fb4adb73acbf97fd2cb550911f57a7298af948ca4f7d27460607256de"),
      C (FFV1_Matroska, Synthetic, P720,
         "12bec94d103b68452c03a52fdf9114a8d283d9f06f57ad69a90230f863221924"),
      C (FFV1_Matroska, Noisy, P720,
         "a04ae8a1a7a405f7c70e784d5daa1a824a23ec75477b57ca45673bdd45613585"),
      C (Raw_Y4M, Synthetic, P1080,
         "f4b7fc2f106d039b2bb8401d21649aee708cabf6f0b69649a5c31599c0d99359"),
      C (MJPEG_AVI, Synthetic, P1080,
         "ae06cd1a34a3e584545a244523d312e921c02141a0b82d1f68507d7f70c47784"),
      C (MJPEG_AVI, Noisy, P1080,
         "61b7f7ae9ea7b480d292374e65ed3e87340639a6829b4164de9dd18254a3036c"),
      C (VP8_WebM, Synthetic, P1080,
         "b570c1911a6fb229916261b8a46e136821a836038c5780656ddb77eccc712e89"),
      C (VP8_WebM, Noisy, P1080,
         "a1319449dcc70a12bcd130d943c798599a42d9e9f992255f07641dc10108ad28"),
      C (VP9_WebM, Synthetic, P1080,
         "b3e7154aade263ec9965d884e9797e10ae4e56d40dee62cb1a4814dd26ee0190"),
      C (VP9_WebM, Noisy, P1080,
         "974b9cc540d5e2db5a1fef1f69cb288536a9a466ad8f3f767f9e94d4b9ae9954"),
      C (VP9_MP4, Synthetic, P1080,
         "58ec7e3eee30b9d58a11356e12abf98631e4f453fb071c4aeddd96c61d3c6dcc"),
      C (FFV1_Matroska, Synthetic, P1080,
         "05754407ac569cd29c91638db7103c69b7b878f6b075f523575ffc8a45c719ec"),
      C (FFV1_Matroska, Noisy, P1080,
         "5240e56e916b077c0148acbcabe2f37bacd031f4d37980ea744f6a9803af6f1e")];

   function Cases return Case_List is (The_Cases);

   function Picture (Content : Content_Kind; Size : Resolution; Index : Natural)
      return Ada.Streams.Stream_Element_Array
   is
      W      : constant Natural := Width (Size);
      H      : constant Natural := Height (Size);
      CW     : constant Natural := (W + 1) / 2;
      CH     : constant Natural := (H + 1) / 2;
      Result : Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (W * H + 2 * CW * CH));
      At_Byte : Ada.Streams.Stream_Element_Offset := 1;
      --  xorshift32, seeded per picture so that every picture is reproducible on its own.
      State  : Unsigned_32 := 16#9E37_79B9# xor Unsigned_32 (Index + 1) * 2_654_435_761;
      Block_W : constant Natural := W / 4;
      Block_H : constant Natural := H / 4;
      Block_X : constant Natural := (Index * 24) mod (W - Block_W);
      Block_Y : constant Natural := (Index * 12) mod (H - Block_H);

      function Noise return Integer is
      begin
         State := State xor Shift_Left (State, 13);
         State := State xor Shift_Right (State, 17);
         State := State xor Shift_Left (State, 5);
         return Integer (State and 63) - 32;
      end Noise;

      procedure Put (Value : Integer) is
         V : Integer := Value;
      begin
         if Content = Noisy then
            V := V + Noise;
         end if;
         Result (At_Byte) := Ada.Streams.Stream_Element (Integer'Max (0, Integer'Min (255, V)));
         At_Byte := At_Byte + 1;
      end Put;
   begin
      for Y in 0 .. H - 1 loop
         for X in 0 .. W - 1 loop
            if X in Block_X .. Block_X + Block_W - 1 and then Y in Block_Y .. Block_Y + Block_H - 1 then
               Put (220 - (X - Block_X) / 8);
            else
               Put (16 + ((X + 2 * Y + 4 * Index) mod 512) * 200 / 512);
            end if;
         end loop;
      end loop;
      for Plane in 1 .. 2 loop
         for Y in 0 .. CH - 1 loop
            for X in 0 .. CW - 1 loop
               Put (if Plane = 1 then 64 + ((X + 3 * Index) mod 256) / 2 else 192 - ((Y + 2 * Index) mod 256) / 2);
            end loop;
         end loop;
      end loop;
      return Result;
   end Picture;

   function Encoder_Arguments (Item : Case_Info) return Argument_List is
      Bits : constant String :=
        (case Item.Size is when P480 => "1500k", when P720 => "3000k", when P1080 => "6000k");
      --  Tile columns (log2) as wide as the width allows: 256-sample minimum tile width.
      Tiles : constant String := (case Item.Size is when P480 => "1", when P720 => "2", when P1080 => "2");
   begin
      case Item.Codec is
         when Raw_Y4M =>
            raise Program_Error;
         when MJPEG_AVI =>
            return [S ("-pix_fmt"), S ("yuvj420p"), S ("-c:v"), S ("mjpeg"), S ("-q:v"), S ("3"), S ("-f"), S ("avi")];
         when VP8_WebM =>
            return [S ("-pix_fmt"), S ("yuv420p"), S ("-c:v"), S ("libvpx"), S ("-b:v"), S (Bits), S ("-deadline"),
                    S ("good"), S ("-cpu-used"), S ("4"), S ("-g"), S ("30"), S ("-auto-alt-ref"), S ("0"),
                    S ("-lag-in-frames"), S ("0"), S ("-f"), S ("webm")];
         when VP9_WebM | VP9_MP4 =>
            return [S ("-pix_fmt"), S ("yuv420p"), S ("-c:v"), S ("libvpx-vp9"), S ("-b:v"), S (Bits),
                    S ("-deadline"), S ("good"), S ("-cpu-used"), S ("4"), S ("-g"), S ("30"), S ("-tile-columns"),
                    S (Tiles), S ("-row-mt"), S ("0"), S ("-frame-parallel"), S ("0"), S ("-auto-alt-ref"), S ("0"),
                    S ("-lag-in-frames"), S ("0"), S ("-f"), S ((if Item.Codec = VP9_MP4 then "mp4" else "webm"))];
         when FFV1_Matroska =>
            return [S ("-pix_fmt"), S ("yuv420p"), S ("-c:v"), S ("ffv1"), S ("-level"), S ("3"), S ("-coder"),
                    S ("1"), S ("-context"), S ("0"), S ("-slices"), S ("4"), S ("-slicecrc"), S ("1"), S ("-g"),
                    S ("1"), S ("-f"), S ("matroska")];
      end case;
   end Encoder_Arguments;

end Videolib_Benchmark_Cases;
