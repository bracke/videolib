with Ada.Characters.Handling;
with Interfaces;
with Videolib.Readers;
with Videolib.Internal.Ebml;

package body Videolib.Formats is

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

      Starts (Window, [Character'Val (0), Character'Val (0), Character'Val (1), Character'Val (16#BA#)],
              Matches, Partial);
      if Matches then
         Kind := MPEG_PS;
         Status := Ok;
         return;
      end if;
      Any_Partial := Any_Partial or Partial;

      if At_Offset (Window, 0) = 16#47# then
         if Window'Length < 377 then
            Any_Partial := True;
         elsif At_Offset (Window, 188) = 16#47# and then At_Offset (Window, 376) = 16#47# then
            Kind := MPEG_TS;
            Status := Ok;
            return;
         end if;
      end if;

      if Window'Length >= 8 then
         Detect_BMFF (Window, Kind, Status);
         if Status /= Unknown_Format then
            return;
         end if;
      else
         Any_Partial := True;
      end if;

      Status := (if Any_Partial and then Window'Length < Detect_Window then Need_Input else Unknown_Format);
      Kind := Unknown_Container;
   end Detect;

   function Extension_Hint (Extension : String) return Container_Kind is
      Lower : constant String := Ada.Characters.Handling.To_Lower (Extension);
      Name  : constant String :=
        (if Lower'Length > 0 and then Lower (Lower'First) = '.' then Lower (Lower'First + 1 .. Lower'Last)
         else Lower);
   begin
      if Name = "y4m" then
         return Y4M;
      elsif Name = "ivf" then
         return IVF;
      elsif Name = "avi" then
         return AVI;
      elsif Name = "gif" then
         return GIF;
      elsif Name in "mkv" | "mka" | "mks" | "mk3d" then
         return Matroska;
      elsif Name = "webm" then
         return WebM;
      elsif Name in "mp4" | "m4v" | "m4a" | "3gp" then
         return MP4;
      elsif Name in "mov" | "qt" then
         return QuickTime;
      elsif Name in "ogg" | "ogv" | "oga" then
         return Ogg;
      elsif Name in "ts" | "m2ts" then
         return MPEG_TS;
      elsif Name in "mpg" | "mpeg" | "vob" then
         return MPEG_PS;
      elsif Name in "wmv" | "asf" then
         return ASF;
      else
         return Unknown_Container;
      end if;
   end Extension_Hint;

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
