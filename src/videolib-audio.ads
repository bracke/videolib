with Audiolib.Buffers;
with Audiolib.Descriptions;
with Audiolib.Diagnostics;
with Videolib.Packets;
with Videolib.Tracks;
private with Audiolib.Decoders;
private with Audiolib.Mixing;

package Videolib.Audio is

   --  @summary
   --  Audio decoding of videolib's audio tracks through audiolib.
   --  @description
   --  An Audio_Decoder is configured from an audio track's Track_Info (its CodecID or sample entry, its codec
   --  configuration bytes, rate, channels and bit depth) and decodes the track's packets, as Readers or
   --  Playback deliver them, into audiolib buffers. audiolib (a separate crate, owner decision 2026-12-26)
   --  does the decoding; this package maps the track to it and places the samples on the media timeline.
   --
   --  Timeline: the first sample of a packet is at its PTS less the track's Codec_Delay (RFC 9559 §11.2). A
   --  packet without a PTS follows the previous one, and so does a packet whose time lies within 1 ms and one
   --  sample of where the previous samples end: container timestamps are rounded (Matroska's to 1 ms), and a
   --  continuous stream stays sample-exact; a larger difference places the packet at its own time. For AVI, Flash
   --  video and Windows Media Audio, whose times stray more, 40 ms are allowed, and a second between packets of
   --  Windows Media Audio that are numbered in sequence. Samples
   --  before time 0 are decoded but not returned (RFC 9559: a negative timestamp is decoded, not played), and a
   --  packet's Discard_Padding removes samples from its end (positive) or its start (negative). Decode reports the
   --  media time of the first sample it returns. AAC, AC-3 and DTS blocks overlap: after Reset the first packet only
   --  leads in to the next one and gives no samples, unless it is at or before time 0. An AVI packet of MP3, MP2,
   --  AC-3, DTS or AAC is a piece of a stream: it gives the samples of the frames that end in it, timed by where the
   --  first of them starts, and after Reset leaves out those that lack the frames before them.
   --
   --  Identifiers: a Matroska CodecID (A_OPUS, A_VORBIS, A_FLAC, A_PCM/INT/LIT, A_PCM/INT/BIG,
   --  A_PCM/FLOAT/IEEE, A_AAC, A_AC3, A_EAC3, A_DTS, A_TTA1, A_WAVPACK4, A_MS/ACM), an ISO BMFF or QuickTime
   --  sample entry (mp4a with AAC, ac-3, ec-3, dtsc, dtsh, dtsl, dtse, Opus, fLaC, sowt, twos, raw, in24, in32,
   --  fl32, fl64, lpcm, ipcm, fpcm) or an AVI
   --  WAVEFORMATEX (PCM, ADPCM, MP3, MP2, AC-3, DTS, AAC, Speex, Windows Media Audio), as audiolib takes them, or the
   --  number of a sound format of Flash video; other codecs are refused (Unsupported_Codec).
   --  Videolib.Capabilities lists the verified bindings.
   --
   --  Channels: Decode gives every channel in the codec's own order, which differs from codec to codec (AAC begins with
   --  the centre). Description says which loudspeaker each one is for, as the codec states it or, where that leaves it
   --  open as PCM does, the container. Set_Output asks for the order of a WAVE channel mask instead, or for a mix to
   --  stereo or mono with the gains of Recommendation ITU-R BS.775-4 (Audiolib.Mixing), turned down so far that it
   --  never leaves the nominal range.
   --
   --  An Audio_Decoder belongs to one task.

   --  The channels Decode gives.
   --  @enum As_Coded All of them, in the codec's order.
   --  @enum Mask_Order All of them, in the order of a WAVE channel mask: front left, front right, centre, low
   --  frequencies, back left, back right and so on, as Audiolib.Descriptions.Speaker_Position lists them.
   --  @enum Stereo_Mix Left and right; sound with more channels is mixed down, mono stays mono.
   --  @enum Mono_Mix One channel.
   type Channel_Output is (As_Coded, Mask_Order, Stereo_Mix, Mono_Mix);

   --  Whether Configure would accept the track.
   --  @param Track An audio track.
   --  @return Ok, or the status Configure would give (Invalid_Argument for a track that is not audio,
   --  Unsupported_Codec, Unsupported_Feature, Malformed for damaged configuration bytes).
   function Decodable (Track : Videolib.Tracks.Track_Info) return Status_Code;

   --  The audiolib codec identifier a track maps to: its Matroska CodecID or ISO BMFF sample entry, or
   --  A_MS/ACM for an AVI WAVEFORMATEX.
   --  @param Track An audio track.
   --  @return The identifier, or "" when the track's container gives none.
   function Identifier (Track : Videolib.Tracks.Track_Info) return String;

   --  A decoder of one audio track.
   type Audio_Decoder is tagged limited private;

   --  Configure the decoder for a track; any previous configuration is replaced.
   --  @param Item The decoder.
   --  @param Track An audio track of the media.
   --  @param Status Ok, Invalid_Argument (not an audio track), Unsupported_Codec, Unsupported_Feature,
   --  Malformed (damaged configuration bytes), Over_Limit or Out_Of_Memory; Diagnostics says why.
   procedure Configure
     (Item   : in out Audio_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Status : out Status_Code);

   --  Configure the decoder with a packet at hand. Many HE-AAC tracks do not say that they are ones: only their
   --  packets show it. Prefer this to the other Configure, which plays such a track without its upper frequencies.
   --  @param Item The decoder.
   --  @param Track The track's descriptor.
   --  @param First A packet of the track, best the first to be decoded; it is not decoded here. Null: none is at hand.
   --  @param Status As for the other Configure.
   procedure Configure
     (Item   : in out Audio_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      First  : Videolib.Packets.Packet;
      Status : out Status_Code);

   --  Whether Configure succeeded.
   --  @param Item The decoder.
   --  @return True when configured.
   function Is_Configured (Item : Audio_Decoder) return Boolean;

   --  The track the decoder was configured for.
   --  @param Item The decoder.
   --  @return Its identifier, or No_Track.
   function Track (Item : Audio_Decoder) return Track_Id;

   --  Choose the channels Decode gives from now on, before or after Configure; a new decoder has As_Coded.
   --  @param Item The decoder.
   --  @param Output The channels.
   procedure Set_Output (Item : in out Audio_Decoder; Output : Channel_Output);

   --  The channels Decode gives.
   --  @param Item The decoder.
   --  @return What Set_Output chose last.
   function Output (Item : Audio_Decoder) return Channel_Output;

   --  The decoded format: sample rate, channels, sample kind and bits, and speaker positions, as Decode gives them
   --  after Set_Output.
   --  @param Item The decoder; configured.
   --  @return The description of the decoded samples.
   function Description (Item : Audio_Decoder) return Audiolib.Descriptions.Description
     with Pre => Is_Configured (Item);

   --  Decode one packet of the track.
   --  @param Item The decoder; configured.
   --  @param Packet A packet of the configured track.
   --  @param Samples The decoded samples that lie on the media timeline (0 frames when the packet gives
   --  none: a Vorbis priming packet, an AAC, AC-3 or DTS lead-in packet after Reset, or samples wholly before time 0 or
   --  discarded).
   --  @param Start The media time in nanoseconds of the first sample in Samples.
   --  @param Status Ok; Malformed, Truncated or Integrity_Error for a damaged packet (no samples; the next
   --  packet decodes on); Invalid_Argument for a packet of another track; Over_Limit or Out_Of_Memory.
   procedure Decode
     (Item    : in out Audio_Decoder;
      Packet  : Videolib.Packets.Packet;
      Samples : in out Audiolib.Buffers.Buffer;
      Start   : out Tick;
      Status  : out Status_Code)
     with Pre => Is_Configured (Item) and then not Videolib.Packets.Is_Null (Packet);

   --  After the last packet: the samples the decoder still holds back. Only Windows Media Audio has some, up to two
   --  frames of it. The history is forgotten as by Reset.
   --  @param Item The decoder; configured.
   --  @param Samples The samples; mostly none.
   --  @param Start The media time in nanoseconds of the first one.
   --  @param Status Ok, Over_Limit or Out_Of_Memory.
   procedure Drain
     (Item    : in out Audio_Decoder;
      Samples : in out Audiolib.Buffers.Buffer;
      Start   : out Tick;
      Status  : out Status_Code)
     with Pre => Is_Configured (Item);

   --  Forget the decoding history, after a seek or a flush: the next packet starts afresh (Vorbis, AAC and
   --  AC-3 decoders prime again).
   --  @param Item The decoder.
   procedure Reset (Item : in out Audio_Decoder);

   --  Leave out the samples before a time, as after a seek: a packet may begin long before the position reached, a
   --  WavPack packet by many seconds. It holds until samples at or after the time have been given, or until Reset.
   --  @param Item The decoder; call this after Reset.
   --  @param Time The media time in nanoseconds of the first samples wanted.
   procedure Start_At (Item : in out Audio_Decoder; Time : Tick);

   --  The diagnostics of the last Configure or Decode.
   --  @param Item The decoder.
   --  @return audiolib's diagnostics.
   function Diagnostics (Item : Audio_Decoder) return Audiolib.Diagnostics.Diagnostic_List;

private

   --  128-bit intermediates: nanoseconds times a sample rate do not fit 64 bits for long media.
   type Wide is range -(2 ** 126) .. 2 ** 126;

   type Audio_Decoder is tagged limited record
      Core          : Audiolib.Decoders.Decoder;
      Configured    : Boolean := False;
      Track         : Track_Id := No_Track;
      --  What it was configured with; packets may bring other headers.
      Described     : Videolib.Tracks.Track_Info;
      Rate          : Natural := 0;
      --  The packets are pieces of a stream (AVI): the decoder finds the frames in them.
      Streamed      : Boolean := False;
      --  Frames continue in the next packet, and the decoder tells where the samples of one lie.
      Carried       : Boolean := False;
      --  The times are those of Flash video, which stray.
      Rough         : Boolean := False;
      Delay_Ns      : Tick := 0;
      --  How many frames the decoded sound lags behind its packets (HE-AAC); Delay_Ns includes them.
      Latency       : Natural := 0;
      Anchor_Ns     : Tick := 0;
      Anchor_Frames : Wide := 0;
      Continuing    : Boolean := False;
      --  The packets a seek decodes without delivering them, and how many of them are still to come. In a stream only
      --  whether samples are still to be dropped.
      Lead_Packets  : Natural := 0;
      Lead_In       : Natural := 0;
      --  The decoder needs many packets to be exact, those marked Lead_In.
      Predicts      : Boolean := False;
      Start_Known   : Boolean := False;
      Start_Time    : Tick := 0;
      Diags         : Audiolib.Diagnostics.Diagnostic_List;
      Wanted        : Channel_Output := As_Coded;
      --  The positions the container gives its channels.
      Given_Known    : Boolean := False;
      Given_Channels : Audiolib.Channel_Count := 0;
      Given          : Audiolib.Descriptions.Position_Array := [others => Audiolib.Descriptions.Unassigned];
      --  All channels in the codec's order, where others are wanted.
      Coded         : Audiolib.Buffers.Buffer;
   end record;

   --  What Mix_Down is asked for.
   Targets : constant array (Channel_Output range Stereo_Mix .. Mono_Mix) of Audiolib.Mixing.Mix_Target :=
     [Stereo_Mix => Audiolib.Mixing.Stereo, Mono_Mix => Audiolib.Mixing.Mono];

end Videolib.Audio;
