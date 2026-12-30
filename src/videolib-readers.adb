with Videolib.Capabilities;
with Videolib.Formats;
with Videolib.Internal.Buffers;
with Videolib.Internal.Audio_Lead;
with Videolib.Internal.Codecs;
with Videolib.Internal.Containers.Factory;
with Videolib.Internal.Containers.Feeds;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Packet_Bridge;
with Videolib.Internal.Work_Budget;

package body Videolib.Readers is

   use Videolib.Internal;
   use type Videolib.Internal.Containers.Demuxer_Access;
   use type Videolib.Internal.Containers.Source_Access;
   use type Videolib.Tracks.Track_Kind;
   use type Videolib.Internal.Containers.Sync_Choice;
   use type Ada.Streams.Stream_Element_Offset;

   function Default_Options return Reader_Options is ((others => <>));

   function Has_Track (Info : Videolib.Metadata.Media_Info; Id : Track_Id) return Boolean is
     (for some T of Info.Tracks => T.Id = Id);

   function Is_Selected (Item : Reader; Id : Track_Id) return Boolean is
     (for some T of Item.Chosen => T = Id);

   --  Decide each track's support from the demuxer's verdict and the verified matrix.
   procedure Settle_Support (Info : in out Videolib.Metadata.Media_Info) is
   begin
      for T of Info.Tracks loop
         if T.Encrypted then
            T.Support := Protected_Content;
         elsif T.Support = Ok and then T.Kind = Videolib.Tracks.Video_Track
           and then not Videolib.Capabilities.Is_Supported (Info.Container, T.Codec)
         then
            --  Recognised but not a verified binding: never advertised as playable.
            T.Support := Unsupported_Codec;
         end if;
      end loop;
   end Settle_Support;

   --  Ok when some enabled video track can be played, else why not: the first enabled video track's reason, or
   --  Unsupported_Codec without one. A refusal is recorded in the diagnostics. A fake decoder that a test
   --  installed plays Other_Video tracks.
   procedure Check_Playable (Item : in out Reader; Status : out Status_Code) is
      First : Videolib.Tracks.Track_Info;
      Found : Boolean := False;
   begin
      for T of Item.Info.Tracks loop
         if T.Kind = Videolib.Tracks.Video_Track and then T.Enabled then
            if T.Support = Ok or else (T.Codec = Other_Video and then Codecs."/=" (Codecs.Test_Factory, null)) then
               Status := Ok;
               return;
            elsif not Found then
               First := T;
               Found := True;
            end if;
         end if;
      end loop;
      if Found then
         Status := First.Support;
         Videolib.Diagnostics.Add
           (Item.Env.Diagnostics, Videolib.Diagnostics.Generic_Unsupported,
            Detail => "no playable video track: " & Codec_Image (First.Codec) & " " & Status_Image (First.Support),
            Track  => First.Id);
      else
         Status := Unsupported_Codec;
         Videolib.Diagnostics.Add (Item.Env.Diagnostics, Videolib.Diagnostics.Generic_Unsupported,
                                   Detail => "no enabled video track");
      end if;
   end Check_Playable;

   procedure Default_Selection (Item : in out Reader) is
      Video : Track_Id := No_Track;
   begin
      Item.Chosen.Clear;
      for T of Item.Info.Tracks loop
         if T.Kind = Videolib.Tracks.Video_Track and then T.Support = Ok and then T.Enabled and then T.Default
         then
            Video := T.Id;
            exit;
         end if;
      end loop;
      if Video = No_Track then
         for T of Item.Info.Tracks loop
            if T.Kind = Videolib.Tracks.Video_Track and then T.Support = Ok and then T.Enabled then
               Video := T.Id;
               exit;
            end if;
         end loop;
      end if;
      if Video /= No_Track then
         Item.Chosen.Append (Video);
      end if;
      if Item.Options.Include_Audio then
         for T of Item.Info.Tracks loop
            if T.Kind = Videolib.Tracks.Audio_Track and then T.Enabled then
               Item.Chosen.Append (T.Id);
               exit;
            end if;
         end loop;
      end if;
      if Item.Options.Include_Subtitles then
         for T of Item.Info.Tracks loop
            if T.Kind = Videolib.Tracks.Subtitle_Track and then T.Support = Ok and then T.Enabled then
               Item.Chosen.Append (T.Id);
               exit;
            end if;
         end loop;
      end if;
   end Default_Selection;

   procedure Release_Everything (Item : in out Reader) is
      Ignored : Status_Code;
   begin
      Containers.Free (Item.Demux);
      Item.Env.Unpacked := Videolib.Internal.Buffers.Null_Buffer;
      if Item.Source /= null and then Item.Borrowed then
         Videolib.Sources.Release (Item.Source.all);
      end if;
      if not Item.Borrowed then
         Videolib.Sources.Close (Item.Owned, Ignored);
      end if;
      Item.Source := null;
      Item.Borrowed := False;
      Item.Info := (others => <>);
      Item.Chosen.Clear;
      Item.Current := Closed;
   end Release_Everything;

   procedure Finish_Open (Item : in out Reader; Status : out Status_Code);

   --  Open with Item.Source already set (and leased when borrowed).
   procedure Start (Item : in out Reader; Options : Reader_Options; Bounds : Videolib.Limits.Limit_Set;
                    Status : out Status_Code)
   is
      Head : Byte_Array (1 .. Videolib.Formats.Detect_Window);
      Last : Byte_Offset;
      Kind : Container_Kind;
   begin
      Item.Options := Options;
      Item.Env := (Source      => Item.Source,
                   Account     => Memory_Budget.Create (Bounds.Max_Session_Memory),
                   Bounds      => Bounds,
                   Work        => Work_Budget.Start (Natural_64 (Bounds.Max_Probe_Read_Bytes) + Bounds.Max_Work_Units,
                                                     Options.Token),
                   Diagnostics => Videolib.Diagnostics.Empty,
                   Unpacked    => Videolib.Internal.Buffers.Null_Buffer);
      --  Detection reads at most Detect_Window bytes; a forward-only source keeps them in its window.
      declare
         Filled : Byte_Offset := 0;
      begin
         loop
            Videolib.Sources.Read_At (Item.Source.all, Byte_Count (Filled), Head (Filled + 1 .. Head'Last), Last,
                                      Status);
            exit when Status /= Ok or else Last <= Filled;
            Filled := Last;
            exit when Filled = Head'Last;
         end loop;
         if Status = Ok or else (Status = Need_Input and then Filled > 0) then
            Videolib.Formats.Detect (Head (1 .. Filled), Kind, Status);
            if Status = Need_Input and then Videolib.Sources.Size_Known (Item.Source.all)
              and then Byte_Count (Filled) >= Videolib.Sources.Size (Item.Source.all)
            then
               --  The whole input was seen and is too short to be anything.
               Status := Unknown_Format;
            end if;
         end if;
      end;
      if Status /= Ok then
         Release_Everything (Item);
         return;
      end if;
      if not Videolib.Formats.Is_Demultiplexed (Kind) then
         Videolib.Diagnostics.Add (Item.Env.Diagnostics, Videolib.Diagnostics.Detect_Recognised_Unsupported,
                                   Detail => Container_Image (Kind) & " is recognised but not supported");
         Release_Everything (Item);
         Status := Unsupported_Container;
         return;
      end if;
      Item.Demux := Containers.Factory.Create (Kind);
      if Item.Demux = null then
         Release_Everything (Item);
         Status := Unsupported_Container;
         return;
      end if;
      Item.Info.Container := Kind;
      Finish_Open (Item, Status);
   end Start;

   --  Open with Item.Demux, Item.Env and Item.Options set, and the container found in Item.Info unless the packets
   --  come from a feed, which names it.
   procedure Finish_Open (Item : in out Reader; Status : out Status_Code) is
      Options : Reader_Options renames Item.Options;
      Kind    : constant Container_Kind := Item.Info.Container;
   begin
      begin
         Item.Demux.Open (Item.Env, Item.Info, Status);
      exception
         when Storage_Error =>
            Status := Out_Of_Memory;
      end;
      if Status = Over_Limit and then Item.Env.Work.Used >= Item.Env.Work.Limit
        and then not Videolib.Diagnostics.Contains (Item.Env.Diagnostics, Videolib.Diagnostics.Work_Limit)
      then
         Videolib.Diagnostics.Add (Item.Env.Diagnostics, Videolib.Diagnostics.Work_Limit,
                                   Detail => "opening beyond Max_Work_Units");
      end if;
      if Status /= Ok then
         Release_Everything (Item);
         return;
      end if;
      if Item.Source /= null then
         Item.Info.Container := Kind;
         Item.Info.Size_Known := Videolib.Sources.Size_Known (Item.Source.all);
         Item.Info.Size := Videolib.Sources.Size (Item.Source.all);
         Item.Info.Seekable := Item.Info.Seekable and then Videolib.Sources.Can_Seek (Item.Source.all);
      end if;
      Settle_Support (Item.Info);
      if Options.Require_Video and then not Item.Any_Tracks then
         Check_Playable (Item, Status);
         if Status /= Ok then
            Release_Everything (Item);
            return;
         end if;
      end if;
      --  Diagnostics from parsing go into the description too.
      for I in 1 .. Item.Env.Diagnostics.Count loop
         Videolib.Diagnostics.Add (Item.Info.Diagnostics, Item.Env.Diagnostics.Items (I));
      end loop;
      if Options.Tracks.Is_Empty then
         Default_Selection (Item);
      else
         for T of Options.Tracks loop
            if not Has_Track (Item.Info, T) then
               Release_Everything (Item);
               Status := Invalid_Argument;
               return;
            end if;
         end loop;
         Item.Chosen := Options.Tracks;
      end if;
      Item.Gen := Item.Gen + 1;
      Item.Goal := Videolib.Timestamps.Unknown;
      Item.Current := Open;
      Status := Ok;
   end Finish_Open;

   procedure Open
     (Item    : in out Reader;
      Source  : aliased in out Videolib.Sources.Source;
      Options : Reader_Options;
      Bounds  : Videolib.Limits.Limit_Set;
      Status  : out Status_Code) is
   begin
      if Item.Current /= Closed then
         Status := Invalid_State;
         return;
      elsif not Videolib.Limits.Is_Valid (Bounds) then
         Status := Invalid_Argument;
         return;
      elsif not Videolib.Sources.Is_Open (Source) then
         Status := Invalid_State;
         return;
      end if;
      Item.Source := Source'Unchecked_Access;
      Item.Borrowed := True;
      Videolib.Sources.Acquire (Source);
      Start (Item, Options, Bounds, Status);
   end Open;

   procedure Open_Feed
     (Item    : in out Reader;
      Feed    : aliased in out Videolib.Feeds.Packet_Feed'Class;
      Options : Reader_Options;
      Bounds  : Videolib.Limits.Limit_Set;
      Status  : out Status_Code) is
   begin
      if Item.Current /= Closed then
         Status := Invalid_State;
         return;
      elsif not Videolib.Limits.Is_Valid (Bounds) then
         Status := Invalid_Argument;
         return;
      end if;
      Item.Options := Options;
      Item.Env := (Source      => null,
                   Account     => Memory_Budget.Create (Bounds.Max_Session_Memory),
                   Bounds      => Bounds,
                   Work        => Work_Budget.Start (Bounds.Max_Work_Units, Options.Token),
                   Diagnostics => Videolib.Diagnostics.Empty,
                   Unpacked    => Videolib.Internal.Buffers.Null_Buffer);
      Item.Demux := new Containers.Feeds.Feed_Demuxer'
        (Containers.Demuxer with Feed => Feed'Unchecked_Access, Tracks => <>);
      Finish_Open (Item, Status);
   end Open_Feed;

   procedure Open_File
     (Item    : in out Reader;
      Path    : String;
      Options : Reader_Options;
      Bounds  : Videolib.Limits.Limit_Set;
      Status  : out Status_Code) is
   begin
      if Item.Current /= Closed then
         Status := Invalid_State;
         return;
      elsif not Videolib.Limits.Is_Valid (Bounds) then
         Status := Invalid_Argument;
         return;
      end if;
      Videolib.Sources.Open_File (Item.Owned, Path, Bounds, Status);
      if Status /= Ok then
         return;
      end if;
      Item.Source := Item.Owned'Unchecked_Access;
      Item.Borrowed := False;
      Start (Item, Options, Bounds, Status);
   end Open_File;

   procedure Open_Memory
     (Item    : in out Reader;
      Data    : Byte_Array;
      Options : Reader_Options;
      Bounds  : Videolib.Limits.Limit_Set;
      Status  : out Status_Code) is
   begin
      if Item.Current /= Closed then
         Status := Invalid_State;
         return;
      elsif not Videolib.Limits.Is_Valid (Bounds) then
         Status := Invalid_Argument;
         return;
      end if;
      Videolib.Sources.Open_Memory (Item.Owned, Data, Bounds, Status);
      if Status /= Ok then
         return;
      end if;
      Item.Source := Item.Owned'Unchecked_Access;
      Item.Borrowed := False;
      Start (Item, Options, Bounds, Status);
   end Open_Memory;

   function Inspect (Item : Reader) return Videolib.Metadata.Media_Info is (Item.Info);

   procedure Select_Tracks
     (Item   : in out Reader;
      Tracks : Videolib.Tracks.Track_Id_Vectors.Vector;
      Status : out Status_Code) is
   begin
      if Item.Current not in Open | Ended then
         Status := Invalid_State;
         return;
      end if;
      for T of Tracks loop
         if not Has_Track (Item.Info, T) then
            Status := Invalid_Argument;
            return;
         end if;
      end loop;
      Item.Chosen := Tracks;
      Item.Gen := Item.Gen + 1;
      Status := Ok;
   end Select_Tracks;

   function Selected (Item : Reader) return Videolib.Tracks.Track_Id_Vectors.Vector is (Item.Chosen);

   function Selected_Video (Item : Reader) return Track_Id is
   begin
      for Id of Item.Chosen loop
         for T of Item.Info.Tracks loop
            if T.Id = Id and then T.Kind = Videolib.Tracks.Video_Track then
               return Id;
            end if;
         end loop;
      end loop;
      return No_Track;
   end Selected_Video;

   --  Mark a packet of another track that ends before the time of the last seek.
   procedure Mark_Lead_In (Item : Reader; Packet : in out Videolib.Packets.Packet) is
      Info : Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
      Stop : Videolib.Timestamps.Timestamp;
   begin
      if Item.Goal.Known and then Info.Track /= Item.Sought then
         Stop := Videolib.Internal.Audio_Lead.End_Of (Packet);
         if Stop.Known and then Stop.Value <= Item.Goal.Value then
            Info.Lead_In := True;
            Videolib.Internal.Packet_Bridge.Update (Packet, Info);
         end if;
      end if;
   end Mark_Lead_In;

   procedure Next_Packet
     (Item   : in out Reader;
      Packet : out Videolib.Packets.Packet;
      Status : out Status_Code) is
   begin
      Packet := Videolib.Packets.Null_Packet;
      case Item.Current is
         when Closed | Failed =>
            Status := Invalid_State;
            return;
         when Ended =>
            Status := End_Of_Stream;
            return;
         when Open =>
            null;
      end case;
      if Item.Chosen.Is_Empty then
         Status := Invalid_State;
         return;
      end if;
      loop
         Work_Budget.Restart (Item.Env.Work);
         begin
            Item.Demux.Next_Packet (Item.Env, Packet, Status);
         exception
            when Storage_Error =>
               Status := Out_Of_Memory;
         end;
         case Status is
            when Ok =>
               if Is_Selected (Item, Videolib.Packets.Info (Packet).Track) then
                  Mark_Lead_In (Item, Packet);
                  return;
               end if;
               Videolib.Packets.Release (Packet);
            when End_Of_Stream =>
               Item.Current := Ended;
               return;
            when Need_Input | Would_Block =>
               return;
            when others =>
               Item.Current := Failed;
               return;
         end case;
      end loop;
   end Next_Packet;

   procedure Seek
     (Item   : in out Reader;
      Track  : Track_Id;
      Target : Tick;
      Mode   : Seek_Mode;
      Result : out Seek_Result;
      Status : out Status_Code)
   is
      Found  : Boolean;
      T      : Videolib.Tracks.Track_Info;
      Local  : Tick;
      Landed : Videolib.Timestamps.Timestamp;
      Choice : constant Containers.Sync_Choice :=
        (if Mode = Next_Sync then Containers.At_Or_After else Containers.At_Or_Before);
   begin
      Result := (Requested => Target, others => <>);
      if Item.Current not in Open | Ended then
         Status := Invalid_State;
         return;
      end if;
      T := Videolib.Metadata.Find_Track (Item.Info, Track, Found);
      if not Found then
         Status := Invalid_Argument;
         return;
      elsif not Item.Info.Seekable then
         Status := Not_Seekable;
         return;
      end if;
      Videolib.Timestamps.Rescale
        (Target, Videolib.Timestamps.Nanoseconds, T.Time_Base, Local, Status,
         (if Choice = Containers.At_Or_After then Videolib.Timestamps.Toward_Positive
          else Videolib.Timestamps.Toward_Negative));
      if Status /= Ok then
         Status := Invalid_Argument;
         return;
      end if;
      --  The time of a picture or packet, rounded to nanoseconds, means that picture.
      declare
         Beside  : constant Tick := (if Choice = Containers.At_Or_After then -1 else 1);
         Its     : Tick;
         Checked : Status_Code;
      begin
         if Local in Tick'First + 1 .. Tick'Last - 1 then
            Videolib.Timestamps.To_Nanoseconds (Local + Beside, T.Time_Base, Its, Checked);
            if Checked = Ok and then Its = Target then
               Local := Local + Beside;
            end if;
         end if;
      end;
      Work_Budget.Restart (Item.Env.Work);
      begin
         Item.Demux.Seek (Item.Env, Track, Local, Choice, Landed, Status);
      exception
         when Storage_Error =>
            Status := Out_Of_Memory;
      end;
      case Status is
         when Ok =>
            Item.Current := Open;
            Item.Gen := Item.Gen + 1;
            Item.Sought := Track;
            Item.Goal := Videolib.Timestamps.Unknown;
            if Landed.Known then
               Videolib.Timestamps.Rescale (Landed, T.Time_Base, Videolib.Timestamps.Nanoseconds,
                                            Result.Sync_Time, Status);
               if Status /= Ok then
                  Result.Sync_Time := Videolib.Timestamps.Unknown;
                  Status := Ok;
               end if;
               Item.Goal := Result.Sync_Time;
            end if;
         when End_Of_Stream =>
            Item.Current := Ended;
            Item.Gen := Item.Gen + 1;
         when Not_Seekable | Timestamp_Unavailable | Invalid_Argument =>
            --  Refused before anything was consumed: the position is unchanged.
            null;
         when others =>
            Videolib.Diagnostics.Add (Item.Env.Diagnostics, Videolib.Diagnostics.Seek_Position_Unknown,
                                      Detail => "seek failed: " & Status_Image (Status));
            Item.Current := Failed;
      end case;
   end Seek;

   procedure Close (Item : in out Reader) is
   begin
      if Item.Current /= Closed or else Item.Source /= null then
         Release_Everything (Item);
      end if;
      Item.Current := Closed;
   end Close;

   function State (Item : Reader) return Reader_State is (Item.Current);

   function Generation (Item : Reader) return Generation_Number is (Item.Gen);

   function Diagnostics (Item : Reader) return Videolib.Diagnostics.Diagnostic_List is (Item.Env.Diagnostics);

   procedure Accounting (Item : Reader; Live : out Byte_Count; Peak : out Byte_Count) is
   begin
      Live := Memory_Budget.Live (Item.Env.Account);
      Peak := Memory_Budget.Peak (Item.Env.Account);
   end Accounting;

   function Can_Seek (Item : Reader) return Boolean is (Item.Current /= Closed and then Item.Info.Seekable);

   function Container (Item : Reader) return Container_Kind is
     (if Item.Current = Closed then Unknown_Container else Item.Info.Container);

   procedure Read_Attachment
     (Item    : in out Reader;
      Index   : Positive;
      Maximum : Byte_Count;
      Data    : out Videolib.Tracks.Byte_Vectors.Vector;
      Status  : out Status_Code)
   is
      Buffer : Byte_Array (1 .. 65_536);
      Next   : Byte_Count;
      Left   : Byte_Count;
      Count  : Byte_Offset;
   begin
      Data := Videolib.Tracks.Byte_Vectors.Empty_Vector;
      if Item.Current not in Open | Ended then
         Status := Invalid_State;
      elsif Index > Natural (Item.Info.Attachments.Length) then
         Status := Invalid_Argument;
      elsif Item.Info.Attachments (Index).Size > Maximum then
         Status := Over_Limit;
      elsif Item.Source = null or else not Videolib.Sources.Can_Seek (Item.Source.all) then
         Status := Not_Seekable;
      else
         Next := Item.Info.Attachments (Index).Position;
         Left := Item.Info.Attachments (Index).Size;
         Status := Ok;
         while Left > 0 loop
            Count := Byte_Offset (Byte_Count'Min (Left, Buffer'Length));
            Videolib.Sources.Read_Exact_At (Item.Source.all, Next, Buffer (1 .. Count), Status);
            exit when Status /= Ok;
            for V of Buffer (1 .. Count) loop
               Data.Append (V);
            end loop;
            Next := Next + Byte_Count (Count);
            Left := Left - Byte_Count (Count);
         end loop;
         if Status /= Ok then
            Data.Clear;
         end if;
      end if;
   end Read_Attachment;

   overriding procedure Finalize (Item : in out Reader) is
   begin
      Close (Item);
   end Finalize;

end Videolib.Readers;
