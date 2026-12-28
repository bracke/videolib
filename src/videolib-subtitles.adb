with Ada.Containers.Generic_Array_Sort;
with Ada.Strings.Fixed;
with Ada.Streams;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Sources;
with Videolib.Subtitles.Scripts;
with Videolib.Timestamps;
with Videolib.Tracks;

package body Videolib.Subtitles is

   use Ada.Strings.Unbounded;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Containers.Count_Type;
   use type Videolib.Tracks.Track_Kind;

   package Diag renames Videolib.Diagnostics;
   package TS renames Videolib.Timestamps;

   Replacement : constant String := Character'Val (16#EF#) & Character'Val (16#BF#) & Character'Val (16#BD#);
   LF          : constant Character := ASCII.LF;

   Nanoseconds_Per_Millisecond : constant := 1_000_000;
   Max_Hours                   : constant := 2_000_000;

   function Empty return Cue_Track is (others => <>);

   function Length (Item : Cue_Track) return Natural is (Natural (Item.Cues.Length));

   function Element (Item : Cue_Track; Index : Positive) return Cue is (Item.Cues (Index));

   function Source_Track (Item : Cue_Track) return Track_Id is (Item.Track);

   function Language (Item : Cue_Track) return String is (To_String (Item.Lang));

   function Styled (Item : Cue_Track) return Boolean is (Item.Is_Styled);

   function Skipped (Item : Cue_Track) return Natural is (Item.Skip_Count);

   function Diagnostics (Item : Cue_Track) return Diag.Diagnostic_List is (Item.Diag);

   ------------------------------------------------------------------------------------------------------------
   --  UTF-8

   --  Validate UTF-8 (RFC 3629: no overlong forms, surrogates or values above U+10FFFF), drop a leading
   --  byte order mark and replace U+0000 with U+FFFD.
   procedure Clean_Text
     (Data   : Byte_Array;
      Text   : out Unbounded_String;
      Bad_At : out Byte_Offset;
      Status : out Status_Code)
   is
      I : Byte_Offset := Data'First;
   begin
      Text := Null_Unbounded_String;
      Bad_At := 0;
      Status := Ok;
      if Data'Length >= 3 and then Data (I) = 16#EF# and then Data (I + 1) = 16#BB# and then Data (I + 2) = 16#BF#
      then
         I := I + 3;
      end if;
      while I <= Data'Last loop
         declare
            B     : constant Byte := Data (I);
            Count : Byte_Offset;
            Low   : Byte := 16#80#;
            High  : Byte := 16#BF#;
         begin
            if B = 0 then
               Append (Text, Replacement);
               I := I + 1;
            elsif B < 16#80# then
               Append (Text, Character'Val (B));
               I := I + 1;
            else
               case B is
                  when 16#C2# .. 16#DF# => Count := 2;
                  when 16#E0# => Count := 3; Low := 16#A0#;
                  when 16#E1# .. 16#EC# | 16#EE# .. 16#EF# => Count := 3;
                  when 16#ED# => Count := 3; High := 16#9F#;
                  when 16#F0# => Count := 4; Low := 16#90#;
                  when 16#F1# .. 16#F3# => Count := 4;
                  when 16#F4# => Count := 4; High := 16#8F#;
                  when others =>
                     Bad_At := I;
                     Status := Malformed;
                     return;
               end case;
               if Data'Last - I < Count - 1 then
                  Bad_At := I;
                  Status := Malformed;
                  return;
               end if;
               for K in 1 .. Count - 1 loop
                  declare
                     C : constant Byte := Data (I + K);
                  begin
                     if (K = 1 and then (C < Low or else C > High)) or else (K > 1 and then C not in 16#80# .. 16#BF#)
                     then
                        Bad_At := I;
                        Status := Malformed;
                        return;
                     end if;
                  end;
               end loop;
               for K in 0 .. Count - 1 loop
                  Append (Text, Character'Val (Data (I + K)));
               end loop;
               I := I + Count;
            end if;
         end;
      end loop;
   end Clean_Text;

   --  The UTF-8 encoding of a code point (a valid scalar value).
   function Encode (Code : Natural) return String is
     (if Code < 16#80# then [Character'Val (Code)]
      elsif Code < 16#800# then
        [Character'Val (16#C0# + Code / 64), Character'Val (16#80# + Code mod 64)]
      elsif Code < 16#1_0000# then
        [Character'Val (16#E0# + Code / 4096), Character'Val (16#80# + (Code / 64) mod 64),
         Character'Val (16#80# + Code mod 64)]
      else
        [Character'Val (16#F0# + Code / 262_144), Character'Val (16#80# + (Code / 4096) mod 64),
         Character'Val (16#80# + (Code / 64) mod 64), Character'Val (16#80# + Code mod 64)]);

   ------------------------------------------------------------------------------------------------------------
   --  Lines

   type Line_Span is record
      First : Positive := 1;
      Last  : Natural := 0;
   end record;

   package Line_Vectors is new Ada.Containers.Vectors (Positive, Line_Span);

   --  Split at CR LF, LF or CR.
   function Split (S : String) return Line_Vectors.Vector is
      Result : Line_Vectors.Vector;
      Start  : Positive := S'First;
      I      : Positive := S'First;
   begin
      while I <= S'Last loop
         if S (I) = ASCII.CR or else S (I) = LF then
            Result.Append (Line_Span'(First => Start, Last => I - 1));
            if S (I) = ASCII.CR and then I < S'Last and then S (I + 1) = LF then
               I := I + 1;
            end if;
            Start := I + 1;
         end if;
         I := I + 1;
      end loop;
      if Start <= S'Last then
         Result.Append (Line_Span'(First => Start, Last => S'Last));
      end if;
      return Result;
   end Split;

   function Contains_Arrow (S : String) return Boolean is
   begin
      for I in S'First .. S'Last - 2 loop
         if S (I .. I + 2) = "-->" then
            return True;
         end if;
      end loop;
      return False;
   end Contains_Arrow;

   function Is_Space (C : Character) return Boolean is (C = ' ' or else C = ASCII.HT);

   function Is_Digit (C : Character) return Boolean is (C in '0' .. '9');

   function Is_Letter (C : Character) return Boolean is (C in 'a' .. 'z' | 'A' .. 'Z');

   --  Whether a line is Word alone or Word followed by a space, a tab or more text after one of them.
   function Starts_Block (S : String; Word : String) return Boolean is
     (S'Length >= Word'Length and then S (S'First .. S'First + Word'Length - 1) = Word
      and then (S'Length = Word'Length or else Is_Space (S (S'First + Word'Length))));

   ------------------------------------------------------------------------------------------------------------
   --  Timestamps

   --  Collect digits from Pos; Count is their number and Value their value (saturated above Max_Hours).
   procedure Digits_At (S : String; Pos : in out Natural; Value : out Natural; Count : out Natural) is
   begin
      Value := 0;
      Count := 0;
      while Pos <= S'Last and then Is_Digit (S (Pos)) loop
         if Value <= Max_Hours then
            Value := Value * 10 + (Character'Pos (S (Pos)) - Character'Pos ('0'));
         end if;
         Count := Count + 1;
         Pos := Pos + 1;
      end loop;
   end Digits_At;

   function To_Ticks (H, M, Sec, Ms : Natural) return Tick is
     ((((Tick (H) * 60 + Tick (M)) * 60 + Tick (Sec)) * 1000 + Tick (Ms)) * Nanoseconds_Per_Millisecond);

   --  A WebVTT timestamp: (hours ":")? minutes ":" seconds "." thousandths, where hours has two or more
   --  digits, minutes and seconds two digits up to 59 and thousandths three digits (W3C WebVTT, "collect a
   --  WebVTT timestamp").
   procedure WebVTT_Time (S : String; Pos : in out Natural; Value : out Tick; Ok_Out : out Boolean) is
      V1, V2, V3, V4 : Natural := 0;
      N1, N2, N3, N4 : Natural := 0;
      Hours_Given    : Boolean;
      H, M, Sec      : Natural;
   begin
      Value := 0;
      Ok_Out := False;
      Digits_At (S, Pos, V1, N1);
      if N1 = 0 then
         return;
      end if;
      Hours_Given := N1 /= 2 or else V1 > 59;
      if Pos > S'Last or else S (Pos) /= ':' then
         return;
      end if;
      Pos := Pos + 1;
      Digits_At (S, Pos, V2, N2);
      if N2 /= 2 then
         return;
      end if;
      if Hours_Given or else (Pos <= S'Last and then S (Pos) = ':') then
         if Pos > S'Last or else S (Pos) /= ':' then
            return;
         end if;
         Pos := Pos + 1;
         Digits_At (S, Pos, V3, N3);
         if N3 /= 2 then
            return;
         end if;
         H := V1;
         M := V2;
         Sec := V3;
      else
         H := 0;
         M := V1;
         Sec := V2;
      end if;
      if Pos > S'Last or else S (Pos) /= '.' then
         return;
      end if;
      Pos := Pos + 1;
      Digits_At (S, Pos, V4, N4);
      if N4 /= 3 or else M > 59 or else Sec > 59 or else H > Max_Hours then
         return;
      end if;
      Value := To_Ticks (H, M, Sec, V4);
      Ok_Out := True;
   end WebVTT_Time;

   --  An SRT timestamp: hours ":" minutes ":" seconds ("," or ".") milliseconds, hours one or more digits,
   --  minutes and seconds two digits up to 59, milliseconds three digits.
   procedure SRT_Time (S : String; Pos : in out Natural; Value : out Tick; Ok_Out : out Boolean) is
      H, M, Sec, Ms : Natural := 0;
      NH, NM, NS, NMs : Natural := 0;
   begin
      Value := 0;
      Ok_Out := False;
      Digits_At (S, Pos, H, NH);
      if NH = 0 or else Pos > S'Last or else S (Pos) /= ':' then
         return;
      end if;
      Pos := Pos + 1;
      Digits_At (S, Pos, M, NM);
      if NM /= 2 or else Pos > S'Last or else S (Pos) /= ':' then
         return;
      end if;
      Pos := Pos + 1;
      Digits_At (S, Pos, Sec, NS);
      if NS /= 2 or else Pos > S'Last or else S (Pos) not in ',' | '.' then
         return;
      end if;
      Pos := Pos + 1;
      Digits_At (S, Pos, Ms, NMs);
      if NMs /= 3 or else M > 59 or else Sec > 59 or else H > Max_Hours then
         return;
      end if;
      Value := To_Ticks (H, M, Sec, Ms);
      Ok_Out := True;
   end SRT_Time;

   --  A timing line: start, whitespace, "-->", whitespace, end, then optional whitespace and settings.
   procedure Timing
     (S        : String;
      Format   : Text_Format;
      Start    : out Tick;
      Finish   : out Tick;
      Settings : out Unbounded_String;
      Ok_Out   : out Boolean)
   is
      Pos  : Natural := S'First;
      Good : Boolean;

      procedure Stamp (Value : out Tick) is
      begin
         if Format = WebVTT then
            WebVTT_Time (S, Pos, Value, Good);
         else
            SRT_Time (S, Pos, Value, Good);
         end if;
      end Stamp;

      procedure Skip is
      begin
         while Pos <= S'Last and then Is_Space (S (Pos)) loop
            Pos := Pos + 1;
         end loop;
      end Skip;
   begin
      Start := 0;
      Finish := 0;
      Settings := Null_Unbounded_String;
      Ok_Out := False;
      Skip;
      Stamp (Start);
      if not Good then
         return;
      end if;
      Skip;
      if Pos + 2 > S'Last or else S (Pos .. Pos + 2) /= "-->" then
         return;
      end if;
      Pos := Pos + 3;
      Skip;
      Stamp (Finish);
      if not Good then
         return;
      end if;
      if Pos <= S'Last then
         if not Is_Space (S (Pos)) then
            return;
         end if;
         Skip;
         Settings := To_Unbounded_String (S (Pos .. S'Last));
      end if;
      Ok_Out := True;
   end Timing;

   ------------------------------------------------------------------------------------------------------------
   --  Markup

   type Markup_Syntax is (WebVTT_Markup, Tag_Markup);

   --  A WebVTT character reference at S (Pos) = '&': its code point when it is one of amp, lt, gt, lrm, rlm,
   --  nbsp, quot, apos or a decimal or hexadecimal numeric reference; Next is the index after ';'.
   procedure Reference (S : String; Pos : Positive; Code : out Natural; Next : out Positive; Found : out Boolean) is
      Stop : Natural := 0;
   begin
      Code := 0;
      Next := Pos + 1;
      Found := False;
      for I in Pos + 1 .. Natural'Min (S'Last, Pos + 33) loop
         if S (I) = ';' then
            Stop := I;
            exit;
         elsif not (Is_Letter (S (I)) or else Is_Digit (S (I)) or else S (I) = '#') then
            return;
         end if;
      end loop;
      if Stop = 0 or else Stop = Pos + 1 then
         return;
      end if;
      declare
         Name : constant String := S (Pos + 1 .. Stop - 1);
      begin
         if Name = "amp" then
            Code := 16#26#;
         elsif Name = "lt" then
            Code := 16#3C#;
         elsif Name = "gt" then
            Code := 16#3E#;
         elsif Name = "lrm" then
            Code := 16#200E#;
         elsif Name = "rlm" then
            Code := 16#200F#;
         elsif Name = "nbsp" then
            Code := 16#A0#;
         elsif Name = "quot" then
            Code := 16#22#;
         elsif Name = "apos" then
            Code := 16#27#;
         elsif Name'Length >= 2 and then Name (Name'First) = '#' then
            declare
               Hex   : constant Boolean := Name (Name'First + 1) in 'x' | 'X';
               First : constant Positive := Name'First + (if Hex then 2 else 1);
               Value : Natural := 0;
            begin
               if First > Name'Last then
                  return;
               end if;
               for C of Name (First .. Name'Last) loop
                  declare
                     D : Natural;
                  begin
                     if Is_Digit (C) then
                        D := Character'Pos (C) - Character'Pos ('0');
                     elsif Hex and then C in 'a' .. 'f' then
                        D := Character'Pos (C) - Character'Pos ('a') + 10;
                     elsif Hex and then C in 'A' .. 'F' then
                        D := Character'Pos (C) - Character'Pos ('A') + 10;
                     else
                        return;
                     end if;
                     if Value <= 16#11_0000# then
                        Value := Value * (if Hex then 16 else 10) + D;
                     end if;
                  end;
               end loop;
               --  Invalid scalar values become U+FFFD.
               Code := (if Value = 0 or else Value in 16#D800# .. 16#DFFF# or else Value > 16#10_FFFF# then 16#FFFD#
                        else Value);
            end;
         else
            return;
         end if;
      end;
      Next := Stop + 1;
      Found := True;
   end Reference;

   --  Whether S (Pos) = '<' starts a tag: always in WebVTT; in SRT text when followed by a letter or by '/'
   --  and a letter, and closed by '>' on the same line. Stop is the index of '>' (or S'Last when unclosed).
   procedure Tag_At (S : String; Pos : Positive; Syntax : Markup_Syntax; Stop : out Natural; Found : out Boolean) is
      Next : constant Natural := (if Pos < S'Last then Pos + 1 else 0);
   begin
      Stop := 0;
      Found := False;
      if Syntax = Tag_Markup then
         if Next = 0
           or else not (Is_Letter (S (Next))
                        or else (S (Next) = '/' and then Next < S'Last and then Is_Letter (S (Next + 1))))
         then
            return;
         end if;
      end if;
      for I in Pos + 1 .. S'Last loop
         if S (I) = '>' then
            Stop := I;
            Found := True;
            return;
         elsif S (I) = LF and then Syntax = Tag_Markup then
            return;
         end if;
      end loop;
      if Syntax = WebVTT_Markup then
         --  An unclosed WebVTT tag runs to the end of the cue text.
         Stop := S'Last;
         Found := True;
      end if;
   end Tag_At;

   --  Apply the markup policy to raw cue text.
   procedure Apply_Markup
     (Raw    : String;
      Syntax : Markup_Syntax;
      Policy : Markup_Policy;
      Text   : out Unbounded_String;
      Had    : out Boolean;
      Status : out Status_Code)
   is
      I : Positive := Raw'First;
   begin
      Text := Null_Unbounded_String;
      Had := False;
      Status := Ok;
      while I <= Raw'Last loop
         declare
            C     : constant Character := Raw (I);
            Stop  : Natural;
            Next  : Positive;
            Code  : Natural;
            Found : Boolean := False;
         begin
            if C = '<' then
               Tag_At (Raw, I, Syntax, Stop, Found);
               if Found then
                  Had := True;
                  if Policy = Keep_Markup then
                     Append (Text, Raw (I .. Stop));
                  end if;
                  I := Stop + 1;
               end if;
            elsif C = '&' and then Syntax = WebVTT_Markup then
               Reference (Raw, I, Code, Next, Found);
               if Found then
                  Had := True;
                  if Policy = Keep_Markup then
                     Append (Text, Raw (I .. Next - 1));
                  else
                     Append (Text, Encode (Code));
                  end if;
                  I := Next;
               end if;
            end if;
            if not Found then
               Append (Text, C);
               I := I + 1;
            end if;
         end;
      end loop;
      if Had and then Policy = Reject_Markup then
         Text := Null_Unbounded_String;
         Status := Unsupported_Feature;
      end if;
   end Apply_Markup;

   ------------------------------------------------------------------------------------------------------------
   --  Building a track

   type Builder is record
      Result  : Cue_Track;
      Options : Parse_Options;
      Bounds  : Videolib.Limits.Limit_Set;
      Next    : Positive := 1;
      Syntax  : Markup_Syntax := Tag_Markup;
      Removed : Boolean := False;
   end record;

   --  A malformed cue: refused or skipped by policy.
   procedure Bad_Cue (B : in out Builder; Where : String; Why : String; Status : out Status_Code) is
   begin
      Diag.Add (B.Result.Diag, Diag.Subtitle_Bad_Cue,
                (if B.Options.Errors = Skip_Cue then Diag.Warning else Diag.Error), Where & ": " & Why);
      if B.Options.Errors = Skip_Cue then
         B.Result.Skip_Count := B.Result.Skip_Count + 1;
         Status := Ok;
      else
         Status := Malformed;
      end if;
   end Bad_Cue;

   --  Add one cue after checking its times, bounds and markup.
   procedure Add_Cue
     (B          : in out Builder;
      Where      : String;
      Identifier : String;
      Start      : Tick;
      Finish     : Tick;
      Settings   : String;
      Raw        : String;
      Status     : out Status_Code)
   is
      C   : Cue;
      Had : Boolean;
   begin
      if Finish <= Start then
         Bad_Cue (B, Where, "end time not after start time", Status);
         return;
      elsif Byte_Count (Raw'Length) > B.Bounds.Max_Cue_Bytes
        or else Byte_Count (Identifier'Length) > B.Bounds.Max_Cue_Bytes
        or else Byte_Count (Settings'Length) > B.Bounds.Max_Cue_Bytes
      then
         Diag.Add (B.Result.Diag, Diag.Generic_Limit, Detail => Where & ": cue longer than Max_Cue_Bytes");
         Status := Over_Limit;
         return;
      elsif Length (B.Result) >= B.Bounds.Max_Cues then
         Diag.Add (B.Result.Diag, Diag.Generic_Limit, Detail => Where & ": more cues than Max_Cues");
         Status := Over_Limit;
         return;
      end if;
      if Settings'Length > 0 then
         B.Result.Is_Styled := True;
         if B.Options.Markup = Reject_Markup then
            Diag.Add (B.Result.Diag, Diag.Subtitle_Unsupported, Detail => Where & ": cue settings refused");
            Status := Unsupported_Feature;
            return;
         end if;
      end if;
      Apply_Markup (Raw, B.Syntax, B.Options.Markup, C.Text, Had, Status);
      if Status /= Ok then
         Diag.Add (B.Result.Diag, Diag.Subtitle_Unsupported, Detail => Where & ": markup refused");
         return;
      end if;
      if Had and then B.Options.Markup = Strip_Markup and then not B.Removed then
         B.Removed := True;
         Diag.Add (B.Result.Diag, Diag.Subtitle_Markup_Removed, Diag.Information, Where & ": markup removed");
      end if;
      C.Had_Markup := Had;
      C.Sequence := B.Next;
      C.Identifier := To_Unbounded_String (Identifier);
      C.Settings := To_Unbounded_String (Settings);
      C.Start := Start;
      C.Finish := Finish;
      B.Next := B.Next + 1;
      B.Result.Cues.Append (C);
      Status := Ok;
   end Add_Cue;

   function Earlier (Left, Right : Cue) return Boolean is
     (Left.Start < Right.Start or else (Left.Start = Right.Start and then Left.Sequence < Right.Sequence));

   --  Sort by start then source order and compute the running maximum of end times.
   procedure Finish_Track (Item : in out Cue_Track) is
      type Cue_Array is array (Positive range <>) of Cue;
      procedure Sort is new Ada.Containers.Generic_Array_Sort (Positive, Cue, Cue_Array, Earlier);
      All_Cues : Cue_Array (1 .. Length (Item));
      Highest  : Tick := Tick'First;
   begin
      for I in All_Cues'Range loop
         All_Cues (I) := Item.Cues (I);
      end loop;
      Sort (All_Cues);
      Item.Cues.Clear;
      Item.Max_Finish.Clear;
      for C of All_Cues loop
         Item.Cues.Append (C);
         Highest := Tick'Max (Highest, C.Finish);
         Item.Max_Finish.Append (Highest);
      end loop;
   end Finish_Track;

   function Line_Name (Number : Positive) return String is ("line" & Number'Image);

   ------------------------------------------------------------------------------------------------------------
   --  Files

   --  The text of lines First .. Last joined by LF.
   function Join (S : String; Lines : Line_Vectors.Vector; First, Last : Natural) return String is
      Result : Unbounded_String;
   begin
      for K in First .. Last loop
         if K > First then
            Append (Result, LF);
         end if;
         Append (Result, S (Lines (K).First .. Lines (K).Last));
      end loop;
      return To_String (Result);
   end Join;

   procedure Parse_SRT (B : in out Builder; S : String; Status : out Status_Code) is
      Lines : constant Line_Vectors.Vector := Split (S);
      Count : constant Natural := Natural (Lines.Length);
      K     : Positive := 1;

      function Line (N : Positive) return String is (S (Lines (N).First .. Lines (N).Last));

      function Blank (N : Positive) return Boolean is
        (for all C of S (Lines (N).First .. Lines (N).Last) => Is_Space (C));
   begin
      Status := Ok;
      B.Syntax := Tag_Markup;
      while K <= Count loop
         if Blank (K) then
            K := K + 1;
         else
            declare
               First    : constant Positive := K;
               Last     : Positive := K;
               Time_At  : Positive := K;
               Start    : Tick;
               Finish   : Tick;
               Settings : Unbounded_String;
               Good     : Boolean;
            begin
               while Last < Count and then not Blank (Last + 1) loop
                  Last := Last + 1;
               end loop;
               K := Last + 1;
               if not Contains_Arrow (Line (First)) then
                  --  A sequence number line precedes the timing.
                  if (for some C of Line (First) => not (Is_Digit (C) or else Is_Space (C))) or else First = Last then
                     Bad_Cue (B, Line_Name (First), "no timing line", Status);
                     if Status /= Ok then
                        return;
                     end if;
                     goto Next_Block;
                  end if;
                  Time_At := First + 1;
               end if;
               Timing (Line (Time_At), SRT, Start, Finish, Settings, Good);
               if not Good then
                  Bad_Cue (B, Line_Name (Time_At), "invalid timing", Status);
               else
                  Add_Cue (B, Line_Name (Time_At), "", Start, Finish, To_String (Settings),
                           Join (S, Lines, Time_At + 1, Last), Status);
               end if;
               if Status /= Ok then
                  return;
               end if;
            end;
         end if;
         <<Next_Block>>
      end loop;
   end Parse_SRT;

   procedure Parse_WebVTT (B : in out Builder; S : String; Status : out Status_Code) is
      Lines : constant Line_Vectors.Vector := Split (S);
      Count : constant Natural := Natural (Lines.Length);
      K     : Positive := 1;
      Cue_Seen : Boolean := False;

      function Line (N : Positive) return String is (S (Lines (N).First .. Lines (N).Last));

      function Blank (N : Positive) return Boolean is (Lines (N).Last < Lines (N).First);
   begin
      Status := Ok;
      B.Syntax := WebVTT_Markup;
      --  The signature: "WEBVTT" alone or followed by a space or a tab.
      if Count = 0 or else not Starts_Block (Line (1), "WEBVTT") then
         Diag.Add (B.Result.Diag, Diag.Subtitle_Bad_Cue, Detail => "line 1: no WEBVTT signature");
         Status := Malformed;
         return;
      end if;
      --  The header runs to the first blank line (or a timing line).
      K := 2;
      while K <= Count and then not Blank (K) and then not Contains_Arrow (Line (K)) loop
         K := K + 1;
      end loop;
      while K <= Count loop
         if Blank (K) then
            K := K + 1;
         else
            declare
               First : constant Positive := K;
               Last  : Positive := K;
            begin
               while Last < Count and then not Blank (Last + 1) loop
                  Last := Last + 1;
               end loop;
               if Contains_Arrow (Line (First))
                 or else (First < Last and then Contains_Arrow (Line (First + 1)))
               then
                  declare
                     Has_Id   : constant Boolean := not Contains_Arrow (Line (First));
                     Time_At  : constant Positive := (if Has_Id then First + 1 else First);
                     Text_End : Positive := Time_At;
                     Start    : Tick;
                     Finish   : Tick;
                     Settings : Unbounded_String;
                     Good     : Boolean;
                  begin
                     --  Cue text ends at the block's end or before a line holding "-->", which starts the
                     --  next cue.
                     while Text_End < Last and then not Contains_Arrow (Line (Text_End + 1)) loop
                        Text_End := Text_End + 1;
                     end loop;
                     K := Text_End + 1;
                     if not Cue_Seen then
                        B.Result.Head := To_Unbounded_String (S (S'First .. Lines (First).First - 1));
                     end if;
                     Cue_Seen := True;
                     Timing (Line (Time_At), WebVTT, Start, Finish, Settings, Good);
                     if not Good then
                        Bad_Cue (B, Line_Name (Time_At), "invalid timing", Status);
                     else
                        Add_Cue (B, Line_Name (Time_At), (if Has_Id then Line (First) else ""), Start, Finish,
                                 To_String (Settings), Join (S, Lines, Time_At + 1, Text_End), Status);
                     end if;
                     if Status /= Ok then
                        return;
                     end if;
                  end;
               else
                  K := Last + 1;
                  if Starts_Block (Line (First), "NOTE") then
                     null;
                  elsif not Cue_Seen and then (Starts_Block (Line (First), "STYLE")
                                               or else Starts_Block (Line (First), "REGION"))
                  then
                     B.Result.Is_Styled := True;
                     if B.Options.Markup = Reject_Markup then
                        Diag.Add (B.Result.Diag, Diag.Subtitle_Unsupported,
                                  Detail => Line_Name (First) & ": STYLE or REGION block refused");
                        Status := Unsupported_Feature;
                        return;
                     end if;
                  else
                     Bad_Cue (B, Line_Name (First), "block without a timing line", Status);
                     if Status /= Ok then
                        return;
                     end if;
                  end if;
               end if;
            end;
         end if;
      end loop;
   end Parse_WebVTT;

   procedure Parse
     (Data    : Byte_Array;
      Format  : Text_Format;
      Cues    : out Cue_Track;
      Status  : out Status_Code;
      Options : Parse_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
   is
      B      : Builder := (Result => Empty, Options => Options, Bounds => Bounds, others => <>);
      Text   : Unbounded_String;
      Bad_At : Byte_Offset;
   begin
      Cues := Empty;
      if Byte_Count (Data'Length) > Bounds.Max_Subtitle_Bytes then
         Diag.Add (Cues.Diag, Diag.Generic_Limit, Detail => "subtitle file larger than Max_Subtitle_Bytes");
         Status := Over_Limit;
         return;
      end if;
      Clean_Text (Data, Text, Bad_At, Status);
      if Status /= Ok then
         Diag.Add (Cues.Diag, Diag.Subtitle_Bad_Cue, Detail => "invalid UTF-8",
                   Offset => Long_Long_Integer (Bad_At - Data'First));
         return;
      end if;
      declare
         S : constant String := To_String (Text);
      begin
         case Format is
            when SRT => Parse_SRT (B, S, Status);
            when WebVTT => Parse_WebVTT (B, S, Status);
         end case;
      end;
      if Status = Ok then
         Finish_Track (B.Result);
         Cues := B.Result;
      else
         Cues.Diag := B.Result.Diag;
      end if;
   end Parse;

   procedure Parse_File
     (Path    : String;
      Format  : Text_Format;
      Cues    : out Cue_Track;
      Status  : out Status_Code;
      Options : Parse_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
   is
      Source : Videolib.Sources.Source;
      Closed : Status_Code;
   begin
      Cues := Empty;
      Videolib.Sources.Open_File (Source, Path, Bounds, Status);
      if Status /= Ok then
         return;
      end if;
      if not Videolib.Sources.Size_Known (Source) then
         Status := Io_Error;
      elsif Videolib.Sources.Size (Source) > Bounds.Max_Subtitle_Bytes then
         Diag.Add (Cues.Diag, Diag.Generic_Limit, Detail => "subtitle file larger than Max_Subtitle_Bytes");
         Status := Over_Limit;
      else
         declare
            Data : Byte_Array (1 .. Byte_Offset (Videolib.Sources.Size (Source)));
         begin
            Videolib.Sources.Read_Exact_At (Source, 0, Data, Status);
            if Status = Truncated then
               Status := Io_Error;
            end if;
            if Status = Ok then
               Parse (Data, Format, Cues, Status, Options, Bounds);
            end if;
         end;
      end if;
      Videolib.Sources.Close (Source, Closed);
   end Parse_File;

   ------------------------------------------------------------------------------------------------------------
   --  Matroska tracks

   function Box_Size (Data : Byte_Array) return Byte_Offset is
     (Byte_Offset (Data (Data'First + 1)) * 2 ** 16 + Byte_Offset (Data (Data'First + 2)) * 2 ** 8
      + Byte_Offset (Data (Data'First + 3)));

   --  The WebVTT header held in an S_TEXT/WEBVTT CodecPrivate: STYLE and REGION blocks mark the track styled.
   procedure Scan_Header (B : in out Builder; Data : Byte_Array; Status : out Status_Code) is
      Text   : Unbounded_String;
      Bad_At : Byte_Offset;
   begin
      Status := Ok;
      if Data'Length = 0 then
         return;
      end if;
      Clean_Text (Data, Text, Bad_At, Status);
      if Status /= Ok then
         Diag.Add (B.Result.Diag, Diag.Subtitle_Bad_Cue, Detail => "CodecPrivate: invalid UTF-8");
         return;
      end if;
      declare
         S     : constant String := To_String (Text);
         Lines : constant Line_Vectors.Vector := Split (S);
         After : Boolean := True;
      begin
         B.Result.Head := Text;
         for L of Lines loop
            declare
               Line : constant String := S (L.First .. L.Last);
            begin
               if After and then (Starts_Block (Line, "STYLE") or else Starts_Block (Line, "REGION")) then
                  B.Result.Is_Styled := True;
                  if B.Options.Markup = Reject_Markup then
                     Diag.Add (B.Result.Diag, Diag.Subtitle_Unsupported,
                               Detail => "CodecPrivate: STYLE or REGION block refused");
                     Status := Unsupported_Feature;
                     return;
                  end if;
               end if;
               After := Line'Length = 0;
            end;
         end loop;
      end;
   end Scan_Header;

   --  A WebVTT sample of an MP4 file (ISO/IEC 14496-30): boxes, "vttc" for each cue and "vtte" for none.
   procedure Add_Boxes
     (B : in out Builder; Where : String; Data : Byte_Array; Start, Finish : Tick; Status : out Status_Code)
   is
      Next, Stop, Inner, Inner_Stop : Byte_Offset;

      function Word (First : Byte_Offset) return Natural_64 is
        (Natural_64 (Data (First)) * 2 ** 24 + Natural_64 (Data (First + 1)) * 2 ** 16
         + Natural_64 (Data (First + 2)) * 2 ** 8 + Natural_64 (Data (First + 3)));

      function Name (First : Byte_Offset) return String is
        ([for K in 1 .. 4 => Character'Val (Data (First + 3 + Byte_Offset (K)))]);

      --  The end of the box at First in front of Limit, or 0.
      function End_Of (First, Limit : Byte_Offset) return Byte_Offset is
        (if Limit - First < 7 or else Word (First) not in 8 .. Natural_64 (Limit - First + 1) then 0
         else First + Byte_Offset (Word (First)) - 1);

      Text, Settings, Ident : Unbounded_String;
      Bad_At                : Byte_Offset;
   begin
      Status := Ok;
      Next := Data'First;
      while Next <= Data'Last and then Status = Ok loop
         Stop := End_Of (Next, Data'Last);
         if Stop = 0 then
            Bad_Cue (B, Where, "bad box", Status);
            return;
         end if;
         if Name (Next) = "vttc" then
            Text := Null_Unbounded_String;
            Settings := Null_Unbounded_String;
            Ident := Null_Unbounded_String;
            Inner := Next + 8;
            while Inner <= Stop loop
               Inner_Stop := End_Of (Inner, Stop);
               if Inner_Stop = 0 then
                  Bad_Cue (B, Where, "bad box", Status);
                  return;
               end if;
               if Name (Inner) = "payl" then
                  Clean_Text (Data (Inner + 8 .. Inner_Stop), Text, Bad_At, Status);
               elsif Name (Inner) = "sttg" then
                  Clean_Text (Data (Inner + 8 .. Inner_Stop), Settings, Bad_At, Status);
               elsif Name (Inner) = "iden" then
                  Clean_Text (Data (Inner + 8 .. Inner_Stop), Ident, Bad_At, Status);
               end if;
               if Status /= Ok then
                  Diag.Add (B.Result.Diag, Diag.Subtitle_Bad_Cue, Detail => Where & ": invalid UTF-8");
                  return;
               end if;
               Inner := Inner_Stop + 1;
            end loop;
            Add_Cue (B, Where, To_String (Ident), Start, Finish, To_String (Settings), To_String (Text), Status);
         end if;
         Next := Stop + 1;
      end loop;
   end Add_Boxes;

   --  One block of a text track (Matroska codec specification, sections 5.2 and 5.4).
   procedure Add_Packet
     (B      : in out Builder;
      Codec  : Codec_Id;
      Tag    : String;
      Packet : Videolib.Packets.Packet;
      Number : Positive;
      Status : out Status_Code)
   is
      Info   : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
      Where  : constant String := "block" & Number'Image;
      Start  : TS.Timestamp;
      Length : TS.Timestamp;
      S      : Status_Code;
      Text   : Unbounded_String;
      Bad_At : Byte_Offset;
   begin
      TS.Rescale (Info.PTS, Info.Time_Base, TS.Nanoseconds, Start, S);
      if S = Ok then
         TS.Rescale (Info.Duration, Info.Time_Base, TS.Nanoseconds, Length, S);
      end if;
      if S /= Ok or else not Start.Known or else not Length.Known or else Length.Value > Tick'Last - abs Start.Value
      then
         Bad_Cue (B, Where, "no block time or BlockDuration", Status);
         return;
      end if;
      if Tag = "wvtt" then
         Add_Boxes (B, Where, Videolib.Packets.Payload (Packet), Start.Value, Start.Value + Length.Value, Status);
         return;
      end if;
      Clean_Text (Videolib.Packets.Payload (Packet), Text, Bad_At, Status);
      if Status /= Ok then
         Diag.Add (B.Result.Diag, Diag.Subtitle_Bad_Cue, Detail => Where & ": invalid UTF-8");
         return;
      end if;
      if Tag'Length > 9 and then Tag (Tag'First .. Tag'First + 8) = "D_WEBVTT/" then
         --  WebM: the identifier, the settings and the text, each behind a line end.
         declare
            Block  : constant String := To_String (Text);
            First  : constant Natural := Ada.Strings.Fixed.Index (Block, [LF]);
            Second : constant Natural := Ada.Strings.Fixed.Index (Block (First + 1 .. Block'Last), [LF]);
         begin
            if First = 0 or else Second = 0 then
               Bad_Cue (B, Where, "no identifier and settings", Status);
            else
               Add_Cue (B, Where, Block (1 .. First - 1), Start.Value, Start.Value + Length.Value,
                        Block (First + 1 .. Second - 1), Block (Second + 1 .. Block'Last), Status);
            end if;
         end;
      elsif Codec = Text_UTF8 then
         Add_Cue (B, Where, "", Start.Value, Start.Value + Length.Value, "", To_String (Text), Status);
      else
         --  BlockAdditional: settings LF identifier LF comments.
         declare
            Side      : Unbounded_String;
            Settings  : Unbounded_String;
            Ident     : Unbounded_String;
         begin
            if Videolib.Packets.Has_Side_Data (Packet) then
               Clean_Text (Videolib.Packets.Side_Data (Packet), Side, Bad_At, Status);
               if Status /= Ok then
                  Diag.Add (B.Result.Diag, Diag.Subtitle_Bad_Cue,
                            Detail => Where & ": invalid UTF-8 in BlockAdditional");
                  return;
               end if;
               declare
                  A     : constant String := To_String (Side);
                  Lines : constant Line_Vectors.Vector := Split (A);
               begin
                  if Lines.Length >= 1 then
                     Settings := To_Unbounded_String (A (Lines (1).First .. Lines (1).Last));
                  end if;
                  if Lines.Length >= 2 then
                     Ident := To_Unbounded_String (A (Lines (2).First .. Lines (2).Last));
                  end if;
               end;
            end if;
            Add_Cue (B, Where, To_String (Ident), Start.Value, Start.Value + Length.Value, To_String (Settings),
                     To_String (Text), Status);
         end;
      end if;
   end Add_Packet;

   procedure Load_Track
     (Reader  : in out Videolib.Readers.Reader;
      Track   : Track_Id;
      Cues    : out Cue_Track;
      Status  : out Status_Code;
      Options : Parse_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
   is
      Found : Boolean;
      T     : constant Videolib.Tracks.Track_Info :=
        Videolib.Metadata.Find_Track (Videolib.Readers.Inspect (Reader), Track, Found);
      B     : Builder := (Result => Empty, Options => Options, Bounds => Bounds, others => <>);
      Only  : Videolib.Tracks.Track_Id_Vectors.Vector;
      P     : Videolib.Packets.Packet;
      Bytes : Byte_Count := 0;
      Count : Natural := 0;
   begin
      Cues := Empty;
      if not Found or else T.Kind /= Videolib.Tracks.Subtitle_Track then
         Status := Invalid_Argument;
         return;
      elsif T.Codec in Styled_Subtitle | Timed_Text | TTML_Subtitle | Closed_Captions and then T.Support = Ok then
         --  The text of styled subtitles, without what the styles add.
         declare
            Script : Videolib.Subtitles.Scripts.Script;
         begin
            Videolib.Subtitles.Scripts.Load_Track (Reader, Track, Script, Status, 1, Options.Errors, Bounds);
            Cues := Videolib.Subtitles.Scripts.To_Cues (Script);
            Cues.Track := Track;
            if Status = Ok and then Options.Markup = Reject_Markup and then Length (Cues) > 0 then
               Cues := Empty;
               Diag.Add (Cues.Diag, Diag.Subtitle_Unsupported, Detail => "styles refused", Track => Track);
               Status := Unsupported_Feature;
            end if;
            return;
         end;
      elsif T.Codec not in Text_UTF8 | WebVTT or else T.Support /= Ok then
         Diag.Add (Cues.Diag, Diag.Subtitle_Unsupported, Detail => "not a supported text subtitle track: "
                   & Ada.Strings.Unbounded.To_String (T.Codec_Tag), Track => Track);
         Status := (if T.Support in Ok | Unsupported_Codec then Unsupported_Codec else T.Support);
         return;
      end if;
      B.Result.Track := Track;
      B.Result.Lang := T.Language;
      B.Syntax := (if T.Codec = WebVTT then WebVTT_Markup else Tag_Markup);
      if T.Codec = WebVTT then
         declare
            Header : Byte_Array (1 .. Byte_Offset (T.Codec_Private.Length));
         begin
            for I in Header'Range loop
               Header (I) := T.Codec_Private (Natural (I - 1));
            end loop;
            --  In MP4 it is behind the header of its box.
            Scan_Header (B, (if To_String (T.Codec_Tag) /= "wvtt" then Header
                             elsif Header'Length < 8 then Header (1 .. 0)
                             else Header (9 .. Byte_Offset'Min (Header'Last, Box_Size (Header)))), Status);
            if Status /= Ok then
               Cues.Diag := B.Result.Diag;
               return;
            end if;
         end;
      end if;
      Only.Append (Track);
      Videolib.Readers.Select_Tracks (Reader, Only, Status);
      if Status /= Ok then
         return;
      end if;
      loop
         Videolib.Readers.Next_Packet (Reader, P, Status);
         exit when Status /= Ok;
         Count := Count + 1;
         Bytes := Bytes + Videolib.Packets.Size (P);
         if Bytes > Bounds.Max_Subtitle_Bytes then
            Diag.Add (B.Result.Diag, Diag.Generic_Limit, Detail => "track text larger than Max_Subtitle_Bytes",
                      Track => Track);
            Status := Over_Limit;
            exit;
         end if;
         Add_Packet (B, T.Codec, To_String (T.Codec_Tag), P, Count, Status);
         Videolib.Packets.Release (P);
         exit when Status /= Ok;
      end loop;
      if Status = End_Of_Stream then
         Status := Ok;
      end if;
      if Status = Ok then
         Finish_Track (B.Result);
         Cues := B.Result;
      else
         Cues.Diag := B.Result.Diag;
      end if;
   end Load_Track;

   procedure Load_File
     (Path    : String;
      Track   : Track_Id;
      Cues    : out Cue_Track;
      Status  : out Status_Code;
      Options : Parse_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
   is
      Reader : Videolib.Readers.Reader;
   begin
      Cues := Empty;
      Videolib.Readers.Open_File (Reader, Path, (Require_Video => False, others => <>), Bounds, Status);
      if Status = Ok then
         Load_Track (Reader, Track, Cues, Status, Options, Bounds);
      end if;
      Videolib.Readers.Close (Reader);
   end Load_File;

   procedure Load_Memory
     (Data    : Byte_Array;
      Track   : Track_Id;
      Cues    : out Cue_Track;
      Status  : out Status_Code;
      Options : Parse_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
   is
      Reader : Videolib.Readers.Reader;
   begin
      Cues := Empty;
      Videolib.Readers.Open_Memory (Reader, Data, (Require_Video => False, others => <>), Bounds, Status);
      if Status = Ok then
         Load_Track (Reader, Track, Cues, Status, Options, Bounds);
      end if;
      Videolib.Readers.Close (Reader);
   end Load_Memory;

   ------------------------------------------------------------------------------------------------------------
   --  Queries

   --  The number of cues starting at or before Time.
   function Started (Item : Cue_Track; Time : Tick) return Natural is
      Low  : Natural := 0;
      High : Natural := Length (Item);
   begin
      --  Invariant: cues 1 .. Low start at or before Time, cues High + 1 .. Length after it.
      while Low < High loop
         declare
            Mid : constant Positive := Low + (High - Low + 1) / 2;
         begin
            if Item.Cues (Mid).Start <= Time then
               Low := Mid;
            else
               High := Mid - 1;
            end if;
         end;
      end loop;
      return Low;
   end Started;

   function Active (Item : Cue_Track; Time : Tick) return Cue_Vectors.Vector is
      Result : Cue_Vectors.Vector;
      I      : Natural := Started (Item, Time);
   begin
      --  Walk back while some earlier cue may still be running (the running maximum of end times).
      while I >= 1 and then Item.Max_Finish (I) > Time loop
         if Item.Cues (I).Finish > Time then
            Result.Prepend (Item.Cues (I));
         end if;
         I := I - 1;
      end loop;
      return Result;
   end Active;

   procedure Next_Change (Item : Cue_Track; Time : Tick; Change : out Tick; Found : out Boolean) is
      Count : constant Natural := Started (Item, Time);
   begin
      Found := False;
      Change := 0;
      if Count < Length (Item) then
         Change := Item.Cues (Count + 1).Start;
         Found := True;
      end if;
      for C of Active (Item, Time) loop
         if not Found or else C.Finish < Change then
            Change := C.Finish;
            Found := True;
         end if;
      end loop;
   end Next_Change;

end Videolib.Subtitles;
