with Videolib.Internal.Byte_Lists;
with Videolib.Internal.Codecs.VP9.Coding_Work;

--  @summary
--  Writing VP9 frames whose blocks are chosen (sections 6 and 9), and the state that a decoder has after them.
private package Videolib.Internal.Codecs.VP9.Coding_Writer is

   --  Take the probabilities that a frame with W.Model.Header starts with, and what they cost. The first time for a
   --  key frame the state of the decoder begins anew.
   procedure Start (W : in out Coding_Work.Work_Frame);

   --  Write the frame. The header must be complete but for its size.
   --  @param To Gets the bytes of the frame after those that it has.
   procedure Write
     (W    : aliased in out Coding_Work.Work_Frame;
      Pool : Worker_Pools.Pool_Access;
      To   : in out Byte_Lists.Byte_List);

   --  The frame that was written last counts: adapt the probabilities, and keep its vectors for the next.
   procedure Finish (W : in out Coding_Work.Work_Frame);

   --  A frame that shows a slot.
   procedure Write_Existing (Slot : Slot_Index; To : in out Byte_Lists.Byte_List);

end Videolib.Internal.Codecs.VP9.Coding_Writer;
