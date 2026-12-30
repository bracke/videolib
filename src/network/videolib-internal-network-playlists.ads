with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

package Videolib.Internal.Network.Playlists is

   --  @summary
   --  The playlists of HTTP Live Streaming (RFC 8216).
   --  @description
   --  Parse reads a playlist from memory: a master playlist, which lists variants of a presentation and other
   --  renditions of its sound, pictures and subtitles, or a media playlist, which lists segments. References are
   --  resolved to addresses. Unknown tags and attributes are ignored, and whatever the standard has clients refuse is
   --  Malformed. All counts are bounded.

   use Ada.Strings.Unbounded;

   --  A resource or a part of it.
   --  @field Address Its address; empty for none.
   --  @field First The first byte.
   --  @field Count How many bytes; 0 for all that follow.
   type Resource is record
      Address : Unbounded_String;
      First   : Videolib.Byte_Count := 0;
      Count   : Videolib.Byte_Count := 0;
   end record;

   --  How a segment is encrypted.
   --  @enum Clear Not at all.
   --  @enum Whole_Segment AES-128 in CBC mode over the whole segment, with a key that anyone who may read the
   --  presentation can fetch.
   --  @enum Not_Supported Another method, or a key in a format of a protection system.
   type Encryption_Kind is (Clear, Whole_Segment, Not_Supported);

   --  An initialisation vector.
   subtype Vector_16 is Videolib.Byte_Array (1 .. 16);

   --  A segment.
   --  @field Media Where it is.
   --  @field Initialisation The section that a reader needs before it; no address for none.
   --  @field Sequence Its media sequence number.
   --  @field Discontinuity Its discontinuity sequence number.
   --  @field Duration Nanoseconds.
   --  @field Start Nanoseconds from the start of the first segment in the playlist.
   --  @field Date_Known Whether Date was given, or follows from another segment's.
   --  @field Date Nanoseconds since 1970 of its first sample.
   --  @field Encryption How it is encrypted.
   --  @field Key The address of the key.
   --  @field Vector_Given Whether Vector was given; else it is made of the sequence number.
   --  @field Vector The initialisation vector.
   --  @field Map_Encrypted Whether the initialisation section is encrypted; the segments may have another key.
   --  @field Map_Vector The initialisation vector of the initialisation section.
   --  @field Map_Key The address of its key.
   type Segment is record
      Media          : Resource;
      Initialisation : Resource;
      Sequence       : Videolib.Natural_64 := 0;
      Discontinuity  : Videolib.Natural_64 := 0;
      Duration       : Videolib.Tick := 0;
      Start          : Videolib.Tick := 0;
      Date_Known     : Boolean := False;
      Date           : Videolib.Tick := 0;
      Encryption     : Encryption_Kind := Clear;
      Key            : Unbounded_String;
      Vector_Given   : Boolean := False;
      Vector         : Vector_16 := [others => 0];
      Map_Encrypted  : Boolean := False;
      Map_Vector     : Vector_16 := [others => 0];
      Map_Key        : Unbounded_String;
   end record;

   --  Segments in order.
   package Segment_Vectors is new Ada.Containers.Vectors (Positive, Segment);

   --  What a rendition is.
   --  @enum Audio Sound.
   --  @enum Video Pictures, such as another angle.
   --  @enum Subtitles Subtitles in segments of their own.
   --  @enum Closed_Captions Captions inside the video.
   type Rendition_Kind is (Audio, Video, Subtitles, Closed_Captions);

   --  A rendition of the same content.
   --  @field Kind What it is.
   --  @field Group The group it belongs to.
   --  @field Name Its name for people.
   --  @field Language Its language tag; may be empty.
   --  @field Address Its media playlist; empty when it is inside the variants.
   --  @field Default Whether it is played unless the user chooses.
   --  @field Automatic Whether it may be chosen by the user's language.
   --  @field Forced Whether these subtitles are needed by everyone.
   --  @field Channels The number of channels; 0 when not given.
   type Rendition is record
      Kind      : Rendition_Kind := Audio;
      Group     : Unbounded_String;
      Name      : Unbounded_String;
      Language  : Unbounded_String;
      Address   : Unbounded_String;
      Default   : Boolean := False;
      Automatic : Boolean := False;
      Forced    : Boolean := False;
      Channels  : Natural := 0;
   end record;

   --  Renditions in the order of the playlist.
   package Rendition_Vectors is new Ada.Containers.Vectors (Positive, Rendition);

   --  A variant of the presentation.
   --  @field Address Its media playlist.
   --  @field Bandwidth The highest rate in bits per second.
   --  @field Average The average rate; 0 when not given.
   --  @field Codecs The formats in it, as RFC 6381 names them; may be empty.
   --  @field Width The width in pixels; 0 when not given.
   --  @field Height The height in pixels; 0 when not given.
   --  @field Frame_Rate Thousandths of pictures per second; 0 when not given.
   --  @field Audio_Group The group of its sound; may be empty.
   --  @field Video_Group The group of its pictures; may be empty.
   --  @field Subtitle_Group The group of its subtitles; may be empty.
   type Variant is record
      Address        : Unbounded_String;
      Bandwidth      : Videolib.Natural_64 := 0;
      Average        : Videolib.Natural_64 := 0;
      Codecs         : Unbounded_String;
      Width          : Natural := 0;
      Height         : Natural := 0;
      Frame_Rate     : Natural := 0;
      Audio_Group    : Unbounded_String;
      Video_Group    : Unbounded_String;
      Subtitle_Group : Unbounded_String;
   end record;

   --  Variants in the order of the playlist, the author's first choice first.
   package Variant_Vectors is new Ada.Containers.Vectors (Positive, Variant);

   --  A playlist.
   --  @field Is_Master Whether it lists variants rather than segments.
   --  @field Version The protocol version it states; 1 without one.
   --  @field Independent Whether every segment can be decoded without the others.
   --  @field Variants The variants of a master playlist.
   --  @field Renditions Its renditions.
   --  @field Target Nanoseconds that no segment is longer than.
   --  @field Ended Whether no segment will be added.
   --  @field Fixed Whether the playlist never changes (type VOD).
   --  @field Growing Whether segments are only added, never removed (type EVENT).
   --  @field Pictures_Only Whether every segment is one intra picture.
   --  @field Segments The segments.
   --  @field Length Nanoseconds of all segments together.
   --  @field Start_Given Whether the author names a place to start.
   --  @field Start_At Nanoseconds from the start of the playlist, or, when negative, from its end.
   --  @field Start_Exact Whether pictures before it are not to be shown.
   type Playlist is record
      Is_Master     : Boolean := False;
      Version       : Positive := 1;
      Independent   : Boolean := False;
      Variants      : Variant_Vectors.Vector;
      Renditions    : Rendition_Vectors.Vector;
      Target        : Videolib.Tick := 0;
      Ended         : Boolean := False;
      Fixed         : Boolean := False;
      Growing       : Boolean := False;
      Pictures_Only : Boolean := False;
      Segments      : Segment_Vectors.Vector;
      Length        : Videolib.Tick := 0;
      Start_Given   : Boolean := False;
      Start_At      : Videolib.Tick := 0;
      Start_Exact   : Boolean := False;
   end record;

   --  The most segments, variants and renditions that a playlist may have.
   Max_Segments   : constant := 100_000;
   Max_Variants   : constant := 256;
   Max_Renditions : constant := 1_024;

   --  Read a playlist.
   --  @param Text Its bytes.
   --  @param Address Its address after redirects.
   --  @param Item The playlist when Status is Ok.
   --  @param Status Ok; Unknown_Format when it is no playlist; Malformed; Over_Limit; or Unsupported_Feature for a
   --  protocol version above 13.
   procedure Parse
     (Text    : String;
      Address : String;
      Item    : out Playlist;
      Status  : out Videolib.Status_Code);

   --  The initialisation vector of a segment without one of its own.
   --  @param Sequence Its media sequence number.
   --  @return The number in sixteen bytes, the highest first.
   function Vector_Of (Sequence : Videolib.Natural_64) return Vector_16;

end Videolib.Internal.Network.Playlists;
