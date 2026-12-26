with Ada.Strings.Fixed;

package body Videolib_Fixtures.Audio_Interop is

   use type Ada.Streams.Stream_Element_Offset;

   --  Allocated once, for the case table below.
   function S (Value : String) return Text is (new String'(Value));

   None : constant Text := S ("");

   Table : constant Case_List :=
     [(S ("webm_vp8_opus_stereo.webm"), WebM_File, Opus_Codec, 48_000, 2, S ("A_OPUS"), Decoder_Output,
       S ("4f000c1d780ef0984565b73c8eea76a77cc29a1efc920a25bce5c6156b5acec5"),
       S ("8d447da3ed91db0bbba5c8ec8979bbcb0bfce58ac4fddf0c6f6501f5ee747ad5"), 0),
      (S ("webm_vp8_vorbis_stereo.webm"), WebM_File, Vorbis_Codec, 44_100, 2, S ("A_VORBIS"), Decoder_Output,
       S ("197b20957048731667ed6e42a256f90aabb5aee4b69b9c355c5881d8679962e6"),
       S ("938ef6edaccabc097c6513c272efd06d7cdee8ec0802facf5d63049c18e80504"), 3_000),
      (S ("mkv_raw_opus_51.mkv"), Matroska_File, Opus_Codec, 48_000, 6, S ("A_OPUS"), Decoder_Output,
       S ("f598539e7d1f89603eca7b008312e27a51ee63ea2251f157f39ccc1914872063"),
       S ("008ba5552bbcb61baede429a7b6163065f6ccd92df483fb3293d1eda80c2299d"), 0),
      (S ("mkv_raw_flac_stereo.mkv"), Matroska_File, FLAC_Codec, 44_100, 2, S ("A_FLAC"), Exact,
       S ("26b8a3d73e0b4a6658f92059f6c78fb2f5cabb30c077d2d55ff1a30ef3e379ed"),
       None, 0),
      (S ("mkv_raw_pcm_s16le.mkv"), Matroska_File, PCM_S16LE, 48_000, 2, S ("A_PCM/INT/LIT"), Exact,
       S ("12249f633c791f7bd4b98180b13c96b6139cd2f0eb72c47bb60db0e42ab73894"),
       None, 0),
      (S ("mkv_raw_pcm_s24be.mkv"), Matroska_File, PCM_S24BE, 48_000, 2, S ("A_PCM/INT/BIG"), Exact,
       S ("8050678aa8c7d26db0abcb3c4c085c041c669ec948c774bd64da54ea6029e489"),
       None, 0),
      (S ("mkv_raw_pcm_f32le.mkv"), Matroska_File, PCM_F32LE, 48_000, 1, S ("A_PCM/FLOAT/IEEE"), Exact,
       S ("09c11f8908c7528469e2631a8bf0357bb3191bd23e500040741c0ab64cf0bacf"),
       None, 0),
      (S ("avi_raw_pcm_s16le.avi"), AVI_File, PCM_S16LE, 44_100, 2, S ("A_MS/ACM"), Exact,
       S ("dbb64f4e9b583063602165fa4b411bbe4c0bc25836282ca342b65ce1437e0172"),
       None, 0),
      (S ("avi_raw_pcm_f32le.avi"), AVI_File, PCM_F32LE, 48_000, 2, S ("A_MS/ACM"), Exact,
       S ("847534d8dca1c76a88a3ebc790764e889461825b360da714cbe4667ac6b14688"),
       None, 0),
      (S ("mp4_mjpeg_flac_stereo.mp4"), MP4_File, FLAC_Codec, 48_000, 2, S ("fLaC"), Exact,
       S ("b5ffcccb0041dff0ec6134e127254b40cf35374ff1e3ef9b241b38f2e9aceefb"),
       None, 0),
      (S ("mp4_mjpeg_pcm_s16le.mp4"), MP4_File, PCM_S16LE, 48_000, 2, S ("ipcm"), Exact,
       S ("2d4e6c40b2fc524e5e826942a2dab1967f7f1c34150e9452bcfdeedc3a89ff0d"),
       None, 0),
      (S ("mov_raw_pcm_s16le.mov"), MOV_File, PCM_S16LE, 48_000, 2, S ("sowt"), Exact,
       S ("72d9db92dab70200c157bbe619c9ff6313bf44d1c6c4fbc4074f6baa1bab9f3d"),
       None, 0),
      (S ("mov_raw_pcm_s16be.mov"), MOV_File, PCM_S16BE, 44_100, 1, S ("twos"), Exact,
       S ("9f2b66e27b76929fc2abf824687f32dc6bb094dc17bd6b5b93727fd41bbca7f3"),
       None, 0),
      (S ("mov_raw_pcm_s24be.mov"), MOV_File, PCM_S24BE, 48_000, 2, S ("in24"), Exact,
       S ("a825939d3946db6ede1677548157f962513996f6c7399a3ebfe9e9a9096de290"),
       None, 0),
      (S ("mov_raw_pcm_f32le.mov"), MOV_File, PCM_F32LE, 48_000, 2, S ("fl32"), Exact,
       S ("b43092e4b762b784670ec699b14f659a4e57c33fd785a7bd6e3b3fd007a3f943"),
       None, 0),
      (S ("mov_raw_pcm_s16le_51.mov"), MOV_File, PCM_S16LE, 48_000, 6, S ("sowt"), Exact,
       S ("5f0f8b21189b24cf50b3d16ecd1eb77074315807b748c4de78a76ac18dbd1b7a"),
       None, 0),
      (S ("mov_raw_pcm_u8.mov"), MOV_File, PCM_U8, 22_050, 2, S ("raw "), Exact,
       S ("233ccc0744fd4755461fb7a9e05a71f11594bd01312d2ff0b7c76c8539b9f7b9"),
       None, 0),
      (S ("mov_raw_pcm_s32be.mov"), MOV_File, PCM_S32BE, 48_000, 2, S ("in32"), Exact,
       S ("e9bb2752014df432d349b8ff8478cb8e30e1a659e779f48d52d0e3ee2f2343c8"),
       None, 0),
      (S ("mov_raw_pcm_f64be.mov"), MOV_File, PCM_F64BE, 48_000, 2, S ("fl64"), Exact,
       S ("98beebc55b4fdca39dce0004223e953821fd3b54f5370520e210e644cc2bef88"),
       None, 0),
      (S ("mp4_mjpeg_pcm_f32le.mp4"), MP4_File, PCM_F32LE, 48_000, 2, S ("fpcm"), Exact,
       S ("77a855842ceee4eeecee6abe9380cf755afaca599177c1f225f5ce2cb06fdae4"),
       None, 0),
      (S ("avi_raw_pcm_s24le_51.avi"), AVI_File, PCM_S24LE, 48_000, 6, S ("A_MS/ACM"), Exact,
       S ("fe9b4bb2294554e91bacf2aaccfa940eb4c12923dba8f5bda97e2d67154675b4"),
       None, 0),
      (S ("avi_raw_pcm_u8.avi"), AVI_File, PCM_U8, 22_050, 1, S ("A_MS/ACM"), Exact,
       S ("33bca799f9ffa84f6a24826c481fe19e27b2096f10e849738e79a8b77185b3e0"),
       None, 0)];

   function Cases return Case_List is (Table);

   function Frame_Count (Item : Case_Info) return Positive is (Item.Rate * Duration_Ms / 1000);

   function Signal (C : Positive; N : Natural) return Integer is
      Amplitude : constant := 12_000;
      Period    : constant Positive := 60 + 17 * C;
      K         : constant Natural := N mod Period;
   begin
      --  Rising over the first half period, falling over the second.
      if 2 * K < Period then
         return -Amplitude + (4 * Amplitude * K) / Period;
      else
         return 3 * Amplitude - (4 * Amplitude * K) / Period;
      end if;
   end Signal;

   function Stored (Audio : Encoding; C : Positive; N : Natural) return Long_Float is
     (if Audio = PCM_U8
      then Long_Float (Integer (Long_Float'Floor (Long_Float (Signal (C, N)) / 256.0))) / 128.0
      else Long_Float (Signal (C, N)) / 32_768.0);

   function Raw_Audio (Item : Case_Info) return Byte_Array is
      Result : Byte_Array (1 .. Ada.Streams.Stream_Element_Offset (2 * Item.Channels * Frame_Count (Item)));
      P      : Ada.Streams.Stream_Element_Offset := Result'First;
   begin
      for N in 0 .. Frame_Count (Item) - 1 loop
         for C in 1 .. Item.Channels loop
            declare
               V : constant Natural := (Signal (C, N) + 65_536) mod 65_536;
            begin
               Result (P) := Byte (V mod 256);
               Result (P + 1) := Byte (V / 256);
               P := P + 2;
            end;
         end loop;
      end loop;
      return Result;
   end Raw_Audio;

   function Oracle_Name (Item : Case_Info) return String is
      Dot : constant Natural := Ada.Strings.Fixed.Index (Item.Name.all, ".", Ada.Strings.Backward);
   begin
      return Item.Name (Item.Name'First .. Dot - 1) & ".f32";
   end Oracle_Name;

   function Encoder_Name (Audio : Encoding) return String is
     (case Audio is
         when PCM_U8 => "pcm_u8",
         when PCM_S16LE => "pcm_s16le",
         when PCM_S16BE => "pcm_s16be",
         when PCM_S24LE => "pcm_s24le",
         when PCM_S24BE => "pcm_s24be",
         when PCM_S32BE => "pcm_s32be",
         when PCM_F32LE => "pcm_f32le",
         when PCM_F64BE => "pcm_f64be",
         when FLAC_Codec => "flac",
         when Opus_Codec => "libopus",
         when Vorbis_Codec => "libvorbis");

   function Image (N : Natural) return String is (Ada.Strings.Fixed.Trim (N'Image, Ada.Strings.Left));

   function Manifest_Row (Item : Case_Info; Size : Natural) return String is
     ("| " & Item.Name.all & " | " & Image (Size) & " | " & Item.Digest.all & " | "
      & (case Item.Audio is
            when PCM_U8 => "unsigned 8-bit PCM",
            when PCM_S16LE => "16-bit little-endian PCM",
            when PCM_S16BE => "16-bit big-endian PCM",
            when PCM_S24LE => "24-bit little-endian PCM",
            when PCM_S24BE => "24-bit big-endian PCM",
            when PCM_S32BE => "32-bit big-endian PCM",
            when PCM_F32LE => "32-bit float PCM",
            when PCM_F64BE => "64-bit float big-endian PCM",
            when FLAC_Codec => "FLAC",
            when Opus_Codec => "Opus",
            when Vorbis_Codec => "Vorbis")
      & ", " & Image (Item.Channels) & " ch, " & Image (Item.Rate) & " Hz, in "
      & (case Item.Box is
            when Matroska_File => "Matroska",
            when WebM_File => "WebM",
            when AVI_File => "AVI",
            when MP4_File => "MP4",
            when MOV_File => "QuickTime")
      & ", " & Image (Duration_Ms) & " ms, oracle: "
      & (case Item.Oracle is
            when Exact => "exact",
            when Decoder_Output => "decoder output " & Oracle_Name (Item))
      & " | MIT (videolib_fixtures signal and frames; encoded offline by FFmpeg 6.1.1) |");

   function Oracle_Manifest_Row (Item : Case_Info; Size : Natural) return String is
     ("| " & Oracle_Name (Item) & " | " & Image (Size) & " | " & Item.Oracle_Digest.all & " | "
      & (if Item.Audio = Opus_Codec then "libopus 1.4" else "libvorbis 1.3.7")
      & " decoder output of " & Item.Name.all & " through FFmpeg 6.1.1, 32-bit float interleaved, codec delay and"
      & " end padding removed | MIT (decoded offline from the videolib_fixtures signal) |");

end Videolib_Fixtures.Audio_Interop;
