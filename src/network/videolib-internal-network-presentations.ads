with Ada.Containers.Vectors;
with Ada.Real_Time;
with Ada.Strings.Unbounded;
with Videolib.Limits;
with Videolib.Internal.Network.Downloads;
with Videolib.Internal.Network.Manifests;
with Videolib.Internal.Network.Playlists;

package Videolib.Internal.Network.Presentations is

   --  @summary
   --  HLS and DASH presentations as one kind of thing: lanes of segments in several codings.
   --  @description
   --  A presentation has a lane of pictures, whose segments may hold sound as well, and perhaps one of sound only.
   --  Each lane has choices of the same content. A place names a segment of a choice; Get finds it, and reads the
   --  playlist or manifest again when that is due. All times are nanoseconds on one timeline whose 0 is the start of a
   --  recorded presentation, or of what a live one offered when it was opened. Used by one task at a time.

   use Ada.Strings.Unbounded;

   type Lane_Kind is (Pictures, Sound);

   --  A coding of a lane's content. Sound_Group ties HLS variants and renditions.
   type Choice is record
      Bandwidth   : Videolib.Natural_64 := 0;
      Width       : Natural := 0;
      Height      : Natural := 0;
      Codecs      : Unbounded_String;
      Language    : Unbounded_String;
      Name        : Unbounded_String;
      Address     : Unbounded_String;
      Sound_Group : Unbounded_String;
      Id          : Unbounded_String;
   end record;
   package Choice_Vectors is new Ada.Containers.Vectors (Positive, Choice);

   --  A segment's place: for HLS its media sequence number, for DASH its period's start and position in it.
   type Place is record
      Part  : Videolib.Tick := 0;
      Index : Videolib.Natural_64 := 0;
   end record;

   --  A segment to fetch. Group is the same for segments with one clock. When Has_Shift, a time in the segment minus
   --  Shift is the time on the timeline. Sound at or behind Until, and pictures decoded there, are not wanted.
   type Slot is record
      Media         : Playlists.Resource;
      Setup         : Playlists.Resource;
      Parent        : Unbounded_String;
      Start         : Videolib.Tick := 0;
      Length        : Videolib.Tick := 0;
      Group         : Videolib.Natural_64 := 0;
      Has_Shift     : Boolean := False;
      Shift         : Videolib.Tick := 0;
      Until_Time    : Videolib.Tick := Videolib.Tick'Last;
      Encrypted     : Boolean := False;
      Key           : Unbounded_String;
      Vector        : Playlists.Vector_16 := [others => 0];
      Setup_Hidden  : Boolean := False;
      Setup_Key     : Unbounded_String;
      Setup_Vector  : Playlists.Vector_16 := [others => 0];
   end record;

   --  What Get found: the segment; that it is not there yet; that there is none any more; or that it was too old, in
   --  which case the place was moved to the oldest one left.
   type Answer is (Found, Later, Finished, Moved);

   type Presentation is limited private;

   --  Read the playlist or manifest at an address. Language is preferred for the sound.
   procedure Open
     (Item     : in out Presentation;
      Address  : String;
      Rules    : Videolib.Internal.Network.Downloads.Context;
      Language : String;
      Status   : out Videolib.Status_Code);

   --  From now on, cancelling Token ends transfers.
   procedure Set_Token (Item : in out Presentation; Token : Videolib.Limits.Cancellation_Token);

   function Is_DASH (Item : Presentation) return Boolean;
   function Is_Live (Item : Presentation) return Boolean;
   function Has_Sound_Lane (Item : Presentation) return Boolean;

   --  The codings; those of formats that videolib does not decode are left out.
   function Choices (Item : Presentation; Lane : Lane_Kind) return Choice_Vectors.Vector;

   --  The languages of the sound, in the order of the presentation, separated by commas.
   function Languages (Item : Presentation) return String;

   --  The coding of the sound that goes with one of the pictures, within a number of bits per second.
   function Sound_For
     (Item : Presentation; Picture : Positive; Budget : Videolib.Natural_64) return Positive;

   --  The length of a recorded presentation, 0 when it is not known.
   function Length (Item : Presentation) return Videolib.Tick;

   --  The time to begin at: 0, or where the author says, or a safe distance before the present.
   procedure Get_Start (Item : in out Presentation; Choice : Positive; Time : out Videolib.Tick);

   --  The place of the segment that covers a time, or the nearest.
   procedure Locate
     (Item   : in out Presentation;
      Lane   : Lane_Kind;
      Choice : Positive;
      Time   : Videolib.Tick;
      Where  : out Place;
      Status : out Videolib.Status_Code);

   --  Find a segment. Where moves on over the end of a period.
   procedure Get
     (Item   : in out Presentation;
      Lane   : Lane_Kind;
      Choice : Positive;
      Where  : in out Place;
      Result : out Slot;
      State  : out Answer;
      Status : out Videolib.Status_Code);

private

   --  A media playlist that was read. Shift is added to its times.
   type Loaded_List is record
      Address    : Unbounded_String;
      Final      : Unbounded_String;
      List       : Playlists.Playlist;
      Shift      : Videolib.Tick := 0;
      Due        : Ada.Real_Time.Time := Ada.Real_Time.Time_First;
      Changed_At : Ada.Real_Time.Time := Ada.Real_Time.Time_First;
      Failures   : Natural := 0;
      Used       : Natural := 0;
   end record;
   package Loaded_Vectors is new Ada.Containers.Vectors (Positive, Loaded_List);

   --  A DASH representation in one file, with the segments that its index names.
   type Divided_File is record
      Period : Videolib.Tick := 0;
      Lane   : Lane_Kind := Pictures;
      Id     : Unbounded_String;
      Item   : Manifests.Representation;
   end record;
   package Divided_Vectors is new Ada.Containers.Vectors (Positive, Divided_File);

   type Lane_Choices is array (Lane_Kind) of Choice_Vectors.Vector;

   type Presentation is limited record
      Rules     : Videolib.Internal.Network.Downloads.Context;
      Address   : Unbounded_String;
      Language  : Unbounded_String;
      Manifold  : Boolean := False;             --  a DASH manifest
      Lanes     : Lane_Choices;
      Tongues   : Unbounded_String;
      --  HLS
      Lists     : Loaded_Vectors.Vector;
      Uses      : Natural := 0;
      --  DASH
      Doc       : Manifests.Manifest;
      Base      : Videolib.Tick := 0;           --  the presentation time that counts as 0
      Clock     : Videolib.Tick := 0;           --  the server's time minus this machine's
      Due       : Ada.Real_Time.Time := Ada.Real_Time.Time_First;
      Failures  : Natural := 0;
      Divided   : Divided_Vectors.Vector;
   end record;

end Videolib.Internal.Network.Presentations;
