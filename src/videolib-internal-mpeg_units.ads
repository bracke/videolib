with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with Interfaces;
with Videolib.Colour;
with Videolib.Internal.AVC_Pictures;
with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs.MPEG2_Headers;
with Videolib.Internal.Codecs.VC1_Headers;
with Videolib.Internal.LATM;
with Videolib.Internal.Memory_Budget;
with Videolib.Timestamps;
with Videolib.Tracks;

--  @summary
--  Cuts the byte streams of MPEG systems into pictures and sound frames, and times them.
--  @description
--  Transport and program streams carry codec data in PES packets, which need not agree with pictures or sound frames,
--  and tell the time only of the first one that starts in a packet (Rec. ITU-T H.222.0 section 2.4.3.7). A Cutter takes
--  the bytes as they come, finds the units, and gives each a time: its own, or the one that follows from the units
--  before it. Times count in 1/90000 s. Files of nothing but H.264, MPEG-1, MPEG-2 or VC-1 pictures use it too, with
--  times counted from the start, and those whose container tells no times.
package Videolib.Internal.MPEG_Units is

   --  How the bytes are divided.
   --  @enum Whole_Packets A PES packet is a unit; its content is not looked at.
   --  @enum MPEG_Video MPEG-1 or MPEG-2 pictures; both fields of a frame are one unit.
   --  @enum MPEG4_Video MPEG-4 Part 2 pictures.
   --  @enum VC1_Video VC-1 pictures; both fields of a frame are one unit.
   --  @enum AVC_Video H.264 pictures; both fields of a frame are one unit.
   --  @enum AVC_Views What a stream of its own adds to H.264 pictures: other views or layers of them.
   --  @enum MPEG_Sound MPEG audio frames.
   --  @enum ADTS_Sound AAC frames with ADTS headers.
   --  @enum LATM_Sound AAC frames in LATM.
   --  @enum AC3_Sound AC-3 or Enhanced AC-3 frames, with their dependent substreams.
   --  @enum DTS_Sound DTS frames, with their extension substreams.
   --  @enum MLP_Sound Access units of MLP or Dolby TrueHD.
   --  @enum Disc_PCM Samples as DVDs have them: 20 and 24 bits in groups of two samples.
   --  @enum Blu_Ray_PCM Samples as Blu-ray discs have them.
   type Stream_Form is
     (Whole_Packets, MPEG_Video, MPEG4_Video, VC1_Video, AVC_Video, AVC_Views, MPEG_Sound, ADTS_Sound, LATM_Sound,
      AC3_Sound, DTS_Sound, MLP_Sound, Disc_PCM, Blu_Ray_PCM);

   subtype Video_Form is Stream_Form range MPEG_Video .. AVC_Views;
   subtype Sound_Form is Stream_Form range MPEG_Sound .. Blu_Ray_PCM;

   --  What the units turned out to be.
   --  @field Known Whether enough was seen to configure a decoder.
   --  @field Codec The codec.
   --  @field Tag The identifier that decoders know it by.
   --  @field Setup The codec configuration.
   --  @field Width The picture width, 0 when unknown.
   --  @field Height The picture height.
   --  @field Aspect_Width The sample aspect ratio, 0 when unknown.
   --  @field Aspect_Height Its other part.
   --  @field Rate_Above Pictures in Rate_Below seconds; 0 when unknown.
   --  @field Rate_Below See Rate_Above.
   --  @field Scan Whether the pictures are interlaced.
   --  @field Colour The colour description.
   --  @field Sample_Rate Samples per second, 0 when unknown.
   --  @field Channels The channels, 0 when unknown.
   --  @field Bits Bits of a sample, 0 but for PCM.
   type Stream_Shape is record
      Known         : Boolean := False;
      Codec         : Codec_Id := Unknown_Codec;
      Tag           : Ada.Strings.Unbounded.Unbounded_String;
      Setup         : Videolib.Tracks.Byte_Vectors.Vector;
      Width         : Natural := 0;
      Height        : Natural := 0;
      Aspect_Width  : Natural := 0;
      Aspect_Height : Natural := 0;
      Rate_Above    : Natural_64 := 0;
      Rate_Below    : Natural_64 := 1;
      Scan          : Videolib.Tracks.Scan_Type := Videolib.Tracks.Unknown_Scan;
      Colour        : Videolib.Colour.Colour_Description;
      Sample_Rate   : Natural := 0;
      Channels      : Natural := 0;
      Bits          : Natural := 0;
   end record;

   --  A picture or sound frame.
   --  @field Storage Its bytes; null when the cutter only looks.
   --  @field Size Their number.
   --  @field PTS The presentation time.
   --  @field DTS The decoding time, when the stream tells one.
   --  @field Duration How long it lasts; 0 when unknown.
   --  @field Key Whether decoding can start here.
   --  @field Offset The Offset of the piece its first byte came in; for a Counted cutter, of the byte itself.
   --  @field Broken Whether data is missing before it.
   --  @field Leads For a Counted cutter: when the first of the pictures coded after it is shown, if that is before it.
   type Unit is record
      Storage  : Buffers.Shared_Buffer;
      Size     : Byte_Count := 0;
      PTS      : Videolib.Timestamps.Timestamp;
      DTS      : Videolib.Timestamps.Timestamp;
      Duration : Natural_64 := 0;
      Key      : Boolean := False;
      Offset   : Byte_Count := 0;
      Broken   : Boolean := False;
      Leads    : Videolib.Timestamps.Timestamp;
   end record;

   --  How PCM samples lie in the stream.
   --  @field Bits Bits of a sample: 16, 20 or 24.
   --  @field Rate Samples per second; 0 when unknown.
   --  @field Channels The channels; 0 when unknown.
   --  @field Layout channel_assignment of a Blu-ray disc.
   type PCM_Shape is record
      Bits     : Positive range 16 .. 24 := 16;
      Rate     : Natural := 0;
      Channels : Natural range 0 .. 8 := 0;
      Layout   : Natural range 0 .. 15 := 0;
   end record;

   --  Put what the units turned out to be into the description of a picture or sound track.
   --  @param Track The track; its Kind is set.
   --  @param Shape What is known.
   procedure Fill (Track : in out Videolib.Tracks.Track_Info; Shape : Stream_Shape);

   type Cutter is limited private;

   --  Prepare a cutter.
   --  @param Item The cutter; what it held is dropped.
   --  @param Form How the bytes are divided.
   --  @param Account Pays for the bytes held and the units.
   --  @param Max_Unit The most bytes a unit may have.
   --  @param Counted Whether times are counted, because the stream has none.
   --  @param Quiet Whether units come without their bytes.
   procedure Start
     (Item     : in out Cutter;
      Form     : Stream_Form;
      Account  : Memory_Budget.Account;
      Max_Unit : Byte_Count;
      Counted  : Boolean := False;
      Quiet    : Boolean := False);

   --  The form given to Start.
   --  @param Item The cutter.
   --  @return The form.
   function Form (Item : Cutter) return Stream_Form;

   --  What is known of the units.
   --  @param Item The cutter.
   --  @return Their description.
   function Shape (Item : Cutter) return Stream_Shape;

   --  Append bytes.
   --  @param Item The cutter.
   --  @param Data The bytes.
   --  @param Status Ok, Over_Limit when a unit exceeds its limit, or Out_Of_Memory.
   procedure Feed (Item : in out Cutter; Data : Byte_Array; Status : out Status_Code);

   --  Note that the next byte starts a PES packet, or in a counted stream a piece of the file.
   --  @param Item The cutter.
   --  @param PTS The time of the first unit that starts from here on, when it is told.
   --  @param DTS Its decoding time. In a counted stream that isn't H.264: Leads of that unit.
   --  @param Offset Where the packet starts in the source.
   --  @param Ahead Bytes of PCM data that belong to the packet before.
   procedure Mark
     (Item   : in out Cutter;
      PTS    : Videolib.Timestamps.Timestamp;
      DTS    : Videolib.Timestamps.Timestamp;
      Offset : Byte_Count;
      Ahead  : Natural := 0);

   --  Note that the last byte given ends its PES packet.
   --  @param Item The cutter.
   procedure End_Packet (Item : in out Cutter);

   --  Tell the layout of the PCM samples that follow.
   --  @param Item The cutter.
   --  @param Layout The layout.
   procedure Set_PCM (Item : in out Cutter; Layout : PCM_Shape);

   --  Tell how often the pictures of a counted MPEG-4 stream come, which it need not say itself.
   --  @param Item The cutter, just started.
   --  @param Above Pictures in Below seconds.
   --  @param Below See Above.
   procedure Set_Rate (Item : in out Cutter; Above, Below : Positive_64);

   --  Data is missing: drop the unit under way, and go on where decoding can start.
   --  @param Item The cutter.
   procedure Interrupt (Item : in out Cutter);

   --  Tell the parameter sets of H.264 pictures ahead of the data, so that the slices of pictures that come before a
   --  key picture can be read, or the headers of a VC-1 sequence, which need not be repeated, or the StreamMuxConfig of
   --  LATM elements that do not bring it. Nothing for other forms.
   --  @param Item The cutter, just started.
   --  @param Setup The parameter sets or headers behind start codes, or the StreamMuxConfig.
   --  @param Status Ok or Out_Of_Memory.
   procedure Prepare (Item : in out Cutter; Setup : Videolib.Tracks.Byte_Vectors.Vector; Status : out Status_Code);

   --  Take the next unit.
   --  @param Item The cutter.
   --  @param Final Whether no more bytes come.
   --  @param Result The unit, when Found.
   --  @param Found Whether one was complete.
   --  @param Status Ok, Over_Limit or Out_Of_Memory.
   procedure Take
     (Item : in out Cutter; Final : Boolean; Result : out Unit; Found : out Boolean; Status : out Status_Code);

   --  Whether bytes were dropped because they fit no unit, since the last call.
   --  @param Item The cutter.
   --  @param Dropped Whether some were.
   procedure Take_Damage (Item : in out Cutter; Dropped : out Boolean);

   --  Drop everything and give the memory back.
   --  @param Item The cutter.
   procedure Clear (Item : in out Cutter);

private

   --  Places count bytes from the start of the stream.
   subtype Place is Natural_64;

   type Marker is record
      At_Place : Place := 0;
      PTS      : Videolib.Timestamps.Timestamp;
      DTS      : Videolib.Timestamps.Timestamp;
      Offset   : Byte_Count := 0;
      Used     : Boolean := False;
   end record;

   package Marker_Vectors is new Ada.Containers.Vectors (Positive, Marker);
   package Unit_Vectors is new Ada.Containers.Vectors (Positive, Unit);

   type Picture_Kind is (No_Picture, I_Picture, P_Picture, B_Picture);

   --  The picture under way.
   --  @field Started Whether its unit began.
   --  @field First Where its unit begins.
   --  @field Header_Seen Whether its header came, at Commence.
   --  @field Data_Seen Whether slices came.
   --  @field Field Whether it is a single field (1 top, 2 bottom) so far; 3 for a frame.
   --  @field Reference temporal_reference.
   --  @field Fields How many fields long it is shown.
   --  @field Sets Whether parameter sets or a recovery point came with it.
   --  @field Described Whether a sequence parameter set came with it.
   --  @field Prefix Where a prefix unit for the next slice lies, plus one.
   --  @field Layer For AVC_Views: the view or layer that comes first.
   --  @field Based For H.264: whether slices of the base layer or view came.
   --  @field Rank For scalable video: the layer that came last.
   --  @field Upper Its last slice.
   --  @field Joined For H.264: whether the second field of the frame came as well.
   --  @field Next_Sets Whether Sets holds for the picture after it, should that begin at Prefix.
   type Picture_State is record
      Started     : Boolean := False;
      First       : Place := 0;
      Header_Seen : Boolean := False;
      Commence    : Place := 0;
      Data_Seen   : Boolean := False;
      Kind        : Picture_Kind := No_Picture;
      Field       : Natural range 0 .. 3 := 3;
      Reference   : Natural := 0;
      Fields      : Positive := 2;
      Sets        : Boolean := False;
      Described   : Boolean := False;
      Key         : Boolean := False;
      Prefix      : Place := 0;
      Next_Sets   : Boolean := False;
      Layer       : Interfaces.Unsigned_32 := 0;
      Opening     : AVC_Pictures.Slice_Start;   --  the first slice of the unit
      Slice       : AVC_Pictures.Slice_Start;   --  the last one
      Based       : Boolean := False;
      Rank        : Natural := 0;
      Upper       : AVC_Pictures.Slice_Start;
      Second      : Boolean := False;
      Joined      : Boolean := False;
   end record;

   type Set_Access is access AVC_Pictures.Set_Store;

   type Cutter is limited record
      Form      : Stream_Form := Whole_Packets;
      Account   : Memory_Budget.Account;
      Max_Unit  : Byte_Count := 0;
      Counted   : Boolean := False;
      Quiet     : Boolean := False;
      Shape     : Stream_Shape;

      Store     : Buffers.Shared_Buffer;
      Base      : Place := 0;         --  the place of the first byte of Store
      Head      : Place := 0;         --  the first byte still needed
      Fill      : Place := 0;         --  the place after the last byte
      Marks     : Marker_Vectors.Vector;
      Ends      : Place := 0;         --  the end of the last complete PES packet
      Ready     : Unit_Vectors.Vector;
      Broken    : Boolean := False;   --  the next unit follows a loss
      Wait_Key  : Boolean := True;
      Damaged   : Boolean := False;

      --  Start codes: the one whose segment is read, and how far the next one was looked for.
      Has_Code  : Boolean := False;
      Code_At   : Place := 0;
      Search    : Place := 0;
      Picture   : Picture_State;
      Pending   : Boolean := False;   --  a picture header came that may be of the second field
      Pend_At   : Place := 0;
      Before    : AVC_Pictures.Slice_Start;   --  a slice of the picture before
      Paired    : Boolean := False;           --  that picture was itself a second field
      Has_Views : Boolean := False;           --  the stream has several views or layers
      Sequence  : Codecs.MPEG2_Headers.Sequence;
      Windows   : Codecs.VC1_Headers.Sequence;
      Plain     : Buffers.Shared_Buffer;      --  a header of VC-1 without what keeps start codes apart
      Setup_At  : Place := 0;
      In_Setup  : Boolean := False;
      Sets      : Set_Access;

      --  Times in thousandths of 1/90000 s.
      Clock_Known : Boolean := False;
      Clock       : Tick := 0;        --  when the pictures shown so far end
      Anchor      : Boolean := False; --  a reference picture that is shown after the B pictures
      Anchor_Held : Boolean := False; --  its time is not known yet: it is Ready (Held_At)
      Held_At     : Natural := 0;
      Anchor_PTS  : Videolib.Timestamps.Timestamp;
      Anchor_Lasts : Tick := 0;
      Anchor_Reference : Natural := 0;
      Frame_Lasts : Tick := 0;        --  of an H.264 frame
      Timed       : Videolib.Timestamps.Timestamp;        --  the last time given to a VC-1 picture of an unknown rate
      Since_Timed : Tick := 0;        --  and how many came after it
      Order_Known : Boolean := False;   --  Order_Last is shown at Order_Time
      Order_Last  : Natural := 0;
      Order_Time  : Tick := 0;
      Order_Step  : Tick := 0;          --  the time that the order counts in
      Shown_Known : Boolean := False;
      Shown_End   : Tick := 0;          --  when the last picture so far ends
      Count       : Natural_64 := 0;  --  H.264 frames since Count_From
      Count_From  : Tick := 0;

      --  Sound.
      Locked      : Boolean := False;
      Time_Known  : Boolean := False;
      Time_From   : Tick := 0;
      Samples     : Natural_64 := 0;
      Keep_Header : Boolean := False;
      Lone_Rate   : Natural := 0;       --  the clock and length of frames that do not all tell them, once told
      Lone_Length : Natural := 0;
      Streams     : Natural := 0;       --  the substreams of MLP and TrueHD, once told
      Mux         : LATM.Mux_Config;
      PCM         : PCM_Shape;
   end record;

end Videolib.Internal.MPEG_Units;
