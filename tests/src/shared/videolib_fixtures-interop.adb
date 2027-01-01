package body Videolib_Fixtures.Interop is

   No_Digest : aliased constant String := "";

   None : constant Digest_List := [others => No_Digest'Access];

   type Text is not null access constant String;

   --  Allocated once, for the case table below.
   function S (Value : String) return Text is (new String'(Value));

   function Digests (A, B, C, D : String) return Digest_List is [S (A), S (B), S (C), S (D)];

   Table : constant Case_List :=
     [(S ("y4m_yuv420p_32x24.y4m"), Y4M_File, Raw, YUV420P, Exact,
       S ("1a891193a26fde27039dc47f249503322f64c286ed8f0588ab6e242677cb06e5"), None),
      (S ("y4m_gray_32x24.y4m"), Y4M_File, Raw, Gray, Exact,
       S ("b642482722ce3045cb5f7792ddc446510695e5f08355170fe22c708b6ce5e4df"), None),
      (S ("avi_bgr24_32x24.avi"), AVI_File, Raw, BGR24, Exact,
       S ("8504feb7cf1c21059a22aa1cceb19dbf8536831a8c0d0172db8f2b6204eca1e3"), None),
      (S ("avi_yuyv422_32x24.avi"), AVI_File, Raw, YUYV422, Exact,
       S ("5cc50fbfe00d0d060a507e586ed7beb4630b02037735e8519b905fb49b0cb5a0"), None),
      (S ("avi_mjpeg_32x24.avi"), AVI_File, MJPEG, YUVJ420P, Lossy,
       S ("dc4732bbc0b72d644b4f6d5513d74d2f644606951e93d968a9c46f98540796ca"), None),
      (S ("gif_gray_32x24.gif"), GIF_File, GIF_Codec, Gray, Exact,
       S ("99ffcd913e86a588fb9c6d034cc224141eff29595535b0167f94b945dbe5f354"), None),
      (S ("mkv_yuv420p_32x24.mkv"), Matroska_File, Raw, YUV420P, Exact,
       S ("5d387ff0cd929d287f22e183b1ab9a92c4c4c95b1bbf9bc91b98c42d6d1277f8"), None),
      (S ("mkv_mjpeg_32x24.mkv"), Matroska_File, MJPEG, YUVJ420P, Lossy,
       S ("ff194f02b3a42050d25d1586ab96dba645d8b37b4505719ebf7519234507d45b"), None),
      (S ("mkv_vp8_32x24.mkv"), Matroska_File, VP8_Codec, YUV420P, Decoder_Digests,
       S ("c2282bbeda283deab348e7a4f1d75bc0acdedf43492d137b5c527eff67155bb7"),
       Digests ("c5622165423895a9c6bfb01ac1fc0a98", "33519a80fce9f2663af4819e0a19cd69",
                "7f199cc428b2ed5721d270340eb024d8", "5b42471e0a48b02c162b91b8ae0d22df")),
      (S ("mkv_vp9_lossless_32x24.mkv"), Matroska_File, VP9_Codec, YUV420P, Exact,
       S ("87ff4bfa2578fd5468bbc711451c9879cdcde10cd93c5fecdd91423f4091b0f7"), None),
      (S ("webm_vp8_32x24.webm"), WebM_File, VP8_Codec, YUV420P, Decoder_Digests,
       S ("28aac579820983a0cc3f53b77b1c2e5da211b80e4a335bd350d86e840425b321"),
       Digests ("c5622165423895a9c6bfb01ac1fc0a98", "33519a80fce9f2663af4819e0a19cd69",
                "7f199cc428b2ed5721d270340eb024d8", "5b42471e0a48b02c162b91b8ae0d22df")),
      (S ("webm_vp9_lossless_32x24.webm"), WebM_File, VP9_Codec, YUV420P, Exact,
       S ("bd19130179f3b6e3be80948292fc6867ee7e4f318a3fc50583adb3953a723906"), None),
      (S ("mp4_mjpeg_32x24.mp4"), MP4_File, MJPEG, YUVJ420P, Lossy,
       S ("10f58d956491fffc7b5daeb2e3026cb91b8b6c6e3ee8f1238265ff77b2ed4f59"), None),
      (S ("mp4_vp9_lossless_32x24.mp4"), MP4_File, VP9_Codec, YUV420P, Exact,
       S ("6191e08f3ce9fdeddaec1b4de513834d405d6285effe6414b2c53a155a524876"), None),
      (S ("mov_mjpeg_32x24.mov"), MOV_File, MJPEG, YUVJ420P, Lossy,
       S ("489e9f1fa5829b498623b1c0f9dfdef569321122ddc28973d128a92936126d5b"), None),
      (S ("mov_rgb24_32x24.mov"), MOV_File, Raw, RGB24, Exact,
       S ("8e6f944ddecefa14fad8b8f3a4dbdd8a54ed0deafabb1f2395b460badda4904b"), None),
      (S ("avi_avc_32x24.avi"), AVI_File, AVC_Codec, YUV420P, Decoder_Digests,
       S ("3e5fa835dee75ae5240a1109acd922f08ff3749d56de389b1ee1d121641263ba"),
       Digests ("34763c0bd21000d4cb056278abd75fdc", "e2b37711f8caa0c6e76a86be864d4d41",
                "001770d54547883ae0b60e577bbd5281", "a742891eefdd5bc89aeb13a4c2e4987c")),
      (S ("mkv_avc_32x24.mkv"), Matroska_File, AVC_Codec, YUV420P, Decoder_Digests,
       S ("2b4f382d02cec80ecdb82e3e27722569aeb282dae7bea737295b4365be2c769e"),
       Digests ("34763c0bd21000d4cb056278abd75fdc", "e2b37711f8caa0c6e76a86be864d4d41",
                "001770d54547883ae0b60e577bbd5281", "a742891eefdd5bc89aeb13a4c2e4987c")),
      (S ("mp4_avc_32x24.mp4"), MP4_File, AVC_Codec, YUV420P, Decoder_Digests,
       S ("3d9f7e52b7e9b8555be6786d07e8dd07ba7e6babb49b50eaf616cee27904c1bc"),
       Digests ("34763c0bd21000d4cb056278abd75fdc", "e2b37711f8caa0c6e76a86be864d4d41",
                "001770d54547883ae0b60e577bbd5281", "a742891eefdd5bc89aeb13a4c2e4987c")),
      (S ("mov_avc_32x24.mov"), MOV_File, AVC_Codec, YUV420P, Decoder_Digests,
       S ("e8846b33cf96022a3fbbe18c08389573666c88bd1bfdc40cfc1bc37725149801"),
       Digests ("34763c0bd21000d4cb056278abd75fdc", "e2b37711f8caa0c6e76a86be864d4d41",
                "001770d54547883ae0b60e577bbd5281", "a742891eefdd5bc89aeb13a4c2e4987c")),
      (S ("flv_screen_32x24.flv"), FLV_File, Screen_1, BGR24, Exact,
       S ("ae6c101e294c6e9be2421ed6e43b53bb91762f774315aa69a926c460525ce548"), None),
      (S ("flv_screen2_32x24.flv"), FLV_File, Screen_2, BGR24, Decoder_Digests,
       S ("2778092ebfb9c58c1612e1d2fc1585dddba3b13c727154ae773a6b14fc9996dc"),
       Digests ("2422bfb3bcae33eb2aca1d59de2f428c", "e8d2ca1e68af2a18451f9d69e59cb066",
                "a9c253299e0f692ecf796602f1649258", "594fa2eb375feb9d34bf577628574ae0")),
      (S ("avi_screen_32x24.avi"), AVI_File, Screen_1, BGR24, Exact,
       S ("dac459cd3e9bde9109b1208604339a49cd12d9e3cc9e3b431718698fe5283a5a"), None),
      (S ("mkv_screen_32x24.mkv"), Matroska_File, Screen_1, BGR24, Exact,
       S ("f259cdff6d4cdef816b9b31ce7e5520d58dd225415094dec2bc57950f77bc819"), None)];

   function Cases return Case_List is (Table);

   function Is_Patented (Item : Case_Info) return Boolean is (Item.Kind in VP9_Codec | AVC_Codec);

   function Plane_Count (Format : Source_Format) return Positive is
     (case Format is
         when YUV420P | YUVJ420P => 3,
         when Gray | BGR24 | RGB24 | YUYV422 => 1);

   function Row_Bytes (Format : Source_Format; Plane : Positive) return Positive is
     (case Format is
         when YUV420P | YUVJ420P => (if Plane = 1 then Width else (Width + 1) / 2),
         when Gray => Width,
         when BGR24 | RGB24 => 3 * Width,
         when YUYV422 => 2 * Width);

   function Rows (Format : Source_Format; Plane : Positive) return Positive is
     (if Format in YUV420P | YUVJ420P and then Plane > 1 then (Height + 1) / 2 else Height);

   function Luma (X, Y, F : Natural) return Natural is (16 + 3 * X + 2 * Y + 4 * F);
   function Blue_Difference (X, Y, F : Natural) return Natural is (60 + 2 * X + Y + 3 * F);
   function Red_Difference (X, Y, F : Natural) return Natural is (180 - 2 * X - Y - 2 * F);

   function RGB (Component : Positive; X, Y, F : Natural) return Natural is
     (case Component is
         when 1 => 20 + 4 * X + 5 * F,
         when 2 => 30 + 5 * Y + 3 * F,
         when others => 200 - 2 * X - 3 * Y - 4 * F);

   function Source_Byte (Format : Source_Format; Plane : Positive; X, Y, F : Natural) return Natural is
     (case Format is
         when YUV420P | YUVJ420P =>
           (case Plane is
               when 1 => Luma (X, Y, F),
               when 2 => Blue_Difference (X, Y, F),
               when others => Red_Difference (X, Y, F)),
         when Gray => Luma (X, Y, F),
         when BGR24 => RGB (3 - X mod 3, X / 3, Y, F),
         when RGB24 => RGB (1 + X mod 3, X / 3, Y, F),
         when YUYV422 =>
           (case X mod 4 is
               when 0 | 2 => Luma (X / 2, Y, F),
               when 1 => Blue_Difference (X / 4, Y, F),
               when others => Red_Difference (X / 4, Y, F)));

   function Raw_Frames (Format : Source_Format) return Byte_Array is
      B : Builder;
   begin
      for F in 0 .. Frames - 1 loop
         for P in 1 .. Plane_Count (Format) loop
            for Y in 0 .. Rows (Format, P) - 1 loop
               for X in 0 .. Row_Bytes (Format, P) - 1 loop
                  B.U8 (Source_Byte (Format, P, X, Y, F));
               end loop;
            end loop;
         end loop;
      end loop;
      return B.To_Array;
   end Raw_Frames;

   function Pixel_Format_Name (Format : Source_Format) return String is
     (case Format is
         when YUV420P => "yuv420p",
         when YUVJ420P => "yuvj420p",
         when Gray => "gray",
         when BGR24 => "bgr24",
         when RGB24 => "rgb24",
         when YUYV422 => "yuyv422");

   function Image (N : Natural) return String is
      Text : constant String := N'Image;
   begin
      return Text (Text'First + 1 .. Text'Last);
   end Image;

   function Manifest_Row (Item : Case_Info; Size : Natural) return String is
     ("| " & Item.Name.all & " | " & Image (Size) & " | " & Item.Digest.all & " | "
      & (case Item.Kind is
            when Raw => "raw video",
            when MJPEG => "Motion JPEG",
            when GIF_Codec => "GIF animation",
            when VP8_Codec => "VP8",
            when VP9_Codec => "VP9 lossless",
            when AVC_Codec => "AVC High profile",
            when Screen_1 => "Flash Screen Video",
            when Screen_2 => "Flash Screen Video version 2")
      & " in "
      & (case Item.Box is
            when Y4M_File => "YUV4MPEG2",
            when AVI_File => "AVI",
            when GIF_File => "GIF",
            when Matroska_File => "Matroska",
            when WebM_File => "WebM",
            when MP4_File => "MP4",
            when MOV_File => "QuickTime",
            when FLV_File => "FLV")
      & ", " & Pixel_Format_Name (Item.Source) & " source, " & Image (Width) & "x" & Image (Height) & ", "
      & Image (Frames) & " frames, oracle: "
      & (case Item.Oracle is
            when Exact => "exact",
            when Lossy => "PSNR",
            when Decoder_Digests => "FFmpeg decoder MD5")
      & " | MIT (videolib_fixtures frames; encoded offline by FFmpeg 6.1.1) |");

end Videolib_Fixtures.Interop;
