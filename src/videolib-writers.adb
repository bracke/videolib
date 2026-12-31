with Ada.Unchecked_Deallocation;
with Videolib.Internal.Muxing.AVI;
with Videolib.Internal.Muxing.Matroska;
with Videolib.Internal.Muxing.MP4;
with Videolib.Internal.Muxing.Simple;
with Videolib.Internal.Muxing.TS;
with Videolib.Internal.Stream_Forms;
with Videolib.Timestamps;

package body Videolib.Writers is

   use type Byte_Offset;
   use type Videolib.Tracks.Track_Kind;

   package Forms renames Videolib.Internal.Stream_Forms;
   package Timing renames Videolib.Internal.Packet_Timing;

   procedure Free is new Ada.Unchecked_Deallocation (Track_Writer, Track_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Muxing.Muxer'Class, Muxer_Access);

   --  So many packets are looked at to find a frame rate that the track doesn't tell.
   Rate_Packets : constant := 12;

   --  Tracks need not have a packet for this long before the others go on without them, in nanoseconds.
   Most_Behind : constant := 10 * Muxing.Second;

   procedure Clear (Item : in out Writer) is
   begin
      for T of Item.Tracks loop
         Free (T);
      end loop;
      Item.Tracks.Clear;
      Free (Item.Muxer);
      Item.Target := null;
      Item.Started := False;
      Item.Waiting := 0;
      Item.Failed := Ok;
   end Clear;

   procedure Abandon (Item : in out Writer) is
   begin
      if Item.Target /= null then
         Videolib.Outputs.Discard (Item.Target.all);
      end if;
      Clear (Item);
   end Abandon;

   overriding procedure Finalize (Item : in out Writer) is
   begin
      Abandon (Item);
   end Finalize;

   procedure Open
     (Item      : in out Writer;
      Target    : not null access Videolib.Outputs.Output;
      Container : Container_Kind;
      Status    : out Status_Code;
      Options   : Writer_Options := (others => <>)) is
   begin
      Abandon (Item);
      if not Can_Write (Container) then
         Status := Unsupported_Container;
      elsif not Videolib.Outputs.Is_Open (Target.all) then
         Status := Invalid_State;
      elsif Container = QuickTime and then Options.Layout = Fragments then
         --  Only the ISO's movies have fragments.
         Status := Unsupported_Feature;
      else
         --  The writer is used no longer than Target lives, as its specification demands.
         Item.Target := Target.all'Unchecked_Access;
         Item.Container := Container;
         Item.Options := Options;
         Item.Muxer :=
           (case Container is
               when MP4 | QuickTime => new Muxing.MP4.MP4_Muxer (Quick_Time => Container = QuickTime),
               when AVI             => new Muxing.AVI.AVI_Muxer,
               when MPEG_TS         => new Muxing.TS.TS_Muxer,
               when IVF             => new Muxing.Simple.IVF_Muxer,
               when Y4M             => new Muxing.Simple.Y4M_Muxer,
               when GIF             => new Muxing.Simple.GIF_Muxer,
               when others          => new Muxing.Matroska.Matroska_Muxer (Web => Container = WebM));
         Status := Ok;
      end if;
   end Open;

   --  Whether the container takes a track whose form is known.
   function Support (Container : Container_Kind; Track : Muxing.Stream) return Status_Code is
     (case Container is
         when MP4 | QuickTime => Muxing.MP4.Support (Track, Quick_Time => Container = QuickTime),
         when AVI             => Muxing.AVI.Support (Track),
         when MPEG_TS         => Muxing.TS.Support (Track),
         when IVF             => Muxing.Simple.IVF_Support (Track),
         when Y4M             => Muxing.Simple.Y4M_Support (Track),
         when GIF             => Muxing.Simple.GIF_Support (Track),
         when others          => Muxing.Matroska.Support (Track, Web => Container = WebM));

   --  Whether a stream may carry the headers that its container does not have.
   function Tells_Itself (Codec : Codec_Id) return Boolean is
     (Codec in AVC | MPEG1_Video | MPEG2_Video | MPEG4_Part2 | VC1);

   function Track_Rate (T : Track_Writer) return Natural_64 is
     (if T.Item.Info.Audio.Rate_Known then T.Item.Info.Audio.Sample_Rate else 0);

   procedure Describe (Item : Writer; T : in out Track_Writer; First : Byte_Array; Status : out Status_Code) is
   begin
      Forms.Describe (T.Item.Info, First, T.Item.Form, Status);
      T.Known := Status = Ok
        and then (T.Item.Form.Setup.Length > 0 or else not Tells_Itself (T.Item.Form.Codec));
      if T.Known then
         Status := Support (Item.Container, T.Item);
         if T.Item.Form.Codec = PCM_Audio and then Track_Rate (T) > 0 then
            T.Frame := T.Item.Form.Bits / 8 * Natural'Max (T.Item.Info.Audio.Channels, 1);
         end if;
         Timing.Start (T.Timing, T.Item.Form, Item.Options.Max_Packet);
      end if;
   end Describe;

   function Can_Store (Container : Container_Kind; Track : Videolib.Tracks.Track_Info) return Status_Code is
      Trial  : Writer;
      T      : Track_Writer;
      Status : Status_Code;
   begin
      if not Can_Write (Container) then
         return Unsupported_Container;
      elsif Track.Encrypted then
         return Protected_Content;
      elsif Track.Kind = Videolib.Tracks.Other_Track then
         return Unsupported_Codec;
      end if;
      Trial.Container := Container;
      T.Item.Info := Track;
      Describe (Trial, T, [1 .. 0 => 0], Status);
      return (if not T.Known and then Tells_Itself (Track.Codec) then Ok else Status);
   end Can_Store;

   procedure Add_Track
     (Item   : in out Writer;
      Track  : Videolib.Tracks.Track_Info;
      Number : out Track_Id;
      Status : out Status_Code)
   is
      T : Track_Access;
   begin
      Number := No_Track;
      if Item.Target = null or else Item.Started or else (for some T of Item.Tracks => not T.Queue.Is_Empty) then
         Status := Invalid_State;
         return;
      elsif Track.Encrypted then
         Status := Protected_Content;
         return;
      elsif Track.Kind = Videolib.Tracks.Other_Track then
         Status := Unsupported_Codec;
         return;
      end if;
      T := new Track_Writer;
      T.Item.Info := Track;
      if Track.Audio.Delay_Known then
         T.Item.Lead := Muxing.Nanoseconds (Track.Audio.Codec_Delay, Track.Time_Base);
      end if;
      Describe (Item, T.all, [1 .. 0 => 0], Status);
      if not T.Known and then Tells_Itself (Track.Codec) then
         --  The first packet may have them.
         Status := Ok;
      end if;
      if Status /= Ok then
         Free (T);
         return;
      end if;
      if Item.Container in IVF | Y4M | GIF and then not Item.Tracks.Is_Empty then
         --  They hold a single track.
         Free (T);
         Status := Unsupported_Feature;
         return;
      end if;
      Item.Tracks.Append (T);
      Number := Track_Id (Item.Tracks.Last_Index);
   end Add_Track;

   function Time_Of (Packet : Videolib.Packets.Packet) return Tick is
     (declare
         Info : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
      begin
        Muxing.Nanoseconds (Info.DTS.Value, Info.Time_Base));

   --  Write what stands before the packets.
   procedure Start (Item : in out Writer; Status : out Status_Code) is
      Before  : Tick := 0;
      About   : Muxing.Movie;
      Streams : Muxing.Stream_Vectors.Vector;
   begin
      About.Title := Item.Options.Title;
      About.Tags := Item.Options.Tags;
      About.Chapters := Item.Options.Chapters;
      About.Layout := Muxing.Layout_Kind'Val (Movie_Layout'Pos (Item.Options.Layout));
      for F of Item.Options.Files loop
         About.Files.Append (Muxing.Attached_File'(F.Name, F.Media_Type, F.Data));
      end loop;
      for T of Item.Tracks loop
         T.Item.Steady := not T.Queue.Is_Empty;
         for K in T.Queue.First_Index .. T.Queue.Last_Index loop
            declare
               Info  : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (T.Queue (K));
               Shown : constant Tick := Muxing.Nanoseconds (Info.PTS.Value, Info.Time_Base);
               Lasts : constant Tick :=
                 (if Info.Duration.Known then Muxing.Nanoseconds (Info.Duration.Value, Info.Time_Base) else 0);
            begin
               if K = T.Queue.First_Index then
                  T.Item.First.Clear;
                  T.Item.First.Add (Videolib.Packets.Payload (T.Queue (K)));
                  T.Item.First_DTS := Muxing.Nanoseconds (Info.DTS.Value, Info.Time_Base);
                  T.Item.First_PTS := Shown;
                  T.Item.Skipped := Tick'Max (0, -Info.Discard_Padding);
                  T.Item.Lasts := Lasts;
               else
                  declare
                     Step : constant Tick := Muxing.Nanoseconds (Info.DTS.Value, Info.Time_Base) - Before;
                  begin
                     if Step > 0 and then (T.Item.Least = 0 or else Step < T.Item.Least) then
                        T.Item.Least := Step;
                     end if;
                  end;
               end if;
               Before := Muxing.Nanoseconds (Info.DTS.Value, Info.Time_Base);
               T.Item.First_PTS := Tick'Min (T.Item.First_PTS, Shown);
               T.Item.Steady := T.Item.Steady and then Lasts = T.Item.Lasts;
            end;
         end loop;
         Streams.Append (T.Item'Unchecked_Access);
      end loop;
      Item.Started := True;
      Item.Muxer.Start (Item.Target.all, About, Streams, Status);
   end Start;

   --  Write the packets whose turn has come: all of them when Final.
   procedure Advance (Item : in out Writer; Final : Boolean; Status : out Status_Code) is
      Best      : Natural;
      Best_Time : Tick := 0;
      Latest    : Tick;
      Any_Empty : Boolean;
   begin
      Status := Ok;
      loop
         Best := 0;
         Latest := Tick'First;
         Any_Empty := False;
         for K in 1 .. Item.Tracks.Last_Index loop
            declare
               T : Track_Writer renames Item.Tracks (K).all;
            begin
               if T.Queue.Is_Empty then
                  --  Subtitles come when they come.
                  Any_Empty := Any_Empty or else T.Item.Info.Kind /= Videolib.Tracks.Subtitle_Track
                    or else not Item.Started;
               else
                  Latest := Tick'Max (Latest, Time_Of (T.Queue.Last_Element));
                  if Best = 0 or else Time_Of (T.Queue (T.Next)) < Best_Time then
                     Best := K;
                     Best_Time := Time_Of (T.Queue (T.Next));
                  end if;
               end if;
            end;
         end loop;
         exit when Best = 0
           or else (Any_Empty and then not Final and then Latest - Best_Time < Most_Behind
                    and then Item.Waiting < Item.Options.Max_Waiting);
         if not Item.Started then
            if (for some T of Item.Tracks => not T.Known) then
               --  A track that never told its headers can't be described.
               Status := (if Item.Waiting >= Item.Options.Max_Waiting then Over_Limit
                          elsif Final then Malformed else Ok);
               return;
            elsif not Final and then Item.Container in AVI | Y4M and then Item.Waiting < Item.Options.Max_Waiting
              and then (for some T of Item.Tracks =>
                          T.Item.Info.Kind = Videolib.Tracks.Video_Track and then not T.Item.Info.Video.Rate_Known
                          and then Natural (T.Queue.Length) < Rate_Packets)
            then
               --  These formats need a frame rate: more packets may show it.
               return;
            end if;
            Start (Item, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
         declare
            T    : Track_Writer renames Item.Tracks (Best).all;
            Next : constant Videolib.Packets.Packet := T.Queue (T.Next);
         begin
            T.Queue.Replace_Element (T.Next, Videolib.Packets.Null_Packet);
            T.Next := T.Next + 1;
            if T.Next > T.Queue.Last_Index then
               T.Queue.Clear;
               T.Next := 1;
            elsif T.Next > 256 then
               --  Packets are moved rather than deleted: the vector would keep them in the freed places.
               for K in T.Next .. T.Queue.Last_Index loop
                  T.Queue.Replace_Element (K - T.Next + 1, T.Queue.Element (K));
                  T.Queue.Replace_Element (K, Videolib.Packets.Null_Packet);
               end loop;
               T.Queue.Delete_Last (Ada.Containers.Count_Type (T.Next - 1));
               T.Next := 1;
            end if;
            Item.Waiting := Item.Waiting - Videolib.Packets.Size (Next);
            Item.Muxer.Put (Item.Target.all, Best, Next, Status);
         end;
         if Status = Ok then
            Status := Videolib.Outputs.Failure (Item.Target.all);
         end if;
         exit when Status /= Ok;
      end loop;
   end Advance;

   --  Take the packets of a track whose times are known.
   procedure Collect (Item : in out Writer; T : in out Track_Writer) is
      Packet : Videolib.Packets.Packet;
      Found  : Boolean;
   begin
      loop
         Timing.Take (T.Timing, Packet, Found);
         exit when not Found;
         Item.Waiting := Item.Waiting + Videolib.Packets.Size (Packet);
         T.Queue.Append (Packet);
      end loop;
   end Collect;

   --  Write the PCM samples that are held.
   procedure Send_Held (Item : in out Writer; T : in out Track_Writer; Status : out Status_Code) is
      Packet : Videolib.Packets.Packet;
      Base   : constant Videolib.Timestamps.Time_Base := T.Held_Info.Time_Base;
   begin
      Status := Ok;
      if T.Held.Length = 0 then
         return;
      end if;
      T.Held_Info.Duration :=
        Videolib.Timestamps.At_Tick
          (Muxing.Convert (Tick (T.Held.Length) / Tick (T.Frame),
                           (Numerator => 1, Denominator => Positive_64 (T.Item.Info.Audio.Sample_Rate)), Base));
      Videolib.Packets.Create (Packet, T.Held_Info, T.Held.Data, Item.Options.Max_Packet, Status);
      T.Held.Clear;
      if Status = Ok then
         Timing.Put (T.Timing, Packet, Status);
      end if;
   end Send_Held;

   --  Some files have a packet for every few samples of PCM: put them together to blocks of at least 40 ms.
   procedure Gather
     (Item : in out Writer; T : in out Track_Writer; Packet : Videolib.Packets.Packet; Status : out Status_Code)
   is
      Info   : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
      Rate   : constant Tick := Tick (T.Item.Info.Audio.Sample_Rate);
      Enough : constant Byte_Offset := Byte_Offset (Rate / 25 + 1) * Byte_Offset (T.Frame);

      function Start_Of (Its : Videolib.Packets.Packet_Info) return Tick is
        (Muxing.Nanoseconds ((if Its.PTS.Known then Its.PTS.Value else Its.DTS.Value), Its.Time_Base));

      procedure Add (Data : Byte_Array) is
      begin
         T.Held.Add (Data);
      end Add;
   begin
      Status := Ok;
      if T.Held.Length > 0
        and then abs (Start_Of (Info) - Start_Of (T.Held_Info)
                      - Tick (T.Held.Length) / Tick (T.Frame) * Muxing.Second / Rate) > 1_100_000
      then
         Send_Held (Item, T, Status);
      end if;
      if Status /= Ok then
         return;
      elsif T.Held.Length = 0 then
         if Videolib.Packets.Size (Packet) >= Byte_Count (Enough) then
            Timing.Put (T.Timing, Packet, Status);
            return;
         end if;
         T.Held_Info := Info;
      end if;
      Videolib.Packets.Read_Payload (Packet, Add'Access);
      if T.Held.Length >= Enough then
         Send_Held (Item, T, Status);
      end if;
   end Gather;

   procedure Write (Item : in out Writer; Packet : Videolib.Packets.Packet; Status : out Status_Code) is
      Info : Videolib.Packets.Packet_Info;
   begin
      if Item.Target = null then
         Status := Invalid_State;
         return;
      elsif Item.Failed /= Ok then
         Status := Item.Failed;
         return;
      elsif Videolib.Packets.Is_Null (Packet) then
         Status := Invalid_Argument;
         return;
      end if;
      Info := Videolib.Packets.Info (Packet);
      if Info.Track = No_Track or else Info.Track > Track_Id (Item.Tracks.Length)
        or else (not Info.PTS.Known and then not Info.DTS.Known)
      then
         Status := Invalid_Argument;
         return;
      elsif Videolib.Packets.Size (Packet) > Item.Options.Max_Packet then
         Status := Over_Limit;
         return;
      end if;
      declare
         T : Track_Writer renames Item.Tracks (Positive (Info.Track)).all;

         procedure Look (Data : Byte_Array) is
         begin
            Describe (Item, T, Data, Status);
         end Look;
      begin
         Status := Ok;
         if not T.Known then
            Videolib.Packets.Read_Payload (Packet, Look'Access);
            if not T.Known then
               Status := Ok;
               return;
            end if;
         end if;
         if Status = Ok and then Videolib.Packets.Has_Side_Data (Packet)
           and then Videolib.Packets.Side_Data_Id (Packet) = Videolib.Packets.New_Headers
         then
            Status := Unsupported_Feature;
         end if;
         if Status = Ok then
            if T.Frame > 0 then
               Gather (Item, T, Packet, Status);
            else
               Timing.Put (T.Timing, Packet, Status);
            end if;
         end if;
         if Status = Ok then
            Collect (Item, T);
            Advance (Item, Final => False, Status => Status);
         end if;
      end;
      Item.Failed := Status;
   exception
      when Storage_Error =>
         Item.Failed := Out_Of_Memory;
         Status := Out_Of_Memory;
   end Write;

   procedure Finish (Item : in out Writer; Status : out Status_Code) is
   begin
      if Item.Target = null or else Item.Tracks.Is_Empty then
         Status := Invalid_State;
         return;
      end if;
      Status := Item.Failed;
      if Status = Ok then
         for T of Item.Tracks loop
            if T.Known then
               if Status = Ok then
                  Send_Held (Item, T.all, Status);
               end if;
               Timing.Finish (T.Timing);
               Collect (Item, T.all);
            end if;
         end loop;
         if Status = Ok then
            Advance (Item, Final => True, Status => Status);
         end if;
      end if;
      if Status = Ok and then not Item.Started then
         --  A file without packets.
         if (for some T of Item.Tracks => not T.Known) then
            Status := Malformed;
         else
            Start (Item, Status);
         end if;
      end if;
      if Status = Ok then
         Item.Muxer.Finish (Item.Target.all, Status);
      end if;
      if Status = Ok then
         Videolib.Outputs.Commit (Item.Target.all, Status);
      end if;
      if Status = Ok then
         Clear (Item);
      else
         Abandon (Item);
      end if;
   exception
      when Storage_Error =>
         Abandon (Item);
         Status := Out_Of_Memory;
   end Finish;

end Videolib.Writers;
