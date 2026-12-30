--  @summary
--  Recognises MPEG transport and program streams and files of bare pictures by their first bytes.
package Videolib.Internal.MPEG_Layouts is

   --  @enum Transport Transport packets (Rec. ITU-T H.222.0 section 2.4).
   --  @enum Packs Program stream packs (section 2.5).
   --  @enum AVC_Pictures An H.264 byte stream.
   --  @enum MPEG_Pictures An MPEG-1 or MPEG-2 video sequence.
   --  @enum VC1_Pictures A VC-1 stream of the advanced profile.
   type Layout_Kind is (Transport, Packs, AVC_Pictures, MPEG_Pictures, VC1_Pictures);
   subtype Picture_Layout is Layout_Kind range AVC_Pictures .. VC1_Pictures;

   --  How packets lie in the file.
   --  @field Kind The layout.
   --  @field Stride From one transport packet to the next.
   --  @field Lead Bytes before a transport packet.
   --  @field First The offset of the first packet.
   type File_Layout is record
      Kind   : Layout_Kind := Transport;
      Stride : Positive := 188;
      Lead   : Natural := 0;
      First  : Byte_Count := 0;
   end record;

   --  @enum Found The layout is known.
   --  @enum Perhaps More bytes may tell.
   --  @enum Absent It is something else.
   type Verdict is (Found, Perhaps, Absent);

   --  Look at the beginning of a file.
   --  @param Head Its first bytes; 4096 are enough.
   --  @param Layout The layout, when Found.
   --  @param Answer Whether it is one of these.
   procedure Find (Head : Byte_Array; Layout : out File_Layout; Answer : out Verdict);

end Videolib.Internal.MPEG_Layouts;
