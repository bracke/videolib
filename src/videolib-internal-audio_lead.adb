package body Videolib.Internal.Audio_Lead is

   procedure Take (Item : in out Lead; Size : Natural_64) is
      --  At least 1, so that the walk ends.
      Data : constant Natural_64 :=
        (if Size > Natural_64 (Item.Overhead) then Size - Natural_64 (Item.Overhead) else 1);
   begin
      if Item.Packets > 0 then
         Item.Packets := Item.Packets - 1;
      else
         Item.Bytes := (if Data >= Natural_64 (Item.Bytes) then 0 else Item.Bytes - Natural (Data));
      end if;
   end Take;

end Videolib.Internal.Audio_Lead;
