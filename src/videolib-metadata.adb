package body Videolib.Metadata is

   function Find_Track (Info : Media_Info; Track : Track_Id; Found : out Boolean)
      return Videolib.Tracks.Track_Info is
   begin
      for T of Info.Tracks loop
         if T.Id = Track then
            Found := True;
            return T;
         end if;
      end loop;
      Found := False;
      return (others => <>);
   end Find_Track;

end Videolib.Metadata;
