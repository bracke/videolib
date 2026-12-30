with Ada.Streams;

package Videolib
  with Preelaborate
is

   --  @summary
   --  Common scalar types, statuses and identifiers shared by every videolib package.
   --  @description
   --  videolib reads video: it detects and inspects local media containers, demultiplexes typed packets,
   --  decodes the verified codec subsets to native frames, renders frames to straight RGBA compatible with
   --  Imagelib.Image, seeks, makes thumbnails and runs bounded deterministic playback. Reading
   --  writes nothing; files are made only by Videolib.Outputs, for Videolib.Writers and Videolib.Copying. No script is
   --  executed and no program launched. Only the packages under Videolib.Network open
   --  connections, and only when a program calls them.
   --
   --  Bytes use the same convention as imagelib: Ada.Streams.Stream_Element and Stream_Element_Array.
   --  Offsets and counts are 64-bit and checked; a value that is not known is never represented by zero
   --  but by an explicit Known flag or Unknown enumeration value.
   --
   --  Every fallible public operation reports a Status_Code. Invalid input never raises an unhandled
   --  exception; Storage_Error at a public allocation boundary is reported as Out_Of_Memory. Exceptions
   --  that escape are programming defects and are never turned into a successful result.

   --  One byte of encoded or decoded data.
   subtype Byte is Ada.Streams.Stream_Element;

   --  A run of bytes, indexed by Byte_Offset.
   subtype Byte_Array is Ada.Streams.Stream_Element_Array;

   --  An index into a Byte_Array (signed 64-bit, as Ada.Streams defines it).
   subtype Byte_Offset is Ada.Streams.Stream_Element_Offset;

   --  A non-negative count of bytes, or an absolute offset in a source.
   type Byte_Count is range 0 .. 2 ** 63 - 1;

   --  A signed count of time-base ticks. The range is symmetric so that negation never overflows.
   type Tick is range -(2 ** 63 - 1) .. 2 ** 63 - 1;

   --  A positive 64-bit quantity (time-base terms, rates, sizes).
   type Positive_64 is range 1 .. 2 ** 63 - 1;

   --  A non-negative 64-bit quantity (counts, indexes).
   type Natural_64 is range 0 .. 2 ** 63 - 1;

   --  A positive ratio such as a sample aspect ratio or a frame rate.
   --  @field Numerator The numerator.
   --  @field Denominator The denominator.
   type Ratio is record
      Numerator   : Positive_64 := 1;
      Denominator : Positive_64 := 1;
   end record;

   --  The outcome of an operation.
   --  @enum Ok The operation completed.
   --  @enum End_Of_Stream There is no more data; stable after a completed drain.
   --  @enum Need_Input More input (packets or bytes from a live source) is required; nothing is wrong.
   --  @enum Need_Output Output must be received before more input is accepted; the input was not consumed.
   --  @enum Would_Block The operation made no progress and would block; poll again later.
   --  @enum Unknown_Format The bytes are no format this library recognises.
   --  @enum Unsupported_Container A recognised container whose structure variant is not supported.
   --  @enum Unsupported_Codec A recognised track whose codec this library does not decode.
   --  @enum Unsupported_Profile A supported codec in a profile, level or bit depth outside the verified subset.
   --  @enum Unsupported_Feature A tool, flag or mapping that would affect output and is not implemented.
   --  @enum Protected_Content Encrypted or DRM-protected data; never decoded.
   --  @enum Malformed The data breaks its format's rules.
   --  @enum Truncated The final input ends before a structure that it declares.
   --  @enum Integrity_Error A normative checksum did not match.
   --  @enum Over_Limit A resource, work or queue limit was reached; the input may be valid.
   --  @enum Out_Of_Memory An allocation failed (Storage_Error at an allocation boundary).
   --  @enum Unreadable A file or source could not be opened or read at all.
   --  @enum Io_Error A read or seek failed part way.
   --  @enum Not_Seekable A random-access operation on a forward-only source.
   --  @enum Timestamp_Unavailable The requested time cannot be derived from the media.
   --  @enum Invalid_Argument A parameter is outside its documented domain.
   --  @enum Invalid_State The handle is in a state where the operation is not allowed.
   --  @enum Cancelled A cancellation token was set.
   --  @enum Timed_Out A deadline passed.
   type Status_Code is
     (Ok,
      End_Of_Stream,
      Need_Input,
      Need_Output,
      Would_Block,
      Unknown_Format,
      Unsupported_Container,
      Unsupported_Codec,
      Unsupported_Profile,
      Unsupported_Feature,
      Protected_Content,
      Malformed,
      Truncated,
      Integrity_Error,
      Over_Limit,
      Out_Of_Memory,
      Unreadable,
      Io_Error,
      Not_Seekable,
      Timestamp_Unavailable,
      Invalid_Argument,
      Invalid_State,
      Cancelled,
      Timed_Out);

   --  Control-flow statuses: they describe progress, not a defect of the input.
   subtype Control_Status is Status_Code range Ok .. Would_Block;

   --  Statuses that say the media (or a part of it) is not supported.
   subtype Unsupported_Status is Status_Code range Unknown_Format .. Protected_Content;

   --  Statuses that say the media is damaged.
   subtype Damage_Status is Status_Code range Malformed .. Integrity_Error;

   --  A stable development string for a status, such as "malformed"; for logs and tests, not for end users
   --  (consumers localise from the enumeration value).
   --  @param Status The status.
   --  @return Its lower-case name with underscores.
   function Status_Image (Status : Status_Code) return String;

   --  Whether a status is a control-flow status.
   --  @param Status The status.
   --  @return True for Ok, End_Of_Stream, Need_Input, Need_Output and Would_Block.
   function Is_Control_Flow (Status : Status_Code) return Boolean is (Status in Control_Status);

   --  Identifies a track within one reader generation. Track identifiers are assigned from 1 in container
   --  order (or taken from the container when it numbers tracks) and are stable until the reader is
   --  reopened.
   type Track_Id is range 0 .. 2 ** 32 - 1;

   --  The absent track.
   No_Track : constant Track_Id := 0;

   --  A generation counter: incremented by reopen, seek, reset and track switch so that results from an
   --  earlier generation can be recognised and discarded.
   type Generation_Number is range 0 .. 2 ** 62;

   --  The family of a container format.
   --  @enum Unknown_Container Not recognised.
   --  @enum Y4M YUV4MPEG2 raw video.
   --  @enum IVF The DKIF VP8/VP9 elementary-frame container.
   --  @enum AVI RIFF AVI 1.0 and OpenDML.
   --  @enum GIF GIF87a or GIF89a, as an animation.
   --  @enum Matroska Matroska (EBML DocType "matroska").
   --  @enum WebM WebM (EBML DocType "webm").
   --  @enum MP4 ISO base media file format with an MP4-family brand (MP4, M4V, ISO brands).
   --  @enum QuickTime A QuickTime movie (MOV).
   --  @enum MPEG_TS MPEG-2 transport stream (broadcasts, AVCHD, Blu-ray).
   --  @enum MPEG_PS MPEG program stream (DVD).
   --  @enum Elementary_Video An H.264, MPEG-1, MPEG-2 or VC-1 video stream without a container.
   --  @enum Ogg Ogg, with video.
   --  @enum FLV Flash video.
   --  @enum RCV VC-1 pictures with their sizes and times (SMPTE ST 421 Annex L), as test files have them.
   --  @enum ASF ASF: Windows Media video and audio.
   --  @enum MXF MXF: the Material Exchange Format of SMPTE.
   type Container_Kind is
     (Unknown_Container, Y4M, IVF, AVI, GIF, Matroska, WebM, MP4, QuickTime, MPEG_TS, MPEG_PS,
      Elementary_Video, Ogg, FLV, RCV, ASF, MXF);

   --  Containers that videolib demultiplexes.
   subtype Demuxed_Container is Container_Kind range Y4M .. MXF;

   --  The codec of a track. Recognition is not support: see Videolib.Capabilities.
   --  @enum Unknown_Codec No mapping is known.
   --  @enum Raw_Video Uncompressed video (Y4M, DIB, YUY2, raw sample entries).
   --  @enum MJPEG Motion JPEG: each packet one JPEG picture.
   --  @enum GIF_Animation GIF frames composited to RGBA.
   --  @enum FFV1 FFV1 (RFC 9043).
   --  @enum VP8 VP8 (RFC 6386).
   --  @enum VP9 VP9.
   --  @enum AVC H.264 / MPEG-4 AVC.
   --  @enum MPEG1_Video MPEG-1 video (ISO/IEC 11172-2).
   --  @enum MPEG2_Video MPEG-2 video (H.262).
   --  @enum HEVC H.265; recognised only.
   --  @enum AV1 AV1; recognised only.
   --  @enum Theora Theora.
   --  @enum MPEG4_Part2 MPEG-4 Part 2 visual (Xvid, DivX 4 and later).
   --  @enum H263 H.263.
   --  @enum Sorenson_H263 Sorenson H.263, the first video format of Flash.
   --  @enum MS_MPEG4_V1 Microsoft MPEG-4 version 1.
   --  @enum MS_MPEG4_V2 Microsoft MPEG-4 version 2.
   --  @enum MS_MPEG4_V3 Microsoft MPEG-4 version 3 (DivX 3).
   --  @enum VP3 VP3, which Theora was made of.
   --  @enum VP6 VP6, a video format of Flash, with or without alpha.
   --  @enum Screen_Video Screen recordings of Flash, versions 1 and 2.
   --  @enum WMV1 Windows Media Video 7.
   --  @enum WMV2 Windows Media Video 8.
   --  @enum VC1 VC-1, which Windows Media Video 9 is.
   --  @enum ProRes Apple ProRes 422 and 4444.
   --  @enum VC3 VC-3, which DNxHD and DNxHR are.
   --  @enum Other_Video Another recognised video codec.
   --  @enum PCM_Audio Uncompressed PCM audio.
   --  @enum AAC AAC audio.
   --  @enum MP3 MPEG-1/2 layer III audio.
   --  @enum MP2 MPEG-1/2 layer II audio.
   --  @enum MP1 MPEG-1/2 layer I audio.
   --  @enum Opus Opus audio.
   --  @enum Vorbis Vorbis audio.
   --  @enum FLAC FLAC audio.
   --  @enum AC3 AC-3 audio.
   --  @enum EAC3 E-AC-3 audio.
   --  @enum ALAC Apple lossless audio.
   --  @enum ADPCM Microsoft, IMA or Flash ADPCM audio.
   --  @enum DTS DTS audio (DTS Coherent Acoustics), DTS-HD included.
   --  @enum TTA TTA, True Audio.
   --  @enum WavPack WavPack audio.
   --  @enum TrueHD Dolby TrueHD.
   --  @enum MLP Meridian Lossless Packing.
   --  @enum Speex Speex audio.
   --  @enum AMR_NB AMR speech of 8 kHz.
   --  @enum AMR_WB AMR-WB speech of 16 kHz.
   --  @enum Nellymoser Nellymoser Asao, the speech format of Flash.
   --  @enum WMA Windows Media Audio 1 and 2.
   --  @enum WMA_Pro Windows Media Audio Pro.
   --  @enum WMA_Lossless Windows Media Audio Lossless.
   --  @enum WMA_Voice Windows Media Audio Voice, for speech.
   --  @enum Other_Audio Another audio codec.
   --  @enum Text_UTF8 Plain UTF-8 subtitle text (Matroska S_TEXT/UTF8, SRT).
   --  @enum WebVTT WebVTT cues.
   --  @enum Styled_Subtitle Styled text of SubStation Alpha (SSA, ASS).
   --  @enum Timed_Text MP4 and QuickTime timed text (tx3g, text).
   --  @enum TTML_Subtitle Timed text markup (TTML, IMSC; stpp in MP4).
   --  @enum Closed_Captions CEA-608 and CEA-708 captions.
   --  @enum PGS_Subtitle Picture subtitles of Blu-ray discs.
   --  @enum DVD_Subtitle Picture subtitles of DVDs (VobSub).
   --  @enum DVB_Subtitle Picture subtitles of DVB broadcasts.
   --  @enum Other_Subtitle Another subtitle format.
   type Codec_Id is
     (Unknown_Codec,
      Raw_Video, MJPEG, GIF_Animation, FFV1, VP8, VP9, AVC, MPEG1_Video, MPEG2_Video,
      HEVC, AV1, Theora, MPEG4_Part2, H263, Sorenson_H263, MS_MPEG4_V1, MS_MPEG4_V2, MS_MPEG4_V3,
      VP3, VP6, Screen_Video, WMV1, WMV2, VC1, ProRes, VC3, Other_Video,
      PCM_Audio, AAC, MP3, MP2, MP1, Opus, Vorbis, FLAC, AC3, EAC3, ALAC, ADPCM, DTS, TTA,
      WavPack, TrueHD, MLP, Speex, AMR_NB, AMR_WB, Nellymoser, WMA, WMA_Pro, WMA_Lossless, WMA_Voice, Other_Audio,
      Text_UTF8, WebVTT, Styled_Subtitle, Timed_Text, TTML_Subtitle, Closed_Captions,
      PGS_Subtitle, DVD_Subtitle, DVB_Subtitle, Other_Subtitle);

   --  Subtitles that are pictures (Videolib.Subtitles.Pictures).
   subtype Picture_Subtitle_Codec is Codec_Id range PGS_Subtitle .. DVB_Subtitle;

   --  Video codecs.
   subtype Video_Codec is Codec_Id range Raw_Video .. Other_Video;

   --  Audio codecs.
   subtype Audio_Codec is Codec_Id range PCM_Audio .. Other_Audio;

   --  Subtitle codecs.
   subtype Subtitle_Codec is Codec_Id range Text_UTF8 .. Other_Subtitle;

   --  A stable development string for a codec, such as "vp8".
   --  @param Codec The codec.
   --  @return Its lower-case name.
   function Codec_Image (Codec : Codec_Id) return String;

   --  A stable development string for a container, such as "matroska".
   --  @param Kind The container.
   --  @return Its lower-case name.
   function Container_Image (Kind : Container_Kind) return String;

end Videolib;
