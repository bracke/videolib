with Ada.Containers.Doubly_Linked_Lists;
with Ada.Real_Time;
with Ada.Streams;
with Ada.Unchecked_Deallocation;
with Videolib.Tracks;
with Videolib.Internal.Network.Attics;
with Videolib.Internal.Network.Downloads;
with Videolib.Internal.Network.Playlists;
with Videolib.Internal.Network.Presentations;
with Videolib.Internal.Network.Segments;

package body Videolib.Network.Streams is

   package Downloads renames Videolib.Internal.Network.Downloads;
   package Playlists renames Videolib.Internal.Network.Playlists;
   package Presentations renames Videolib.Internal.Network.Presentations;
   package Segments renames Videolib.Internal.Network.Segments;

   use Ada.Strings.Unbounded;
   use Videolib;
   use type Ada.Real_Time.Time;
   use type Playlists.Resource;
   use type Presentations.Answer;
   use type Presentations.Lane_Kind;
   use type Videolib.Byte_Offset;
   use type Videolib.Feeds.Sync_Choice;
   use type Videolib.Tracks.Byte_Vectors.Vector;

   package TS renames Videolib.Timestamps;
   package Packet_Lists is new Ada.Containers.Doubly_Linked_Lists (Videolib.Packets.Packet, Videolib.Packets."=");

   subtype Lane_Kind is Presentations.Lane_Kind;
   Pictures : constant Lane_Kind := Presentations.Pictures;
   Sound    : constant Lane_Kind := Presentations.Sound;

   Second : constant := 1_000_000_000;

   --  Sound this long before the point a seek reaches is delivered for the decoder.
   Sound_Lead : constant Tick := Second / 5;

   --  Failures in a row of one segment, and segments skipped in a row, that a stream survives.
   Max_Attempts : constant := 3;
   Max_Skips    : constant := 3;

   --  When a packet is due, as far as is known.
   function Due (Packet : Videolib.Packets.Packet) return Tick is
      Info : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
   begin
      return (if Info.DTS.Known then Info.DTS.Value elsif Info.PTS.Known then Info.PTS.Value else 0);
   end Due;

   ------------------------------------------------------------------------------------------------------------
   --  What the downloading task and the reading one share.

   type Lane_Store is record
      Packets  : Packet_Lists.List;
      Bytes    : Byte_Count := 0;
      Used     : Boolean := False;
      Done     : Boolean := False;
      --  The end of what was put in, and whether anything was.
      Finish   : Tick := 0;
      Has_End  : Boolean := False;
   end record;
   type Lane_Stores is array (Lane_Kind) of Lane_Store;
   type Event_List is array (1 .. 64) of Event;

   --  What the downloading task is to do: load from a time on. Number counts the jobs.
   type Job is record
      Number : Natural := 0;
      From_Start : Boolean := True;
      Target : Tick := 0;
      Choice : Videolib.Feeds.Sync_Choice := Videolib.Feeds.At_Or_Before;
   end record;

   protected type Store is

      procedure Stop;
      function Is_Stopping return Boolean;

      --  For the reading task.
      procedure Take (Packet : out Videolib.Packets.Packet; Status : out Status_Code);
      procedure Begin_Job (Next : Job; Old_Token : out Videolib.Limits.Cancellation_Token);
      function Job_Token return Videolib.Limits.Cancellation_Token;
      entry Await_Landing (Time : out TS.Timestamp; Status : out Status_Code);
      function Description return Videolib.Metadata.Media_Info;

      --  For anyone.
      procedure Set_Choice (Number : Natural);
      function Choice return Natural;
      function State return Stream_State;
      procedure Take_Event (Result : out Event; Found : out Boolean);

      --  For the downloading task.
      procedure Start_Job (Token : Videolib.Limits.Cancellation_Token; Mine : out Job);
      function Is_Current (Mine : Job) return Boolean;
      entry Await_Change (Mine : Job);
      procedure Use_Lanes (With_Sound : Boolean);
      procedure Put (Mine : Job; Lane : Lane_Kind; List : Segments.Packet_Vectors.Vector; Finish : Tick);
      procedure Finish (Mine : Job; Lane : Lane_Kind);
      procedure Land (Mine : Job; Time : TS.Timestamp; Status : Status_Code);
      procedure Fail (Mine : Job; Status : Status_Code);
      procedure Describe (Info : Videolib.Metadata.Media_Info);
      procedure Note (What : Event);
      procedure Note_Segment (Quality : Natural; Bytes : Byte_Count; Throughput : Natural_64; Live : Boolean);
      function Loaded (Lane : Lane_Kind) return Tick;
      function Loaded_Bytes return Byte_Count;
   private
      Lanes      : Lane_Stores;
      Current    : Job;
      Taken      : Boolean := False;
      Token      : Videolib.Limits.Cancellation_Token;
      Landed     : Boolean := False;
      Landing    : TS.Timestamp;
      Land_State : Status_Code := Ok;
      Failure    : Status_Code := Ok;
      Stopping   : Boolean := False;
      Wanted     : Natural := 0;
      Info       : Videolib.Metadata.Media_Info;
      Health     : Stream_State;
      Events     : Event_List;
      First      : Positive := 1;
      Count      : Natural := 0;
   end Store;

   protected body Store is

      procedure Add_Event (What : Event) is
      begin
         if Count = Event_List'Last then
            First := First mod Event_List'Last + 1;
            Count := Count - 1;
         end if;
         Events ((First + Count - 1) mod Event_List'Last + 1) := What;
         Count := Count + 1;
      end Add_Event;

      procedure Stop is
      begin
         Stopping := True;
         for L of Lanes loop
            L.Packets.Clear;
         end loop;
      end Stop;

      function Is_Stopping return Boolean is (Stopping);

      procedure Take (Packet : out Videolib.Packets.Packet; Status : out Status_Code) is
         Best : Lane_Kind := Pictures;
         Any  : Boolean := False;
      begin
         Packet := Videolib.Packets.Null_Packet;
         for L in Lane_Kind loop
            if Lanes (L).Used then
               if Lanes (L).Packets.Is_Empty then
                  if not Lanes (L).Done then
                     Status := (if Failure /= Ok then Failure else Need_Input);
                     if Failure = Ok and then not Health.Is_Waiting then
                        Health.Is_Waiting := True;
                        Add_Event ((Kind => Waiting_For_Data, others => <>));
                     end if;
                     return;
                  end if;
               elsif not Any or else Due (Lanes (L).Packets.First_Element) < Due (Lanes (Best).Packets.First_Element)
               then
                  Best := L;
                  Any := True;
               end if;
            end if;
         end loop;
         if not Any then
            Status := End_Of_Stream;
            return;
         end if;
         Packet := Lanes (Best).Packets.First_Element;
         Lanes (Best).Packets.Delete_First;
         Lanes (Best).Bytes := Lanes (Best).Bytes - Videolib.Packets.Size (Packet);
         if Health.Is_Waiting then
            Health.Is_Waiting := False;
            Add_Event ((Kind => Data_Arrived, others => <>));
         end if;
         Status := Ok;
      end Take;

      procedure Begin_Job (Next : Job; Old_Token : out Videolib.Limits.Cancellation_Token) is
      begin
         Current := (Next with delta Number => Current.Number + 1);
         Taken := False;
         Old_Token := Token;
         Landed := False;
         Failure := Ok;
         Health.Is_Waiting := False;
         for L of Lanes loop
            L.Packets.Clear;
            L.Bytes := 0;
            L.Done := False;
            L.Has_End := False;
         end loop;
      end Begin_Job;

      function Job_Token return Videolib.Limits.Cancellation_Token is (Token);

      entry Await_Landing (Time : out TS.Timestamp; Status : out Status_Code) when Landed or else Failure /= Ok is
      begin
         Time := Landing;
         Status := (if Landed then Land_State else Failure);
      end Await_Landing;

      function Description return Videolib.Metadata.Media_Info is (Info);

      procedure Set_Choice (Number : Natural) is
      begin
         Wanted := Number;
      end Set_Choice;

      function Choice return Natural is (Wanted);

      function State return Stream_State is
         Total : Byte_Count := 0;
         Least : Tick := Tick'Last;
      begin
         for L in Lane_Kind loop
            if Lanes (L).Used then
               Total := Total + Lanes (L).Bytes;
               Least := (if Lanes (L).Done and then Lanes (L).Packets.Is_Empty then Least
                         else Tick'Min (Least, Loaded (L)));
            end if;
         end loop;
         return (Health with delta Loaded => (if Least = Tick'Last then 0 else Least), Loaded_Bytes => Total);
      end State;

      procedure Take_Event (Result : out Event; Found : out Boolean) is
      begin
         Result := (others => <>);
         Found := Count > 0;
         if Found then
            Result := Events (First);
            First := First mod Event_List'Last + 1;
            Count := Count - 1;
         end if;
      end Take_Event;

      procedure Start_Job (Token : Videolib.Limits.Cancellation_Token; Mine : out Job) is
      begin
         Store.Token := Token;
         Taken := True;
         Mine := Current;
      end Start_Job;

      function Is_Current (Mine : Job) return Boolean is (Mine.Number = Current.Number and then not Stopping);

      entry Await_Change (Mine : Job) when Stopping or else not Taken is
         pragma Unreferenced (Mine);
      begin
         null;
      end Await_Change;

      procedure Use_Lanes (With_Sound : Boolean) is
      begin
         Lanes (Pictures).Used := True;
         Lanes (Sound).Used := With_Sound;
      end Use_Lanes;

      procedure Put (Mine : Job; Lane : Lane_Kind; List : Segments.Packet_Vectors.Vector; Finish : Tick) is
      begin
         if Is_Current (Mine) then
            for P of List loop
               Lanes (Lane).Packets.Append (P);
               Lanes (Lane).Bytes := Lanes (Lane).Bytes + Videolib.Packets.Size (P);
            end loop;
            Lanes (Lane).Finish := Finish;
            Lanes (Lane).Has_End := True;
         end if;
      end Put;

      procedure Finish (Mine : Job; Lane : Lane_Kind) is
      begin
         if Is_Current (Mine) then
            Lanes (Lane).Done := True;
         end if;
      end Finish;

      procedure Land (Mine : Job; Time : TS.Timestamp; Status : Status_Code) is
      begin
         if Is_Current (Mine) then
            Landed := True;
            Landing := Time;
            Land_State := Status;
         end if;
      end Land;

      procedure Fail (Mine : Job; Status : Status_Code) is
      begin
         if Is_Current (Mine) and then Failure = Ok then
            Failure := Status;
            Add_Event ((Kind => Stream_Failed, Detail => 0, Outcome => Status));
         end if;
      end Fail;

      procedure Describe (Info : Videolib.Metadata.Media_Info) is
      begin
         Store.Info := Info;
      end Describe;

      procedure Note (What : Event) is
      begin
         Add_Event (What);
      end Note;

      procedure Note_Segment (Quality : Natural; Bytes : Byte_Count; Throughput : Natural_64; Live : Boolean) is
      begin
         if Quality > 0 and then Quality /= Health.Current then
            if Health.Current > 0 then
               Add_Event ((Kind => Quality_Changed, Detail => Quality, Outcome => Ok));
            end if;
            Health.Current := Quality;
         end if;
         Health.Segments := Health.Segments + 1;
         Health.Received := Health.Received + Bytes;
         Health.Throughput := Throughput;
         Health.Is_Live := Live;
      end Note_Segment;

      function Loaded (Lane : Lane_Kind) return Tick is
        (if Lanes (Lane).Packets.Is_Empty or else not Lanes (Lane).Has_End then 0
         else Tick'Max (0, Lanes (Lane).Finish - Due (Lanes (Lane).Packets.First_Element)));

      function Loaded_Bytes return Byte_Count is (Lanes (Pictures).Bytes + Lanes (Sound).Bytes);

   end Store;

   ------------------------------------------------------------------------------------------------------------

   task type Downloader (E : not null access Engine) is
      pragma Storage_Size (2 * 1024 * 1024);
   end Downloader;
   type Downloader_Access is access Downloader;

   type Engine is limited record
      Shared    : Store;
      Address   : Unbounded_String;
      Set       : Videolib.Network.Rules.Rule_Set;
      Options   : Stream_Options;
      Token     : Videolib.Limits.Cancellation_Token;
      --  Written by the task before the first landing, and only read then.
      List      : Quality_Vectors.Vector;
      Tongues   : Unbounded_String;
      Worker    : Downloader_Access;
   end record;

   procedure Free is new Ada.Unchecked_Deallocation (Engine, Engine_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Downloader, Downloader_Access);

   ------------------------------------------------------------------------------------------------------------

   task body Downloader is

      --  A lane as the download sees it.
      type Lane_State is record
         Used      : Boolean := False;
         Done      : Boolean := False;
         Choice    : Positive := 1;
         Where     : Presentations.Place;
         --  Where the job begins is known.
         Placed    : Boolean := False;
         --  Nothing was put in since the job began.
         Fresh     : Boolean := True;
         --  Data is missing before the next segment.
         Broken    : Boolean := False;
         Finish    : Tick := 0;
         Attempts  : Natural := 0;
         Skips     : Natural := 0;
         Not_Before : Ada.Real_Time.Time := Ada.Real_Time.Time_First;
         --  The section that sets segments up.
         Setup     : Playlists.Resource;
         Setup_Key : Unbounded_String;
      end record;
      type Lane_States is array (Lane_Kind) of Lane_State;

      --  A described track, and what its packets need.
      type Kind_State is record
         Described  : Boolean := False;
         Codec      : Codec_Id := Unknown_Codec;
         Last_Setup : Videolib.Tracks.Byte_Vectors.Vector;
         Changed    : Boolean := False;
         --  The next packet has to carry its headers.
         Again      : Boolean := False;
         Interval   : Tick := 0;
      end record;
      type Kind_States is array (Lane_Kind) of Kind_State;

      --  The clock of a group of segments.
      type Clock_Entry is record
         Group : Natural_64 := 0;
         Lane  : Lane_Kind := Pictures;
         Own   : Boolean := False;
         Shift : Tick := 0;
      end record;
      type Clock_List is array (1 .. 32) of Clock_Entry;

      type Key_Entry is record
         Address : Unbounded_String;
         Key     : Playlists.Vector_16 := [others => 0];
      end record;
      type Key_List is array (1 .. 4) of Key_Entry;

      Shared      : Store renames E.Shared;
      Source      : Presentations.Presentation;
      Lanes       : Lane_States;
      Kinds       : Kind_States;
      Setups      : array (Lane_Kind) of Downloads.Buffer;
      Clocks      : Clock_List;
      Clock_Count : Natural := 0;
      Keys        : Key_List;
      Next_Key    : Positive := 1;
      Mine        : Job;
      Token       : Videolib.Limits.Cancellation_Token;
      Status      : Status_Code;
      --  Choices of the pictures by bandwidth: Order (K) is the K-th quality.
      type Number_List is array (Positive range <>) of Positive;
      Order       : Number_List (1 .. Playlists.Max_Variants) := [others => 1];
      Speed       : Natural_64 := 0;
      Refusals    : Natural := 0;
      Info        : Videolib.Metadata.Media_Info;
      Landed      : Boolean := False;
      Landing     : Tick := 0;
      Ready       : Boolean := False;

      function Rules return Downloads.Context is
        ((Set => E.Set, Origin => E.Address, Token => Token));

      --------------------------------------------------------------------------------------------------------
      --  Fetching

      procedure Get_Key (Address, Parent : Unbounded_String; Key : out Playlists.Vector_16; Status : out Status_Code) is
         Bytes : Downloads.Buffer;
         Final : Unbounded_String;
      begin
         Key := [others => 0];
         for K of Keys loop
            if K.Address = Address then
               Key := K.Key;
               Status := Ok;
               return;
            end if;
         end loop;
         Downloads.Get
           (Bytes, (Address => Address, others => <>), To_String (Parent), Rules, E.Set.Max_Document, Final, Status);
         if Status /= Ok then
            return;
         elsif Bytes.Last /= 16 then
            Status := Malformed;
            return;
         end if;
         Key := Bytes.Data (1 .. 16);
         Keys (Next_Key) := (Address, Key);
         Next_Key := Next_Key mod Key_List'Last + 1;
      end Get_Key;

      procedure Fetch
        (Lane : Lane_Kind; What : Presentations.Slot; Result : out Segments.Content; Received : out Byte_Count;
         Status : out Status_Code)
      is
         Bytes : Downloads.Buffer;
         Final : Unbounded_String;
         Key   : Playlists.Vector_16;
         First : Byte_Offset;
         Began : Ada.Real_Time.Time;
         Spent : Duration;
         Rate  : Long_Long_Float;
      begin
         Result := (others => <>);
         Received := 0;
         Status := Ok;
         if What.Setup.Address /= Null_Unbounded_String then
            if Lanes (Lane).Setup /= What.Setup or else Lanes (Lane).Setup_Key /= What.Setup_Key
              or else Setups (Lane).Last = 0
            then
               Setups (Lane).Last := 0;
               Downloads.Get
                 (Setups (Lane), What.Setup, To_String (What.Parent), Rules, E.Set.Max_Document, Final, Status);
               if Status = Ok and then What.Setup_Hidden then
                  Get_Key (What.Setup_Key, What.Parent, Key, Status);
                  if Status = Ok then
                     Segments.Decrypt (Setups (Lane), 1, Key, What.Setup_Vector, Status);
                  end if;
               end if;
               if Status /= Ok then
                  Setups (Lane).Last := 0;
                  return;
               end if;
               Lanes (Lane).Setup := What.Setup;
               Lanes (Lane).Setup_Key := What.Setup_Key;
            end if;
            Downloads.Append (Bytes, Setups (Lane).Data (1 .. Setups (Lane).Last));
         end if;
         if What.Encrypted then
            Get_Key (What.Key, What.Parent, Key, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
         First := Bytes.Last + 1;
         Began := Ada.Real_Time.Clock;
         Downloads.Get (Bytes, What.Media, To_String (What.Parent), Rules, E.Set.Max_Segment, Final, Status);
         if Status /= Ok then
            return;
         end if;
         Received := Byte_Count (Bytes.Last - First + 1);
         Spent := Ada.Real_Time.To_Duration (Ada.Real_Time.Clock - Began);
         if Received >= 16_384 or else Speed = 0 then
            Rate := Long_Long_Float (Received) * 8.0 / Long_Long_Float (Duration'Max (Spent, 0.001));
            --  A drop counts at once, a rise by and by.
            Speed :=
              (if Speed = 0 or else Rate < Long_Long_Float (Speed)
               then Natural_64 (Long_Long_Float'Min (Rate, 1.0E15) * 0.7 + Long_Long_Float (Speed) * 0.3)
               else Natural_64 (Long_Long_Float'Min (Rate, 1.0E15) * 0.3 + Long_Long_Float (Speed) * 0.7));
         end if;
         if What.Encrypted then
            Segments.Decrypt (Bytes, First, Key, What.Vector, Status);
         end if;
         if Status = Ok then
            Segments.Read (Bytes, Result, Status);
         end if;
      end Fetch;

      --------------------------------------------------------------------------------------------------------
      --  Placing on the timeline

      --  Move the times of a segment to the timeline.
      procedure Move (Lane : Lane_Kind; What : Presentations.Slot; Item : in out Segments.Content) is
         First : Tick := Tick'Last;
         Shift : Tick := What.Shift;
         --  2**33 ticks of 90 kHz.
         Turn  : constant Tick := 2 ** 33 * 100_000 / 9;
         Known : Boolean := What.Has_Shift;

         --  The multiple of a whole turn of the clock that brings First nearest to where it belongs.
         procedure Unwrap is
            Off : constant Tick := First - Shift - What.Start;
         begin
            if Item.Wraps then
               if Off > Turn / 2 then
                  Shift := Shift + (Off + Turn / 2) / Turn * Turn;
               elsif Off < -Turn / 2 then
                  Shift := Shift - (-Off + Turn / 2) / Turn * Turn;
               end if;
            end if;
         end Unwrap;

         function Fits return Boolean is
           (abs (First - Shift - What.Start) <= 5 * Second + What.Length);

         procedure Remember (Own : Boolean) is
         begin
            if Clock_Count = Clock_List'Last then
               Clocks (1 .. Clock_List'Last - 1) := Clocks (2 .. Clock_List'Last);
               Clock_Count := Clock_Count - 1;
            end if;
            Clock_Count := Clock_Count + 1;
            Clocks (Clock_Count) := (What.Group, Lane, Own, Shift);
         end Remember;
      begin
         for P of Item.Packets loop
            declare
               I : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
            begin
               --  The first picture is what belongs at the start; sound may begin a little earlier.
               if I.PTS.Known and then (I.Track = 1) = (Lane = Pictures) then
                  First := Tick'Min (First, I.PTS.Value);
               end if;
            end;
         end loop;
         if First = Tick'Last then
            return;
         end if;
         if Known then
            Unwrap;
         elsif Item.Is_Timed then
            for K in reverse 1 .. Clock_Count loop
               if Clocks (K).Group = What.Group and then (not Clocks (K).Own or else Clocks (K).Lane = Lane) then
                  Shift := Clocks (K).Shift;
                  Unwrap;
                  Known := Fits;
                  exit when Known;
               end if;
            end loop;
            if not Known then
               Shift := First - What.Start;
               --  A second clock in one group is one lane's own.
               Remember (Own => (for some K in 1 .. Clock_Count => Clocks (K).Group = What.Group));
            end if;
         else
            Shift := First - What.Start;
         end if;
         for P of Item.Packets loop
            declare
               I : Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
            begin
               if I.PTS.Known then
                  I.PTS := TS.At_Tick (I.PTS.Value - Shift);
               end if;
               if I.DTS.Known then
                  I.DTS := TS.At_Tick (I.DTS.Value - Shift);
               end if;
               Videolib.Packets.Set_Info (P, I);
            end;
         end loop;
      end Move;

      --  Give a packet the headers of its segment when the decoder does not have them.
      procedure Attach
        (Packet : in out Videolib.Packets.Packet; Kind : Lane_Kind; Setup : Videolib.Tracks.Byte_Vectors.Vector;
         Status : out Status_Code)
      is
         K : Kind_State renames Kinds (Kind);
      begin
         Status := Ok;
         if K.Last_Setup /= Setup then
            K.Changed := True;
            K.Again := True;
            K.Last_Setup := Setup;
         end if;
         if K.Again and then K.Changed and then not Setup.Is_Empty then
            declare
               Data : Byte_Array (1 .. Byte_Offset (Setup.Length));
            begin
               for J in Data'Range loop
                  Data (J) := Setup (Natural (J - 1));
               end loop;
               if K.Codec in Audio_Codec or else K.Codec in AVC | Theora then
                  Videolib.Packets.Set_New_Headers (Packet, Data, Status);
               elsif K.Codec = MPEG4_Part2 then
                  --  Its headers are allowed in front of any picture that decoding can start with.
                  declare
                     I    : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
                     Both : constant Byte_Array := Ada.Streams."&" (Data, Videolib.Packets.Payload (Packet));
                  begin
                     Videolib.Packets.Create (Packet, I, Both, Byte_Count (Both'Length), Status);
                  end;
               end if;
            end;
         end if;
         K.Again := False;
      end Attach;

      --------------------------------------------------------------------------------------------------------
      --  Taking a segment in

      type Verdict is (Taken_In, Look_Before, Look_After, Does_Not_Fit, Failed);

      --  Choose the packets of a segment that are wanted, and hand them over. Switching tells that the coding is new,
      --  so that it must go on exactly where the lane ends.
      procedure Admit
        (Lane : Lane_Kind; What : Presentations.Slot; Item : in out Segments.Content; Switching : Boolean;
         Can_Go_Back : Boolean; Result : out Verdict; Status : out Status_Code)
      is
         L      : Lane_State renames Lanes (Lane);
         Main   : constant Track_Id := (if Lane = Pictures then 1 else 2);
         Start  : Natural := 0;
         Kept   : Segments.Packet_Vectors.Vector;
         Finish : Tick := L.Finish;
         With_Sound : constant Boolean :=
           Item.Has_Sound and then (Lane = Sound or else not Lanes (Sound).Used)
           and then (Kinds (Sound).Described or else not Ready);
         First_Seen : array (Lane_Kind) of Boolean := [others => False];
         Count  : Natural := 0;
         Low, High : Tick := 0;

         procedure Check_Kind (Kind : Lane_Kind; Track : Videolib.Tracks.Track_Info) is
         begin
            if Kinds (Kind).Codec = Unknown_Codec then
               Kinds (Kind).Codec := Track.Codec;
               Kinds (Kind).Last_Setup := Track.Codec_Private;
            elsif Kinds (Kind).Codec /= Track.Codec then
               Status := Unsupported_Feature;
            end if;
         end Check_Kind;

         function Is_Entry (K : Positive) return Boolean is
            I : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Item.Packets (K));
         begin
            return I.Track = Main and then I.PTS.Known and then (I.Random_Access or else I.Keyframe);
         end Is_Entry;

         function Shown (K : Positive) return Tick is (Videolib.Packets.Info (Item.Packets (K)).PTS.Value);
      begin
         Result := Failed;
         Status := Ok;
         if not (if Lane = Pictures then Item.Has_Picture else Item.Has_Sound) then
            Status := Malformed;
            return;
         end if;
         if Item.Has_Picture and then Lane = Pictures then
            Check_Kind (Pictures, Item.Picture);
         end if;
         if With_Sound then
            Check_Kind (Sound, Item.Sound);
         end if;
         if Status /= Ok then
            return;
         end if;
         Move (Lane, What, Item);

         --  The usual distance of the packets, for the end of the last one.
         for P of Item.Packets loop
            declare
               I : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
            begin
               if I.Track = Main and then I.PTS.Known then
                  Low := (if Count = 0 then I.PTS.Value else Tick'Min (Low, I.PTS.Value));
                  High := (if Count = 0 then I.PTS.Value else Tick'Max (High, I.PTS.Value));
                  Count := Count + 1;
               end if;
            end;
         end loop;
         if Count > 1 then
            Kinds (Lane).Interval := (High - Low) / Tick (Count - 1);
         end if;

         --  Where to begin.
         if L.Fresh and then Lane = Pictures then
            for K in 1 .. Item.Packets.Last_Index loop
               if Is_Entry (K) then
                  if Mine.From_Start and then Start = 0 then
                     Start := K;
                     exit when not Presentations.Is_Live (Source) and then Mine.Target = 0;
                  elsif Mine.Choice = Videolib.Feeds.At_Or_Before and then Shown (K) <= Mine.Target then
                     Start := K;
                  elsif Mine.Choice = Videolib.Feeds.At_Or_After and then Shown (K) >= Mine.Target then
                     Start := K;
                     exit;
                  end if;
               end if;
            end loop;
            if Start = 0 and then Mine.Choice = Videolib.Feeds.At_Or_After then
               Result := Look_After;
               return;
            elsif Start = 0 and then Can_Go_Back then
               Result := Look_Before;
               return;
            elsif Start = 0 then
               for K in 1 .. Item.Packets.Last_Index loop
                  if Is_Entry (K) then
                     Start := K;
                     exit;
                  end if;
               end loop;
               if Start = 0 then
                  Result := Look_After;
                  return;
               end if;
            end if;
            Landing := Shown (Start);
         elsif Lane = Pictures and then (Switching or else L.Broken) then
            for K in 1 .. Item.Packets.Last_Index loop
               if Is_Entry (K)
                 and then (if L.Broken then Shown (K) >= L.Finish - Kinds (Pictures).Interval / 2
                           else abs (Shown (K) - L.Finish) <= Tick'Max (Kinds (Pictures).Interval / 2, Second / 500))
               then
                  Start := K;
                  exit;
               end if;
            end loop;
            if Start = 0 then
               Result := (if L.Broken then Look_After else Does_Not_Fit);
               return;
            end if;
         else
            Start := 1;
         end if;

         for K in 1 .. Item.Packets.Last_Index loop
            declare
               P    : Videolib.Packets.Packet := Item.Packets (K);
               I    : Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
               Kind : constant Lane_Kind := (if I.Track = 1 then Pictures else Sound);
               Past : constant Tick :=
                 (if I.PTS.Known
                  then I.PTS.Value + (if I.Duration.Known then I.Duration.Value else Kinds (Kind).Interval) else 0);
               Good : Boolean;
            begin
               if Kind = Pictures then
                  Good := Lane = Pictures and then K >= Start and then Due (P) < What.Until_Time;
               else
                  Good := With_Sound and then (not I.PTS.Known or else I.PTS.Value < What.Until_Time);
                  if Good and then I.PTS.Known and then L.Fresh then
                     --  Sound from before the point reached is for the decoder only.
                     Good := Past > Landing - Sound_Lead;
                     I.Lead_In := Good and then Past <= Landing;
                  elsif Good and then I.PTS.Known and then Lane = Sound and then (Switching or else L.Broken) then
                     Good := I.PTS.Value >= L.Finish - Tick'Max (Kinds (Sound).Interval / 2, 0);
                  end if;
               end if;
               if Good then
                  if not First_Seen (Kind) then
                     First_Seen (Kind) := True;
                     I.Discontinuity := L.Broken;
                     Videolib.Packets.Set_Info (P, I);
                     Attach
                       (P, Kind, (if Kind = Pictures then Item.Picture.Codec_Private else Item.Sound.Codec_Private),
                        Status);
                     if Status /= Ok then
                        return;
                     end if;
                  else
                     Videolib.Packets.Set_Info (P, I);
                  end if;
                  Kept.Append (P);
                  if (Kind = Pictures) = (Lane = Pictures) then
                     Finish := (if Kept.Last_Index = 1 then Past
                                else Tick'Max (Finish, Past));
                  end if;
               end if;
            end;
         end loop;
         if L.Fresh and then Lane = Pictures then
            Landed := True;
         end if;
         if not Kept.Is_Empty then
            Shared.Put (Mine, Lane, Kept, Finish);
            L.Finish := Finish;
            L.Fresh := False;
            L.Broken := False;
         end if;
         Result := Taken_In;
      end Admit;

      --------------------------------------------------------------------------------------------------------
      --  Quality

      --  The place of a choice in the order of the qualities.
      function Number_Of (Choice : Positive) return Positive is
      begin
         for K in 1 .. E.List.Last_Index loop
            if Order (K) = Choice then
               return K;
            end if;
         end loop;
         return 1;
      end Number_Of;

      --  The choice of the pictures to load next.
      function Decide (Length : Tick) return Positive is
         Chosen   : constant Natural := Shared.Choice;
         Now      : constant Positive := Lanes (Pictures).Choice;
         Usable   : constant Natural_64 := (if Speed = 0 then E.Options.First_Bandwidth else Speed / 10 * 7);
         Reserve  : constant Tick := Shared.Loaded (Pictures);
         Enough   : constant Tick :=
           Tick'Min
             (10 * Second,
              (if Presentations.Is_Live (Source) then Length + Length / 2 else E.Options.Ahead / 3));
         Best     : Positive := 1;
      begin
         if Chosen in 1 .. E.List.Last_Index then
            return Order (Chosen);
         elsif not E.Options.Adapt and then not Lanes (Pictures).Fresh then
            return Now;
         end if;
         for K in 2 .. E.List.Last_Index loop
            declare
               Q : Quality renames E.List (K);
            begin
               if Q.Bandwidth <= Usable
                 and then (E.Options.Max_Width = 0 or else Q.Width <= E.Options.Max_Width)
                 and then (E.Options.Max_Height = 0 or else Q.Height <= E.Options.Max_Height)
                 and then (E.Options.Max_Bandwidth = 0 or else Q.Bandwidth <= E.Options.Max_Bandwidth)
               then
                  Best := K;
               end if;
            end;
         end loop;
         if Lanes (Pictures).Fresh and then Speed = 0 then
            return Order (Best);
         elsif Refusals >= 2 then
            --  The codings do not fit together.
            return Now;
         elsif Best > Number_Of (Now) then
            return (if Reserve >= Enough then Order (Best) else Now);
         elsif Best < Number_Of (Now) then
            return (if Reserve < 2 * Enough or else Lanes (Pictures).Attempts > 0 then Order (Best) else Now);
         end if;
         return Now;
      end Decide;

      procedure Sort_Qualities is
         All_Choices : constant Presentations.Choice_Vectors.Vector := Presentations.Choices (Source, Pictures);
         Count       : constant Natural := Natural'Min (All_Choices.Last_Index, Order'Last);
         Held        : Positive;
         J           : Natural;
      begin
         for K in 1 .. Count loop
            Held := K;
            J := K - 1;
            while J > 0 and then All_Choices (Order (J)).Bandwidth > All_Choices (Held).Bandwidth loop
               Order (J + 1) := Order (J);
               J := J - 1;
            end loop;
            Order (J + 1) := Held;
         end loop;
         for K in 1 .. Count loop
            E.List.Append
              (Quality'(Bandwidth => All_Choices (Order (K)).Bandwidth, Width => All_Choices (Order (K)).Width,
                        Height    => All_Choices (Order (K)).Height, Codecs => All_Choices (Order (K)).Codecs));
         end loop;
      end Sort_Qualities;

      --------------------------------------------------------------------------------------------------------

      --  Describe the tracks once both are known.
      procedure Describe_Track (Lane : Lane_Kind; Item : Segments.Content) is

         procedure Add (Kind : Lane_Kind; Track : Videolib.Tracks.Track_Info) is
            T : Videolib.Tracks.Track_Info := Track;
         begin
            if Kinds (Kind).Described then
               return;
            end if;
            T.Id := (if Kind = Pictures then 1 else 2);
            T.Container_Number := Natural_64 (T.Id);
            T.Time_Base := TS.Nanoseconds;
            T.Start := TS.Unknown;
            T.Duration := TS.Unknown;
            T.Count_Known := False;
            T.Packet_Count := 0;
            T.Default := True;
            if Kind = Sound and then Lanes (Sound).Used then
               T.Language := Presentations.Choices (Source, Sound) (Lanes (Sound).Choice).Language;
            end if;
            Kinds (Kind).Described := True;
            Info.Tracks.Append (T);
         end Add;
      begin
         if Lane = Pictures then
            Info.Container := Item.Container;
            Add (Pictures, Item.Picture);
            if Item.Has_Sound and then not Lanes (Sound).Used then
               Add (Sound, Item.Sound);
            end if;
         else
            Add (Sound, Item.Sound);
         end if;
      end Describe_Track;

      --  Tell the reading task that the job has reached its place.
      procedure Announce is
      begin
         if Landed and then not Ready and then (not Lanes (Sound).Used or else Kinds (Sound).Described) then
            Info.Seekable := True;
            if Presentations.Length (Source) > 0 then
               Info.Duration := TS.At_Tick (Presentations.Length (Source));
            end if;
            Shared.Describe (Info);
            Ready := True;
            Shared.Land (Mine, TS.At_Tick (Landing), Ok);
         elsif Landed and then Ready then
            Shared.Land (Mine, TS.At_Tick (Landing), Ok);
         end if;
      end Announce;

      --  Begin a job: forget what was loaded, and find the place.
      procedure Begin_New (Status : out Status_Code) is
         Time : Tick;
      begin
         Landed := False;
         for L of Lanes loop
            L.Done := False;
            L.Fresh := True;
            L.Placed := False;
            L.Broken := False;
            L.Attempts := 0;
            L.Skips := 0;
            L.Not_Before := Ada.Real_Time.Time_First;
         end loop;
         Kinds (Pictures).Again := True;
         Kinds (Sound).Again := True;
         Lanes (Pictures).Choice := Decide (0);
         if Mine.From_Start then
            Presentations.Get_Start (Source, Lanes (Pictures).Choice, Time);
            Mine.Target := Time;
         elsif Mine.Choice = Videolib.Feeds.At_Or_Before and then Presentations.Length (Source) > 0 then
            --  Behind the end, the last point before it is meant.
            Mine.Target := Tick'Min (Mine.Target, Presentations.Length (Source) - 1);
         end if;
         Presentations.Locate
           (Source, Pictures, Lanes (Pictures).Choice, Mine.Target, Lanes (Pictures).Where, Status);
      end Begin_New;

      --  Load one segment of a lane. Idle tells that there was none yet.
      procedure Load (Lane : Lane_Kind; Idle : out Boolean) is
         L         : Lane_State renames Lanes (Lane);
         What      : Presentations.Slot;
         Other     : Presentations.Slot;
         Found     : Presentations.Answer;
         Content   : Segments.Content;
         Bytes     : Byte_Count;
         Result    : Verdict;
         S         : Status_Code;
         New_Choice : Positive;
         Place     : Presentations.Place;

         --  A failure: try again, skip in a live stream, or give up.
         procedure Handle (Why : Status_Code) is
         begin
            if not Shared.Is_Current (Mine) then
               return;
            elsif Why = Cancelled then
               --  Nobody waits for this job any longer, and no other has begun.
               Shared.Fail (Mine, Timed_Out);
               L.Done := True;
               return;
            end if;
            L.Attempts := L.Attempts + 1;
            Shared.Note ((Kind => Transfer_Failed, Detail => L.Attempts, Outcome => Why));
            if Why in Invalid_Argument | Protected_Content | Unsupported_Feature | Unsupported_Codec | Over_Limit
              or else (L.Attempts >= Max_Attempts
                       and then (not Presentations.Is_Live (Source) or else L.Fresh or else L.Skips >= Max_Skips))
            then
               Shared.Fail (Mine, Why);
               L.Done := True;
            elsif L.Attempts >= Max_Attempts then
               L.Skips := L.Skips + 1;
               L.Attempts := 0;
               L.Broken := True;
               L.Where.Index := L.Where.Index + 1;
               Shared.Note ((Kind => Segments_Skipped, Detail => 1, Outcome => Why));
            else
               L.Not_Before := Ada.Real_Time.Clock + Ada.Real_Time.Milliseconds (300);
            end if;
         end Handle;

         procedure Take_In is
         begin
            Describe_Track (Lane, Content);
            L.Attempts := 0;
            L.Skips := 0;
            Shared.Note_Segment
              ((if Lane = Pictures then Number_Of (L.Choice) else 0), Bytes, Speed, Presentations.Is_Live (Source));
            L.Where.Index := L.Where.Index + 1;
         end Take_In;

         Back : Natural := 0;
      begin
         Idle := False;
         if Lane = Sound and then not L.Placed then
            L.Choice := Presentations.Sound_For
              (Source, Lanes (Pictures).Choice, Natural_64'Max (E.Options.First_Bandwidth, Speed) / 5);
            Presentations.Locate (Source, Sound, L.Choice, Landing, L.Where, S);
            if S /= Ok then
               Handle (S);
               return;
            end if;
            L.Placed := True;
         end if;
         loop
            Presentations.Get (Source, Lane, L.Choice, L.Where, What, Found, S);
            if S /= Ok then
               Handle (S);
               return;
            end if;
            case Found is
               when Presentations.Later =>
                  Idle := True;
                  return;
               when Presentations.Finished =>
                  L.Done := True;
                  if Lane = Pictures and then not Landed then
                     Shared.Land (Mine, TS.Unknown, End_Of_Stream);
                  end if;
                  Shared.Finish (Mine, Lane);
                  return;
               when Presentations.Moved =>
                  if not L.Fresh then
                     L.Broken := True;
                     Shared.Note ((Kind => Segments_Skipped, others => <>));
                  end if;
               when Presentations.Found =>
                  exit;
            end case;
         end loop;

         --  Another quality, if it fits.
         New_Choice := (if Lane = Pictures then Decide (What.Length)
                        elsif Presentations.Is_DASH (Source) then L.Choice
                        else Presentations.Sound_For (Source, Lanes (Pictures).Choice, 0));
         if New_Choice /= L.Choice and then not L.Fresh then
            Presentations.Locate
              (Source, Lane, New_Choice, What.Start + Tick'Min (What.Length / 4, Second / 2), Place, S);
            if S = Ok then
               Presentations.Get (Source, Lane, New_Choice, Place, Other, Found, S);
            end if;
            if S = Ok and then Found = Presentations.Found then
               Fetch (Lane, Other, Content, Bytes, S);
               if S = Ok then
                  Admit (Lane, Other, Content, True, False, Result, S);
                  if Result = Taken_In then
                     L.Choice := New_Choice;
                     L.Where := Place;
                     Take_In;
                     return;
                  end if;
               end if;
               if S /= Cancelled then
                  Refusals := Refusals + 1;
               end if;
            end if;
            if not Shared.Is_Current (Mine) then
               return;
            end if;
         end if;

         loop
            Fetch (Lane, What, Content, Bytes, S);
            if S /= Ok then
               Handle (S);
               return;
            end if;
            Admit (Lane, What, Content, False, Back < 10, Result, S);
            case Result is
               when Taken_In =>
                  Take_In;
                  return;
               when Failed =>
                  Handle (S);
                  return;
               when Look_After | Does_Not_Fit =>
                  L.Where.Index := L.Where.Index + 1;
                  return;
               when Look_Before =>
                  --  The segment has no point to start at that early.
                  Back := (if What.Start <= 0 then 10 else Back + 1);
                  if Back < 10 then
                     Presentations.Locate (Source, Lane, L.Choice, What.Start - 1, L.Where, S);
                     if S = Ok then
                        Presentations.Get (Source, Lane, L.Choice, L.Where, Other, Found, S);
                     end if;
                     if S /= Ok then
                        Handle (S);
                        return;
                     end if;
                     if Found = Presentations.Found and then Other.Start < What.Start then
                        What := Other;
                     else
                        Back := 10;
                     end if;
                  end if;
            end case;
         end loop;
      end Load;

      --  Wait for the reading task, a while at most.
      procedure Rest (Time : Duration) is
      begin
         select
            Shared.Await_Change (Mine);
         or
            delay Time;
         end select;
      end Rest;

      Idle : Boolean;
      Best : Lane_Kind;
      Any  : Boolean;
      Opened : Boolean := False;
   begin
      loop
         exit when Shared.Is_Stopping;
         Token := Videolib.Limits.New_Token;
         Shared.Start_Job (Token, Mine);
         if not Opened then
            Presentations.Open (Source, To_String (E.Address), Rules, To_String (E.Options.Language), Status);
            if Status = Ok then
               Opened := True;
               Sort_Qualities;
               E.Tongues := To_Unbounded_String (Presentations.Languages (Source));
               Lanes (Pictures).Used := True;
               Lanes (Sound).Used := Presentations.Has_Sound_Lane (Source);
               Shared.Use_Lanes (Lanes (Sound).Used);
            end if;
         else
            Presentations.Set_Token (Source, Token);
            Status := Ok;
         end if;
         if Status = Ok then
            Begin_New (Status);
         end if;
         if Status /= Ok then
            Shared.Fail (Mine, Status);
            Shared.Await_Change (Mine);
         else
            while Shared.Is_Current (Mine) loop
               --  The lane with the least loaded that may go on.
               Any := False;
               Best := Pictures;
               for L in Lane_Kind loop
                  if Lanes (L).Used and then not Lanes (L).Done and then (L = Pictures or else Landed)
                    and then Ada.Real_Time.Clock >= Lanes (L).Not_Before
                    and then (Shared.Loaded (L) = 0
                              or else (Shared.Loaded (L) < E.Options.Ahead
                                       and then Shared.Loaded_Bytes < E.Options.Ahead_Bytes))
                    and then (not Any or else Shared.Loaded (L) < Shared.Loaded (Best))
                  then
                     Best := L;
                     Any := True;
                  end if;
               end loop;
               if Any then
                  Load (Best, Idle);
                  Announce;
                  if Idle then
                     --  Nothing new yet in this lane; the other one is asked after a short rest too.
                     Lanes (Best).Not_Before := Ada.Real_Time.Clock + Ada.Real_Time.Milliseconds (100);
                  end if;
               else
                  Rest (0.05);
               end if;
            end loop;
         end if;
      end loop;
   exception
      when Storage_Error =>
         Shared.Fail (Mine, Out_Of_Memory);
      when others =>
         --  An error of this program: the stream ends as failed.
         Shared.Fail (Mine, Invalid_State);
   end Downloader;

   ------------------------------------------------------------------------------------------------------------

   function Has_Ended (Item : Engine_Access) return Boolean is (Item.Worker'Terminated);

   procedure Free_All (Item : in out Engine_Access) is
   begin
      Free (Item.Worker);
      Free (Item);
   end Free_All;

   package Attic is new Videolib.Internal.Network.Attics (Engine, Engine_Access, Has_Ended, Free_All);

   procedure Shut (Item : in out Engine_Access) is
      Token  : Videolib.Limits.Cancellation_Token;
      Rounds : Natural := 0;
   begin
      Attic.Clear;
      if Item = null then
         return;
      end if;
      if Item.Worker /= null then
         Item.Shared.Stop;
         --  A job that starts at this moment has a token of its own.
         while not Item.Worker'Terminated loop
            Token := Item.Shared.Job_Token;
            Videolib.Limits.Cancel (Token);
            delay 0.001;
            Rounds := Rounds + 1;
            if Rounds = 100 then
               Attic.Put (Item);
               Item := null;
               return;
            end if;
         end loop;
         Free (Item.Worker);
      end if;
      Free (Item);
   end Shut;

   overriding procedure Finalize (Item : in out Holder) is
   begin
      Shut (Item.Engine);
   end Finalize;

   procedure Close (Item : in out Stream) is
   begin
      Shut (Item.Held.Engine);
   end Close;

   function Default_Options return Stream_Options is ((others => <>));

   --  Wait until the job has landed, the time is over, or the caller cancels.
   procedure Await (Item : in out Engine; Landed : out TS.Timestamp; Status : out Status_Code) is
      Limit : constant Ada.Real_Time.Time :=
        Ada.Real_Time.Clock + Ada.Real_Time.Seconds (Item.Options.Open_Limit);
   begin
      loop
         select
            Item.Shared.Await_Landing (Landed, Status);
            return;
         or
            delay 0.05;
         end select;
         if Videolib.Limits.Is_Cancelled (Item.Token) then
            Status := Cancelled;
            exit;
         elsif Ada.Real_Time.Clock >= Limit then
            Status := Timed_Out;
            exit;
         end if;
      end loop;
      Landed := TS.Unknown;
      Videolib.Limits.Cancel (Item.Shared.Job_Token);
   end Await;

   procedure Open
     (Item    : in out Stream;
      Address : String;
      Set     : Videolib.Network.Rules.Rule_Set;
      Status  : out Status_Code;
      Options : Stream_Options := Default_Options;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
   is
      Landed : TS.Timestamp;
      Old    : Videolib.Limits.Cancellation_Token;
   begin
      Close (Item);
      Item.Held.Engine := new Engine;
      declare
         E : Engine renames Item.Held.Engine.all;
      begin
         E.Address := To_Unbounded_String (Address);
         E.Set := Set;
         E.Options := Options;
         E.Token := Token;
         E.Shared.Begin_Job ((others => <>), Old);
         E.Worker := new Downloader (Item.Held.Engine);
         Await (E, Landed, Status);
      end;
      if Status = End_Of_Stream then
         --  A presentation without a single picture.
         Status := Malformed;
      end if;
      if Status /= Ok then
         Close (Item);
      end if;
   end Open;

   function Qualities (Item : Stream) return Quality_Vectors.Vector is
     (if Item.Held.Engine = null then Quality_Vectors.Empty_Vector else Item.Held.Engine.List);

   function Languages (Item : Stream) return String is
     (if Item.Held.Engine = null then "" else To_String (Item.Held.Engine.Tongues));

   procedure Choose (Item : in out Stream; Number : Natural) is
   begin
      if Item.Held.Engine /= null then
         Item.Held.Engine.Shared.Set_Choice (Number);
      end if;
   end Choose;

   function State (Item : Stream) return Stream_State is
     (if Item.Held.Engine = null then (others => <>) else Item.Held.Engine.Shared.State);

   procedure Take_Event (Item : in out Stream; Result : out Event; Found : out Boolean) is
   begin
      Result := (others => <>);
      Found := False;
      if Item.Held.Engine /= null then
         Item.Held.Engine.Shared.Take_Event (Result, Found);
      end if;
   end Take_Event;

   overriding procedure Describe
     (Feed : in out Stream; Info : out Videolib.Metadata.Media_Info; Status : out Status_Code) is
   begin
      Info := (others => <>);
      Status := Invalid_State;
      if Feed.Held.Engine /= null then
         Info := Feed.Held.Engine.Shared.Description;
         Status := Ok;
      end if;
   end Describe;

   overriding procedure Next_Packet
     (Feed : in out Stream; Packet : out Videolib.Packets.Packet; Status : out Status_Code) is
   begin
      Packet := Videolib.Packets.Null_Packet;
      if Feed.Held.Engine = null then
         Status := Invalid_State;
      elsif Videolib.Limits.Is_Cancelled (Feed.Held.Engine.Token) then
         Status := Cancelled;
      else
         Feed.Held.Engine.Shared.Take (Packet, Status);
      end if;
   end Next_Packet;

   overriding procedure Seek
     (Feed   : in out Stream;
      Track  : Track_Id;
      Target : Tick;
      Choice : Videolib.Feeds.Sync_Choice;
      Landed : out TS.Timestamp;
      Status : out Status_Code)
   is
      pragma Unreferenced (Track);
      Old : Videolib.Limits.Cancellation_Token;
   begin
      Landed := TS.Unknown;
      if Feed.Held.Engine = null then
         Status := Invalid_State;
         return;
      end if;
      Feed.Held.Engine.Shared.Begin_Job
        ((From_Start => False, Target => Tick'Max (0, Target), Choice => Choice, others => <>), Old);
      Videolib.Limits.Cancel (Old);
      Await (Feed.Held.Engine.all, Landed, Status);
   end Seek;

end Videolib.Network.Streams;
