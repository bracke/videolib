package Videolib.Capabilities is

   --  @summary
   --  What this build of videolib supports, from its verified support matrix.
   --  @description
   --  Every answer comes from one table that docs/FORMAT_SUPPORT.md mirrors and the check_support tool
   --  compares with the test evidence. Only Verified entries are advertised: Is_Supported is True only for
   --  them. Recognising a container or codec is not supporting it; a parsed container is not necessarily a
   --  playable video.

   --  The state of one entry.
   --  @enum Planned Scheduled in the roadmap; not implemented.
   --  @enum Implemented_Unverified Code exists but its acceptance evidence is incomplete; not advertised.
   --  @enum Optional Implemented and tested, but left out of this build; a build option adds it.
   --  @enum Verified Implemented, and its acceptance tests pass.
   --  @enum Unsupported Out of scope (recognised at most).
   type Support_Level is (Planned, Implemented_Unverified, Optional, Verified, Unsupported);

   --  Library features.
   --  @enum Packet_Reading Opening, inspecting and reading packets.
   --  @enum Packet_Seeking Seeking to random-access points.
   --  @enum Frame_Seeking Exact frame-accurate seeking with pre-roll.
   --  @enum Thumbnails Thumbnails at a time.
   --  @enum RGBA_Rendering Rendering frames to straight RGBA.
   --  @enum Synchronous_Playback The Poll/Tick playback engine.
   --  @enum Asynchronous_Playback Playback with worker tasks.
   --  @enum Subtitle_Cues Plain-text subtitle cues.
   --  @enum Styled_Subtitles ASS and SSA scripts, WebVTT, TTML, 3GPP timed text and CEA-608 and CEA-708 captions
   --  with their styles and places (Videolib.Subtitles.Scripts).
   --  @enum Picture_Subtitles Blu-ray, DVD, VobSub and DVB subtitles (Videolib.Subtitles.Pictures).
   --  @enum Subtitle_Drawing Drawing either kind on RGBA pictures (Videolib.Subtitles.Drawing).
   --  @enum Audio_Packets Timed audio packet delivery and the external clock interface.
   --  @enum Audio_Decoding Decoding audio tracks through audiolib (Videolib.Audio, Next_Audio_Samples).
   --  @enum Fragmented_MP4 Local fragmented MP4.
   --  @enum Parallel_Decoding Decoder helper tasks (VP9 tile columns and loop-filter rows, VP8 macroblock
   --  rows, FFV1 slices, MJPEG pictures) with the serial decode's results.
   --  @enum Card_Decoding Decoding on the graphics card (Videolib.Cards); see Card_Support for the codecs.
   --  @enum Card_Rendering Converting and scaling pictures on the graphics card (Videolib.Card_Rendering).
   --  @enum Card_Images Images on the graphics card for other parts of a program (Videolib.Card_Rendering).
   --  @enum Card_Encoding Encoding H.264 on the graphics card (Videolib.Cards.Report tells whether it can).
   --  @enum Writing Files from packets (Videolib.Writers, Videolib.Copying; Writers.Can_Write tells the containers).
   --  @enum Encoding Packets from pictures (Videolib.Encoders; Encoders.Can_Encode tells the codecs).
   type Feature is
     (Packet_Reading, Packet_Seeking, Frame_Seeking, Thumbnails, RGBA_Rendering, Synchronous_Playback,
      Asynchronous_Playback, Subtitle_Cues, Styled_Subtitles, Picture_Subtitles, Subtitle_Drawing, Audio_Packets,
      Audio_Decoding, Fragmented_MP4, Parallel_Decoding, Card_Decoding, Card_Rendering, Card_Images,
      Card_Encoding, Writing, Encoding);

   --  Whether this build of the library has the formats that patents may cover (Is_Patented_Format). The build option
   --  MEDIA_PATENTED_FORMATS decides, which audiolib shares; without it these formats are recognised and refused.
   --  @return True if they are there.
   function Patented_Formats return Boolean;

   --  Whether a codec is one of those that only a build with patented formats has. Of DTS, which is not one of them,
   --  DTS-HD beyond its core and DTS Express depend on that build too.
   --  @param Codec The codec.
   --  @return True for AVC, VP9, VC1, ProRes, VC3, AAC, Opus, TrueHD, AMR_WB, WMA_Pro, WMA_Lossless and WMA_Voice.
   function Is_Patented_Format (Codec : Codec_Id) return Boolean;

   --  The support of a container's demultiplexer.
   --  @param Kind The container.
   --  @return Its level.
   function Container_Support (Kind : Container_Kind) return Support_Level;

   --  The support of decoding a codec carried in a container (the binding): video through Videolib.Decoders,
   --  audio through Videolib.Audio.
   --  @param Kind The container.
   --  @param Codec The codec.
   --  @return Its level.
   function Binding_Support (Kind : Container_Kind; Codec : Codec_Id) return Support_Level;

   --  The support of a feature.
   --  @param Item The feature.
   --  @return Its level.
   function Feature_Support (Item : Feature) return Support_Level;

   --  The support of decoding a codec on the graphics card, where the computer has one that decodes it
   --  (Videolib.Cards.Report tells). What the card does not decode is decoded on the processor.
   --  @param Codec The codec.
   --  @return Its level.
   function Card_Support (Codec : Codec_Id) return Support_Level;

   --  Whether a codec in a container is advertised as decodable.
   --  @param Kind The container.
   --  @param Codec The codec.
   --  @return True only for Verified bindings.
   function Is_Supported (Kind : Container_Kind; Codec : Codec_Id) return Boolean is
     (Binding_Support (Kind, Codec) = Verified);

   --  The verified subset of a binding, for documentation.
   --  @param Kind The container.
   --  @param Codec The codec.
   --  @return A short description, or "" when the binding is not verified.
   function Verified_Profile (Kind : Container_Kind; Codec : Codec_Id) return String;

   --  The verified subset of what Card_Support tells, for documentation.
   --  @param Codec The codec.
   --  @return A short description, or "" when the graphics card is not used for the codec.
   function Card_Profile (Codec : Codec_Id) return String;

   --  A stable development string, such as "verified".
   --  @param Level The level.
   --  @return Its lower-case name.
   function Level_Image (Level : Support_Level) return String;

end Videolib.Capabilities;
