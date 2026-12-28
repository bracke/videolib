with Ada.Numerics.Elementary_Functions;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Subtitles.Scripts.Captions;
with Videolib.Subtitles.Scripts.Markup;
with Videolib.Subtitles.Scripts.Reading;
with Videolib.Subtitles.Scripts.Substation;
with Videolib.Subtitles.Scripts.MP4_Text;
with Videolib.Subtitles.Scripts.Timed_XML;
with Videolib.Timestamps;

package body Videolib.Subtitles.Scripts is

   use type Videolib.Tracks.Track_Kind;
   use type Ada.Containers.Count_Type;
   use type Byte;
   use type Byte_Offset;

   package Diag renames Videolib.Diagnostics;

   --  A share of the way, with the power of an animation.
   function Raised (Part, Power : Float) return Float is
     (if Part <= 0.0 then 0.0 elsif Part >= 1.0 then 1.0
      else Ada.Numerics.Elementary_Functions."**" (Part, Float'Min (Power, 100.0)));

   function Empty return Script is (others => <>);

   function Length (Item : Script) return Natural is (Natural (Item.Events.Length));

   function Start (Item : Script; Index : Positive) return Tick is (Item.Events.Constant_Reference (Index).Start);

   function Finish (Item : Script; Index : Positive) return Tick is (Item.Events.Constant_Reference (Index).Finish);

   function Style_Name (Item : Script; Index : Positive) return String is
     (To_String (Item.Styles (Item.Events.Constant_Reference (Index).Style).Name));

   function Animated (Item : Script; Index : Positive) return Boolean is
     (Item.Events.Constant_Reference (Index).Changes);

   function Canvas_Width (Item : Script) return Positive is (Item.Wide);

   function Canvas_Height (Item : Script) return Positive is (Item.High);

   function Scaled_Borders (Item : Script) return Boolean is (Item.Scaled);
   function Layout_Height (Item : Script) return Natural is (Item.Layout_High);

   function Language (Item : Script) return String is (To_String (Item.Lang));

   function Skipped (Item : Script) return Natural is (Item.Skip_Count);

   function Diagnostics (Item : Script) return Diag.Diagnostic_List is (Item.Diag);

   function Font_Count (Item : Script) return Natural is (Natural (Item.Fonts.Length));

   function Font_Data (Item : Script; Index : Positive) return Byte_Array is
      Data : Videolib.Tracks.Byte_Vectors.Vector renames Item.Fonts.Constant_Reference (Index);
   begin
      return Result : Byte_Array (1 .. Byte_Offset (Data.Length)) do
         for I in Result'Range loop
            Result (I) := Data (Natural (I - 1));
         end loop;
      end return;
   end Font_Data;

   function Plain_Text (Item : Script; Index : Positive) return String is
      Result  : Unbounded_String;
      Drawing : Boolean := False;
   begin
      for T of Item.Events.Constant_Reference (Index).Tokens loop
         case T.Kind is
            when Text_Token =>
               if not Drawing then
                  Append (Result, T.Text);
               end if;
            when Hard_Break => Append (Result, ASCII.LF);
            when Soft_Break => Append (Result, ' ');
            when Tag_Drawing => Drawing := T.Values (1) > 0.0;
            when others     => null;
         end case;
      end loop;
      return To_String (Result);
   end Plain_Text;

   ------------------------------------------------------------------------------------------------------------
   --  Looks at a time

   function Mix (From, To, Part : Float) return Float is (From + (To - From) * Part);

   function Mix (From : Byte; To, Part : Float) return Byte is
     (Byte (Float'Max (0.0, Float'Min (255.0, Float'Rounding (Mix (Float (From), To, Part))))));

   --  Apply a tag to a look. Part is how far an animation has come.
   procedure Change (Shown : in out Look; T : Token; Base : Look; Part : Float := 1.0) is
      V : constant Float := T.Values (1);
      G : constant Boolean := T.Given > 0;

      procedure Set (Item : in out Float; Normal : Float; Least : Float := Float'First) is
      begin
         Item := Float'Max (Least, Mix (Item, (if G then V else Normal), Part));
      end Set;

      procedure Shade (Item : in out Colour; Normal : Colour) is
      begin
         Item.Red := Mix (Item.Red, (if G then T.Values (1) else Float (Normal.Red)), Part);
         Item.Green := Mix (Item.Green, (if G then T.Values (2) else Float (Normal.Green)), Part);
         Item.Blue := Mix (Item.Blue, (if G then T.Values (3) else Float (Normal.Blue)), Part);
      end Shade;

      procedure Fade (Item : in out Colour; Normal : Colour) is
      begin
         Item.Alpha := Mix (Item.Alpha, (if G then V else Float (Normal.Alpha)), Part);
      end Fade;
   begin
      case T.Kind is
         when Tag_Border    =>
            Set (Shown.Border_X, Base.Border_X, 0.0);
            Set (Shown.Border_Y, Base.Border_Y, 0.0);
         when Tag_Border_X  => Set (Shown.Border_X, Base.Border_X, 0.0);
         when Tag_Border_Y  => Set (Shown.Border_Y, Base.Border_Y, 0.0);
         when Tag_Shadow    =>
            Set (Shown.Shadow_X, Base.Shadow_X, 0.0);
            Set (Shown.Shadow_Y, Base.Shadow_Y, 0.0);
         when Tag_Shadow_X  => Set (Shown.Shadow_X, Base.Shadow_X);
         when Tag_Shadow_Y  => Set (Shown.Shadow_Y, Base.Shadow_Y);
         when Tag_Edge_Blur =>
            Shown.Edge_Blur :=
              Natural (Float'Max (0.0, Float'Min (100.0, Mix (Float (Shown.Edge_Blur), (if G then V else 0.0), Part))));
         when Tag_Blur      => Shown.Blur := Float'Max (0.0, Float'Min (100.0, Mix (Shown.Blur, V, Part)));
         when Tag_Size      =>
            Set (Shown.Size, Base.Size);
            if Shown.Size <= 0.0 then
               Shown.Size := Base.Size;
            end if;
         when Tag_Size_Step =>
            Shown.Size := Shown.Size * (1.0 + Part * V / 10.0);
            if Shown.Size <= 0.0 then
               Shown.Size := Base.Size;
            end if;
         when Tag_Scale_X   => Set (Shown.Scale_X, Base.Scale_X, 0.0);
         when Tag_Scale_Y   => Set (Shown.Scale_Y, Base.Scale_Y, 0.0);
         when Tag_Spacing   => Set (Shown.Spacing, Base.Spacing);
         when Tag_Angle_X   => Set (Shown.Angle_X, 0.0);
         when Tag_Angle_Y   => Set (Shown.Angle_Y, 0.0);
         when Tag_Angle_Z   => Set (Shown.Angle_Z, Base.Angle_Z);
         when Tag_Shear_X   => Set (Shown.Shear_X, 0.0);
         when Tag_Shear_Y   => Set (Shown.Shear_Y, 0.0);
         when Tag_Colour_1  => Shade (Shown.Primary, Base.Primary);
         when Tag_Colour_2  => Shade (Shown.Secondary, Base.Secondary);
         when Tag_Colour_3  => Shade (Shown.Outline, Base.Outline);
         when Tag_Colour_4  => Shade (Shown.Back, Base.Back);
         when Tag_Alpha_1   => Fade (Shown.Primary, Base.Primary);
         when Tag_Alpha_2   => Fade (Shown.Secondary, Base.Secondary);
         when Tag_Alpha_3   => Fade (Shown.Outline, Base.Outline);
         when Tag_Alpha_4   => Fade (Shown.Back, Base.Back);
         when Tag_Alpha_All =>
            Fade (Shown.Primary, Base.Primary);
            Fade (Shown.Secondary, Base.Secondary);
            Fade (Shown.Outline, Base.Outline);
            Fade (Shown.Back, Base.Back);
         when Tag_Bold      =>
            Shown.Weight := (if not G then Base.Weight elsif V = 1.0 then 700 elsif V < 100.0 then 400
                             else Natural (Float'Min (1_000.0, V)));
         when Tag_Italic    => Shown.Italic := (if G then V /= 0.0 else Base.Italic);
         when Tag_Underline => Shown.Underline := (if G then V /= 0.0 else Base.Underline);
         when Tag_Strike    => Shown.Strike := (if G then V /= 0.0 else Base.Strike);
         when Tag_Font      => Shown.Font := (if Length (T.Text) > 0 then T.Text else Base.Font);
         when Tag_Scale_Reset =>
            Shown.Scale_X := Base.Scale_X;
            Shown.Scale_Y := Base.Scale_Y;
         when Tag_Box       => Shown.Box := (if G then V /= 0.0 else Base.Box);
         when others        => null;
      end case;
   end Change;

   function Resolve (Item : Script; Index : Positive; Time : Tick) return Shown_Event is
      E        : Event renames Item.Events.Constant_Reference (Index);
      Base     : Look := Item.Styles (E.Style).Shown;
      Now      : Look := Base;
      --  Times are in milliseconds from the start.
      Moment   : constant Float := Float (Tick'Max (0, Tick'Min (Time, E.Finish - 1) - E.Start)) / 1.0E6;
      Span     : constant Float := Float (E.Finish - E.Start) / 1.0E6;
      Result   : Shown_Event;
      Drawing  : Float := 0.0;
      Shift    : Float := 0.0;
      --  The syllable's start and how long it lasts.
      Sung_At, Sung_For : Float := 0.0;
      Syllable : Token_Kind := Text_Token;
      Has_Place, Has_Alignment, Has_Fade : Boolean := False;

      --  How far time has come from First to Last.
      function Progress (First, Last : Float) return Float is
        (if Moment < First then 0.0 elsif Moment >= Last then 1.0 else (Moment - First) / (Last - First));

      procedure Set_Karaoke is
      begin
         Now.Karaoke := No_Karaoke;
         Now.Sung_Part := 0.0;
         case Syllable is
            when Tag_Karaoke         =>
               if Moment < Sung_At then
                  Now.Karaoke := Unsung;
               end if;
            when Tag_Karaoke_Outline =>
               if Moment < Sung_At then
                  Now.Karaoke := No_Outline;
               end if;
            when Tag_Karaoke_Sweep   =>
               if Moment < Sung_At then
                  Now.Karaoke := Unsung;
               elsif Moment < Sung_At + Sung_For then
                  Now.Karaoke := Sweeping;
                  Now.Sung_Part := (Moment - Sung_At) / Sung_For;
               end if;
            when others => null;
         end case;
      end Set_Karaoke;

      procedure Set_Clip (T : Token; Part : Float) is
         Had : constant Boolean := Result.Clip /= Everywhere and then Length (Result.Clip_Shape) = 0;
      begin
         Result.Clip_Left := Mix ((if Had then Result.Clip_Left else 0.0), T.Values (1), Part);
         Result.Clip_Top := Mix ((if Had then Result.Clip_Top else 0.0), T.Values (2), Part);
         Result.Clip_Right := Mix ((if Had then Result.Clip_Right else Float (Item.Wide)), T.Values (3), Part);
         Result.Clip_Bottom := Mix ((if Had then Result.Clip_Bottom else Float (Item.High)), T.Values (4), Part);
         Result.Clip := (if T.Values (5) /= 0.0 then Outside else Inside);
         Result.Clip_Shape := Null_Unbounded_String;
      end Set_Clip;

      procedure Animate (T : Token; First : Positive) is
         From  : constant Float := T.Values (1);
         Last  : constant Float := (if T.Values (2) <= 0.0 then Span else T.Values (2));
         Power : constant Float := T.Values (3);
         Part  : Float := Progress (From, Last);
      begin
         if Part > 0.0 and then Part < 1.0 and then Power /= 1.0 then
            Part := (if Power <= 0.0 then 1.0 else Raised (Part, Power));
         end if;
         if Part > 0.0 then
            for I in First .. First + Natural (T.Values (4)) - 1 loop
               declare
                  Own : Token renames E.Tokens.Constant_Reference (I);
               begin
                  if Own.Kind = Tag_Clip then
                     Set_Clip (Own, Part);
                  elsif Own.Kind in Animated_Tag then
                     Change (Now, Own, Base, Part);
                  end if;
               end;
            end loop;
         end if;
      end Animate;

      I : Positive := 1;
   begin
      Result.Layer := E.Layer;
      Result.Alignment := Item.Styles (E.Style).Alignment;
      Result.Left := E.Left;
      Result.Right := E.Right;
      Result.Vertical := E.Vertical;
      Result.Wrap := Item.Wrap;
      Result.By_Letters := Item.Styles (Item.Events (Index).Style).By_Letters;
      Result.Moves := E.Moves;
      Result.To_Right := E.To_Right;
      Result.Upper := E.Upper;
      Result.Lower := E.Lower;
      Result.Soft_Edge := E.Soft_Edge;
      if E.Moves /= No_Movement then
         Result.Travelled := Moment / E.Delay_Of_Step;
      end if;
      while I <= Natural (E.Tokens.Length) loop
         declare
            T : Token renames E.Tokens.Constant_Reference (I);
            V : Arguments renames T.Values;
         begin
            case T.Kind is
               when Text_Token =>
                  Set_Karaoke;
                  Result.Pieces.Append
                    (Piece'(Kind        => (if Drawing > 0.0 then Shape else Words),
                            Text        => T.Text,
                            Style       => Now,
                            Shape_Scale => Float'Max (1.0, Drawing),
                            Shape_Shift => Shift));
               when Hard_Break =>
                  Result.Pieces.Append (Piece'(Kind => Line_Break, Style => Now, others => <>));
               when Soft_Break =>
                  Result.Pieces.Append
                    (Piece'(Kind   => (if Result.Wrap = No_Wrapping then Line_Break else Words),
                            Text   => To_Unbounded_String (" "),
                            Style  => Now,
                            others => <>));
               when Tag_Clip =>
                  Set_Clip (T, 1.0);
               when Tag_Border .. Tag_Alpha_All | Tag_Bold .. Tag_Scale_Reset | Tag_Box =>
                  Change (Now, T, Base);
               when Tag_Reset =>
                  Base := Item.Styles (Positive (V (1))).Shown;
                  Now := Base;
               when Tag_Karaoke | Tag_Karaoke_Sweep | Tag_Karaoke_Outline =>
                  Sung_At := Sung_At + Sung_For;
                  Sung_For := V (1);
                  Syllable := T.Kind;
               when Tag_Karaoke_At =>
                  Sung_At := V (1);
                  Sung_For := 0.0;
               when Tag_Drawing =>
                  Drawing := V (1);
               when Tag_Baseline =>
                  Shift := V (1);
               when Tag_Alignment =>
                  --  Of these the first counts.
                  if not Has_Alignment then
                     Result.Alignment := (if T.Given > 0 then Keypad (V (1)) else Item.Styles (E.Style).Alignment);
                     Has_Alignment := True;
                  end if;
               when Tag_Wrap =>
                  Result.Wrap := (if T.Given > 0 then Wrapping'Val (Natural (V (1))) else Item.Wrap);
               when Tag_Position | Tag_Move =>
                  if not Has_Place then
                     Result.Positioned := True;
                     Result.X := V (1);
                     Result.Y := V (2);
                     if T.Kind = Tag_Move then
                        declare
                           Part : constant Float :=
                             (if V (5) <= 0.0 and then V (6) <= 0.0 then Progress (0.0, Span)
                              else Progress (V (5), V (6)));
                        begin
                           Result.X := Mix (V (1), V (3), Part);
                           Result.Y := Mix (V (2), V (4), Part);
                        end;
                     end if;
                     Has_Place := True;
                  end if;
               when Tag_Origin =>
                  if not Result.Has_Origin then
                     Result.Has_Origin := True;
                     Result.Origin_X := V (1);
                     Result.Origin_Y := V (2);
                  end if;
               when Tag_Fade =>
                  --  Three opacities and four times; the last two from the end of the event when negative.
                  if not Has_Fade then
                     declare
                        Out_From : constant Float := (if V (6) < 0.0 then Span + V (6) + V (7) else V (6));
                        Out_To   : constant Float := (if V (6) < 0.0 then Span + V (7) else V (7));
                     begin
                        Result.Opacity :=
                          (if Moment < V (5) then Mix (V (1), V (2), Progress (V (4), V (5)))
                           elsif Moment < Out_From then V (2)
                           else Mix (V (2), V (3), Progress (Out_From, Out_To)));
                     end;
                     Has_Fade := True;
                  end if;
               when Tag_Clip_Shape =>
                  Result.Clip := (if V (2) /= 0.0 then Outside else Inside);
                  Result.Clip_Shape := T.Text;
                  Result.Clip_Scale := Float'Max (1.0, V (1));
               when Tag_Animate =>
                  Animate (T, I + 1);
                  I := I + Natural (V (4));
            end case;
         end;
         I := I + 1;
      end loop;
      return Result;
   end Resolve;

   ------------------------------------------------------------------------------------------------------------
   --  Queries

   --  The events that start at or before Time.
   function Started (Item : Script; Time : Tick) return Natural is
      Low  : Natural := 0;
      High : Natural := Length (Item);
   begin
      while Low < High loop
         declare
            Middle : constant Positive := Low + (High - Low + 1) / 2;
         begin
            if Item.Events.Constant_Reference (Middle).Start <= Time then
               Low := Middle;
            else
               High := Middle - 1;
            end if;
         end;
      end loop;
      return Low;
   end Started;

   function Active (Item : Script; Time : Tick) return Index_Vectors.Vector is
      Result : Index_Vectors.Vector;
   begin
      for I in reverse 1 .. Started (Item, Time) loop
         exit when Item.Max_Finish (I) <= Time;
         if Finish (Item, I) > Time then
            Result.Prepend (I);
         end if;
      end loop;
      return Result;
   end Active;

   procedure Next_Change (Item : Script; Time : Tick; Change : out Tick; Found : out Boolean) is
      Last : constant Natural := Started (Item, Time);
   begin
      Change := Tick'Last;
      for I in reverse 1 .. Last loop
         exit when Item.Max_Finish (I) <= Time;
         if Finish (Item, I) > Time then
            Change := Tick'Min (Change, Finish (Item, I));
         end if;
      end loop;
      if Last < Length (Item) then
         Change := Tick'Min (Change, Start (Item, Last + 1));
      end if;
      Found := Change < Tick'Last;
      if not Found then
         Change := 0;
      end if;
   end Next_Change;

   function To_Cues (Item : Script) return Cue_Track is
      Result : Cue_Track := Videolib.Subtitles.Empty;

      --  Captions fill their rows with no-break spaces, which are in the way where rows are not placed.
      function Without_Padding (Text : String) return String is
         Hard   : constant String := [Character'Val (16#C2#), Character'Val (16#A0#)];
         Kept   : Unbounded_String;
         First  : Positive := Text'First;
         Last   : Natural;
      begin
         loop
            Last := First;
            while Last <= Text'Last and then Text (Last) /= ASCII.LF loop
               Last := Last + 1;
            end loop;
            declare
               From : Positive := First;
               To   : Natural := Last - 1;
            begin
               while From < To and then Text (From .. From + 1) = Hard loop
                  From := From + 2;
               end loop;
               while To > From and then Text (To - 1 .. To) = Hard loop
                  To := To - 2;
               end loop;
               Append (Kept, Text (From .. To));
            end;
            exit when Last > Text'Last;
            Append (Kept, ASCII.LF);
            First := Last + 1;
         end loop;
         return To_String (Kept);
      end Without_Padding;
   begin
      for I in 1 .. Length (Item) loop
         declare
            Text : constant String := Without_Padding (Plain_Text (Item, I));
         begin
            if (for some C of Text => C not in ' ' | ASCII.LF) then
               Result.Cues.Append
                 (Cue'(Sequence   => Result.Cues.Last_Index + 1,
                       Start      => Start (Item, I),
                       Finish     => Finish (Item, I),
                       Text       => To_Unbounded_String (Text),
                       Had_Markup => True,
                       others     => <>));
               Result.Max_Finish.Append
                 (if Result.Max_Finish.Is_Empty then Finish (Item, I)
                  else Tick'Max (Finish (Item, I), Result.Max_Finish.Last_Element));
            end if;
         end;
      end loop;
      Result.Lang := Item.Lang;
      Result.Is_Styled := True;
      Result.Skip_Count := Item.Skip_Count;
      Result.Diag := Item.Diag;
      return Result;
   end To_Cues;

   ------------------------------------------------------------------------------------------------------------
   --  Making scripts

   procedure Damage (B : in out Builder; Detail : String; Status : in out Status_Code) is
   begin
      Diag.Add (B.Result.Diag, Diag.Subtitle_Bad_Cue, Detail => "entry" & B.Number'Image & ": " & Detail);
      if B.Errors = Reject_Input then
         Status := Malformed;
      else
         B.Result.Skip_Count := B.Result.Skip_Count + 1;
         Status := Ok;
      end if;
   end Damage;

   procedure Add (B : in out Builder; Item : Event; Status : in out Status_Code) is
      Bytes : Natural := 0;
   begin
      if Status /= Ok or else (for all T of Item.Tokens => T.Kind not in Text_Token) then
         return;
      end if;
      if Item.Finish <= Item.Start then
         --  Events that are never shown are common in scripts, and no damage.
         return;
      end if;
      for T of Item.Tokens loop
         Bytes := Bytes + Length (T.Text);
      end loop;
      if Natural (B.Result.Events.Length) >= B.Bounds.Max_Cues
        or else Byte_Count (Bytes) > B.Bounds.Max_Cue_Bytes
        or else Byte_Count (Item.Tokens.Length) > B.Bounds.Max_Cue_Bytes
      then
         Diag.Add (B.Result.Diag, Diag.Generic_Limit,
                   Detail => "more events than Max_Cues or one beyond Max_Cue_Bytes");
         Status := Over_Limit;
         return;
      end if;
      B.Result.Events.Append (Item);
      declare
         E : Event renames B.Result.Events.Reference (B.Result.Events.Last_Index);
      begin
         E.Sequence := Positive (B.Result.Events.Length);
         E.Changes := E.Moves /= No_Movement
           or else (for some T of E.Tokens =>
                      T.Kind in Tag_Move | Tag_Fade | Tag_Animate | Tag_Karaoke .. Tag_Karaoke_At);
      end;
   end Add;

   function Before (Left, Right : Event) return Boolean is
     (Left.Start < Right.Start or else (Left.Start = Right.Start and then Left.Sequence < Right.Sequence));

   package Sorting is new Event_Vectors.Generic_Sorting (Before);

   procedure Settle (Item : in out Script) is
      Latest : Tick := Tick'First;
   begin
      Sorting.Sort (Item.Events);
      Item.Max_Finish.Clear;
      for E of Item.Events loop
         Latest := Tick'Max (Latest, E.Finish);
         Item.Max_Finish.Append (Latest);
      end loop;
   end Settle;

   procedure Finish (B : in out Builder; Result : out Script; Status : Status_Code) is
   begin
      if Status = Ok then
         Settle (B.Result);
         Result := B.Result;
      else
         Result := (Diag => B.Result.Diag, others => <>);
      end if;
   end Finish;

   function From_Cues (Cues : Cue_Track; Format : Text_Format) return Script is
      B : Builder := (others => <>);
   begin
      B.Bounds := Videolib.Limits.Hard_Maxima;
      Markup.Convert (B, Cues, Format);
      Settle (B.Result);
      return B.Result;
   end From_Cues;

   function Text_Of (Data : Byte_Array) return String is
     ([for I in 1 .. Data'Length => Character'Val (Data (Data'First + Byte_Offset (I) - 1))]);

   procedure Parse
     (Data   : Byte_Array;
      Format : Styled_Format;
      Result : out Script;
      Status : out Status_Code;
      Errors : Error_Policy := Skip_Cue;
      Bounds : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
   is
      B : Builder := (Errors => Errors, Bounds => Bounds, others => <>);
   begin
      Result := Empty;
      Status := Ok;
      if Byte_Count (Data'Length) > Bounds.Max_Subtitle_Bytes then
         Diag.Add (Result.Diag, Diag.Generic_Limit, Detail => "subtitle file larger than Max_Subtitle_Bytes");
         Status := Over_Limit;
         return;
      end if;
      case Format is
         when ASS  => Substation.Parse_File (B, Data, Status);
         when TTML => Timed_XML.Parse_Document (B, Text_Of (Data), 0, Tick'Last, Status);
         when SCC  => Captions.Parse_SCC (B, Text_Of (Data), Status);
      end case;
      Finish (B, Result, Status);
   end Parse;

   procedure Load_Track
     (Reader  : in out Videolib.Readers.Reader;
      Track   : Track_Id;
      Result  : out Script;
      Status  : out Status_Code;
      Service : Positive := 1;
      Errors  : Error_Policy := Skip_Cue;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token) is separate;

   procedure Add_Fonts
     (Reader : in out Videolib.Readers.Reader;
      Item   : in out Script;
      Status : out Status_Code;
      Bounds : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
   is
      Left : Byte_Count := Bounds.Max_Font_Bytes;
      Data : Videolib.Tracks.Byte_Vectors.Vector;

      function Is_Font (A : Videolib.Metadata.Attachment) return Boolean is
         Name : constant String := Reading.Lower (To_String (A.Name));
         Kind : constant String := Reading.Lower (To_String (A.Media_Type));
      begin
         return Index (To_Unbounded_String (Kind), "font") > 0
           or else Index (To_Unbounded_String (Kind), "opentype") > 0
           or else (Name'Length > 4 and then Name (Name'Last - 3 .. Name'Last) in ".ttf" | ".otf" | ".ttc" | ".otc");
      end Is_Font;

      List : constant Videolib.Metadata.Attachment_Vectors.Vector := Videolib.Readers.Inspect (Reader).Attachments;
   begin
      Status := Ok;
      for I in 1 .. Natural (List.Length) loop
         exit when Status /= Ok or else Natural (Item.Fonts.Length) >= Substation.Max_Fonts;
         if Is_Font (List (I)) then
            Videolib.Readers.Read_Attachment (Reader, I, Left, Data, Status);
            if Status = Ok then
               Left := Left - Byte_Count (Data.Length);
               Item.Fonts.Append (Data);
            elsif Status = Over_Limit then
               Diag.Add (Item.Diag, Diag.Generic_Limit, Detail => "fonts beyond Max_Font_Bytes");
            end if;
         end if;
      end loop;
   end Add_Fonts;

   procedure Load_File
     (Path    : String;
      Track   : Track_Id;
      Result  : out Script;
      Status  : out Status_Code;
      Service : Positive := 1;
      Errors  : Error_Policy := Skip_Cue;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
   is
      Reader : Videolib.Readers.Reader;
   begin
      Result := Empty;
      Videolib.Readers.Open_File (Reader, Path, (Require_Video => False, Token => Token, others => <>),
                                  Bounds, Status);
      if Status = Ok then
         Load_Track (Reader, Track, Result, Status, Service, Errors, Bounds, Token);
      end if;
      if Status = Ok then
         Add_Fonts (Reader, Result, Status, Bounds);
      end if;
      Videolib.Readers.Close (Reader);
   end Load_File;

end Videolib.Subtitles.Scripts;
