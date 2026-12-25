with Ada.Containers.Vectors;

--  @summary
--  Fragmented ISO BMFF fixtures: a movie with a movie extends box followed by movie fragments.
--  @description
--  The movie (its tracks and any sample-table samples) is built by Videolib_Fixtures.MP4.Build and given a
--  movie extends box with one trex per track. Each movie fragment is followed by one media data box holding the
--  data of its track fragments in order. Offsets follow the chosen base data offset rule, and the expected
--  packets (in file order) carry the times the fragments describe.
package Videolib_Fixtures.MP4.Fragments is

   --  How a track fragment's base data offset is given.
   --  @enum Base_Explicit tfhd carries base-data-offset: the start of the track fragment's data.
   --  @enum Base_Moof default-base-is-moof: the movie fragment box.
   --  @enum Base_Implicit Neither flag: the movie fragment box for the first track fragment, the end of the
   --  previous track fragment's data for the others.
   type Base_Mode is (Base_Explicit, Base_Moof, Base_Implicit);

   --  A track run.
   --  @field Samples The samples; with a field absent, the sample's value must equal the inherited default.
   --  @field Durations Whether the run carries sample durations.
   --  @field Sizes Whether the run carries sample sizes.
   --  @field Flags Whether the run carries sample flags.
   --  @field Compositions Whether the run carries composition offsets.
   --  @field First_Flags Whether the run carries first-sample-flags (the first sample's sync state).
   --  @field Data_Offset Whether the run carries data_offset; without it the data must continue the previous run
   --  (or start at the base for the first run).
   --  @field Version The run's version: 1 for signed composition offsets.
   type Run_Spec is record
      Samples      : Sample_Vectors.Vector;
      Durations    : Boolean := True;
      Sizes        : Boolean := True;
      Flags        : Boolean := True;
      Compositions : Boolean := False;
      First_Flags  : Boolean := False;
      Data_Offset  : Boolean := True;
      Version      : Natural := 0;
   end record;

   package Run_Vectors is new Ada.Containers.Vectors (Positive, Run_Spec);

   --  A track fragment.
   --  @field Track The track number (tkhd track_ID).
   --  @field Base The base data offset rule.
   --  @field Decode_Time Whether a tfdt is written.
   --  @field Decode_Version The tfdt version.
   --  @field Decode_Gap Added to the tfdt time beyond the track's previous decode end.
   --  @field Description The tfhd sample-description-index; 0 writes none.
   --  @field Has_Duration Whether tfhd carries default-sample-duration.
   --  @field Duration The tfhd default duration.
   --  @field Has_Size Whether tfhd carries default-sample-size.
   --  @field Size The tfhd default size.
   --  @field Has_Flags Whether tfhd carries default-sample-flags.
   --  @field Sync The sync state of the tfhd default flags.
   --  @field Empty Whether tfhd sets duration-is-empty.
   --  @field Extra Boxes appended to the track fragment (sample groups, encryption boxes).
   --  @field Runs The runs.
   type Traf_Spec is record
      Track          : Positive := 1;
      Base           : Base_Mode := Base_Moof;
      Decode_Time    : Boolean := True;
      Decode_Version : Natural := 0;
      Decode_Gap     : Natural := 0;
      Description    : Natural := 0;
      Has_Duration   : Boolean := False;
      Duration       : Natural := 0;
      Has_Size       : Boolean := False;
      Size           : Natural := 0;
      Has_Flags      : Boolean := False;
      Sync           : Boolean := True;
      Empty          : Boolean := False;
      Extra          : Builder;
      Runs           : Run_Vectors.Vector;
   end record;

   package Traf_Vectors is new Ada.Containers.Vectors (Positive, Traf_Spec);

   --  A movie fragment.
   --  @field Trafs Its track fragments.
   --  @field Without_Header Whether the movie fragment header (mfhd) is left out.
   type Moof_Spec is record
      Trafs          : Traf_Vectors.Vector;
      Without_Header : Boolean := False;
   end record;

   package Moof_Vectors is new Ada.Containers.Vectors (Positive, Moof_Spec);

   --  The defaults of one track (trex).
   --  @field Track The track number.
   --  @field Description The default sample description index.
   --  @field Duration The default sample duration.
   --  @field Size The default sample size.
   --  @field Sync The sync state of the default sample flags.
   type Trex_Spec is record
      Track       : Positive := 1;
      Description : Positive := 1;
      Duration    : Natural := 0;
      Size        : Natural := 0;
      Sync        : Boolean := True;
   end record;

   package Trex_Vectors is new Ada.Containers.Vectors (Positive, Trex_Spec);

   --  A fragmented file.
   --  @field Movie The movie; its sample-table samples need Moov_First False, which keeps their offsets.
   --  @field Trexes The track defaults.
   --  @field Fragments The movie fragments.
   --  @field Segment_Index Whether a sidx for the first track precedes the first movie fragment, one reference
   --  per fragment.
   --  @field Index_Error Added to the segment index's earliest presentation time.
   type Fragmented_Spec is record
      Movie         : Movie_Spec;
      Trexes        : Trex_Vectors.Vector;
      Fragments     : Moof_Vectors.Vector;
      Segment_Index : Boolean := False;
      Index_Error   : Natural := 0;
   end record;

   --  Build a fragmented file and its expected packets, in file order.
   --  @param Spec The file.
   --  @return The file and its packets.
   function Build (Spec : Fragmented_Spec) return Fixture;

   --  A representative fragmented file, a fuzzing seed: a video and an audio track, a segment index, three
   --  movie fragments with explicit, movie-fragment and implicit bases, continuing runs, tfhd and trex defaults
   --  and signed composition offsets.
   --  @return The file and its packets.
   function Example return Fixture;

   --  The sample flags for a sync or non-sync sample.
   --  @param Sync Whether the sample is a sync sample.
   --  @return The flags word.
   function Sample_Flags (Sync : Boolean) return Interfaces.Unsigned_32;

end Videolib_Fixtures.MP4.Fragments;
