with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Characters.Handling;
with Ada.Containers;
with Ada.Strings.Fixed;
with Videolib.Capabilities;
with Videolib.Internal.Network.Addresses;
with Videolib.Internal.Network.Fetches;
with Videolib.Internal.Network.File_Indexes;
with Videolib.Internal.Network.Values;

package body Videolib.Internal.Network.Presentations is


   use Ada.Strings.Fixed;
   use type Ada.Containers.Count_Type;
   use type Ada.Real_Time.Time;
   use type Ada.Real_Time.Time_Span;
   use type Videolib.Byte_Offset;
   use type Manifests.Addressing_Kind;
   use type Manifests.Content_Kind;
   use type Playlists.Encryption_Kind;
   use type Playlists.Rendition_Kind;

   Second : constant := 1_000_000_000;

   --  Playlists kept at the same time: of pictures and sound, before and after a change of quality.
   Max_Lists : constant := 4;

   --  Nanoseconds that a live playlist may stay the same before it counts as dead.

   function Span (Time : Tick) return Ada.Real_Time.Time_Span is
     (Ada.Real_Time.To_Time_Span (Duration (Tick'Min (Time, Values.Longest) / 1_000_000) / 1_000));

   ------------------------------------------------------------------------------------------------------------
   --  Formats

   --  The codec that RFC 6381 calls Name.
   function Codec_Of (Name : String) return Codec_Id is
      Word : constant String := Ada.Characters.Handling.To_Lower (Trim (Name, Ada.Strings.Both));

      function Starts (Prefix : String) return Boolean is
        (Word'Length >= Prefix'Length and then Word (Word'First .. Word'First + Prefix'Length - 1) = Prefix);
   begin
      if Starts ("avc1") or else Starts ("avc3") then
         return AVC;
      elsif Starts ("vp09") or else Starts ("vp9") then
         return VP9;
      elsif Starts ("vp08") or else Starts ("vp8") then
         return VP8;
      elsif Starts ("mp4v") then
         return MPEG4_Part2;
      elsif Starts ("hvc1") or else Starts ("hev1") or else Starts ("dvh") then
         return HEVC;
      elsif Starts ("av01") then
         return AV1;
      elsif Word in "mp4a.69" | "mp4a.6b" | "mp4a.40.34" | "mp3" then
         return MP3;
      elsif Starts ("mp4a") then
         return AAC;
      elsif Starts ("ac-3") then
         return AC3;
      elsif Starts ("ec-3") then
         return EAC3;
      elsif Starts ("opus") then
         return Opus;
      elsif Starts ("flac") or else Word = "mp4a.fl" then
         return FLAC;
      elsif Starts ("vorbis") then
         return Vorbis;
      end if;
      return Unknown_Codec;
   end Codec_Of;

   --  The first codec of a kind in a list, Unknown_Codec without one that is known here. Any tells that the list
   --  names something of the kind.
   function Codec_In (Codecs : String; Lane : Lane_Kind) return Codec_Id is
      First : Positive := Codecs'First;
      Stop  : Natural;
      Codec : Codec_Id;
   begin
      while First <= Codecs'Last loop
         Stop := Index (Codecs (First .. Codecs'Last), ",");
         Stop := (if Stop = 0 then Codecs'Last + 1 else Stop);
         Codec := Codec_Of (Codecs (First .. Stop - 1));
         if (Lane = Pictures and then Codec in Video_Codec) or else (Lane = Sound and then Codec in Audio_Codec) then
            return Codec;
         end if;
         First := Stop + 1;
      end loop;
      return Unknown_Codec;
   end Codec_In;

   --  Whether videolib decodes it from MP4 or WebM; what a playlist does not name is tried.
   function Usable (Codec : Codec_Id) return Boolean is
     (Codec = Unknown_Codec or else Videolib.Capabilities.Is_Supported (MP4, Codec)
      or else Videolib.Capabilities.Is_Supported (WebM, Codec));

   --  Keep the usable codings of one codec: that of the first usable one with a known codec.
   procedure Sort_Out (List : in out Choice_Vectors.Vector; Lane : Lane_Kind) is
      Wanted : Codec_Id := Unknown_Codec;
      Kept   : Choice_Vectors.Vector;
      Codec  : Codec_Id;
   begin
      for One of List loop
         Codec := Codec_In (To_String (One.Codecs), Lane);
         if Codec /= Unknown_Codec and then Usable (Codec) and then Wanted = Unknown_Codec then
            Wanted := Codec;
         end if;
      end loop;
      for One of List loop
         Codec := Codec_In (To_String (One.Codecs), Lane);
         if Codec = Wanted then
            Kept.Append (One);
         end if;
      end loop;
      List := Kept;
   end Sort_Out;

   procedure Add_Language (Item : in out Presentation; Tag : Unbounded_String) is
   begin
      if Tag /= Null_Unbounded_String
        and then Index ("," & To_String (Item.Tongues) & ",", "," & To_String (Tag) & ",") = 0
      then
         Append (Item.Tongues, (if Item.Tongues = Null_Unbounded_String then "" else ",") & To_String (Tag));
      end if;
   end Add_Language;

   --  Whether a language tag is the wanted one or a variety of it.
   function Is_Language (Tag, Wanted : Unbounded_String) return Boolean is
      T : constant String := Ada.Characters.Handling.To_Lower (To_String (Tag));
      W : constant String := Ada.Characters.Handling.To_Lower (To_String (Wanted));
   begin
      return W /= "" and then (T = W or else (T'Length > W'Length and then T (1 .. W'Length + 1) = W & "-"));
   end Is_Language;

   procedure Set_Token (Item : in out Presentation; Token : Videolib.Limits.Cancellation_Token) is
   begin
      Item.Rules.Token := Token;
   end Set_Token;

   function Is_DASH (Item : Presentation) return Boolean is (Item.Manifold);
   function Has_Sound_Lane (Item : Presentation) return Boolean is (not Item.Lanes (Sound).Is_Empty);
   function Choices (Item : Presentation; Lane : Lane_Kind) return Choice_Vectors.Vector is (Item.Lanes (Lane));
   function Languages (Item : Presentation) return String is (To_String (Item.Tongues));

   ------------------------------------------------------------------------------------------------------------
   --  HLS

   --  Read a media playlist and place it on the timeline.
   procedure Read_List (Item : in out Presentation; K : Positive; Status : out Status_Code) is
      Bytes : Downloads.Buffer;
      Final : Unbounded_String;
      List  : Playlists.Playlist;
      Mine  : Loaded_List renames Item.Lists (K);
      First : constant Boolean := Mine.Final = Null_Unbounded_String;
      Now   : Ada.Real_Time.Time;
      Wait  : Tick;
   begin
      Downloads.Get
        (Bytes, (Address => Mine.Address, others => <>), To_String (Item.Address), Item.Rules,
         Item.Rules.Set.Max_Document, Final, Status);
      if Status = Ok then
         Playlists.Parse (Downloads.Text (Bytes), To_String (Final), List, Status);
         if Status = Unknown_Format or else (Status = Ok and then List.Is_Master) then
            Status := Malformed;
         end if;
      end if;
      Now := Ada.Real_Time.Clock;
      if Status /= Ok then
         Mine.Failures := Mine.Failures + 1;
         if not First and then Mine.Failures <= Item.Rules.Set.Retries and then Status /= Cancelled then
            --  Go on with what there is, and try again soon.
            Mine.Due := Now + Span (Tick'Max (Mine.List.Target / 2, Second / 2));
            Status := Ok;
         end if;
         return;
      end if;
      Mine.Failures := 0;
      if First then
         Mine.Changed_At := Now;
         if not List.Ended and then not List.Segments.Is_Empty then
            --  Another list of the same live presentation tells where this one lies.
            for J in 1 .. Item.Lists.Last_Index loop
               if J /= K and then Item.Lists (J).Final /= Null_Unbounded_String
                 and then not Item.Lists (J).List.Segments.Is_Empty
               then
                  declare
                     Other : Playlists.Segment_Vectors.Vector renames Item.Lists (J).List.Segments;
                     A     : constant Playlists.Segment := List.Segments.First_Element;
                     B     : constant Playlists.Segment := Other.First_Element;
                     Step  : constant Tick := Tick (A.Sequence) - Tick (B.Sequence);
                  begin
                     if A.Date_Known and then B.Date_Known then
                        Mine.Shift := Item.Lists (J).Shift + (A.Date - B.Date);
                     elsif Step in 0 .. Tick (Other.Last_Index) - 1 then
                        Mine.Shift := Item.Lists (J).Shift + Other (Positive (Step + 1)).Start;
                     elsif -Step in 1 .. Tick (List.Segments.Last_Index) - 1 then
                        Mine.Shift := Item.Lists (J).Shift - List.Segments (Positive (1 - Step)).Start;
                     else
                        Mine.Shift := Item.Lists (J).Shift + Item.Lists (J).List.Length - List.Length;
                     end if;
                  end;
                  exit;
               end if;
            end loop;
         end if;
      elsif not List.Segments.Is_Empty and then not Mine.List.Segments.Is_Empty then
         declare
            Old  : Playlists.Segment_Vectors.Vector renames Mine.List.Segments;
            Step : constant Tick :=
              Tick (List.Segments.First_Element.Sequence) - Tick (Old.First_Element.Sequence);
         begin
            if Step in 0 .. Tick (Old.Last_Index) - 1 then
               Mine.Shift := Mine.Shift + Old (Positive (Step + 1)).Start;
            elsif Step >= Tick (Old.Last_Index) then
               --  What lay between is not known; the longest it can have been is the best guess.
               Mine.Shift := Mine.Shift + Mine.List.Length
                 + Tick'Min (Step - Tick (Old.Last_Index), 86_400) * Tick'Min (List.Target, 3_600 * Second);
            end if;
            if List.Segments.Last_Element.Sequence /= Old.Last_Element.Sequence or else List.Ended then
               Mine.Changed_At := Now;
            end if;
         end;
      end if;
      --  RFC 8216, 6.3.4: the target duration, or half of it when nothing was new.
      Wait := (if Mine.Changed_At = Now then List.Target else List.Target / 2);
      Mine.Due := Now + Span (Tick'Max (Wait, Second / 4));
      Mine.List := List;
      Mine.Final := Final;
   end Read_List;

   --  The number of a choice's playlist in Lists, which is read when it was not.
   procedure Find_List
     (Item : in out Presentation; Lane : Lane_Kind; Choice : Positive; K : out Positive; Status : out Status_Code)
   is
      Address : constant Unbounded_String := Item.Lanes (Lane) (Choice).Address;
      Oldest  : Positive := 1;
   begin
      Status := Ok;
      Item.Uses := Item.Uses + 1;
      for J in 1 .. Item.Lists.Last_Index loop
         if Item.Lists (J).Address = Address then
            Item.Lists (J).Used := Item.Uses;
            K := J;
            return;
         end if;
         Oldest := (if Item.Lists (J).Used < Item.Lists (Oldest).Used then J else Oldest);
      end loop;
      if Item.Lists.Length >= Max_Lists then
         Item.Lists.Delete (Oldest);
      end if;
      Item.Lists.Append (Loaded_List'(Address => Address, Used => Item.Uses, others => <>));
      K := Item.Lists.Last_Index;
      Read_List (Item, K, Status);
      if Status /= Ok then
         Item.Lists.Delete (K);
      end if;
   end Find_List;

   procedure Open_HLS (Item : in out Presentation; Master : Playlists.Playlist; Status : in out Status_Code) is
      One        : Choice;
      Best       : Natural := 0;
      Best_Score : Integer := -1;
      Score      : Integer;
      Group      : Unbounded_String;
   begin
      for V of Master.Variants loop
         --  A variant of sound only is for bad connections, and nothing to look at.
         if V.Codecs = Null_Unbounded_String or else V.Width > 0
           or else Codec_In (To_String (V.Codecs), Pictures) /= Unknown_Codec
         then
            One :=
              (Bandwidth => V.Bandwidth, Width => V.Width, Height => V.Height, Codecs => V.Codecs, Address => V.Address,
               Sound_Group => V.Audio_Group, others => <>);
            if not (for some C of Item.Lanes (Pictures) => C.Address = One.Address) then
               Item.Lanes (Pictures).Append (One);
            end if;
         end if;
      end loop;
      Sort_Out (Item.Lanes (Pictures), Pictures);
      if Item.Lanes (Pictures).Is_Empty then
         Status := (if Master.Variants.Is_Empty then Malformed else Unsupported_Codec);
         return;
      end if;
      Group := Item.Lanes (Pictures).First_Element.Sound_Group;
      for K in 1 .. Master.Renditions.Last_Index loop
         declare
            R : constant Playlists.Rendition := Master.Renditions (K);
         begin
            if R.Kind = Playlists.Audio and then R.Group = Group then
               Add_Language (Item, R.Language);
               Score := (if Is_Language (R.Language, Item.Language) then 4 else 0) + (if R.Default then 2 else 0)
                 + (if R.Automatic then 1 else 0);
               if Score > Best_Score then
                  Best := K;
                  Best_Score := Score;
               end if;
            end if;
         end;
      end loop;
      if Best > 0 and then Master.Renditions (Best).Address /= Null_Unbounded_String then
         for R of Master.Renditions loop
            --  The same rendition in the groups of the other variants, which may be coded otherwise.
            if R.Kind = Playlists.Audio and then R.Name = Master.Renditions (Best).Name
              and then R.Language = Master.Renditions (Best).Language and then R.Address /= Null_Unbounded_String
            then
               One := (Address => R.Address, Name => R.Name, Language => R.Language, Sound_Group => R.Group,
                       others => <>);
               for V of Item.Lanes (Pictures) loop
                  if V.Sound_Group = R.Group then
                     One.Codecs := V.Codecs;
                     exit;
                  end if;
               end loop;
               if not (for some C of Item.Lanes (Sound) => C.Address = One.Address) then
                  Item.Lanes (Sound).Append (One);
               end if;
            end if;
         end loop;
         Sort_Out (Item.Lanes (Sound), Sound);
      end if;
   end Open_HLS;

   --  The segment of a list at a time.
   function Segment_At (Mine : Loaded_List; Time : Tick) return Positive is
      Low  : Positive := 1;
      High : Positive := Positive'Max (1, Mine.List.Segments.Last_Index);
      Mid  : Positive;
   begin
      while Low < High loop
         Mid := (Low + High + 1) / 2;
         if Mine.List.Segments (Mid).Start + Mine.Shift <= Time then
            Low := Mid;
         else
            High := Mid - 1;
         end if;
      end loop;
      return Low;
   end Segment_At;

   --  How long a playlist may stay the same.
   function Dead_After (Item : Presentation; Target : Tick) return Ada.Real_Time.Time_Span is
     (Span (Tick'Max (6 * Tick (Item.Rules.Set.Stall_Limit) * Second, 10 * Target)));

   procedure Get_HLS
     (Item   : in out Presentation;
      Lane   : Lane_Kind;
      Choice : Positive;
      Where  : in out Place;
      Result : out Slot;
      State  : out Answer;
      Status : out Status_Code)
   is
      K     : Positive;
      Fresh : Boolean := False;
   begin
      Result := (others => <>);
      State := Later;
      Find_List (Item, Lane, Choice, K, Status);
      while Status = Ok loop
         declare
            Mine  : Loaded_List renames Item.Lists (K);
            Count : constant Natural := Mine.List.Segments.Last_Index;
            First : constant Natural_64 := (if Count = 0 then 0 else Mine.List.Segments (1).Sequence);
         begin
            if Count > 0 and then Where.Index < First then
               Where.Index := First;
               State := Moved;
               return;
            elsif Count > 0 and then Where.Index - First < Natural_64 (Count) then
               declare
                  S : Playlists.Segment renames Mine.List.Segments (Positive (Where.Index - First + 1));
               begin
                  if S.Encryption = Playlists.Not_Supported then
                     Status := Protected_Content;
                     return;
                  end if;
                  Result :=
                    (Media        => S.Media,
                     Setup        => S.Initialisation,
                     Parent       => Mine.Final,
                     Start        => S.Start + Mine.Shift,
                     Length       => S.Duration,
                     Group        => S.Discontinuity,
                     Encrypted    => S.Encryption /= Playlists.Clear,
                     Key          => S.Key,
                     Vector       => (if S.Vector_Given then S.Vector else Playlists.Vector_Of (S.Sequence)),
                     Setup_Hidden => S.Map_Encrypted,
                     Setup_Key    => S.Map_Key,
                     Setup_Vector => S.Map_Vector,
                     others       => <>);
                  State := Found;
                  return;
               end;
            elsif Mine.List.Ended then
               State := Finished;
               return;
            elsif Fresh or else Ada.Real_Time.Clock < Mine.Due then
               --  A playlist that never grows is not waited for without end.
               if Ada.Real_Time.Clock - Mine.Changed_At > Dead_After (Item, Mine.List.Target) then
                  Status := Timed_Out;
               end if;
               return;
            end if;
            Fresh := True;
         end;
         Read_List (Item, K, Status);
      end loop;
   end Get_HLS;

   ------------------------------------------------------------------------------------------------------------
   --  DASH

   --  Nanoseconds since 1970 by this machine's clock.
   function Local_Time return Tick is
      use Ada.Calendar;
      Since : constant Duration := Clock - Formatting.Time_Of (1970, 1, 1, 0, 0, 0, Time_Zone => 0);
   begin
      return Tick (Long_Long_Float (Since) * 1_000.0) * 1_000_000;
   end Local_Time;

   --  The present on the presentation's own clock.
   function Present (Item : Presentation) return Tick is (Local_Time + Item.Clock - Item.Doc.Epoch);

   --  Learn the server's time.
   procedure Set_Clock (Item : in out Presentation) is
      Bytes : Downloads.Buffer;
      Final : Unbounded_String;
      S     : Status_Code;
      Time  : Tick;
      Good  : Boolean;
      Asked : Tick;
   begin
      Item.Clock := 0;
      for Source of Item.Doc.Clocks loop
         declare
            Scheme : constant String := To_String (Source.Scheme);
            Value  : constant String := To_String (Source.Value);
            Stop   : constant Natural := Index (Value & " ", " ");
            Where  : constant String :=
              Addresses.Resolve (To_String (Item.Address), Value (Value'First .. Stop - 1));
         begin
            Asked := Local_Time;
            Good := False;
            if Index (Scheme, "urn:mpeg:dash:utc:direct:") = 1 then
               Values.Get_Date (Value, Time, Good);
            elsif Index (Scheme, "urn:mpeg:dash:utc:http-xsdate:") = 1
              or else Index (Scheme, "urn:mpeg:dash:utc:http-iso:") = 1
            then
               Bytes.Last := 0;
               Downloads.Get
                 (Bytes, (Address => To_Unbounded_String (Where), others => <>), To_String (Item.Address), Item.Rules,
                  1_024, Final, S);
               if S = Ok then
                  Values.Get_Date (Trim (Downloads.Text (Bytes), Ada.Strings.Both), Time, Good);
               end if;
            elsif Index (Scheme, "urn:mpeg:dash:utc:http-head:") = 1 then
               declare
                  Head : Videolib.Internal.Network.Fetches.Fetch;
               begin
                  Videolib.Internal.Network.Fetches.Open
                    (Head, Where, Item.Rules.Set, S, To_String (Item.Rules.Origin), To_String (Item.Address),
                     Token => Item.Rules.Token);
                  if S = Ok then
                     Videolib.Internal.Network.Fetches.Get_Date (Head, Time, Good);
                     Videolib.Internal.Network.Fetches.Close (Head);
                  end if;
               end;
            end if;
            if Good then
               --  The answer was written somewhere between question and arrival.
               Item.Clock := Time - (Asked + Local_Time) / 2;
               return;
            end if;
         end;
      end loop;
   end Set_Clock;

   procedure Read_Manifest (Item : in out Presentation; Status : out Status_Code) is
      Bytes : Downloads.Buffer;
      Final : Unbounded_String;
      Doc   : Manifests.Manifest;
      Now   : Ada.Real_Time.Time;
      Where : constant Unbounded_String :=
        (if Item.Doc.Location = Null_Unbounded_String then Item.Address else Item.Doc.Location);
   begin
      Downloads.Get
        (Bytes, (Address => Where, others => <>), To_String (Item.Address), Item.Rules, Item.Rules.Set.Max_Document,
         Final, Status);
      if Status = Ok then
         Manifests.Parse (Downloads.Text (Bytes), To_String (Final), Doc, Status);
      end if;
      Now := Ada.Real_Time.Clock;
      if Status = Ok then
         Item.Doc := Doc;
         Item.Failures := 0;
         Item.Due := Now + Span (Tick'Max (Doc.Update_Period, Second));
      else
         Item.Failures := Item.Failures + 1;
         if Item.Failures <= Item.Rules.Set.Retries and then Status /= Cancelled then
            Item.Due := Now + Span (Second);
            Status := Ok;
         end if;
      end if;
   end Read_Manifest;

   --  The set of a period that belongs to a lane, 0 for none.
   function Set_For (Item : Presentation; Period : Positive; Lane : Lane_Kind) return Natural is
      Best       : Natural := 0;
      Best_Score : Integer := -1;
      Score      : Integer;
   begin
      for K in 1 .. Item.Doc.Periods (Period).Sets.Last_Index loop
         declare
            Set   : Manifests.Content_Set renames Item.Doc.Periods (Period).Sets (K);
            Codec : constant Codec_Id := Codec_In (To_String (Set.Representations (1).Codecs), Lane);
         begin
            if Set.Kind = (if Lane = Pictures then Manifests.Video else Manifests.Audio) and then Usable (Codec) then
               Score := (if Is_Language (Set.Language, Item.Language) then 8 else 0) + (if Set.Is_Main then 4 else 0)
                 + (if Set.Is_Alternative then 0 else 2) + (if Codec /= Unknown_Codec then 1 else 0);
               if Score > Best_Score then
                  Best := K;
                  Best_Score := Score;
               end if;
            end if;
         end;
      end loop;
      return Best;
   end Set_For;

   --  The representation of a set that is a choice, or the most similar one.
   function Match (Set : Manifests.Content_Set; Wanted : Choice) return Positive is
      function Apart (Bandwidth : Natural_64) return Natural_64 is
        (if Bandwidth > Wanted.Bandwidth then Bandwidth - Wanted.Bandwidth else Wanted.Bandwidth - Bandwidth);
      Best : Positive := 1;
   begin
      for K in 1 .. Set.Representations.Last_Index loop
         if Set.Representations (K).Id = Wanted.Id then
            return K;
         elsif Apart (Set.Representations (K).Bandwidth) < Apart (Set.Representations (Best).Bandwidth) then
            Best := K;
         end if;
      end loop;
      return Best;
   end Match;

   procedure Open_DASH (Item : in out Presentation; Status : in out Status_Code) is
      K : Natural;
   begin
      for Set of Item.Doc.Periods (1).Sets loop
         if Set.Kind = Manifests.Audio then
            Add_Language (Item, Set.Language);
         end if;
      end loop;
      for Lane in Lane_Kind loop
         K := Set_For (Item, 1, Lane);
         if K > 0 then
            for R of Item.Doc.Periods (1).Sets (K).Representations loop
               Item.Lanes (Lane).Append
                 (Choice'
                    (Bandwidth => R.Bandwidth, Width => R.Width, Height => R.Height, Codecs => R.Codecs, Id => R.Id,
                     Language  => Item.Doc.Periods (1).Sets (K).Language, others => <>));
            end loop;
            Sort_Out (Item.Lanes (Lane), Lane);
         end if;
      end loop;
      if Item.Lanes (Pictures).Is_Empty then
         Status := Unsupported_Codec;
         return;
      end if;
      if Item.Doc.Is_Live then
         Set_Clock (Item);
         Item.Base :=
           (if Item.Doc.Has_Depth
            then Tick'Max (Item.Doc.Periods (1).Start, Present (Item) - Item.Doc.Depth)
            else Item.Doc.Periods (1).Start);
      end if;
   end Open_DASH;

   --  Read the index of a representation in one file, and describe its segments by a list and a timeline.
   procedure Divide
     (Item : in out Presentation; Source : Manifests.Representation; Into : out Manifests.Representation;
      Status : out Status_Code)
   is
      package FI renames Videolib.Internal.Network.File_Indexes;
      Bytes  : Downloads.Buffer;
      Head   : Downloads.Buffer;
      Final  : Unbounded_String;
      Scale  : Natural_64;
      Pieces : FI.Piece_Vectors.Vector;
      Start  : Byte_Count := 0;
      Need   : Byte_Count := 262_144;
      Where  : Playlists.Resource := (Address => Source.Base, others => <>);
      Maximum : constant Byte_Count := Item.Rules.Set.Max_Document;
      First_Units : Natural_64 := 0;

      procedure Fetch (Into_Buffer : in out Downloads.Buffer; First, Count : Byte_Count) is
      begin
         Where.First := First;
         Where.Count := Count;
         Into_Buffer.Last := 0;
         Downloads.Get (Into_Buffer, Where, To_String (Item.Address), Item.Rules, Maximum, Final, Status);
         if Status = Truncated and then Into_Buffer.Last > 0 then
            --  The file is shorter.
            Status := Ok;
         end if;
      end Fetch;

      --  Replace indexes of indexes by what they name.
      procedure Unfold (Depth : Natural) is
         Flat  : FI.Piece_Vectors.Vector;
         Below : FI.Piece_Vectors.Vector;
         Ignored_Start, Ignored_Need : Byte_Count;
         My_Scale : Natural_64;
      begin
         if not (for some P of Pieces => P.Nested) then
            return;
         elsif Depth = 0 then
            Status := Malformed;
            return;
         end if;
         for P of Pieces loop
            if P.Nested then
               Fetch (Bytes, P.First, P.Count);
               exit when Status /= Ok;
               FI.Read_Boxes
                 (Bytes.Data (1 .. Bytes.Last), P.First, My_Scale, Below, Ignored_Start, Ignored_Need, Status);
               Status := (if Status = Ok and then My_Scale = Scale then Ok elsif Status = Over_Limit then Status
                          else Malformed);
               exit when Status /= Ok;
               for B of Below loop
                  Flat.Append (B);
               end loop;
            else
               Flat.Append (P);
            end if;
            if Flat.Length > Manifests.Max_Runs then
               Status := Over_Limit;
               exit;
            end if;
         end loop;
         Pieces := Flat;
         if Status = Ok then
            Unfold (Depth - 1);
         end if;
      end Unfold;
   begin
      Into := Source;
      Into.Has_Last := False;
      Into.First_Number := 1;
      Into.Runs.Clear;
      Into.List.Clear;
      if Index (To_String (Source.Media_Type), "webm") > 0 then
         if Source.Index.Count = 0 then
            Status := Unsupported_Feature;
            return;
         end if;
         Fetch (Head, 0, (if Source.Initialisation.Count > 0
                          then Source.Initialisation.First + Source.Initialisation.Count else 65_536));
         if Status = Ok then
            Fetch (Bytes, Source.Index.First, Source.Index.Count);
         end if;
         if Status = Ok then
            FI.Read_Cues (Head.Data (1 .. Head.Last), Bytes.Data (1 .. Bytes.Last), Scale, Pieces, Status);
         end if;
      elsif Source.Index.Count > 0 then
         Fetch (Bytes, Source.Index.First, Source.Index.Count);
         if Status = Ok then
            FI.Read_Boxes (Bytes.Data (1 .. Bytes.Last), Source.Index.First, Scale, Pieces, Start, Need, Status);
         end if;
      else
         loop
            Fetch (Bytes, 0, Byte_Count'Min (Need, Maximum));
            exit when Status /= Ok;
            FI.Read_Boxes (Bytes.Data (1 .. Bytes.Last), 0, Scale, Pieces, Start, Need, Status);
            exit when Status /= Need_Input or else Byte_Count (Bytes.Last) >= Maximum
              or else Need <= Byte_Count (Bytes.Last) or else Byte_Count (Bytes.Last) < Where.Count;
         end loop;
         if Status in Unknown_Format | Need_Input then
            --  No index: the file is a single segment.
            Into.Addressing := Manifests.Listed;
            Into.Length := 0;
            Into.List.Append (Playlists.Resource'(Address => Source.Base, others => <>));
            Into.Initialisation := (others => <>);
            Status := Ok;
            return;
         end if;
      end if;
      if Status = Ok then
         Unfold (4);
      end if;
      if Status /= Ok then
         Status := (if Status in Unknown_Format | Need_Input then Malformed else Status);
         return;
      end if;
      if Into.Initialisation.Address = Null_Unbounded_String then
         Into.Initialisation :=
           (Address => Source.Base, First => 0, Count => (if Start > 0 then Start else Pieces (1).First));
      end if;
      --  The offset is written in the manifest's units.
      First_Units := Natural_64 (Long_Long_Float (Source.Offset) * Long_Long_Float (Scale)
                                 / Long_Long_Float (Source.Scale));
      Into.Offset := (if Scale = Source.Scale then Source.Offset else First_Units);
      Into.Scale := Scale;
      Into.Addressing := Manifests.Timed;
      for K in 1 .. Pieces.Last_Index loop
         Into.List.Append
           (Playlists.Resource'(Address => Source.Base, First => Pieces (K).First, Count => Pieces (K).Count));
         Into.Runs.Append
           (Manifests.Run'
              (Position => Natural_64 (K - 1), Time => Pieces (K).Time,
               Length   => (if Pieces (K).Length > 0 then Pieces (K).Length else Natural_64 (10 * Scale)), Count => 1));
      end loop;
   end Divide;

   --  The number of the file in Divided for a representation, whose index is read when it was not.
   procedure Find_File
     (Item : in out Presentation; Period, Set, Rep : Positive; Lane : Lane_Kind; K : out Positive;
      Status : out Status_Code)
   is
      P   : constant Tick := Item.Doc.Periods (Period).Start;
      One : Divided_File;
   begin
      Status := Ok;
      for J in 1 .. Item.Divided.Last_Index loop
         if Item.Divided (J).Period = P and then Item.Divided (J).Lane = Lane
           and then Item.Divided (J).Id = Item.Doc.Periods (Period).Sets (Set).Representations (Rep).Id
         then
            K := J;
            return;
         end if;
      end loop;
      K := 1;
      One.Period := P;
      One.Lane := Lane;
      One.Id := Item.Doc.Periods (Period).Sets (Set).Representations (Rep).Id;
      Divide (Item, Item.Doc.Periods (Period).Sets (Set).Representations (Rep), One.Item, Status);
      if Status = Ok then
         if Item.Divided.Length >= Max_Lists then
            Item.Divided.Delete_First;
         end if;
         Item.Divided.Append (One);
         K := Item.Divided.Last_Index;
      end if;
   end Find_File;

   --  The period at a time.
   function Period_At (Item : Presentation; Time : Tick) return Positive is
      Result : Positive := 1;
   begin
      for K in 1 .. Item.Doc.Periods.Last_Index loop
         Result := (if Item.Doc.Periods (K).Start <= Time then K else Result);
      end loop;
      return Result;
   end Period_At;

   --  Look a segment up in a representation of any kind.
   procedure Look_Up
     (Item   : in out Presentation;
      Period : Positive;
      Set    : Positive;
      Lane   : Lane_Kind;
      Choice : Positive;
      By_Time : Boolean;
      Time   : Tick;
      Index  : in out Natural_64;
      Limit  : Tick;
      Known  : out Boolean;
      Result : out Manifests.Segment;
      Setup  : out Playlists.Resource;
      Offset : out Tick;
      Early  : out Tick;
      Status : out Status_Code)
   is
      Rep : constant Positive := Match (Item.Doc.Periods (Period).Sets (Set), Item.Lanes (Lane) (Choice));

      procedure Use_It (R : Manifests.Representation) is
      begin
         if By_Time then
            Index := Manifests.Position_At (R, Time);
         end if;
         Manifests.Find (R, Index, Limit, Known, Result);
         Setup := R.Initialisation;
         Early := R.Early;
         Offset := (Tick (R.Offset / R.Scale) * Second + Tick (R.Offset mod R.Scale) * Second / Tick (R.Scale));
      end Use_It;
      K : Positive;
   begin
      Known := False;
      Result := (others => <>);
      Setup := (others => <>);
      Offset := 0;
      Early := 0;
      Status := Ok;
      if Item.Doc.Periods (Period).Sets (Set).Representations (Rep).Is_Protected then
         Status := Protected_Content;
      elsif Item.Doc.Periods (Period).Sets (Set).Representations (Rep).Addressing = Manifests.Single then
         Find_File (Item, Period, Set, Rep, Lane, K, Status);
         if Status = Ok then
            Use_It (Item.Divided (K).Item);
         end if;
      else
         Use_It (Item.Doc.Periods (Period).Sets (Set).Representations (Rep));
      end if;
   end Look_Up;

   procedure Get_DASH
     (Item   : in out Presentation;
      Lane   : Lane_Kind;
      Choice : Positive;
      Where  : in out Place;
      Result : out Slot;
      State  : out Answer;
      Status : out Status_Code)
   is
      Fresh  : Boolean := False;
      K      : Natural;
      Set    : Natural;
      Limit  : Tick;
      Known  : Boolean;
      Got    : Manifests.Segment;
      Setup  : Playlists.Resource;
      Offset : Tick;
      Early  : Tick;
      Now    : Tick;
      Start  : Tick;
   begin
      Result := (others => <>);
      State := Later;
      Status := Ok;
      if Item.Doc.Is_Live and then Item.Doc.Updates and then Ada.Real_Time.Clock >= Item.Due then
         Read_Manifest (Item, Status);
         Fresh := True;
         if Status /= Ok then
            return;
         end if;
      end if;
      loop
         --  The period, or the first one after it when it is gone.
         K := 0;
         for J in 1 .. Item.Doc.Periods.Last_Index loop
            if Item.Doc.Periods (J).Start >= Where.Part then
               K := J;
               exit;
            end if;
         end loop;
         if K = 0 then
            State := (if Item.Doc.Is_Live and then Item.Doc.Updates then Later else Finished);
            return;
         elsif Item.Doc.Periods (K).Start /= Where.Part then
            Where := (Part => Item.Doc.Periods (K).Start, Index => 0);
         end if;
         Start := Item.Doc.Periods (K).Start;
         Now := (if Item.Doc.Is_Live then Present (Item) else 0);
         Limit := (if Item.Doc.Periods (K).Has_Length then Item.Doc.Periods (K).Length
                   elsif Item.Doc.Is_Live then Tick'Max (0, Now - Start) + Values.Longest / 366
                   else Values.Longest);
         Set := Set_For (Item, K, Lane);
         Known := False;
         if Set > 0 then
            Look_Up
              (Item, K, Set, Lane, Choice, False, 0, Where.Index, Limit, Known, Got, Setup, Offset, Early, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
         if Known then
            if Item.Doc.Is_Live then
               if Start + Got.Start + Got.Length > Now + Early then
                  return;
               elsif Item.Doc.Has_Depth and then Start + Got.Start + 2 * Got.Length < Now - Item.Doc.Depth then
                  declare
                     Index : Natural_64 := 0;
                  begin
                     Look_Up (Item, K, Set, Lane, Choice, True, Now - Item.Doc.Depth - Start + Got.Length, Index, Limit,
                              Known, Got, Setup, Offset, Early, Status);
                     if Status = Ok and then Known and then Index > Where.Index then
                        Where.Index := Index;
                        State := Moved;
                        return;
                     end if;
                  end;
                  Status := Timed_Out;
                  return;
               end if;
            end if;
            Result :=
              (Media      => Got.Media,
               Setup      => Setup,
               Parent     => Item.Address,
               Start      => Start + Got.Start - Item.Base,
               Length     => Got.Length,
               Group      => Natural_64 (Tick'Max (0, Start)),
               Has_Shift  => True,
               Shift      => Offset - Start + Item.Base,
               Until_Time => (if Item.Doc.Periods (K).Has_Length
                              then Start + Item.Doc.Periods (K).Length - Item.Base else Tick'Last),
               others     => <>);
            State := Found;
            return;
         elsif K < Item.Doc.Periods.Last_Index then
            Where := (Part => Item.Doc.Periods (K + 1).Start, Index => 0);
         elsif not Item.Doc.Is_Live
           or else (not Item.Doc.Updates and then (Item.Doc.Periods (K).Has_Length and then Now > Start + Limit))
         then
            State := Finished;
            return;
         elsif Fresh or else not Item.Doc.Updates or else Ada.Real_Time.Clock < Item.Due then
            return;
         else
            Read_Manifest (Item, Status);
            Fresh := True;
            if Status /= Ok then
               return;
            end if;
         end if;
      end loop;
   end Get_DASH;

   ------------------------------------------------------------------------------------------------------------

   procedure Open
     (Item     : in out Presentation;
      Address  : String;
      Rules    : Videolib.Internal.Network.Downloads.Context;
      Language : String;
      Status   : out Status_Code)
   is
      Bytes : Downloads.Buffer;
      Final : Unbounded_String;
      List  : Playlists.Playlist;
      K     : Positive;
   begin
      Item.Rules := Rules;
      Item.Rules.Origin := To_Unbounded_String (Address);
      Item.Language := To_Unbounded_String (Language);
      Item.Lanes := [others => Choice_Vectors.Empty_Vector];
      Item.Tongues := Null_Unbounded_String;
      Item.Lists.Clear;
      Item.Divided.Clear;
      Item.Doc := (others => <>);
      Item.Base := 0;
      Item.Failures := 0;
      Downloads.Get
        (Bytes, (Address => To_Unbounded_String (Address), others => <>), "", Item.Rules, Rules.Set.Max_Document, Final,
         Status);
      if Status /= Ok then
         return;
      end if;
      Item.Address := Final;
      Playlists.Parse (Downloads.Text (Bytes), To_String (Final), List, Status);
      Item.Manifold := Status = Unknown_Format;
      if Item.Manifold then
         Manifests.Parse (Downloads.Text (Bytes), To_String (Final), Item.Doc, Status);
         Item.Due := Ada.Real_Time.Clock + Span (Tick'Max (Item.Doc.Update_Period, Second));
         if Status = Ok then
            Open_DASH (Item, Status);
         end if;
      elsif Status = Ok and then List.Is_Master then
         Open_HLS (Item, List, Status);
      elsif Status = Ok then
         Item.Lanes (Pictures).Append (Choice'(Address => Final, others => <>));
      end if;
      if Status = Ok and then not Item.Manifold then
         Find_List (Item, Pictures, 1, K, Status);
      end if;
   end Open;

   function Is_Live (Item : Presentation) return Boolean is
     (if Item.Manifold then Item.Doc.Is_Live
      else (for some L of Item.Lists => L.Final /= Null_Unbounded_String and then not L.List.Ended));

   function Sound_For (Item : Presentation; Picture : Positive; Budget : Natural_64) return Positive is
      Best : Positive := 1;
      All_Sounds : Choice_Vectors.Vector renames Item.Lanes (Sound);
   begin
      if not Item.Manifold then
         for K in 1 .. All_Sounds.Last_Index loop
            if All_Sounds (K).Sound_Group = Item.Lanes (Pictures) (Picture).Sound_Group then
               return K;
            end if;
         end loop;
         return 1;
      end if;
      for K in 2 .. All_Sounds.Last_Index loop
         if (All_Sounds (K).Bandwidth <= Budget
             and then (All_Sounds (K).Bandwidth > All_Sounds (Best).Bandwidth
                       or else All_Sounds (Best).Bandwidth > Budget))
           or else (All_Sounds (Best).Bandwidth > Budget
                    and then All_Sounds (K).Bandwidth < All_Sounds (Best).Bandwidth)
         then
            Best := K;
         end if;
      end loop;
      return Best;
   end Sound_For;

   function Length (Item : Presentation) return Tick is
   begin
      if Is_Live (Item) then
         return 0;
      elsif Item.Manifold then
         declare
            Last : Manifests.Period renames Item.Doc.Periods (Item.Doc.Periods.Last_Index);
         begin
            return (if Last.Has_Length then Last.Start + Last.Length - Item.Base else 0);
         end;
      end if;
      for L of Item.Lists loop
         if L.Address = Item.Lanes (Pictures) (1).Address then
            return L.List.Length + L.Shift;
         end if;
      end loop;
      return 0;
   end Length;

   procedure Get_Start (Item : in out Presentation; Choice : Positive; Time : out Tick) is
      K      : Positive;
      Status : Status_Code;
      Delay_Time : Tick;
   begin
      Time := 0;
      if Item.Manifold then
         if Item.Doc.Is_Live then
            --  Without a suggestion, three segments of the usual length.
            Delay_Time := (if Item.Doc.Has_Delay then Item.Doc.Suggested_Delay
                           else Tick'Max (10 * Second, 2 * Item.Doc.Least_Buffer));
            Time := Tick'Max (0, Present (Item) - Delay_Time - Item.Base);
         end if;
         return;
      end if;
      Find_List (Item, Pictures, Choice, K, Status);
      if Status /= Ok or else Item.Lists (K).List.Segments.Is_Empty then
         return;
      end if;
      declare
         Mine  : Loaded_List renames Item.Lists (K);
         First : constant Tick := Mine.Shift;
         Past  : constant Tick := Mine.Shift + Mine.List.Length;
      begin
         if Mine.List.Start_Given then
            Time := (if Mine.List.Start_At >= 0 then First else Past) + Mine.List.Start_At;
         elsif not Mine.List.Ended and then not Mine.List.Growing then
            Time := Past - 3 * Mine.List.Target;
         end if;
         Time := Tick'Max (First, Tick'Min (Time, Past));
         if not Mine.List.Ended then
            Time := Mine.List.Segments (Segment_At (Mine, Time)).Start + Mine.Shift;
         end if;
      end;
   end Get_Start;

   procedure Locate
     (Item   : in out Presentation;
      Lane   : Lane_Kind;
      Choice : Positive;
      Time   : Tick;
      Where  : out Place;
      Status : out Status_Code)
   is
      K : Positive;
   begin
      Where := (others => <>);
      if not Item.Manifold then
         Find_List (Item, Lane, Choice, K, Status);
         if Status = Ok and then not Item.Lists (K).List.Segments.Is_Empty then
            Where.Index := Item.Lists (K).List.Segments (Segment_At (Item.Lists (K), Time)).Sequence;
         end if;
         return;
      end if;
      Status := Ok;
      K := Period_At (Item, Tick'Max (0, Time) + Item.Base);
      Where.Part := Item.Doc.Periods (K).Start;
      declare
         Set    : constant Natural := Set_For (Item, K, Lane);
         Known  : Boolean;
         Got    : Manifests.Segment;
         Setup  : Playlists.Resource;
         Offset : Tick;
         Early  : Tick;
      begin
         if Set > 0 then
            Look_Up (Item, K, Set, Lane, Choice, True, Tick'Max (0, Time) + Item.Base - Where.Part, Where.Index,
                     Tick'Last, Known, Got, Setup, Offset, Early, Status);
         end if;
      end;
   end Locate;

   procedure Get
     (Item   : in out Presentation;
      Lane   : Lane_Kind;
      Choice : Positive;
      Where  : in out Place;
      Result : out Slot;
      State  : out Answer;
      Status : out Status_Code) is
   begin
      if Item.Manifold then
         Get_DASH (Item, Lane, Choice, Where, Result, State, Status);
      else
         Get_HLS (Item, Lane, Choice, Where, Result, State, Status);
      end if;
   end Get;

end Videolib.Internal.Network.Presentations;
