with Ada.Containers;
with Ada.Strings.Fixed;
with Videolib.Internal.Network.Addresses;
with Videolib.Internal.Network.Markup;
with Videolib.Internal.Network.Values;

package body Videolib.Internal.Network.Manifests is

   use Ada.Strings.Fixed;
   use Videolib.Internal.Network.Values;
   use type Ada.Containers.Count_Type;

   --  Units of a scale as nanoseconds; what is too long becomes the longest there is.
   function Nanoseconds (Units, Scale : Natural_64) return Tick is
     (if Units / Scale > 9_000_000_000 then 9_000_000_001 * Second
      else Tick (Units / Scale) * Second + Tick (Units mod Scale) * Second / Tick (Scale));

   --  The other way, rounded down.
   function Units (Time : Tick; Scale : Natural_64) return Natural_64 is
      Whole : constant Natural_64 := Natural_64 (Time / Second);
   begin
      if Whole > Natural_64'Last / Scale - 1 then
         return Natural_64'Last;
      end if;
      return Whole * Scale + Natural_64 (Time mod Second) * Scale / Second;
   end Units;

   --  Fill in a template. Good is False when it breaks the rules, or uses a time where there is none.
   procedure Expand
     (Template  : String;
      Item      : Representation;
      Number    : Natural_64;
      Time      : Natural_64;
      Segments  : Boolean;
      Has_Time  : Boolean;
      Result    : out Unbounded_String;
      Good      : out Boolean)
   is
      Next : Positive := Template'First;
      Mark : Natural;
      Stop : Natural;

      procedure Add (Value : Natural_64; Form : String) is
         Digits_Only : constant String := Trim (Value'Image, Ada.Strings.Both);
         Width       : Natural_64 := 1;
      begin
         if Form'Length > 0 then
            --  %0<width>d
            Good := Form'Length in 4 .. 5 and then Form (Form'First .. Form'First + 1) = "%0"
              and then Form (Form'Last) = 'd';
            if Good then
               Get_Integer (Form (Form'First + 2 .. Form'Last - 1), Width, Good);
            end if;
         end if;
         if Good then
            if Width > Digits_Only'Length then
               Append (Result, String'(Natural (Width - Digits_Only'Length) * '0'));
            end if;
            Append (Result, Digits_Only);
         end if;
      end Add;
   begin
      Result := Null_Unbounded_String;
      Good := True;
      while Good and then Next <= Template'Last loop
         Mark := Index (Template (Next .. Template'Last), "$");
         if Mark = 0 then
            Append (Result, Template (Next .. Template'Last));
            exit;
         end if;
         Append (Result, Template (Next .. Mark - 1));
         Stop := (if Mark = Template'Last then 0 else Index (Template (Mark + 1 .. Template'Last), "$"));
         if Stop = 0 then
            Good := False;
            exit;
         end if;
         declare
            Word    : constant String := Template (Mark + 1 .. Stop - 1);
            Percent : constant Natural := Index (Word, "%");
            Name    : constant String := Word (Word'First .. (if Percent = 0 then Word'Last else Percent - 1));
            Form    : constant String := (if Percent = 0 then "" else Word (Percent .. Word'Last));
         begin
            if Word = "" then
               Append (Result, '$');
            elsif Name = "RepresentationID" then
               Good := Form = "";
               Append (Result, Item.Id);
            elsif Name = "Bandwidth" then
               Add (Item.Bandwidth, Form);
            elsif Name = "Number" and then Segments then
               Add (Number, Form);
            elsif Name = "Time" and then Segments and then Has_Time then
               Add (Time, Form);
            else
               Good := False;
            end if;
         end;
         Next := Stop + 1;
      end loop;
   end Expand;

   procedure Find
     (Item     : Representation;
      Position : Natural_64;
      Limit    : Tick;
      Found    : out Boolean;
      Result   : out Segment)
   is
      Time   : Natural_64 := 0;
      Length : Natural_64 := Item.Length;
      Number : Natural_64;
      Offset : constant Tick := Nanoseconds (Item.Offset, Item.Scale);
      Words  : Unbounded_String;
   begin
      Result := (others => <>);
      Found := Item.Addressing /= Single and then Position <= Natural_64'Last - Item.First_Number;
      if not Found then
         return;
      end if;
      Number := Item.First_Number + Position;
      Found := not Item.Has_Last or else Number <= Item.Last_Number;
      case Item.Addressing is
         when Timed =>
            declare
               Low  : Natural := 1;
               High : Natural := Item.Runs.Last_Index;
               Mid  : Positive;
               One  : Run;
            begin
               if High = 0 then
                  Found := False;
                  return;
               end if;
               while Low < High loop
                  Mid := (Low + High + 1) / 2;
                  if Item.Runs (Mid).Position <= Position then
                     Low := Mid;
                  else
                     High := Mid - 1;
                  end if;
               end loop;
               One := Item.Runs (Low);
               Found := Found and then (One.Count = 0 or else Position - One.Position < One.Count)
                 and then Position - One.Position <= (Natural_64'Last - One.Time) / One.Length;
               if not Found then
                  return;
               end if;
               Time := One.Time + (Position - One.Position) * One.Length;
               Length := One.Length;
            end;
            Result.Start := Nanoseconds (Time, Item.Scale) - Offset;
            Result.Length := Nanoseconds (Length, Item.Scale);
         when others =>
            --  A single listed segment may have no length: it lasts as long as the period.
            if Length = 0 then
               Found := Found and then Position = 0;
               Result.Length := Limit;
            elsif Position > (Natural_64'Last - 1) / Length - 1 then
               Found := False;
            else
               Result.Start := Nanoseconds (Position * Length, Item.Scale);
               Result.Length := Nanoseconds ((Position + 1) * Length, Item.Scale) - Result.Start;
            end if;
      end case;
      --  Listed segments may begin later than their equal lengths say, so the one after the last is taken too.
      Found := Found
        and then Result.Start - (if Item.List.Is_Empty or else Length = 0 then 0 else Result.Length) < Limit;
      if not Found then
         return;
      end if;
      if not Item.List.Is_Empty then
         Found := Position < Natural_64 (Item.List.Length);
         if Found then
            Result.Media := Item.List (Positive (Position + 1));
         end if;
      else
         Expand (To_String (Item.Template), Item, Number, Time, True, Item.Addressing = Timed, Words, Found);
         if Found then
            Result.Media.Address :=
              To_Unbounded_String (Addresses.Resolve (To_String (Item.Base), To_String (Words)));
         end if;
      end if;
   end Find;

   function Position_At (Item : Representation; Time : Tick) return Natural_64 is
      From : constant Tick := Tick'Max (Time, 0);
      Unit : Natural_64;
   begin
      if Item.Addressing /= Timed then
         return (if Item.Length = 0 then 0 else Units (From, Item.Scale) / Item.Length);
      elsif Item.Runs.Is_Empty then
         return 0;
      end if;
      Unit := Units (From, Item.Scale);
      Unit := (if Unit > Natural_64'Last - Item.Offset then Natural_64'Last else Unit + Item.Offset);
      declare
         Low  : Positive := 1;
         High : Positive := Item.Runs.Last_Index;
         Mid  : Positive;
         One  : Run;
      begin
         while Low < High loop
            Mid := (Low + High + 1) / 2;
            if Item.Runs (Mid).Time <= Unit then
               Low := Mid;
            else
               High := Mid - 1;
            end if;
         end loop;
         One := Item.Runs (Low);
         if Unit < One.Time then
            return One.Position;
         end if;
         declare
            Steps : constant Natural_64 := (Unit - One.Time) / One.Length;
         begin
            if One.Count > 0 and then Steps >= One.Count then
               --  In a gap, or behind the end: the next one.
               return One.Position + One.Count;
            end if;
            return One.Position + Natural_64'Min (Steps, Natural_64'Last - One.Position);
         end;
      end;
   end Position_At;

   ------------------------------------------------------------------------------------------------------------

   procedure Parse
     (Text    : String;
      Address : String;
      Item    : out Manifest;
      Status  : out Videolib.Status_Code)
   is
      Doc : Markup.Document;

      --  The elements in which a value may be given, the outermost first; 0 for none.
      type Level_List is array (1 .. 3) of Natural;

      procedure Fail (Why : Status_Code := Malformed) is
      begin
         if Status = Ok then
            Status := Why;
         end if;
      end Fail;

      --  Attributes of a kind; without them, Default. A value that cannot be read is a failure.
      function Number_Of (Node : Positive; Name : String; Default : Natural_64 := 0) return Natural_64 is
         Value : Natural_64;
         Good  : Boolean;
      begin
         if not Markup.Has (Doc, Node, Name) then
            return Default;
         end if;
         Get_Integer (Markup.Value (Doc, Node, Name), Value, Good);
         if not Good then
            Fail;
            return Default;
         end if;
         return Value;
      end Number_Of;

      procedure Duration_Of (Node : Positive; Name : String; Given : out Boolean; Value : out Tick) is
         Good : Boolean;
      begin
         Given := Markup.Has (Doc, Node, Name);
         Value := 0;
         if Given then
            Get_Duration (Markup.Value (Doc, Node, Name), Value, Good);
            if not Good then
               Fail;
            end if;
         end if;
      end Duration_Of;

      function Inner (Levels : Level_List; Name : String; Default : String := "") return String is
      begin
         for Node of reverse Levels loop
            if Node > 0 and then Markup.Has (Doc, Node, Name) then
               return Markup.Value (Doc, Node, Name);
            end if;
         end loop;
         return Default;
      end Inner;

      function Inner_Number (Levels : Level_List; Name : String; Default : Natural_64) return Natural_64 is
      begin
         for Node of reverse Levels loop
            if Node > 0 and then Markup.Has (Doc, Node, Name) then
               return Number_Of (Node, Name, Default);
            end if;
         end loop;
         return Default;
      end Inner_Number;

      function Inner_Child (Levels : Level_List; Name : String) return Natural is
         Child : Natural;
      begin
         for Node of reverse Levels loop
            if Node > 0 then
               Child := Markup.Child (Doc, Node, Name);
               if Child > 0 then
                  return Child;
               end if;
            end if;
         end loop;
         return 0;
      end Inner_Child;

      --  The base address inside Node.
      function Base_In (Node : Positive; Outer : String) return String is
         Child : constant Natural := Markup.Child (Doc, Node, "BaseURL");
      begin
         return (if Child = 0 then Outer else Addresses.Resolve (Outer, Markup.Text (Doc, Child)));
      end Base_In;

      --  How much earlier than by the clock segments are there, as a BaseURL or a segment element says.
      function Early_In (Node : Natural) return Tick is
         Value : Tick;
         Good  : Boolean;
      begin
         if Node = 0 or else not Markup.Has (Doc, Node, "availabilityTimeOffset") then
            return 0;
         elsif Markup.Value (Doc, Node, "availabilityTimeOffset") = "INF" then
            return Longest;
         end if;
         Get_Seconds (Markup.Value (Doc, Node, "availabilityTimeOffset"), Value, Good);
         return (if Good then Value else 0);
      end Early_In;

      --  "first-last" as in HTTP.
      procedure Get_Bytes (Words : String; Result : in out Playlists.Resource) is
         Dash : constant Natural := Index (Words, "-");
         A, B : Natural_64 := 0;
         Good : Boolean;
      begin
         if Words = "" then
            return;
         end if;
         Good := Dash > 0;
         if Good then
            Get_Integer (Words (Words'First .. Dash - 1), A, Good);
         end if;
         if Good and then Dash < Words'Last then
            Get_Integer (Words (Dash + 1 .. Words'Last), B, Good);
            Good := Good and then B >= A and then B < Natural_64'Last;
            if Good then
               Result.Count := Byte_Count (B - A + 1);
            end if;
         end if;
         if Good then
            Result.First := Byte_Count (A);
         else
            Fail;
         end if;
      end Get_Bytes;

      --  Whether an essential property forbids the use of Node.
      function Not_Known (Node : Positive) return Boolean is
         Child : Natural := Markup.Child (Doc, Node, "EssentialProperty");
      begin
         while Child > 0 loop
            --  Colour descriptions are in the streams as well.
            if Index (Markup.Value (Doc, Child, "schemeIdUri"), "urn:mpeg:mpegB:cicp:") /= 1 then
               return True;
            end if;
            Child := Markup.Next (Doc, Child, "EssentialProperty");
         end loop;
         return False;
      end Not_Known;

      --  Whether Node is to be fetched from elsewhere; one that resolves to nothing is left out by Skip.
      procedure Check_Link (Node : Positive; Skip : out Boolean) is
         Link : constant String := Markup.Value (Doc, Node, "xlink:href");
      begin
         Skip := Link = "urn:mpeg:dash:resolve-to-zero:2013";
         if Link /= "" and then not Skip then
            Fail (Unsupported_Feature);
         end if;
      end Check_Link;

      procedure Read_Timeline (Node : Positive; Result : in out Representation) is
         S        : Natural := Markup.Child (Doc, Node, "S");
         Time     : Natural_64 := 0;
         Position : Natural_64 := 0;
         One      : Run;
         Open     : Boolean := False;
      begin
         while S > 0 and then Status = Ok loop
            if Result.Runs.Length >= Max_Runs then
               Fail (Over_Limit);
               return;
            end if;
            One := (Position => Position, Time => Number_Of (S, "t", Time), Length => Number_Of (S, "d"), Count => 1);
            if One.Length = 0 or else (One.Time < Time and then not Open) then
               Fail;
               return;
            end if;
            if Open then
               --  The last run fills the time up to here.
               declare
                  Before : Run renames Result.Runs (Result.Runs.Last_Index);
               begin
                  if not Markup.Has (Doc, S, "t") or else One.Time <= Before.Time then
                     Fail;
                     return;
                  end if;
                  Before.Count := (One.Time - Before.Time - 1) / Before.Length + 1;
                  Position := Before.Position + Before.Count;
                  One.Position := Position;
               end;
               Open := False;
            end if;
            declare
               Repeat : constant String := Markup.Value (Doc, S, "r", "0");
            begin
               if Repeat'Length > 1 and then Repeat (Repeat'First) = '-' then
                  Open := True;
                  One.Count := 0;
               else
                  One.Count := Number_Of (S, "r");
                  if One.Count >= 2 ** 40 or else One.Count + 1 > (Natural_64'Last - One.Time) / One.Length then
                     Fail (Over_Limit);
                     return;
                  end if;
                  One.Count := One.Count + 1;
                  Position := Position + One.Count;
                  Time := One.Time + One.Count * One.Length;
               end if;
            end;
            Result.Runs.Append (One);
            S := Markup.Next (Doc, S, "S");
         end loop;
      end Read_Timeline;

      procedure Read_Segments (Holders : Level_List; Result : in out Representation) is

         function Elements (Name : String) return Level_List is
           [for K in Level_List'Range => (if Holders (K) = 0 then 0 else Markup.Child (Doc, Holders (K), Name))];

         Templates : constant Level_List := Elements ("SegmentTemplate");
         Lists     : constant Level_List := Elements ("SegmentList");
         Bases     : constant Level_List := Elements ("SegmentBase");
         Levels    : Level_List;
         Base      : constant String := To_String (Result.Base);
         Child     : Natural;
         Good      : Boolean;
         Words     : Unbounded_String;
      begin
         --  The innermost level that has one of them decides.
         for K in reverse Level_List'Range loop
            if Templates (K) > 0 then
               Levels := Templates;
               Result.Addressing := Numbered;
               exit;
            elsif Lists (K) > 0 then
               Levels := Lists;
               Result.Addressing := Listed;
               exit;
            elsif Bases (K) > 0 or else K = 1 then
               Levels := Bases;
               Result.Addressing := Single;
               exit;
            end if;
         end loop;
         Result.Scale := Inner_Number (Levels, "timescale", 1);
         if Result.Scale not in 1 .. 2 ** 32 - 1 then
            Fail;
            Result.Scale := 1;
            return;
         end if;
         Result.Offset := Inner_Number (Levels, "presentationTimeOffset", 0);
         for Node of reverse Levels loop
            if Early_In (Node) > 0 then
               Result.Early := Tick'Min (Longest, Result.Early + Early_In (Node));
               exit;
            end if;
         end loop;
         Child := Inner_Child (Levels, "Initialization");
         if Child > 0 then
            Result.Initialisation.Address :=
              To_Unbounded_String (Addresses.Resolve (Base, Markup.Value (Doc, Child, "sourceURL")));
            Get_Bytes (Markup.Value (Doc, Child, "range"), Result.Initialisation);
         end if;
         if Result.Addressing = Single then
            Result.Index.Address := Result.Base;
            Get_Bytes (Inner (Levels, "indexRange"), Result.Index);
            return;
         end if;
         Result.Length := Inner_Number (Levels, "duration", 0);
         Result.First_Number := Inner_Number (Levels, "startNumber", 1);
         Result.Last_Number := Inner_Number (Levels, "endNumber", 0);
         Result.Has_Last := Inner (Levels, "endNumber") /= "";
         Child := Inner_Child (Levels, "SegmentTimeline");
         if Child > 0 then
            Read_Timeline (Child, Result);
         end if;
         if Result.Addressing = Listed then
            for Node of reverse Levels loop
               if Node > 0 then
                  declare
                     Skip : Boolean;
                  begin
                     Check_Link (Node, Skip);
                     exit when Skip;
                  end;
                  Child := Markup.Child (Doc, Node, "SegmentURL");
                  while Child > 0 and then Status = Ok loop
                     if Result.List.Length >= Max_Runs then
                        Fail (Over_Limit);
                        return;
                     end if;
                     declare
                        One : Playlists.Resource;
                     begin
                        One.Address :=
                          To_Unbounded_String (Addresses.Resolve (Base, Markup.Value (Doc, Child, "media")));
                        Get_Bytes (Markup.Value (Doc, Child, "mediaRange"), One);
                        Result.List.Append (One);
                     end;
                     Child := Markup.Next (Doc, Child, "SegmentURL");
                  end loop;
                  exit when not Result.List.Is_Empty;
               end if;
            end loop;
            if Result.List.Is_Empty
              or else (Result.Length = 0 and then Result.Runs.Is_Empty and then Result.List.Length > 1)
            then
               Fail;
            end if;
         else
            Result.Template := To_Unbounded_String (Inner (Levels, "media"));
            if Result.Template = Null_Unbounded_String
              or else (Result.Length = 0 and then Result.Runs.Is_Empty)
            then
               Fail;
               return;
            end if;
            Expand (To_String (Result.Template), Result, 1, 1, True, not Result.Runs.Is_Empty, Words, Good);
            if not Good then
               Fail;
            end if;
            if Inner (Levels, "initialization") /= "" then
               Expand (Inner (Levels, "initialization"), Result, 0, 0, False, False, Words, Good);
               if Good then
                  Result.Initialisation :=
                    (Address => To_Unbounded_String (Addresses.Resolve (Base, To_String (Words))), others => <>);
               else
                  Fail;
               end if;
            end if;
         end if;
         if not Result.Runs.Is_Empty then
            Result.Addressing := Timed;
         end if;
      end Read_Segments;

      function Channels_In (Node : Positive) return Natural is
         Child : constant Natural := Markup.Child (Doc, Node, "AudioChannelConfiguration");
         Count : Natural_64;
         Good  : Boolean;
      begin
         if Child = 0
           or else Markup.Value (Doc, Child, "schemeIdUri") /= "urn:mpeg:dash:23003:3:audio_channel_configuration:2011"
         then
            return 0;
         end if;
         Get_Integer (Markup.Value (Doc, Child, "value"), Count, Good);
         --  Number 7 stands for eight channels, the ones below for themselves.
         return (if not Good then 0 elsif Count in 1 .. 6 then Natural (Count) elsif Count = 7 then 8 else 0);
      end Channels_In;

      function Size_Of (Value : Natural_64) return Natural is (if Value <= 65_536 then Natural (Value) else 0);

      --  What a type and a list of formats hold.
      function Kind_Of (Content, Media, Codecs : String) return Content_Kind is
         Word : constant String := (if Content /= "" then Content else Media);
      begin
         if Index (Word, "video") = 1 then
            return Video;
         elsif Index (Word, "audio") = 1 then
            return Audio;
         elsif Index (Word, "text") = 1 or else Index (Media, "application/ttml") = 1
           or else Index (Codecs, "stpp") = 1 or else Index (Codecs, "wvtt") = 1
         then
            return Subtitles;
         end if;
         return Other;
      end Kind_Of;

      procedure Read_Set (Node, Period_Node : Positive; Base : String; Early : Tick; Into : in out Period) is
         One      : Content_Set;
         Child    : Natural;
         Mine     : constant String := Base_In (Node, Base);
         My_Early : constant Tick := Early + Early_In (Markup.Child (Doc, Node, "BaseURL"));
         Content  : Unbounded_String := To_Unbounded_String (Markup.Value (Doc, Node, "contentType"));
         First    : Boolean := True;
      begin
         One.Id := To_Unbounded_String (Markup.Value (Doc, Node, "id"));
         One.Language := To_Unbounded_String (Markup.Value (Doc, Node, "lang"));
         Child := Markup.Child (Doc, Node, "ContentComponent");
         while Child > 0 loop
            --  Pictures decide when several things are multiplexed.
            if Content = Null_Unbounded_String or else Markup.Value (Doc, Child, "contentType") = "video" then
               Content := To_Unbounded_String (Markup.Value (Doc, Child, "contentType"));
            end if;
            Child := Markup.Next (Doc, Child, "ContentComponent");
         end loop;
         Child := Markup.Child (Doc, Node, "Role");
         while Child > 0 loop
            if Markup.Value (Doc, Child, "schemeIdUri") = "urn:mpeg:dash:role:2011" then
               declare
                  Role : constant String := Markup.Value (Doc, Child, "value");
               begin
                  if Role = "main" then
                     One.Is_Main := True;
                  elsif Role in "forced-subtitle" | "forced_subtitle" then
                     One.Is_Forced := True;
                  elsif Role not in "subtitle" | "caption" | "dub" then
                     One.Is_Alternative := True;
                  end if;
               end;
            end if;
            Child := Markup.Next (Doc, Child, "Role");
         end loop;
         Child := Markup.Child (Doc, Node, "Representation");
         while Child > 0 and then Status = Ok loop
            --  One that depends on another cannot be played by itself.
            if not Not_Known (Child) and then not Markup.Has (Doc, Child, "dependencyId") then
               if One.Representations.Length >= Max_Representations then
                  Fail (Over_Limit);
                  return;
               end if;
               declare
                  Levels : constant Level_List := [0, Node, Child];
                  Rep    : Representation;
                  Base_Node : constant Natural := Markup.Child (Doc, Child, "BaseURL");
               begin
                  Rep.Id := To_Unbounded_String (Markup.Value (Doc, Child, "id"));
                  Rep.Bandwidth := Number_Of (Child, "bandwidth");
                  Rep.Width := Size_Of (Inner_Number (Levels, "width", 0));
                  Rep.Height := Size_Of (Inner_Number (Levels, "height", 0));
                  Rep.Codecs := To_Unbounded_String (Inner (Levels, "codecs"));
                  Rep.Media_Type := To_Unbounded_String (Inner (Levels, "mimeType"));
                  Rep.Channels := Channels_In (Child);
                  Rep.Channels := (if Rep.Channels = 0 then Channels_In (Node) else Rep.Channels);
                  Rep.Is_Protected :=
                    Markup.Child (Doc, Node, "ContentProtection") > 0
                    or else Markup.Child (Doc, Child, "ContentProtection") > 0
                    or else Markup.Child (Doc, Period_Node, "ContentProtection") > 0;
                  Rep.Base := To_Unbounded_String (Base_In (Child, Mine));
                  Rep.Early := Tick'Min (Longest, My_Early + Early_In (Base_Node));
                  Read_Segments ([Period_Node, Node, Child], Rep);
                  if First then
                     One.Kind := Kind_Of (To_String (Content), To_String (Rep.Media_Type), To_String (Rep.Codecs));
                     First := False;
                  end if;
                  One.Representations.Append (Rep);
               end;
            end if;
            Child := Markup.Next (Doc, Child, "Representation");
         end loop;
         if not One.Representations.Is_Empty then
            Into.Sets.Append (One);
         end if;
      end Read_Set;

      procedure Read_Periods (Base : String; Early : Tick) is
         Node   : Natural := Markup.Child (Doc, 1, "Period");
         Given  : Boolean;
         Skip   : Boolean;
         Set    : Natural;
         Placed : Boolean;
      begin
         while Node > 0 and then Status = Ok loop
            Check_Link (Node, Skip);
            if not Skip then
               if Item.Periods.Length >= Max_Periods then
                  Fail (Over_Limit);
                  return;
               end if;
               declare
                  One    : Period;
                  Mine   : constant String := Base_In (Node, Base);
                  Before : constant Natural := Item.Periods.Last_Index;
               begin
                  One.Id := To_Unbounded_String (Markup.Value (Doc, Node, "id"));
                  Duration_Of (Node, "start", Given, One.Start);
                  Duration_Of (Node, "duration", One.Has_Length, One.Length);
                  Placed := Given;
                  if not Given then
                     if Before = 0 then
                        --  A live one without a start is only announced.
                        Placed := not Item.Is_Live;
                     elsif Item.Periods (Before).Has_Length then
                        One.Start := Item.Periods (Before).Start + Item.Periods (Before).Length;
                        Placed := True;
                     elsif not Item.Is_Live then
                        Fail;
                     end if;
                  elsif Before > 0 then
                     if One.Start < Item.Periods (Before).Start then
                        Fail;
                        return;
                     elsif not Item.Periods (Before).Has_Length
                       or else Item.Periods (Before).Start + Item.Periods (Before).Length > One.Start
                     then
                        --  A period ends where the next one starts.
                        Item.Periods (Before).Has_Length := True;
                        Item.Periods (Before).Length := One.Start - Item.Periods (Before).Start;
                     end if;
                  end if;
                  exit when not Placed;
                  Set := Markup.Child (Doc, Node, "AdaptationSet");
                  while Set > 0 and then Status = Ok loop
                     Check_Link (Set, Skip);
                     if not Skip and then not Not_Known (Set) then
                        if One.Sets.Length >= Max_Sets then
                           Fail (Over_Limit);
                           return;
                        end if;
                        Read_Set (Set, Node, Mine, Early + Early_In (Markup.Child (Doc, Node, "BaseURL")), One);
                     end if;
                     Set := Markup.Next (Doc, Set, "AdaptationSet");
                  end loop;
                  if One.Start > 100 * Longest then
                     Fail (Over_Limit);
                     return;
                  end if;
                  Item.Periods.Append (One);
               end;
            end if;
            Node := Markup.Next (Doc, Node, "Period");
         end loop;
      end Read_Periods;

      Given : Boolean;
      Good  : Boolean;
      Child : Natural;
   begin
      Item := (others => <>);
      Markup.Parse (Text, Doc, Status);
      if Status /= Ok then
         return;
      elsif Markup.Name (Doc, 1) /= "MPD" then
         Status := Unknown_Format;
         return;
      end if;
      declare
         Kind : constant String := Markup.Value (Doc, 1, "type", "static");
      begin
         if Kind not in "static" | "dynamic" then
            Fail;
         end if;
         Item.Is_Live := Kind = "dynamic";
      end;
      if Markup.Has (Doc, 1, "availabilityStartTime") then
         Get_Date (Markup.Value (Doc, 1, "availabilityStartTime"), Item.Epoch, Good);
         if not Good then
            Fail;
         end if;
      elsif Item.Is_Live then
         Fail;
      end if;
      Duration_Of (1, "mediaPresentationDuration", Item.Has_Length, Item.Length);
      Duration_Of (1, "minimumUpdatePeriod", Item.Updates, Item.Update_Period);
      Duration_Of (1, "timeShiftBufferDepth", Item.Has_Depth, Item.Depth);
      Duration_Of (1, "suggestedPresentationDelay", Item.Has_Delay, Item.Suggested_Delay);
      Duration_Of (1, "minBufferTime", Given, Item.Least_Buffer);
      Child := Markup.Child (Doc, 1, "Location");
      if Child > 0 then
         Item.Location := To_Unbounded_String (Addresses.Resolve (Address, Markup.Text (Doc, Child)));
      end if;
      Child := Markup.Child (Doc, 1, "UTCTiming");
      while Child > 0 and then Item.Clocks.Length < 16 loop
         Item.Clocks.Append
           (Clock_Source'(Scheme => To_Unbounded_String (Markup.Value (Doc, Child, "schemeIdUri")),
                          Value  => To_Unbounded_String (Markup.Value (Doc, Child, "value"))));
         Child := Markup.Next (Doc, Child, "UTCTiming");
      end loop;
      if Status = Ok then
         Read_Periods (Base_In (1, Address), Early_In (Markup.Child (Doc, 1, "BaseURL")));
      end if;
      if Status = Ok and then Item.Periods.Is_Empty then
         Fail;
      end if;
      if Status = Ok and then not Item.Periods (Item.Periods.Last_Index).Has_Length then
         declare
            Last : Period renames Item.Periods (Item.Periods.Last_Index);
         begin
            if Item.Has_Length and then Item.Length >= Last.Start then
               Last.Has_Length := True;
               Last.Length := Item.Length - Last.Start;
            elsif Item.Has_Length then
               Fail;
            end if;
         end;
      end if;
      if Status /= Ok then
         Item := (others => <>);
      end if;
   end Parse;

end Videolib.Internal.Network.Manifests;
