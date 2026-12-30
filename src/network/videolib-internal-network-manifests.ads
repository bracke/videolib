with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with Videolib.Internal.Network.Playlists;

package Videolib.Internal.Network.Manifests is

   --  @summary
   --  The manifests of MPEG-DASH (media presentation descriptions).
   --  @description
   --  Parse reads a manifest from memory into periods, sets of interchangeable representations, and the way in which
   --  each representation's segments are addressed: one file with an index, a list, or a template with numbers or
   --  times. Values given further out apply further in, and references are resolved to addresses. Sets and
   --  representations that carry an essential property not known here are left out, as the standard asks. Remote
   --  elements are Unsupported_Feature. All counts are bounded.

   use Ada.Strings.Unbounded;

   --  How segments are addressed.
   --  @enum Single One file, divided by an index of its own when it has one.
   --  @enum Listed Each segment by its address.
   --  @enum Numbered By a template and segments of the same nominal length.
   --  @enum Timed By a template or a list, with the start and length of every segment.
   type Addressing_Kind is (Single, Listed, Numbered, Timed);

   --  Segments of the same length that follow each other.
   --  @field Position The position of the first in the representation, from 0.
   --  @field Time Its start in units of the representation's scale.
   --  @field Length The length of each in the same units.
   --  @field Count How many; 0 for as many as the period, or the present moment, has room for.
   type Run is record
      Position : Videolib.Natural_64 := 0;
      Time     : Videolib.Natural_64 := 0;
      Length   : Videolib.Natural_64 := 1;
      Count    : Videolib.Natural_64 := 1;
   end record;

   --  Runs in order.
   package Run_Vectors is new Ada.Containers.Vectors (Positive, Run);

   --  Resources in order.
   package Resource_Vectors is new Ada.Containers.Vectors (Positive, Playlists.Resource, Playlists."=");

   --  One coding of a set's content.
   --  @field Id Its identifier.
   --  @field Bandwidth Bits per second.
   --  @field Width The width in pixels; 0 when not given.
   --  @field Height The height in pixels; 0 when not given.
   --  @field Channels The number of channels; 0 when not given in a scheme known here.
   --  @field Codecs The formats in it, as RFC 6381 names them; may be empty.
   --  @field Media_Type The type of its files, such as video/mp4.
   --  @field Is_Protected Whether a protection system encrypts it.
   --  @field Addressing How its segments are addressed.
   --  @field Base What references in it are relative to; the file itself for Single.
   --  @field Initialisation The section that a reader needs first; no address for none.
   --  @field Index Where the index of a single file is; Count is 0 when that is not known.
   --  @field Scale Units per second of Offset, Length and the runs.
   --  @field Offset The time in the segments that is the start of the period.
   --  @field Length The nominal length of numbered or listed segments; 0 when not given.
   --  @field First_Number The number of the first segment.
   --  @field Last_Number The number of the last one, when Has_Last.
   --  @field Has_Last Whether Last_Number was given.
   --  @field Template The template of the segments' addresses.
   --  @field Runs The runs of Timed.
   --  @field List The segments of Listed, or of Timed without a template.
   --  @field Early Nanoseconds that segments are available before they are complete by the clock.
   type Representation is record
      Id             : Unbounded_String;
      Bandwidth      : Videolib.Natural_64 := 0;
      Width          : Natural := 0;
      Height         : Natural := 0;
      Channels       : Natural := 0;
      Codecs         : Unbounded_String;
      Media_Type     : Unbounded_String;
      Is_Protected   : Boolean := False;
      Addressing     : Addressing_Kind := Single;
      Base           : Unbounded_String;
      Initialisation : Playlists.Resource;
      Index          : Playlists.Resource;
      Scale          : Videolib.Natural_64 := 1;
      Offset         : Videolib.Natural_64 := 0;
      Length         : Videolib.Natural_64 := 0;
      First_Number   : Videolib.Natural_64 := 1;
      Last_Number    : Videolib.Natural_64 := 0;
      Has_Last       : Boolean := False;
      Template       : Unbounded_String;
      Runs           : Run_Vectors.Vector;
      List           : Resource_Vectors.Vector;
      Early          : Videolib.Tick := 0;
   end record;

   --  Representations in the order of the manifest.
   package Representation_Vectors is new Ada.Containers.Vectors (Positive, Representation);

   --  What a set holds.
   --  @enum Video Pictures, perhaps with sound.
   --  @enum Audio Sound.
   --  @enum Subtitles Text.
   --  @enum Other Something else.
   type Content_Kind is (Video, Audio, Subtitles, Other);

   --  Representations of the same content.
   --  @field Id Its identifier; empty when not given.
   --  @field Kind What it holds.
   --  @field Language Its language tag; may be empty.
   --  @field Is_Main Whether it has the role "main".
   --  @field Is_Alternative Whether it has another role, such as commentary or description.
   --  @field Is_Forced Whether its subtitles are needed by everyone.
   --  @field Representations Its representations.
   type Content_Set is record
      Id              : Unbounded_String;
      Kind            : Content_Kind := Other;
      Language        : Unbounded_String;
      Is_Main         : Boolean := False;
      Is_Alternative  : Boolean := False;
      Is_Forced       : Boolean := False;
      Representations : Representation_Vectors.Vector;
   end record;

   --  Sets in the order of the manifest.
   package Set_Vectors is new Ada.Containers.Vectors (Positive, Content_Set);

   --  A stretch of the presentation.
   --  @field Id Its identifier; empty when not given.
   --  @field Start Nanoseconds from the start of the presentation.
   --  @field Has_Length Whether its end is known.
   --  @field Length Nanoseconds.
   --  @field Sets What it holds.
   type Period is record
      Id         : Unbounded_String;
      Start      : Videolib.Tick := 0;
      Has_Length : Boolean := False;
      Length     : Videolib.Tick := 0;
      Sets       : Set_Vectors.Vector;
   end record;

   --  Periods in order.
   package Period_Vectors is new Ada.Containers.Vectors (Positive, Period);

   --  A way to learn the server's time.
   --  @field Scheme The method's identifier.
   --  @field Value Its parameter, an address or a date.
   type Clock_Source is record
      Scheme : Unbounded_String;
      Value  : Unbounded_String;
   end record;

   --  Clock sources, the preferred first.
   package Clock_Vectors is new Ada.Containers.Vectors (Positive, Clock_Source);

   --  A manifest.
   --  @field Is_Live Whether segments appear with time (type dynamic).
   --  @field Epoch Nanoseconds since 1970 at which a live presentation's time 0 is.
   --  @field Has_Length Whether the length of the whole is given.
   --  @field Length Nanoseconds.
   --  @field Updates Whether the manifest may change.
   --  @field Update_Period Nanoseconds after which it must be read again.
   --  @field Has_Depth Whether old segments disappear.
   --  @field Depth Nanoseconds that they stay.
   --  @field Has_Delay Whether the author suggests a distance from the present moment.
   --  @field Suggested_Delay Nanoseconds.
   --  @field Least_Buffer Nanoseconds to have loaded before playing at the stated bandwidth.
   --  @field Location Where to read the manifest again; empty for where it came from.
   --  @field Clocks How to learn the server's time.
   --  @field Periods The periods.
   type Manifest is record
      Is_Live         : Boolean := False;
      Epoch           : Videolib.Tick := 0;
      Has_Length      : Boolean := False;
      Length          : Videolib.Tick := 0;
      Updates         : Boolean := False;
      Update_Period   : Videolib.Tick := 0;
      Has_Depth       : Boolean := False;
      Depth           : Videolib.Tick := 0;
      Has_Delay       : Boolean := False;
      Suggested_Delay : Videolib.Tick := 0;
      Least_Buffer    : Videolib.Tick := 0;
      Location        : Unbounded_String;
      Clocks          : Clock_Vectors.Vector;
      Periods         : Period_Vectors.Vector;
   end record;

   --  The most periods, sets in a period, representations in a set, and runs or listed segments in a representation.
   Max_Periods         : constant := 1_000;
   Max_Sets            : constant := 256;
   Max_Representations : constant := 128;
   Max_Runs            : constant := 100_000;

   --  Read a manifest.
   --  @param Text Its bytes.
   --  @param Address Its address after redirects.
   --  @param Item The manifest when Status is Ok.
   --  @param Status Ok; Unknown_Format when it is no manifest; Malformed; Over_Limit; or Unsupported_Feature for
   --  remote elements, document types and other character sets than UTF-8.
   procedure Parse
     (Text    : String;
      Address : String;
      Item    : out Manifest;
      Status  : out Videolib.Status_Code);

   --  A segment.
   --  @field Media Where it is.
   --  @field Start Nanoseconds from the start of the period; may be negative.
   --  @field Length Nanoseconds.
   type Segment is record
      Media  : Playlists.Resource;
      Start  : Videolib.Tick := 0;
      Length : Videolib.Tick := 0;
   end record;

   --  Look up a segment of a representation that is not Single.
   --  @param Item The representation.
   --  @param Position Its position from 0.
   --  @param Limit Nanoseconds from the start of the period at which open runs end.
   --  @param Found Whether there is such a segment that starts before Limit.
   --  @param Result The segment.
   procedure Find
     (Item     : Representation;
      Position : Videolib.Natural_64;
      Limit    : Videolib.Tick;
      Found    : out Boolean;
      Result   : out Segment);

   --  The position of the segment that covers a time, or the nearest there is.
   --  @param Item The representation, not Single.
   --  @param Time Nanoseconds from the start of the period.
   --  @return The position; it need not exist when Time is behind the end.
   function Position_At (Item : Representation; Time : Videolib.Tick) return Videolib.Natural_64;

end Videolib.Internal.Network.Manifests;
