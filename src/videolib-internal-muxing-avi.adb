with Videolib.Pixel_Formats;

package body Videolib.Internal.Muxing.AVI is

   use Ada.Strings.Unbounded;
   use type Byte;
   use type Byte_Offset;
   use type Videolib.Tracks.Track_Kind;
   use type Videolib.Tracks.Scan_Type;

   subtype List_Type is Byte_Lists.Byte_List;

   --  A part ends before it has so many bytes; older readers want the first one below 2 GiB.
   Most_Part : constant := 1024 * 1024 * 1024;

   --  Room for the indexes of so many parts.
   Most_Parts : constant := 1_024;

   --  Pictures that are reordered; no format goes beyond 16.
   Most_Held : constant := 32;

   --  Units that may be put in for a time without packets.
   Most_Fill : constant := 1_000_000;

   --  The name of uncompressed pictures; four zeros for rows of blue, green and red.
   function Raw_Name (Track : Stream) return String is
      V : Videolib.Tracks.Video_Description renames Track.Info.Video;
   begin
      if Is_Raw_RGB (Track) then
         return [1 .. 4 => Character'Val (0)];
      elsif not V.Format_Known or else V.Raw_Bottom_Up or else V.Raw_Row_Alignment /= 1 then
         return "";
      end if;
      return
        (case V.Native_Format is
            when Videolib.Pixel_Formats.YUV420_8 => (if V.Raw_Swap_Chroma then "YV12" else "I420"),
            when Videolib.Pixel_Formats.YUYV_422 => "YUY2",
            when Videolib.Pixel_Formats.Gray_8   => "Y800",
            when others                          => "");
   end Raw_Name;

   function Name_Of (Track : Stream) return String is
     (if Track.Form.Codec = Raw_Video then Raw_Name (Track) else Four_CC (Track));

   function Support (Track : Stream) return Status_Code is
     (case Track.Info.Kind is
         when Videolib.Tracks.Video_Track =>
            (if Name_Of (Track) = "" or else Track.Form.Codec = VP6 then Unsupported_Codec else Ok),
         when Videolib.Tracks.Audio_Track => (if Has_Wave (Track) then Ok else Unsupported_Codec),
         when others                      => Unsupported_Codec);

   --  The identifier of a track's chunks.
   function Chunk_Name (Item : AVI_Muxer; Index : Positive) return String is
      Number : constant Natural := Index - 1;
      Kind   : constant Videolib.Tracks.Track_Kind := Item.Tracks (Index).Info.Kind;
   begin
      return [Character'Val (Character'Pos ('0') + Number / 10), Character'Val (Character'Pos ('0') + Number mod 10)]
        & (if Kind = Videolib.Tracks.Audio_Track then "wb"
           elsif Item.Tracks (Index).Form.Codec = Raw_Video then "db" else "dc");
   end Chunk_Name;

   --  A number of the track's WAVEFORMATEX.
   function Number (Wave : List_Type; At_Byte : Byte_Offset) return Natural is
     (Natural (Wave.Data (At_Byte)) + 256 * Natural (Wave.Data (At_Byte + 1)));

   --  The headers. All parts of them have the same size at the start and at the end.
   procedure Add_Header (Item : AVI_Muxer; List : in out List_Type) is
      Mark, Deep, Inner, Last : Byte_Offset;
      Picture : Natural := 0;
      Period  : Videolib.Timestamps.Time_Base := (1, 25);
      Total   : Natural_64 := 0;

      procedure Add_Stream (Index : Positive) is
         Track : Stream renames Item.Tracks (Index).all;
         State : constant Track_State := Item.States (Index);
         Sound : constant Boolean := Track.Info.Kind = Videolib.Tracks.Audio_Track;
         V     : Videolib.Tracks.Video_Description renames Track.Info.Video;
         Name  : constant String := To_String (Track.Info.Name);
         Wave  : List_Type;
      begin
         List.Open_Chunk ("LIST", Deep);
         List.Add_Text ("strl");
         List.Open_Chunk ("strh", Inner);
         List.Add_Text (if Sound then "auds" else "vids");
         if Sound then
            List.Add_Zeros (4);
         else
            List.Add_Text (Name_Of (Track));
         end if;
         List.Add_LE ((if Track.Info.Enabled then 0 else 1), 4);
         List.Add_Zeros (8);
         List.Add_LE (Unsigned_64 (State.Unit.Numerator), 4);
         List.Add_LE (Unsigned_64 (State.Unit.Denominator), 4);
         List.Add_LE (Unsigned_64 (State.Start), 4);
         List.Add_LE (Unsigned_64 (State.Units), 4);
         List.Add_LE (State.Largest, 4);
         List.Add_LE (16#FFFF_FFFF#, 4);
         List.Add_LE (Unsigned_64 (State.Block), 4);
         List.Add_Zeros (4);
         List.Add_LE ((if Sound then 0 else Unsigned_64 (V.Coded_Width) mod 65_536), 2);
         List.Add_LE ((if Sound then 0 else Unsigned_64 (V.Coded_Height) mod 65_536), 2);
         List.Close_Chunk (Inner);
         List.Open_Chunk ("strf", Inner);
         if Sound then
            Add_Wave (Track, Wave);
            if State.Block = 0 and then Track.Form.Wave.Length = 0 then
               --  A chunk is one unit only when no chunk is larger than a block.
               Wave.Put_LE (13, Unsigned_64'Min (Unsigned_64'Max (State.Largest, 1_152), 65_535), 2);
            end if;
            List.Add_List (Wave);
         elsif Track.Form.Codec = Raw_Video then
            List.Add_LE (40, 4);
            List.Add_LE (Unsigned_64 (V.Coded_Width), 4);
            List.Add_LE (Unsigned_64 (V.Coded_Height), 4);
            List.Add_LE (1, 2);
            List.Add_LE
              ((if Is_Raw_RGB (Track) then 24
                else (case V.Native_Format is
                         when Videolib.Pixel_Formats.YUV420_8 => 12,
                         when Videolib.Pixel_Formats.YUYV_422 => 16,
                         when others                          => 8)), 2);
            List.Add_Text (Name_Of (Track));
            List.Add_LE (State.Largest, 4);
            List.Add_Zeros (16);
         else
            Add_Bitmap_Header (Track, List);
         end if;
         List.Close_Chunk (Inner);
         if Name /= "" then
            List.Open_Chunk ("strn", Inner);
            List.Add_Text (Name);
            List.Add_Zeros (1);
            List.Close_Chunk (Inner);
         end if;
         List.Open_Chunk ("indx", Inner);
         List.Add_LE (4, 2);
         List.Add_LE (0, 2);
         List.Add_LE (Unsigned_64 (State.Parts.Length), 4);
         List.Add_Text (Chunk_Name (Item, Index));
         List.Add_Zeros (12);
         for P of State.Parts loop
            List.Add_LE (P.Offset, 8);
            List.Add_LE (Unsigned_64 (P.Size), 4);
            List.Add_LE (Unsigned_64 (P.Units), 4);
         end loop;
         List.Add_Zeros (16 * (Most_Parts - Natural (State.Parts.Length)));
         List.Close_Chunk (Inner);
         if not Sound and then (V.Aspect_Known or else V.Scan /= Videolib.Tracks.Unknown_Scan) then
            --  VideoPropHeader of OpenDML: only the shape of the picture and its fields matter to readers.
            declare
               Wide   : Natural_64 := Natural_64 (V.Coded_Width)
                 * Natural_64 (if V.Aspect_Known then V.Sample_Aspect.Numerator else 1);
               High   : Natural_64 := Natural_64 (V.Coded_Height)
                 * Natural_64 (if V.Aspect_Known then V.Sample_Aspect.Denominator else 1);
               Fields : constant Unsigned_64 := (if V.Scan = Videolib.Tracks.Interlaced then 2 else 1);
               Common : constant Positive_64 :=
                 Videolib.Timestamps.GCD
                   (Positive_64 (Natural_64'Max (Wide, 1)), Positive_64 (Natural_64'Max (High, 1)));
            begin
               Wide := Wide / Natural_64 (Common);
               High := High / Natural_64 (Common);
               while Wide > 65_535 or else High > 65_535 loop
                  Wide := (Wide + 1) / 2;
                  High := (High + 1) / 2;
               end loop;
               List.Open_Chunk ("vprp", Inner);
               List.Add_LE (0, 4);
               List.Add_LE (0, 4);
               List.Add_LE
                 (Unsigned_64 ((State.Unit.Denominator + State.Unit.Numerator / 2) / State.Unit.Numerator), 4);
               List.Add_LE (Unsigned_64 (V.Coded_Width), 4);
               List.Add_LE (Unsigned_64 (V.Coded_Height), 4);
               List.Add_LE (Unsigned_64 (Wide) * 65_536 + Unsigned_64 (High), 4);
               List.Add_LE (Unsigned_64 (V.Coded_Width), 4);
               List.Add_LE (Unsigned_64 (V.Coded_Height), 4);
               List.Add_LE (Fields, 4);
               for Field in 0 .. Fields - 1 loop
                  for Twice in 1 .. 2 loop
                     List.Add_LE (Unsigned_64 (V.Coded_Height) / Fields, 4);
                     List.Add_LE (Unsigned_64 (V.Coded_Width), 4);
                  end loop;
                  List.Add_Zeros (8);
                  List.Add_LE (0, 4);
                  List.Add_LE (Field, 4);
               end loop;
               List.Close_Chunk (Inner);
            end;
         end if;
         List.Close_Chunk (Deep);
      end Add_Stream;
   begin
      for K in 1 .. Item.Tracks.Last_Index loop
         if Picture = 0 and then Item.Tracks (K).Info.Kind = Videolib.Tracks.Video_Track then
            Picture := K;
            Period := Item.States (K).Unit;
            Total := Natural_64 (Item.States (K).Units);
         end if;
      end loop;
      List.Open_Chunk ("LIST", Mark);
      List.Add_Text ("hdrl");
      List.Open_Chunk ("avih", Deep);
      List.Add_LE
        (Unsigned_64 (Tick'Min (Convert (1, Period, Videolib.Timestamps.Nanoseconds) / 1_000, 2 ** 32 - 1)), 4);
      List.Add_Zeros (8);
      --  It has an index, which tells the chunk types, and its tracks are interleaved.
      List.Add_LE (16#0910#, 4);
      List.Add_LE (Unsigned_64 (Item.Frames_1), 4);
      List.Add_Zeros (4);
      List.Add_LE (Unsigned_64 (Item.Tracks.Length), 4);
      List.Add_LE (0, 4);
      List.Add_LE ((if Picture = 0 then 0 else Unsigned_64 (Item.Tracks (Picture).Info.Video.Coded_Width)), 4);
      List.Add_LE ((if Picture = 0 then 0 else Unsigned_64 (Item.Tracks (Picture).Info.Video.Coded_Height)), 4);
      List.Add_Zeros (16);
      List.Close_Chunk (Deep);
      for K in 1 .. Item.Tracks.Last_Index loop
         Add_Stream (K);
      end loop;
      List.Open_Chunk ("LIST", Deep);
      List.Add_Text ("odml");
      List.Open_Chunk ("dmlh", Last);
      List.Add_LE (Unsigned_64 (Total), 4);
      List.Add_Zeros (244);
      List.Close_Chunk (Last);
      List.Close_Chunk (Deep);
      List.Close_Chunk (Mark);
   end Add_Header;

   procedure Add_Words (About : Movie; List : in out List_Type) is
      Mark, Deep : Byte_Offset;

      procedure Add_Word (Id, Text : String) is
      begin
         if Id /= "" and then Text /= "" then
            List.Open_Chunk (Id, Deep);
            List.Add_Text (Text);
            List.Add_Zeros (1);
            List.Close_Chunk (Deep);
         end if;
      end Add_Word;

      function Id_Of (Name : String) return String is
        (if Name in "artist" | "ARTIST" then "IART" elsif Name in "comment" | "COMMENT" then "ICMT"
         elsif Name in "copyright" | "COPYRIGHT" then "ICOP" elsif Name in "date" | "DATE" then "ICRD"
         elsif Name in "genre" | "GENRE" then "IGNR" elsif Name in "encoder" | "ENCODER" then "ISFT"
         elsif Name in "subject" | "SUBJECT" then "ISBJ" elsif Name in "keywords" | "KEYWORDS" then "IKEY"
         elsif Name in "language" | "LANGUAGE" then "ILNG" elsif Name in "product" | "PRODUCT" then "IPRD"
         elsif Name in "engineer" | "ENGINEER" then "IENG" else "");
   begin
      if About.Title = Null_Unbounded_String and then About.Tags.Is_Empty then
         return;
      end if;
      List.Open_Chunk ("LIST", Mark);
      List.Add_Text ("INFO");
      Add_Word ("INAM", To_String (About.Title));
      for T of About.Tags loop
         if T.Track = No_Track then
            Add_Word (Id_Of (To_String (T.Name)), To_String (T.Value));
         end if;
      end loop;
      List.Close_Chunk (Mark);
   end Add_Words;

   --  Begin a part of the file; the headers stand in the first one.
   procedure Begin_Part
     (Item : in out AVI_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code)
   is
      List : List_Type;
   begin
      Item.Parts := Item.Parts + 1;
      Item.Riff_At := Videolib.Outputs.Size (Target);
      List.Add_Text ("RIFF");
      List.Add_Zeros (4);
      List.Add_Text (if Item.Parts = 1 then "AVI " else "AVIX");
      if Item.Parts = 1 then
         Add_Header (Item, List);
         Item.Header := List.Length - 12;
         Add_Words (Item.About, List);
      end if;
      Item.Movi_At := Item.Riff_At + Byte_Count (List.Length);
      List.Add_Text ("LIST");
      List.Add_Zeros (4);
      List.Add_Text ("movi");
      Send (Target, List, Status);
   end Begin_Part;

   --  End it with its indexes.
   procedure End_Part
     (Item : in out AVI_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code)
   is
      List  : List_Type;
      Size  : List_Type;
      Mark  : Byte_Offset;
      Base  : constant Unsigned_64 := Unsigned_64 (Item.Movi_At);
      Here  : Byte_Count := Videolib.Outputs.Size (Target);
      Units : Unsigned_64;
      Count : Unsigned_64;
   begin
      for K in 1 .. Item.Tracks.Last_Index loop
         Count := 0;
         Units := 0;
         for C of Item.Chunks loop
            if C.Track = K then
               Count := Count + 1;
               Units := Units
                 + (if Item.States (K).Block > 0 then Unsigned_64 (C.Size) / Unsigned_64 (Item.States (K).Block)
                    else 1);
            end if;
         end loop;
         if Count > 0 then
            Mark := List.Length + 1;
            List.Add_Text ("ix");
            List.Add_Text (Chunk_Name (Item, K) (1 .. 2));
            List.Add_LE (24 + 8 * Count, 4);
            List.Add_LE (2, 2);
            List.Add_LE (16#0100#, 2);
            List.Add_LE (Count, 4);
            List.Add_Text (Chunk_Name (Item, K));
            List.Add_LE (Base, 8);
            List.Add_Zeros (4);
            for C of Item.Chunks loop
               if C.Track = K then
                  List.Add_LE (C.Offset + 8 - Base, 4);
                  List.Add_LE (Unsigned_64 (C.Size) + (if C.Key then 0 else 2 ** 31), 4);
               end if;
            end loop;
            Item.States (K).Parts.Append
              (Part_Index'(Offset => Unsigned_64 (Here) + Unsigned_64 (Mark) - 1,
                           Size   => Unsigned_32 (32 + 8 * Count),
                           Units  => Unsigned_32 (Units)));
         end if;
      end loop;
      Send (Target, List, Status);
      if Status /= Ok then
         return;
      end if;
      Here := Videolib.Outputs.Size (Target);
      Size.Add_LE (Unsigned_64 (Here - Item.Movi_At) - 8, 4);
      Videolib.Outputs.Rewrite (Target, Item.Movi_At + 4, Size.Data, Status);
      if Status = Ok and then Item.Parts = 1 then
         --  The index that every reader knows covers the first part.
         List.Clear;
         List.Add_Text ("idx1");
         List.Add_LE (16 * Unsigned_64 (Item.Chunks.Length), 4);
         for C of Item.Chunks loop
            List.Add_Text (Chunk_Name (Item, C.Track));
            List.Add_LE ((if C.Key then 16#10# else 0), 4);
            List.Add_LE (C.Offset - Base - 8, 4);
            List.Add_LE (Unsigned_64 (C.Size), 4);
         end loop;
         Send (Target, List, Status);
         for K in 1 .. Item.Tracks.Last_Index loop
            if Item.Tracks (K).Info.Kind = Videolib.Tracks.Video_Track then
               Item.Frames_1 := Natural_64 (Item.States (K).Units);
               exit;
            end if;
         end loop;
      end if;
      if Status = Ok then
         Size.Clear;
         Size.Add_LE (Unsigned_64 (Videolib.Outputs.Size (Target) - Item.Riff_At) - 8, 4);
         Videolib.Outputs.Rewrite (Target, Item.Riff_At + 4, Size.Data, Status);
      end if;
      Item.Chunks.Clear;
   end End_Part;

   overriding procedure Start
     (Item   : in out AVI_Muxer;
      Target : in out Videolib.Outputs.Output;
      About  : Movie;
      Tracks : Stream_Vectors.Vector;
      Status : out Status_Code)
   is
      State : Track_State;
      Wave  : List_Type;
   begin
      Item.About := About;
      Item.Tracks := Tracks;
      Item.States.Clear;
      Item.Chunks.Clear;
      Item.Parts := 0;
      Item.Frames_1 := 0;
      Item.Shift := 0;
      for T of Tracks loop
         Item.Shift := Tick'Max (Item.Shift, T.Lead - T.First_PTS);
      end loop;
      --  By whole pictures, so that none has to be rounded to another place against the sound.
      for T of Tracks loop
         if T.Info.Kind = Videolib.Tracks.Video_Track and then Item.Shift > 0 then
            declare
               Period : constant Videolib.Timestamps.Time_Base := Period_Of (T.all);
               Whole  : Tick := Convert (Item.Shift, Videolib.Timestamps.Nanoseconds, Period);
            begin
               if Convert (Whole, Period, Videolib.Timestamps.Nanoseconds) < Item.Shift - 1_000_000 then
                  Whole := Whole + 1;
               end if;
               Item.Shift := Convert (Whole, Period, Videolib.Timestamps.Nanoseconds);
            end;
            exit;
         end if;
      end loop;
      if not Videolib.Outputs.Can_Rewrite (Target) then
         Status := Not_Seekable;
         return;
      elsif Tracks.Last_Index > 99 then
         Status := Over_Limit;
         return;
      end if;
      for T of Tracks loop
         State := (others => <>);
         if T.Info.Kind = Videolib.Tracks.Video_Track then
            State.Unit := Period_Of (T.all);
         else
            Wave.Clear;
            Add_Wave (T.all, Wave);
            declare
               Rate  : constant Positive_64 := Positive_64 (Natural_64'Max (T.Info.Audio.Sample_Rate, 1));
               Block : constant Natural := Number (Wave, 13);
               Speed : constant Natural_64 := Natural_64 (Number (Wave, 9)) + 65_536 * Natural_64 (Number (Wave, 11));
            begin
               if T.Form.Codec = PCM_Audio then
                  State.Block := Block;
                  State.Unit := (1, Rate);
               elsif T.Form.Codec = ADPCM and then Block > 0 and then Wave.Length >= 20
                 and then Number (Wave, 19) > 0
               then
                  State.Block := Block;
                  State.Unit := Videolib.Timestamps.Make (Positive_64 (Number (Wave, 19)), Rate);
               elsif T.Form.Codec in WMA .. WMA_Voice and then Block > 0 and then Speed > 0 then
                  State.Block := Block;
                  State.Unit := Videolib.Timestamps.Make (Positive_64 (Block), Positive_64 (Speed));
               else
                  State.Unit := Videolib.Timestamps.Make (Packet_Samples (T.all), Rate);
               end if;
            end;
         end if;
         Item.States.Append (State);
      end loop;
      Begin_Part (Item, Target, Status);
   end Start;

   --  Write a packet at a time in nanoseconds.
   procedure Store_Packet
     (Item   : in out AVI_Muxer;
      Target : in out Videolib.Outputs.Output;
      Index  : Positive;
      Packet : Videolib.Packets.Packet;
      Time   : Tick;
      Status : out Status_Code)
   is
      Track   : Stream renames Item.Tracks (Index).all;
      State   : Track_State := Item.States (Index);
      Info    : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
      Sound   : constant Boolean := Track.Info.Kind = Videolib.Tracks.Audio_Track;
      Key     : constant Boolean := Sound or else Info.Keyframe or else Info.Random_Access;
      Place   : constant Tick :=
        Tick'Max (Convert (Time + Item.Shift, Videolib.Timestamps.Nanoseconds, State.Unit), 0);
      Changed : List_Type;

      procedure Store (Data : Byte_Array) is
      begin
         if Sound then
            if Track.Form.Codec = PCM_Audio then
               Add_PCM (Track, Data, Big_Endian => False, Unsigned_8 => True, Result => Changed);
            else
               Changed.Add (Data);
            end if;
         elsif Is_Raw_RGB (Track) then
            Add_RGB (Track, Data, Red_First => False, Alignment => 4, Bottom_Up => True, Result => Changed,
                     Status => Status);
         elsif Track.Form.Codec = ProRes and then Data'Length >= 8 and then Data (Data'First + 4) /= 16#69# then
            Changed.Add_BE (Data'Length + 8, 4);
            Changed.Add_Text ("icpf");
            Changed.Add (Data);
         else
            Add_With_Headers (Track, Data, Info.Random_Access, Changed, Status);
         end if;
      end Store;

      procedure Write (List : List_Type; Is_Key : Boolean) is
         Head : List_Type;
      begin
         if Videolib.Outputs.Size (Target) - Item.Riff_At + Byte_Count (List.Length)
           + 24 * Byte_Count (Item.Chunks.Length) > Most_Part
           and then not Item.Chunks.Is_Empty
         then
            Item.States (Index) := State;
            End_Part (Item, Target, Status);
            if Status = Ok and then Item.Parts = Most_Parts then
               Status := Over_Limit;
            end if;
            if Status = Ok then
               Begin_Part (Item, Target, Status);
            end if;
            State := Item.States (Index);
            if Status /= Ok then
               return;
            end if;
         end if;
         Item.Chunks.Append
           (Chunk'(Track  => Index,
                   Offset => Unsigned_64 (Videolib.Outputs.Size (Target)),
                   Size   => Unsigned_32 (List.Length),
                   Key    => Is_Key));
         Head.Add_Text (Chunk_Name (Item, Index));
         Head.Add_LE (Unsigned_64 (List.Length), 4);
         Send (Target, Head, Status);
         if Status = Ok and then List.Length > 0 then
            Send (Target, List, Status);
         end if;
         if Status = Ok and then List.Length mod 2 = 1 then
            Videolib.Outputs.Append (Target, [1 => 0], Status);
         end if;
         State.Units := State.Units
           + (if State.Block > 0 then Tick (List.Length) / Tick (State.Block) else 1);
         State.Largest := Unsigned_64'Max (State.Largest, Unsigned_64 (List.Length));
      end Write;

      Missing : Tick;
      Silence : List_Type;
   begin
      Status := Ok;
      Videolib.Packets.Read_Payload (Packet, Store'Access);
      if Status /= Ok then
         return;
      elsif Changed.Length > 2 ** 30 then
         Status := Over_Limit;
         return;
      elsif State.Block > 0 and then Changed.Length mod Byte_Offset (State.Block) /= 0
        and then Track.Form.Codec /= PCM_Audio
      then
         Changed.Add_Zeros (State.Block - Natural (Changed.Length mod Byte_Offset (State.Block)));
      end if;
      if not State.Started then
         State.Started := True;
         State.Start := Place;
      end if;
      Missing := Place - State.Start - State.Units;
      if Sound
        and then Convert (Tick'Max (Missing, 0), State.Unit, Videolib.Timestamps.Nanoseconds) < 40_000_000
      then
         --  Rounded times are no gap.
         Missing := 0;
      end if;
      if Missing > (if Sound then 0 else Most_Fill) and then State.Block = 0 then
         --  An empty chunk stands for a picture, but for no time in coded sound.
         Status := Unsupported_Feature;
         return;
      end if;
      while Missing > 0 loop
         if State.Block = 0 then
            Write (Silence, False);
            Missing := Missing - 1;
         else
            Silence.Clear;
            declare
               Part : constant Tick := Tick'Min (Missing, Tick'Max (1, 65_536 / Tick (State.Block)));
               Zero : constant Byte :=
                 (case Track.Form.Samples is
                     when Stream_Forms.A_Law  => 16#D5#,
                     when Stream_Forms.Mu_Law => 16#FF#,
                     when others              =>
                        (if Track.Form.Codec = PCM_Audio and then Track.Form.Bits = 8 then 16#80# else 0));
            begin
               Silence.Add ([1 .. Byte_Offset (Part) * Byte_Offset (State.Block) => Zero]);
               Write (Silence, True);
               Missing := Missing - Part;
            end;
         end if;
         if Status /= Ok then
            return;
         end if;
      end loop;
      Write (Changed, Key);
      if State.Units + State.Start > 2 ** 32 - 1 then
         Status := Over_Limit;
      end if;
      Item.States (Index) := State;
   end Store_Packet;

   --  Store the first held picture of a track.
   procedure Release
     (Item : in out AVI_Muxer; Target : in out Videolib.Outputs.Output; Index : Positive; Status : out Status_Code)
   is
      State  : Track_State renames Item.States (Index);
      Packet : constant Videolib.Packets.Packet := State.Held.First_Element;
      Time   : constant Tick := State.Times.First_Element;
   begin
      State.Held.Delete_First;
      State.Times.Delete_First;
      Store_Packet (Item, Target, Index, Packet, Time, Status);
   end Release;

   overriding procedure Put
     (Item   : in out AVI_Muxer;
      Target : in out Videolib.Outputs.Output;
      Index  : Positive;
      Packet : Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      Info  : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
      Now   : constant Tick := Nanoseconds (Info.DTS.Value, Info.Time_Base);
   begin
      Status := Ok;
      if Item.Tracks (Index).Info.Kind = Videolib.Tracks.Audio_Track then
         Store_Packet
           (Item, Target, Index, Packet, Nanoseconds (Info.PTS.Value, Info.Time_Base) - Item.Tracks (Index).Lead,
            Status);
         return;
      end if;
      --  The file numbers its pictures in the order of decoding, but a gap has to come where one is seen: the picture
      --  decoded as the n-th stands at the n-th time of presentation. That is known when no later one can be earlier.
      Item.States (Index).Held.Append (Packet);
      Item.States (Index).Times.Insert (Nanoseconds (Info.PTS.Value, Info.Time_Base));
      while Status = Ok and then not Item.States (Index).Held.Is_Empty
        and then (Item.States (Index).Times.First_Element <= Now
                  or else Natural (Item.States (Index).Held.Length) > Most_Held)
      loop
         Release (Item, Target, Index, Status);
      end loop;
   end Put;

   overriding procedure Finish
     (Item : in out AVI_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code)
   is
      List : List_Type;
   begin
      Status := Ok;
      for K in 1 .. Item.States.Last_Index loop
         while Status = Ok and then not Item.States (K).Held.Is_Empty loop
            Release (Item, Target, K, Status);
         end loop;
      end loop;
      if Status = Ok then
         End_Part (Item, Target, Status);
      end if;
      if Status = Ok then
         Add_Header (Item, List);
         Videolib.Outputs.Rewrite (Target, 12, List.Data, Status);
      end if;
   end Finish;

end Videolib.Internal.Muxing.AVI;
