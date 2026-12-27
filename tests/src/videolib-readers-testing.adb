package body Videolib.Readers.Testing is

   procedure Accept_Any_Tracks (Item : in out Reader) is
   begin
      Item.Any_Tracks := True;
   end Accept_Any_Tracks;

end Videolib.Readers.Testing;
