package body Videolib.Internal.Containers.Feeds is

   overriding procedure Open
     (D : in out Feed_Demuxer; Env : in out Environment; Info : out Videolib.Metadata.Media_Info;
      Status : out Status_Code) is
   begin
      D.Feed.Describe (Info, Status);
      if Status /= Ok then
         return;
      elsif Natural (Info.Tracks.Length) > Env.Bounds.Max_Tracks then
         Status := Over_Limit;
         return;
      end if;
      for K in 1 .. Info.Tracks.Last_Index loop
         if Info.Tracks.Element (K).Id = No_Track
           or else (for some J in 1 .. K - 1 => Info.Tracks.Element (J).Id = Info.Tracks.Element (K).Id)
         then
            Status := Malformed;
            return;
         end if;
      end loop;
      for T of Info.Tracks loop
         --  Unsupported_Codec is what a feed leaves there; the reader then looks at the codecs of pictures.
         if T.Support = Unsupported_Codec
           and then T.Codec not in Unknown_Codec | Other_Video | Other_Audio | Other_Subtitle
         then
            T.Support := Ok;
         end if;
      end loop;
      D.Tracks := Info;
   end Open;

   overriding procedure Next_Packet
     (D : in out Feed_Demuxer; Env : in out Environment; Item : out Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      Id : Track_Id;
   begin
      Status := Ok;
      Work_Budget.Charge (Env.Work, 1, Status);
      if Status /= Ok then
         Item := Videolib.Packets.Null_Packet;
         return;
      end if;
      D.Feed.Next_Packet (Item, Status);
      if Status /= Ok then
         Videolib.Packets.Release (Item);
         return;
      elsif Videolib.Packets.Is_Null (Item) then
         Status := Malformed;
         return;
      elsif Videolib.Packets.Size (Item) > Env.Bounds.Max_Packet_Bytes then
         Videolib.Packets.Release (Item);
         Status := Over_Limit;
         return;
      end if;
      Id := Videolib.Packets.Info (Item).Track;
      if not (for some T of D.Tracks.Tracks => T.Id = Id) then
         Videolib.Packets.Release (Item);
         Status := Malformed;
      end if;
   end Next_Packet;

   overriding procedure Seek
     (D : in out Feed_Demuxer; Env : in out Environment; Track : Track_Id; Target : Tick; Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp; Status : out Status_Code) is
   begin
      Landed := Videolib.Timestamps.Unknown;
      Status := Ok;
      Work_Budget.Charge (Env.Work, 1, Status);
      if Status = Ok then
         D.Feed.Seek
           (Track, Target,
            (if Choice = At_Or_Before then Videolib.Feeds.At_Or_Before else Videolib.Feeds.At_Or_After), Landed,
            Status);
      end if;
   end Seek;

   overriding procedure Close (D : in out Feed_Demuxer) is
   begin
      D.Feed := null;
   end Close;

end Videolib.Internal.Containers.Feeds;
