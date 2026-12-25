package body Videolib.Internal.Frame_Bridge is

   procedure Update (Item : in out Videolib.Frames.Frame; Info : Videolib.Frames.Frame_Info) is
   begin
      Update_Hook.all (Item, Info);
   end Update;

end Videolib.Internal.Frame_Bridge;
