with Audiolib.Descriptions;

--  Which loudspeaker each channel of a sound track is for, as MP4 and QuickTime files say it.
package Videolib.Internal.Speaker_Layouts is

   --  Read the contents of a QuickTime channel layout atom ("chan"): a layout tag, a bitmap or a label for every
   --  channel, as in the "chan" chunk of Apple's Core Audio Format.
   --  @param Data The contents, behind the atom's header.
   --  @param Channels The channels of the track.
   --  @param Positions Their positions, when Known.
   --  @param Known Whether the atom describes this number of channels in a known way.
   procedure Read_QuickTime
     (Data      : Byte_Array;
      Channels  : Natural;
      Positions : out Audiolib.Descriptions.Position_Array;
      Known     : out Boolean);

   --  Read the contents of an ISO channel layout box ("chnl", ISO/IEC 14496-12 clause 12.2.4), version 0 or 1: a layout
   --  of ISO/IEC 23001-8, with channels left out or not, or a loudspeaker for every channel.
   --  @param Data The contents, behind the box's header.
   --  @param Channels The channels of the track.
   --  @param Positions Their positions, when Known.
   --  @param Known Whether the box describes this number of channels in a known way.
   procedure Read_ISO
     (Data      : Byte_Array;
      Channels  : Natural;
      Positions : out Audiolib.Descriptions.Position_Array;
      Known     : out Boolean);

end Videolib.Internal.Speaker_Layouts;
