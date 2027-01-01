with Ada.Characters.Handling;
with Ada.Strings.Fixed;
with Interfaces;
with Videolib.Capabilities;
with Videolib.Readers;
with Videolib.Internal.Ebml;
with Videolib.Internal.MPEG_Layouts;
with Videolib.Internal.MXF_Structure;

package body Videolib.Formats is

   function "+" (Text : String) return Ada.Strings.Unbounded.Unbounded_String
     renames Ada.Strings.Unbounded.To_Unbounded_String;

   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   --  Whether Data begins with Signature, or is a proper prefix of it (Partial).
   procedure Starts
     (Data : Byte_Array; Signature : String; Matches : out Boolean; Partial : out Boolean)
   is
      Count : constant Natural := Natural'Min (Data'Length, Signature'Length);
   begin
      Matches := False;
      Partial := False;
      for I in 0 .. Count - 1 loop
         if Character'Val (Data (Data'First + Byte_Offset (I))) /= Signature (Signature'First + I) then
            return;
         end if;
      end loop;
      if Data'Length >= Signature'Length then
         Matches := True;
      else
         Partial := True;
      end if;
   end Starts;

   function At_Offset (Data : Byte_Array; Offset : Natural) return Natural is
     (Natural (Data (Data'First + Byte_Offset (Offset))));

   function Text_At (Data : Byte_Array; Offset : Natural; Length : Natural) return String is
      Result : String (1 .. Length);
   begin
      for I in 1 .. Length loop
         Result (I) := Character'Val (At_Offset (Data, Offset + I - 1));
      end loop;
      return Result;
   end Text_At;

   --  EBML: find DocType inside the EBML header element.
   procedure Detect_EBML (Data : Byte_Array; Kind : out Container_Kind; Status : out Status_Code) is
      Id       : Interfaces.Unsigned_32;
      Size     : Interfaces.Unsigned_64;
      Unknown  : Boolean;
      Length   : Natural;
      Complete : Boolean;
      Index    : Byte_Offset := Data'First + 4;
      Header_End : Byte_Offset;
      Need     : constant Status_Code := (if Data'Length < Detect_Window then Need_Input else Unknown_Format);
   begin
      Kind := Unknown_Container;
      Videolib.Internal.Ebml.Read_Size (Data, Index, Size, Unknown, Length, Complete);
      if not Complete then
         Status := Need;
         return;
      elsif Length = 0 or else Unknown or else Size > 4_096 then
         Status := Unknown_Format;
         return;
      end if;
      Index := Index + Byte_Offset (Length);
      Header_End := Index + Byte_Offset (Size);
      while Index < Header_End loop
         Videolib.Internal.Ebml.Read_Id (Data, Index, Id, Length, Complete);
         if not Complete then
            Status := Need;
            return;
         elsif Length = 0 then
            Status := Unknown_Format;
            return;
         end if;
         Index := Index + Byte_Offset (Length);
         Videolib.Internal.Ebml.Read_Size (Data, Index, Size, Unknown, Length, Complete);
         if not Complete then
            Status := Need;
            return;
         elsif Length = 0 or else Unknown or else Index + Byte_Offset (Length) > Header_End
           or else Size > Interfaces.Unsigned_64 (Header_End - (Index + Byte_Offset (Length)))
         then
            --  A child must lie inside the EBML header element.
            Status := Unknown_Format;
            return;
         end if;
         Index := Index + Byte_Offset (Length);
         if Id = 16#4282# then
            if Index + Byte_Offset (Size) - 1 > Data'Last then
               Status := Need;
               return;
            end if;
            declare
               Doc : constant String :=
                 Text_At (Data, Natural (Index - Data'First), Natural (Size));
               Last : Natural := Doc'Last;
            begin
               --  Strings may be padded with NUL bytes.
               while Last >= Doc'First and then Doc (Last) = Character'Val (0) loop
                  Last := Last - 1;
               end loop;
               if Doc (Doc'First .. Last) = "matroska" then
                  Kind := Matroska;
                  Status := Ok;
               elsif Doc (Doc'First .. Last) = "webm" then
                  Kind := WebM;
                  Status := Ok;
               else
                  Status := Unknown_Format;
               end if;
               return;
            end;
         end if;
         Index := Index + Byte_Offset (Size);
      end loop;
      --  No DocType: RFC 8794 makes DocType mandatory.
      Status := Unknown_Format;
   end Detect_EBML;

   function Is_Printable_Type (Data : Byte_Array; Offset : Natural) return Boolean is
     (for all I in 0 .. 3 => At_Offset (Data, Offset + I) in 16#20# .. 16#7E#);

   --  ISO BMFF / QuickTime by the first box.
   procedure Detect_BMFF (Data : Byte_Array; Kind : out Container_Kind; Status : out Status_Code) is
      Need : constant Status_Code := (if Data'Length < Detect_Window then Need_Input else Unknown_Format);
      First_Type : constant String := Text_At (Data, 4, 4);
      Size       : constant Long_Long_Integer :=
        Long_Long_Integer (At_Offset (Data, 0)) * 2 ** 24 + Long_Long_Integer (At_Offset (Data, 1)) * 2 ** 16
        + Long_Long_Integer (At_Offset (Data, 2)) * 2 ** 8 + Long_Long_Integer (At_Offset (Data, 3));
   begin
      Kind := Unknown_Container;
      if First_Type = "ftyp" then
         if Size < 16 and then Size /= 1 then
            Status := Unknown_Format;
         elsif Data'Length < 12 then
            Status := Need_Input;
         else
            Kind := (if Text_At (Data, 8, 4) = "qt  " then QuickTime else MP4);
            Status := Ok;
         end if;
         return;
      end if;
      if First_Type not in "moov" | "mdat" | "free" | "skip" | "wide" | "pnot" then
         Status := Unknown_Format;
         return;
      end if;
      --  A QuickTime file without ftyp: walk the top-level atoms until moov or mdat.
      declare
         Offset : Natural := 0;
      begin
         loop
            if Offset + 8 > Data'Length then
               Status := Need;
               return;
            end if;
            declare
               Box_Size : constant Long_Long_Integer :=
                 Long_Long_Integer (At_Offset (Data, Offset)) * 2 ** 24
                 + Long_Long_Integer (At_Offset (Data, Offset + 1)) * 2 ** 16
                 + Long_Long_Integer (At_Offset (Data, Offset + 2)) * 2 ** 8
                 + Long_Long_Integer (At_Offset (Data, Offset + 3));
               Box_Type : constant String := Text_At (Data, Offset + 4, 4);
            begin
               if not Is_Printable_Type (Data, Offset + 4) or else (Box_Size < 8 and then Box_Size not in 0 | 1)
               then
                  Status := Unknown_Format;
                  return;
               end if;
               if Box_Type in "moov" | "mdat" then
                  Kind := QuickTime;
                  Status := Ok;
                  return;
               elsif Box_Type not in "free" | "skip" | "wide" | "pnot" | "PICT" then
                  Status := Unknown_Format;
                  return;
               elsif Box_Size < 8 then
                  Status := Unknown_Format;
                  return;
               end if;
               if Box_Size > Long_Long_Integer (Detect_Window) then
                  Status := Unknown_Format;
                  return;
               end if;
               Offset := Offset + Natural (Box_Size);
            end;
         end loop;
      end;
   end Detect_BMFF;

   procedure Detect (Data : Byte_Array; Kind : out Container_Kind; Status : out Status_Code) is
      Matches, Partial : Boolean;
      Any_Partial      : Boolean;
      Window           : Byte_Array renames
        Data (Data'First .. Byte_Offset'Min (Data'Last, Data'First + Detect_Window - 1));
   begin
      Kind := Unknown_Container;
      if Window'Length = 0 then
         Status := Need_Input;
         return;
      end if;

      Starts (Window, "YUV4MPEG2 ", Matches, Partial);
      if Matches then
         Kind := Y4M;
         Status := Ok;
         return;
      end if;
      Any_Partial := Partial;

      Starts (Window, "DKIF", Matches, Partial);
      if Matches then
         if Window'Length < 8 then
            Status := Need_Input;
         elsif At_Offset (Window, 6) + 256 * At_Offset (Window, 7) >= 32 then
            --  Any version: the demultiplexer refuses versions other than 0 with a diagnostic.
            Kind := IVF;
            Status := Ok;
         else
            Status := Unknown_Format;
         end if;
         return;
      end if;
      Any_Partial := Any_Partial or Partial;

      Starts (Window, "RIFF", Matches, Partial);
      if Matches then
         if Window'Length < 12 then
            Status := Need_Input;
         elsif Text_At (Window, 8, 4) = "AVI " then
            Kind := AVI;
            Status := Ok;
         else
            Status := Unknown_Format;
         end if;
         return;
      end if;
      Any_Partial := Any_Partial or Partial;

      Starts (Window, "GIF87a", Matches, Partial);
      Any_Partial := Any_Partial or Partial;
      if not Matches then
         Starts (Window, "GIF89a", Matches, Partial);
         Any_Partial := Any_Partial or Partial;
      end if;
      if Matches then
         Kind := GIF;
         Status := Ok;
         return;
      end if;

      Starts (Window, [Character'Val (16#1A#), Character'Val (16#45#), Character'Val (16#DF#),
                       Character'Val (16#A3#)], Matches, Partial);
      if Matches then
         Detect_EBML (Window, Kind, Status);
         return;
      end if;
      Any_Partial := Any_Partial or Partial;

      Starts (Window, "FLV" & Character'Val (1), Matches, Partial);
      if Matches then
         Kind := FLV;
         Status := Ok;
         return;
      end if;
      Any_Partial := Any_Partial or Partial;

      Starts (Window, "OggS", Matches, Partial);
      if Matches then
         if Window'Length < 5 then
            Status := Need_Input;
         elsif At_Offset (Window, 4) = 0 then
            Kind := Ogg;
            Status := Ok;
         else
            Status := Unknown_Format;
         end if;
         return;
      end if;
      Any_Partial := Any_Partial or Partial;

      Starts (Window, [Character'Val (16#30#), Character'Val (16#26#), Character'Val (16#B2#),
                       Character'Val (16#75#), Character'Val (16#8E#), Character'Val (16#66#),
                       Character'Val (16#CF#), Character'Val (16#11#), Character'Val (16#A6#),
                       Character'Val (16#D9#), Character'Val (16#00#), Character'Val (16#AA#),
                       Character'Val (16#00#), Character'Val (16#62#), Character'Val (16#CE#),
                       Character'Val (16#6C#)], Matches, Partial);
      if Matches then
         Kind := ASF;
         Status := Ok;
         return;
      end if;
      Any_Partial := Any_Partial or Partial;

      Starts (Window, [Character'Val (16#06#), Character'Val (16#0E#), Character'Val (16#2B#),
                       Character'Val (16#34#), Character'Val (16#02#), Character'Val (16#05#),
                       Character'Val (16#01#), Character'Val (16#01#), Character'Val (16#0D#),
                       Character'Val (16#01#), Character'Val (16#02#), Character'Val (16#01#),
                       Character'Val (16#01#), Character'Val (16#02#)], Matches, Partial);
      if Matches then
         Kind := MXF;
         Status := Ok;
         return;
      end if;
      Any_Partial := Any_Partial or Partial;

      if Window'Length > 4 and then At_Offset (Window, 3) = 16#C5# and then At_Offset (Window, 4) in 4 .. 64 then
         --  SMPTE ST 421 Annex L: STRUCT_C, the picture size, and the size of STRUCT_B.
         declare
            Next : constant Natural := 16 + At_Offset (Window, 4);
         begin
            if Window'Length < Next + 4 then
               Any_Partial := True;
            elsif (for all K in 5 .. 7 => At_Offset (Window, K) = 0) and then At_Offset (Window, Next) = 12
              and then (for all K in Next + 1 .. Next + 3 => At_Offset (Window, K) = 0)
            then
               Kind := RCV;
               Status := Ok;
               return;
            end if;
         end;
      end if;

      declare
         use Videolib.Internal.MPEG_Layouts;
         Layout : File_Layout;
         Answer : Verdict;
      begin
         Find (Window, Layout, Answer);
         if Answer = Found then
            Kind :=
              (case Layout.Kind is
                  when Transport => MPEG_TS, when Packs => MPEG_PS, when Picture_Layout => Elementary_Video);
            Status := Ok;
            return;
         end if;
         Any_Partial := Any_Partial or else Answer = Perhaps;
      end;

      if Window'Length >= 8 then
         Detect_BMFF (Window, Kind, Status);
         if Status /= Unknown_Format then
            return;
         end if;
      else
         Any_Partial := True;
      end if;

      --  MXF: anything may come before the first partition (SMPTE ST 377-1, run-in).
      for K in Window'Range loop
         if Window'Last - K < 15 then
            --  The start of a key, cut short.
            declare
               Root : constant Byte_Array (0 .. 3) := [16#06#, 16#0E#, 16#2B#, 16#34#];
               Size : constant Byte_Offset := Byte_Offset'Min (4, Window'Last - K + 1);
            begin
               Any_Partial := Any_Partial
                 or else ((K = Window'First or else Size = 4)
                          and then Window (K .. K + Size - 1) = Root (0 .. Size - 1));
            end;
         elsif Window (K) = 16#06#
           and then Videolib.Internal.MXF_Structure."="
                      (Videolib.Internal.MXF_Structure.Kind_Of (Window (K .. K + 15)),
                       Videolib.Internal.MXF_Structure.Partition)
           and then Window (K + 13) = 2
         then
            Kind := MXF;
            Status := Ok;
            return;
         end if;
      end loop;

      Status := (if Any_Partial and then Window'Length < Detect_Window then Need_Input else Unknown_Format);
      Kind := Unknown_Container;
   end Detect;

   --  What a file name extension usually holds.
   --  @field Name The extension: lower case, no dot, blank padded.
   --  @field Kind The usual container.
   --  @field Video Whether such files usually hold video this library may play: not sound (mka, m4a, oga) or
   --  subtitles (mks); nor names that more often mean something else (ps, mod).
   type Extension_Entry is record
      Name  : String (1 .. 4);
      Kind  : Container_Kind;
      Video : Boolean := True;
   end record;

   Extensions : constant array (Positive range <>) of Extension_Entry :=
     [("y4m ", Y4M, True), ("ivf ", IVF, True), ("avi ", AVI, True), ("gif ", GIF, True),
      ("mkv ", Matroska, True), ("mk3d", Matroska, True), ("mka ", Matroska, False), ("mks ", Matroska, False),
      ("webm", WebM, True), ("mp4 ", MP4, True), ("m4v ", MP4, True), ("m4a ", MP4, False), ("3gp ", MP4, True),
      ("3g2 ", MP4, True), ("mov ", QuickTime, True), ("qt  ", QuickTime, True),
      ("ogg ", Ogg, True), ("ogv ", Ogg, True), ("oga ", Ogg, False),
      ("flv ", FLV, True), ("f4v ", MP4, True),
      ("ts  ", MPEG_TS, True), ("m2ts", MPEG_TS, True), ("mts ", MPEG_TS, True), ("m2t ", MPEG_TS, True),
      ("trp ", MPEG_TS, True), ("tp  ", MPEG_TS, True), ("tod ", MPEG_TS, True),
      ("mpg ", MPEG_PS, True), ("mpeg", MPEG_PS, True), ("vob ", MPEG_PS, True), ("m2p ", MPEG_PS, True),
      ("ps  ", MPEG_PS, False), ("mod ", MPEG_PS, False),
      ("h264", Elementary_Video, True), ("264 ", Elementary_Video, True), ("avc ", Elementary_Video, True),
      ("m1v ", Elementary_Video, True), ("m2v ", Elementary_Video, True), ("mpv ", Elementary_Video, True),
      ("vc1 ", Elementary_Video, True), ("rcv ", RCV, True), ("evo ", MPEG_PS, True),
      ("wmv ", ASF, True), ("asf ", ASF, True), ("mxf ", MXF, True)];

   --  The internet media types of a container's video files.
   type Media_Type_Entry is record
      Name : Ada.Strings.Unbounded.Unbounded_String;
      Kind : Container_Kind;
   end record;

   Media_Types : constant array (Positive range <>) of Media_Type_Entry :=
     [(+"video/x-msvideo", AVI), (+"video/vnd.avi", AVI), (+"image/gif", GIF),
      (+"video/matroska", Matroska), (+"video/x-matroska", Matroska), (+"video/webm", WebM),
      (+"video/mp4", MP4), (+"video/x-m4v", MP4), (+"video/3gpp", MP4), (+"video/3gpp2", MP4),
      (+"video/quicktime", QuickTime), (+"video/mp2t", MPEG_TS), (+"video/mpeg", MPEG_PS), (+"video/mp2p", MPEG_PS),
      (+"video/h264", Elementary_Video), (+"video/ogg", Ogg), (+"video/x-flv", FLV), (+"video/x-f4v", MP4),
      (+"video/x-ms-wmv", ASF), (+"video/x-ms-asf", ASF), (+"video/vc1", Elementary_Video),
      (+"application/mxf", MXF)];

   --  Whether this build decodes what files with an extension or a media type always hold.
   function Is_Built_In (Name : String) return Boolean is
     (if Name in "h264" | "264 " | "avc " | "video/h264" then Videolib.Capabilities.Is_Supported (Elementary_Video, AVC)
      elsif Name in "vc1 " | "video/vc1" then Videolib.Capabilities.Is_Supported (Elementary_Video, VC1)
      else True);

   function Is_Readable (Kind : Container_Kind) return Boolean is
     (Videolib.Capabilities."=" (Videolib.Capabilities.Container_Support (Kind), Videolib.Capabilities.Verified));

   --  The table's entry for an extension, or 0.
   function Find (Extension : String) return Natural is
      Lower : constant String := Ada.Characters.Handling.To_Lower (Extension);
      Name  : constant String :=
        (if Lower'Length > 0 and then Lower (Lower'First) = '.' then Lower (Lower'First + 1 .. Lower'Last)
         else Lower);
   begin
      for I in Extensions'Range loop
         if Name = Ada.Strings.Fixed.Trim (Extensions (I).Name, Ada.Strings.Right) then
            return I;
         end if;
      end loop;
      return 0;
   end Find;

   function Extension_Hint (Extension : String) return Container_Kind is
      Index : constant Natural := Find (Extension);
   begin
      return (if Index = 0 then Unknown_Container else Extensions (Index).Kind);
   end Extension_Hint;

   function Is_Supported_Extension (Extension : String) return Boolean is
      Index : constant Natural := Find (Extension);
   begin
      return Index /= 0 and then Extensions (Index).Video and then Is_Readable (Extensions (Index).Kind)
        and then Is_Built_In (Extensions (Index).Name);
   end Is_Supported_Extension;

   function Supported_Extensions return Name_List is
     ([for E of Extensions when E.Video and then Is_Readable (E.Kind) and then Is_Built_In (E.Name) =>
         +Ada.Strings.Fixed.Trim (E.Name, Ada.Strings.Right)]);

   function Supported_Media_Types return Name_List is
     ([for M of Media_Types when Is_Readable (M.Kind) and then Is_Built_In (Ada.Strings.Unbounded.To_String (M.Name)) =>
         M.Name]);

   procedure Probe_File
     (Path   : String;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code;
      Bounds : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
   is
      R : Videolib.Readers.Reader;
   begin
      Videolib.Readers.Open_File (R, Path, Videolib.Readers.Default_Options, Bounds, Status);
      Info := (if Status = Ok then Videolib.Readers.Inspect (R) else (others => <>));
      Videolib.Readers.Close (R);
   end Probe_File;

   procedure Probe_Memory
     (Data   : Byte_Array;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code;
      Bounds : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
   is
      R : Videolib.Readers.Reader;
   begin
      Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options, Bounds, Status);
      Info := (if Status = Ok then Videolib.Readers.Inspect (R) else (others => <>));
      Videolib.Readers.Close (R);
   end Probe_Memory;

end Videolib.Formats;
