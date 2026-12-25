with Videolib.Frames;
with Videolib.Internal.Buffers;

--  @summary
--  Construction of public frames by codec implementations.
--  @description
--  Videolib.Frames keeps its representation private. Its body installs these hooks at elaboration so
--  that decoders can publish a frame from storage they filled, and read the storage of reference frames
--  without copying. Storage handed to Make must not be written afterwards.
package Videolib.Internal.Frame_Bridge is

   type Make_Function is access function
     (Info : Videolib.Frames.Frame_Info; Storage : Buffers.Shared_Buffer) return Videolib.Frames.Frame;

   type Storage_Function is access function (Item : Videolib.Frames.Frame) return Buffers.Shared_Buffer;

   type Update_Procedure is access procedure
     (Item : in out Videolib.Frames.Frame; Info : Videolib.Frames.Frame_Info);

   Make_Hook    : Make_Function := null;
   Storage_Hook : Storage_Function := null;
   Update_Hook  : Update_Procedure := null;

   --  A frame over Storage, which must hold Info.Layout.Total_Bytes bytes laid out as Info.Layout says.
   function Make (Info : Videolib.Frames.Frame_Info; Storage : Buffers.Shared_Buffer) return Videolib.Frames.Frame
   is (Make_Hook.all (Info, Storage));

   --  The storage of a frame (shared).
   function Storage (Item : Videolib.Frames.Frame) return Buffers.Shared_Buffer is (Storage_Hook.all (Item));

   --  Replace the information of one handle (timestamps, generation): the samples stay shared.
   procedure Update (Item : in out Videolib.Frames.Frame; Info : Videolib.Frames.Frame_Info);

end Videolib.Internal.Frame_Bridge;
