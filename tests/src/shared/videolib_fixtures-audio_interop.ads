--  @summary
--  Audio interoperability samples (M22): one file per audio binding, written by FFmpeg offline from this
--  project's signal and frames.
--  @description
--  The audio of every case is the closed-form 16-bit signal of Signal, at the case's rate and channel count;
--  its video is the YUV420P frames of Videolib_Fixtures.Interop, encoded as the container needs. FFmpeg 6.1.1
--  encodes and multiplexes them once, by tools/bin/make_audio_samples, and the outputs are committed under
--  Directory with their SHA-256 (the offline oracle of owner decision 2026-12-25, docs/TESTING.md).
--
--  A case's oracle is the signal itself for PCM and FLAC: every decoded sample equals the source sample
--  scaled to the decoded format, which the 16 to 24-bit and 16 to 32-bit float conversions make exact. For
--  Opus, Vorbis and AAC it is the decoded output of libopus, libvorbis and FFmpeg, committed beside the
--  sample as 32-bit float little-endian interleaved (Oracle_Name), with the codec delay and the end padding
--  already removed: the decoded track must match it within 2**-14 and with the same length. FFmpeg is never
--  run by the tests.
package Videolib_Fixtures.Audio_Interop is

   --  Where the samples are committed, relative to the repository root.
   Directory : constant String := "tests/fixtures/interop/audio";

   --  A stream of DTS Express without a container, 6 random frames of 48 kHz stereo written by audiolib's generator
   --  (Audiolib_Fixtures.DTS_Express, seed 32), under Directory. It is the sound of the DTS_Express_Codec cases.
   Express_Source : constant String := "express_input.dts";
   Express_Digest : constant String := "c6ae9e5f098575bce6bc14dd469a1778af2b96cd66ae68f43fe4fc1fee85810b";

   --  The containers of the samples.
   --  @enum Matroska_File Matroska.
   --  @enum WebM_File WebM.
   --  @enum AVI_File RIFF AVI.
   --  @enum MP4_File ISO BMFF MP4.
   --  @enum MOV_File QuickTime.
   --  @enum GP3_File 3GP, the MP4 of phones, with MPEG-4 video.
   --  @enum TS_File MPEG transport stream.
   --  @enum LATM_File The same, its AAC in the LATM multiplex instead of ADTS.
   --  @enum M2TS_File Blu-ray's transport stream.
   --  @enum VOB_File MPEG program stream as on a DVD.
   --  @enum Ogg_File Ogg, with Theora.
   --  @enum FLV_File Flash video.
   --  @enum New_FLV_File Flash video whose sound is named by four letters (Enhanced RTMP), written by FFmpeg 9.1.
   --  @enum ASF_File ASF, with Windows Media Video 7.
   type Container is
     (Matroska_File, WebM_File, AVI_File, MP4_File, MOV_File, GP3_File, TS_File, LATM_File, M2TS_File, VOB_File,
      Ogg_File, FLV_File, New_FLV_File, ASF_File);

   subtype MPEG_File is Container range TS_File .. VOB_File;

   --  The audio encodings, as FFmpeg's encoder names them.
   --  @enum PCM_U8 Unsigned 8-bit PCM (FFmpeg keeps the top 8 bits of the signal: (V >> 8) + 128).
   --  @enum PCM_S16LE Signed 16-bit little-endian PCM.
   --  @enum PCM_S16BE Signed 16-bit big-endian PCM.
   --  @enum PCM_BD Signed 16-bit PCM as Blu-ray discs hold it.
   --  @enum PCM_DVD Signed 16-bit PCM as DVDs hold it.
   --  @enum PCM_S24LE Signed 24-bit little-endian PCM.
   --  @enum PCM_S24BE Signed 24-bit big-endian PCM.
   --  @enum PCM_S32BE Signed 32-bit big-endian PCM.
   --  @enum PCM_F32LE IEEE 754 single precision little-endian PCM.
   --  @enum PCM_F64BE IEEE 754 double precision big-endian PCM.
   --  @enum PCM_A_Law A-law (ITU-T G.711).
   --  @enum PCM_Mu_Law Mu-law (ITU-T G.711).
   --  @enum FLAC_Codec FLAC, 16-bit.
   --  @enum Opus_Codec Opus (libopus).
   --  @enum Vorbis_Codec Vorbis (libvorbis).
   --  @enum DTS_Codec DTS (FFmpeg's encoder).
   --  @enum DTS_Express_Codec DTS Express, the frames of Express_Source as they are: FFmpeg has no encoder.
   --  @enum TrueHD_Codec Dolby TrueHD of 16-bit sound.
   --  @enum MLP_Codec MLP, 16-bit.
   --  @enum TTA_Codec TTA, 16-bit.
   --  @enum WavPack_Codec WavPack, 16-bit.
   --  @enum Speex_Codec Speex (libspeex).
   --  @enum AMR_Codec AMR (OpenCORE).
   --  @enum AMR_WB_Codec AMR-WB (VisualOn's encoder, OpenCORE's decoder).
   --  @enum MP3_Codec MPEG audio Layer III (LAME).
   --  @enum MP2_Codec MPEG audio Layer II (FFmpeg's encoder).
   --  @enum ADPCM_MS Microsoft ADPCM.
   --  @enum ADPCM_DVI IMA ADPCM in WAVE blocks.
   --  @enum ADPCM_QT IMA ADPCM in QuickTime packets (ima4).
   --  @enum ADPCM_Flash The ADPCM of Flash, 4 bits.
   --  @enum Nellymoser_Codec Nellymoser Asao (FFmpeg's encoder).
   --  @enum AAC_Codec AAC-LC (FFmpeg's encoder, without noise substitution, whose decoded values are random).
   --  @enum AAC_Main_Codec The same in the Main profile, with prediction.
   --  @enum AAC_LTP_Codec The same in the Long Term Prediction profile.
   --  @enum HE_AAC_Codec HE-AAC: AAC-LC with band replication (the Fraunhofer FDK encoder).
   --  @enum HE_AAC_V2_Codec HE-AAC v2: one coded channel with band replication and parametric stereo (the same).
   --  @enum WMA_1_Codec Windows Media Audio, first version (FFmpeg's encoder).
   --  @enum WMA_2_Codec Windows Media Audio, second version (the same).
   type Encoding is
     (PCM_U8, PCM_S16LE, PCM_S16BE, PCM_BD, PCM_DVD, PCM_S24LE, PCM_S24BE, PCM_S32BE, PCM_F32LE, PCM_F64BE,
      PCM_A_Law, PCM_Mu_Law, FLAC_Codec, Opus_Codec,
      Vorbis_Codec, AAC_Codec, AAC_Main_Codec, AAC_LTP_Codec, HE_AAC_Codec, HE_AAC_V2_Codec, AC3_Codec, EAC3_Codec,
      DTS_Codec, DTS_Express_Codec, TrueHD_Codec, MLP_Codec, ALAC_Codec,
      TTA_Codec, WavPack_Codec, Speex_Codec, AMR_Codec, AMR_WB_Codec,
      MP3_Codec, MP2_Codec, ADPCM_MS, ADPCM_DVI, ADPCM_QT, ADPCM_Flash, Nellymoser_Codec,
      WMA_1_Codec, WMA_2_Codec);

   subtype Companded is Encoding range PCM_A_Law .. PCM_Mu_Law;

   subtype ADPCM_Encoding is Encoding range ADPCM_MS .. ADPCM_Flash;

   subtype WMA_Encoding is Encoding range WMA_1_Codec .. WMA_2_Codec;

   subtype AAC_Encoding is Encoding range AAC_Codec .. HE_AAC_V2_Codec;

   subtype HE_AAC_Encoding is Encoding range HE_AAC_Codec .. HE_AAC_V2_Codec;

   --  How decoded samples are checked.
   --  @enum Exact Every decoded sample equals the source signal as the encoding stores it (Stored).
   --  @enum Decoder_Output Every decoded sample is within Tolerance of the committed decoder output; for AC-3 and
   --  Nellymoser, whose decoders each draw random noise, the root mean square difference of every channel is within
   --  Noise_Tolerance.
   type Oracle_Kind is (Exact, Decoder_Output);

   --  The largest difference allowed against a decoder's output.
   Tolerance : constant := 2.0 ** (-14);

   --  The largest difference allowed for IMA ADPCM in WAVE blocks: FFmpeg multiplies where the IMA document shifts and
   --  adds, which rounds differently.
   DVI_Tolerance : constant := 2.0 ** (-8);

   --  The largest difference allowed for Speex: libspeex works in single precision and gives 16-bit samples.
   Speex_Tolerance : constant := 2.0 ** (-12);

   --  The same for the Opus decoder that FFmpeg wrote itself, which differs so much from libopus; videolib differs from
   --  that by 2.0 ** (-15).
   Own_Opus_Tolerance : constant := 2.0 ** (-9);

   --  The largest root mean square difference allowed for AC-3 and Nellymoser; a shift of the signal by
   --  one sample exceeds it.
   Noise_Tolerance : constant := 2.0 ** (-9);

   --  The samples that FFmpeg 9.1 gives after the last packet of HE-AAC: what its filters still hold.
   HE_AAC_Tail : constant := 962;

   --  The length of every signal, in milliseconds.
   Duration_Ms : constant := 200;

   type Text is not null access constant String;

   --  One sample.
   --  @field Name The file name under Directory.
   --  @field Box The container.
   --  @field Audio The audio encoding.
   --  @field Rate The sample rate.
   --  @field Channels The channel count.
   --  @field Identifier The audiolib identifier Videolib.Audio must map the track to.
   --  @field Oracle How decoded samples are checked.
   --  @field Digest The SHA-256 of the file.
   --  @field Oracle_Digest For Decoder_Output: the SHA-256 of the committed decoder output; "" otherwise.
   --  @field First_Us The media time of the first decoded sample, in microseconds: 0, except for Vorbis in
   --  Matroska, which states no pre-skip: its first samples come from the second packet, at that packet's
   --  time (where FFmpeg's decoder also places them), and for Opus in FLV, whose samples to skip have times.
   type Case_Info is record
      Name          : Text;
      Box           : Container;
      Audio         : Encoding;
      Rate          : Positive;
      Channels      : Positive;
      Identifier    : Text;
      Oracle        : Oracle_Kind;
      Digest        : Text;
      Oracle_Digest : Text;
      First_Us      : Natural := 0;
   end record;

   type Case_List is array (Positive range <>) of Case_Info;

   --  Every sample.
   --  @return The cases.
   function Cases return Case_List;

   --  Whether a build needs the formats with patents (MEDIA_PATENTED_FORMATS) to play a case.
   --  @param Item The case.
   --  @return True if so.
   function Is_Patented (Item : Case_Info) return Boolean;

   --  The frames of a case's signal.
   --  @param Item The case.
   --  @return Rate * Duration_Ms / 1000.
   function Frame_Count (Item : Case_Info) return Positive;

   --  Sample N (from 0) of channel C (from 1) of the signal: a triangle wave whose period depends on the
   --  channel, amplitude 12000, so every channel differs and no sample clips.
   --  @param C The channel.
   --  @param N The frame.
   --  @return The 16-bit sample.
   function Signal (C : Positive; N : Natural) return Integer
     with Post => Signal'Result in -12_000 .. 12_000;

   --  Sample N of channel C of the signal as an encoding stores it, normalised to -1.0 .. 1.0: the 16-bit
   --  value over 2**15, which 24 and 32-bit integers and floats hold exactly; for 8-bit, its top 8 bits over 2**7.
   --  @param Audio The encoding.
   --  @param C The channel.
   --  @param N The frame.
   --  @return The value a decoder must give.
   function Stored (Audio : Encoding; C : Positive; N : Natural) return Long_Float;

   --  The signal of a case as FFmpeg raw audio (s16le, interleaved).
   --  @param Item The case.
   --  @return The bytes.
   function Raw_Audio (Item : Case_Info) return Byte_Array;

   --  The file of a case's decoder output under Directory.
   --  @param Item The case.
   --  @return Its name with ".f32" in place of the extension.
   function Oracle_Name (Item : Case_Info) return String;

   --  FFmpeg's encoder name of an encoding.
   --  @param Audio The encoding.
   --  @return The -c:a value.
   function Encoder_Name (Audio : Encoding) return String;

   --  The MANIFEST.md row of a case with the given file size.
   --  @param Item The case.
   --  @param Size The file size.
   --  @return The row.
   function Manifest_Row (Item : Case_Info; Size : Natural) return String;

   --  The MANIFEST.md row of a Decoder_Output case's committed decoder output.
   --  @param Item The case.
   --  @param Size The file size.
   --  @return The row.
   function Oracle_Manifest_Row (Item : Case_Info; Size : Natural) return String;

end Videolib_Fixtures.Audio_Interop;
