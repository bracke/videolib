with Videolib_Fixtures.MP4;

--  @summary
--  The MP4 and QuickTime files of the fixture catalogue.
--  @description
--  Each is written by Videolib_Fixtures.MP4 from the box syntax of ISO/IEC 14496-12 and the QuickTime File
--  Format; the expected packets come with the file.
package Videolib_Fixtures.MP4_Set is

   --  QuickTime 'raw ' 24-bit RGB 5x3 (rows padded to even length), four frames, movie box after the media.
   --  @return The fixture.
   function MOV_Raw_RGB return MP4.Fixture;

   --  MP4 JPEG 32x16 with PCM sound: an empty and a media edit, signed composition offsets, 64-bit chunk
   --  offsets, compact sample sizes for the sound, two chunks per round, a rotation matrix and pasp.
   --  @return The fixture.
   function MP4_MJPEG_Audio return MP4.Fixture;

   --  MP4 'vp08' with vpcC, the Plain VP8 sequence at 48x32, movie box first.
   --  @return The fixture.
   function MP4_VP8_Plain return MP4.Fixture;

end Videolib_Fixtures.MP4_Set;
