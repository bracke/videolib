with Ada.Characters.Latin_1;
with Ada.Containers;
with Ada.Streams;
with Ada.Strings.Fixed;
with Interfaces;
with Videolib.Internal.Network.Addresses;
with Videolib.Internal.Network.Values;

package body Videolib.Internal.Network.Playlists is

   use Ada.Strings.Fixed;
   use Videolib.Internal.Network.Values;
   use type Ada.Containers.Count_Type;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_64;

   function Vector_Of (Sequence : Natural_64) return Vector_16 is
      Left : Interfaces.Unsigned_64 := Interfaces.Unsigned_64 (Sequence);
   begin
      return Result : Vector_16 := [others => 0] do
         for K in reverse Byte_Offset range 9 .. 16 loop
            Result (K) := Ada.Streams.Stream_Element (Left mod 256);
            Left := Left / 256;
         end loop;
      end return;
   end Vector_Of;

   ------------------------------------------------------------------------------------------------------------
   --  Attribute lists

   type Attribute is record
      Name   : Unbounded_String;
      Value  : Unbounded_String;
      Quoted : Boolean := False;
   end record;
   package Attribute_Vectors is new Ada.Containers.Vectors (Positive, Attribute);

   procedure Get_Attributes (Text : String; List : out Attribute_Vectors.Vector; Good : out Boolean) is
      Next  : Positive := Text'First;
      Equal : Natural;
      Stop  : Natural;
      One   : Attribute;
   begin
      List := Attribute_Vectors.Empty_Vector;
      Good := True;
      while Next <= Text'Last loop
         --  Some writers put spaces after the commas.
         while Next < Text'Last and then Text (Next) = ' ' loop
            Next := Next + 1;
         end loop;
         Equal := Index (Text (Next .. Text'Last), "=");
         Good := Equal > Next
           and then (for all C of Text (Next .. Equal - 1) => C in 'A' .. 'Z' | '0' .. '9' | '-');
         exit when not Good;
         One.Name := To_Unbounded_String (Text (Next .. Equal - 1));
         One.Quoted := Equal < Text'Last and then Text (Equal + 1) = '"';
         if One.Quoted then
            Stop := Index (Text (Equal + 2 .. Text'Last), """");
            Good := Stop > 0 and then (Stop = Text'Last or else Text (Stop + 1) = ',');
            exit when not Good;
            One.Value := To_Unbounded_String (Text (Equal + 2 .. Stop - 1));
            Stop := Stop + 1;
         else
            Stop := Index (Text (Equal + 1 .. Text'Last), ",");
            Stop := (if Stop = 0 then Text'Last + 1 else Stop);
            One.Value := To_Unbounded_String (Text (Equal + 1 .. Stop - 1));
         end if;
         --  A name twice makes the playlist invalid.
         Good := List.Length < 64 and then not (for some A of List => A.Name = One.Name);
         exit when not Good;
         List.Append (One);
         exit when Stop >= Text'Last;
         Next := Stop + 1;
      end loop;
   end Get_Attributes;

   function Has (List : Attribute_Vectors.Vector; Name : String) return Boolean is
     (for some A of List => To_String (A.Name) = Name);

   function Value (List : Attribute_Vectors.Vector; Name : String) return String is
   begin
      for A of List loop
         if To_String (A.Name) = Name then
            return To_String (A.Value);
         end if;
      end loop;
      return "";
   end Value;

   ------------------------------------------------------------------------------------------------------------

   procedure Parse
     (Text    : String;
      Address : String;
      Item    : out Playlist;
      Status  : out Videolib.Status_Code)
   is
      LF : Character renames Ada.Characters.Latin_1.LF;
      CR : Character renames Ada.Characters.Latin_1.CR;

      Next     : Positive := Text'First;
      Stop     : Natural;
      First    : Boolean := True;
      --  What was seen, to tell the kinds apart and to refuse what must not come twice.
      Media, Master, Had_Version, Had_Target, Had_Sequence, Had_Break, Had_Type : Boolean := False;
      Sequence : Natural_64 := 0;
      Break    : Natural_64 := 0;
      --  What applies to the next segment.
      Has_Length : Boolean := False;
      Has_Range  : Boolean := False;
      Now        : Segment;
      Range_Last : Resource;
      Last_Range : Boolean := False;
      --  The next variant.
      Awaiting   : Boolean := False;
      Choice     : Variant;
      --  Whether keys that apply until the next one are known here.
      Usable_Key : Boolean := False;

      procedure Fail (Why : Status_Code := Malformed) is
      begin
         if Status = Ok then
            Status := Why;
         end if;
      end Fail;

      function Resolved (Reference : String) return Unbounded_String is
        (To_Unbounded_String (Addresses.Resolve (Address, Reference)));

      procedure Do_Key (Line : String) is
         List   : Attribute_Vectors.Vector;
         Good   : Boolean;
         Number : Natural := 0;
      begin
         Get_Attributes (Line, List, Good);
         if not Good or else not Has (List, "METHOD") then
            Fail;
            return;
         end if;
         declare
            Method : constant String := Value (List, "METHOD");
            Format : constant String := Value (List, "KEYFORMAT");
            Text   : constant String := Value (List, "IV");
         begin
            if Method = "NONE" then
               Now.Encryption := Clear;
               Now.Key := Null_Unbounded_String;
               Now.Vector_Given := False;
               Usable_Key := False;
            elsif Method = "AES-128" and then Format in "" | "identity" then
               if not Has (List, "URI") then
                  Fail;
                  return;
               end if;
               Now.Encryption := Whole_Segment;
               Now.Key := Resolved (Value (List, "URI"));
               Now.Vector_Given := Text'Length > 0;
               Now.Vector := [others => 0];
               Usable_Key := True;
               if Text'Length > 0 then
                  if Text'Length not in 3 .. 34 or else Text (Text'First) /= '0'
                    or else Text (Text'First + 1) not in 'x' | 'X'
                  then
                     Fail;
                     return;
                  end if;
                  for C of reverse Text (Text'First + 2 .. Text'Last) loop
                     declare
                        Digit : Ada.Streams.Stream_Element;
                        Place : constant Byte_Offset := 16 - Byte_Offset (Number / 2);
                        use type Ada.Streams.Stream_Element;
                     begin
                        case C is
                           when '0' .. '9' => Digit := Character'Pos (C) - Character'Pos ('0');
                           when 'A' .. 'F' => Digit := Character'Pos (C) - Character'Pos ('A') + 10;
                           when 'a' .. 'f' => Digit := Character'Pos (C) - Character'Pos ('a') + 10;
                           when others     =>
                              Fail;
                              return;
                        end case;
                        Now.Vector (Place) :=
                          Now.Vector (Place) + (if Number mod 2 = 0 then Digit else Digit * 16);
                        Number := Number + 1;
                     end;
                  end loop;
               end if;
            elsif Method in "AES-128" | "SAMPLE-AES" | "SAMPLE-AES-CTR" and then not Usable_Key then
               --  Another key for the same segments may be one that can be used.
               Now.Encryption := Not_Supported;
            elsif Method not in "AES-128" | "SAMPLE-AES" | "SAMPLE-AES-CTR" then
               Now.Encryption := Not_Supported;
               Usable_Key := False;
            end if;
         end;
      end Do_Key;

      procedure Do_Map (Line : String) is
         List : Attribute_Vectors.Vector;
         Good, Has_First : Boolean;
      begin
         Get_Attributes (Line, List, Good);
         if not Good or else not Has (List, "URI") then
            Fail;
            return;
         end if;
         Now.Initialisation := (Address => Resolved (Value (List, "URI")), others => <>);
         if Has (List, "BYTERANGE") then
            Get_Range (Value (List, "BYTERANGE"), Now.Initialisation.Count, Now.Initialisation.First, Has_First, Good);
            if not Good then
               Fail;
            end if;
         end if;
         Now.Map_Encrypted := Now.Encryption /= Clear;
         Now.Map_Vector := Now.Vector;
         Now.Map_Key := Now.Key;
         if Now.Encryption = Whole_Segment and then not Now.Vector_Given then
            --  There is no sequence number to take instead.
            Fail;
         end if;
      end Do_Map;

      procedure Do_Rendition (Line : String) is
         List  : Attribute_Vectors.Vector;
         Good  : Boolean;
         One   : Rendition;
         Count : Natural_64;
      begin
         Get_Attributes (Line, List, Good);
         if not Good or else not Has (List, "TYPE") or else not Has (List, "GROUP-ID")
           or else not Has (List, "NAME")
         then
            Fail;
            return;
         elsif Item.Renditions.Length >= Max_Renditions then
            Fail (Over_Limit);
            return;
         end if;
         declare
            Kind : constant String := Value (List, "TYPE");
         begin
            if Kind = "AUDIO" then
               One.Kind := Audio;
            elsif Kind = "VIDEO" then
               One.Kind := Video;
            elsif Kind = "SUBTITLES" then
               One.Kind := Subtitles;
            elsif Kind = "CLOSED-CAPTIONS" then
               One.Kind := Closed_Captions;
            else
               --  A kind not known here: the tag is ignored.
               return;
            end if;
         end;
         if (One.Kind = Subtitles and then not Has (List, "URI"))
           or else (One.Kind = Closed_Captions and then Has (List, "URI"))
         then
            Fail;
            return;
         end if;
         One.Group := To_Unbounded_String (Value (List, "GROUP-ID"));
         One.Name := To_Unbounded_String (Value (List, "NAME"));
         One.Language := To_Unbounded_String (Value (List, "LANGUAGE"));
         if Has (List, "URI") then
            One.Address := Resolved (Value (List, "URI"));
         end if;
         One.Default := Value (List, "DEFAULT") = "YES";
         One.Automatic := One.Default or else Value (List, "AUTOSELECT") = "YES";
         One.Forced := Value (List, "FORCED") = "YES";
         declare
            Channels : constant String := Value (List, "CHANNELS");
            Slash    : constant Natural := Index (Channels, "/");
         begin
            Get_Integer (Channels (Channels'First .. (if Slash = 0 then Channels'Last else Slash - 1)), Count, Good);
            One.Channels := (if Good and then Count <= 1_024 then Natural (Count) else 0);
         end;
         Item.Renditions.Append (One);
      end Do_Rendition;

      procedure Do_Variant (Line : String) is
         List  : Attribute_Vectors.Vector;
         Good  : Boolean;
         Count : Natural_64;
         Rate  : Tick;
      begin
         Get_Attributes (Line, List, Good);
         if not Good or else Awaiting then
            Fail;
            return;
         end if;
         Choice := (others => <>);
         Get_Integer (Value (List, "BANDWIDTH"), Choice.Bandwidth, Good);
         if not Good then
            Fail;
            return;
         end if;
         Get_Integer (Value (List, "AVERAGE-BANDWIDTH"), Count, Good);
         Choice.Average := (if Good then Count else 0);
         Choice.Codecs := To_Unbounded_String (Value (List, "CODECS"));
         declare
            Size  : constant String := Value (List, "RESOLUTION");
            Cross : constant Natural := Index (Size, "x");
         begin
            if Cross > 0 then
               Get_Integer (Size (Size'First .. Cross - 1), Count, Good);
               if Good and then Count <= 65_536 then
                  Choice.Width := Natural (Count);
                  Get_Integer (Size (Cross + 1 .. Size'Last), Count, Good);
                  Choice.Height := (if Good and then Count <= 65_536 then Natural (Count) else 0);
               end if;
            end if;
         end;
         Get_Seconds (Value (List, "FRAME-RATE"), Rate, Good);
         if Good and then Rate < 1_000 * Tick'(Second) then
            Choice.Frame_Rate := Natural (Rate / 1_000_000);
         end if;
         Choice.Audio_Group := To_Unbounded_String (Value (List, "AUDIO"));
         Choice.Video_Group := To_Unbounded_String (Value (List, "VIDEO"));
         Choice.Subtitle_Group := To_Unbounded_String (Value (List, "SUBTITLES"));
         Awaiting := True;
      end Do_Variant;

      procedure Do_Start (Line : String) is
         List : Attribute_Vectors.Vector;
         Good : Boolean;
      begin
         Get_Attributes (Line, List, Good);
         if not Good or else not Has (List, "TIME-OFFSET") then
            Fail;
            return;
         end if;
         declare
            Offset : constant String := Value (List, "TIME-OFFSET");
            Minus  : constant Boolean := Offset'Length > 0 and then Offset (Offset'First) = '-';
         begin
            Get_Seconds (Offset (Offset'First + (if Minus then 1 else 0) .. Offset'Last), Item.Start_At, Good);
            if not Good then
               Fail;
               return;
            end if;
            Item.Start_At := (if Minus then -Item.Start_At else Item.Start_At);
            Item.Start_Given := True;
            Item.Start_Exact := Value (List, "PRECISE") = "YES";
         end;
      end Do_Start;

      --  The address line of a segment.
      procedure Do_Segment (Line : String) is
         Mine : constant Unbounded_String := Resolved (Line);
      begin
         if not Has_Length then
            Fail;
            return;
         elsif Item.Segments.Length >= Max_Segments then
            Fail (Over_Limit);
            return;
         end if;
         if Has_Range then
            if Now.Media.Address = To_Unbounded_String ("next") then
               --  It follows the last segment, which must be of the same resource.
               if not Last_Range or else Range_Last.Address /= Mine
                 or else Range_Last.First > Byte_Count'Last - Range_Last.Count - Now.Media.Count
               then
                  Fail;
                  return;
               end if;
               Now.Media.First := Range_Last.First + Range_Last.Count;
            end if;
         else
            Now.Media := (others => <>);
         end if;
         Now.Media.Address := Mine;
         Now.Sequence := Sequence;
         Now.Discontinuity := Break;
         Now.Start := Item.Length;
         Item.Segments.Append (Now);
         --  A key that follows is for the next segments, not another one for this.
         Usable_Key := False;
         Range_Last := Now.Media;
         Last_Range := Has_Range;
         if Item.Length > Tick'Last - Longest * 2 or else Sequence = Natural_64'Last then
            Fail (Over_Limit);
            return;
         end if;
         Item.Length := Item.Length + Now.Duration;
         Sequence := Sequence + 1;
         if Now.Date_Known then
            --  The next one follows from it unless it has a date of its own.
            if Now.Date > Tick'Last - Now.Duration then
               Fail (Over_Limit);
               return;
            end if;
            Now.Date := Now.Date + Now.Duration;
         end if;
         Has_Length := False;
         Has_Range := False;
         Now.Media := (others => <>);
      end Do_Segment;

      procedure Do_Line (Line : String) is
         Colon : constant Natural := Index (Line, ":");
         Tag   : constant String := Line (Line'First .. (if Colon = 0 then Line'Last else Colon - 1));
         Rest  : constant String := (if Colon = 0 then "" else Line (Colon + 1 .. Line'Last));
         Good  : Boolean;
         Count : Natural_64;
      begin
         if Line'Length = 0 then
            return;
         elsif Line (Line'First) /= '#' then
            if Awaiting then
               Awaiting := False;
               if Item.Variants.Length >= Max_Variants then
                  Fail (Over_Limit);
                  return;
               end if;
               Choice.Address := Resolved (Line);
               Item.Variants.Append (Choice);
            elsif Master then
               Fail;
            else
               Do_Segment (Line);
            end if;
         elsif Line'Length < 4 or else Line (Line'First .. Line'First + 3) /= "#EXT" then
            return;
         elsif Tag = "#EXTINF" then
            Media := True;
            declare
               Comma : constant Natural := Index (Rest, ",");
            begin
               Get_Seconds
                 (Trim (Rest (Rest'First .. (if Comma = 0 then Rest'Last else Comma - 1)), Ada.Strings.Both),
                  Now.Duration, Good);
               Has_Length := Good;
               if not Good then
                  Fail;
               end if;
            end;
         elsif Tag = "#EXT-X-VERSION" then
            Get_Integer (Rest, Count, Good);
            if not Good or else Had_Version or else Count = 0 then
               Fail;
            elsif Count > 13 then
               Fail (Unsupported_Feature);
            else
               Item.Version := Positive (Count);
               Had_Version := True;
            end if;
         elsif Tag = "#EXT-X-TARGETDURATION" then
            Media := True;
            Get_Integer (Rest, Count, Good);
            if not Good or else Had_Target or else Count > 86_400 then
               Fail;
            else
               Had_Target := True;
               Item.Target := Tick (Count) * Second;
            end if;
         elsif Tag = "#EXT-X-MEDIA-SEQUENCE" then
            Media := True;
            Get_Integer (Rest, Sequence, Good);
            if not Good or else Had_Sequence or else not Item.Segments.Is_Empty then
               Fail;
            end if;
            Had_Sequence := True;
         elsif Tag = "#EXT-X-DISCONTINUITY-SEQUENCE" then
            Media := True;
            Get_Integer (Rest, Break, Good);
            if not Good or else Had_Break or else not Item.Segments.Is_Empty then
               Fail;
            end if;
            Had_Break := True;
         elsif Tag = "#EXT-X-DISCONTINUITY" then
            Media := True;
            if Break = Natural_64'Last then
               Fail (Over_Limit);
            else
               Break := Break + 1;
            end if;
            --  Dates do not go on over it by themselves.
            Now.Date_Known := False;
         elsif Tag = "#EXT-X-BYTERANGE" then
            Media := True;
            declare
               Has_First : Boolean;
            begin
               Get_Range (Rest, Now.Media.Count, Now.Media.First, Has_First, Good);
               Has_Range := Good;
               Now.Media.Address := To_Unbounded_String (if Has_First then "" else "next");
               if not Good then
                  Fail;
               end if;
            end;
         elsif Tag = "#EXT-X-KEY" then
            Media := True;
            Do_Key (Rest);
         elsif Tag = "#EXT-X-MAP" then
            Media := True;
            Do_Map (Rest);
         elsif Tag = "#EXT-X-PROGRAM-DATE-TIME" then
            Media := True;
            Get_Date (Rest, Now.Date, Now.Date_Known);
         elsif Tag = "#EXT-X-ENDLIST" then
            Media := True;
            Item.Ended := True;
         elsif Tag = "#EXT-X-PLAYLIST-TYPE" then
            Media := True;
            if Had_Type then
               Fail;
            end if;
            Had_Type := True;
            Item.Fixed := Rest = "VOD";
            Item.Growing := Rest = "EVENT";
         elsif Tag = "#EXT-X-I-FRAMES-ONLY" then
            Media := True;
            Item.Pictures_Only := True;
         elsif Tag = "#EXT-X-INDEPENDENT-SEGMENTS" then
            Item.Independent := True;
         elsif Tag = "#EXT-X-START" then
            Do_Start (Rest);
         elsif Tag = "#EXT-X-MEDIA" then
            Master := True;
            Do_Rendition (Rest);
         elsif Tag = "#EXT-X-STREAM-INF" then
            Master := True;
            Do_Variant (Rest);
         elsif Tag in "#EXT-X-I-FRAME-STREAM-INF" | "#EXT-X-SESSION-DATA" | "#EXT-X-SESSION-KEY" then
            Master := True;
         end if;
      end Do_Line;
   begin
      Item := (others => <>);
      Status := Ok;
      while Next <= Text'Last and then Status = Ok loop
         Stop := Index (Text (Next .. Text'Last), [LF]);
         Stop := (if Stop = 0 then Text'Last + 1 else Stop);
         declare
            Last : constant Natural := (if Stop > Next and then Text (Stop - 1) = CR then Stop - 2 else Stop - 1);
            Line : constant String := Text (Next .. Last);
         begin
            if (for some C of Line => C in Ada.Characters.Latin_1.NUL .. Ada.Characters.Latin_1.US
                  and then C /= Ada.Characters.Latin_1.HT)
            then
               Status := (if First then Unknown_Format else Malformed);
            elsif First then
               if Trim (Line, Ada.Strings.Right) /= "#EXTM3U" then
                  Status := Unknown_Format;
               end if;
               First := False;
            else
               Do_Line (Trim (Line, Ada.Strings.Right));
            end if;
         end;
         Next := Stop + 1;
      end loop;
      if Status = Ok and then First then
         Status := Unknown_Format;
      elsif Status = Ok and then ((Master and then Media) or else Awaiting or else not (Master or else Media)) then
         Status := Malformed;
      elsif Status = Ok and then Media and then not Had_Target then
         Status := Malformed;
      end if;
      if Status /= Ok then
         Item := (others => <>);
         return;
      end if;
      Item.Is_Master := Master;
      --  Segments before the first date have theirs from it, as far as the last discontinuity.
      for K in reverse 1 .. Item.Segments.Last_Index - 1 loop
         declare
            Mine  : constant Segment := Item.Segments.Element (K);
            After : constant Segment := Item.Segments.Element (K + 1);
         begin
            if not Mine.Date_Known and then After.Date_Known and then After.Discontinuity = Mine.Discontinuity then
               Item.Segments (K).Date_Known := True;
               Item.Segments (K).Date := After.Date - Mine.Duration;
            end if;
         end;
      end loop;
   end Parse;

end Videolib.Internal.Network.Playlists;
