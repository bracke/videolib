with Ada.Streams;
with Ada.Strings.Unbounded;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Readers;
with Videolib.Sound_Frames;
with Videolib.Timestamps;
with Videolib.Internal.Network.Block_Ciphers;
with Videolib.Internal.Network.File_Indexes;

package body Videolib.Internal.Network.Segments is

   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Streams.Stream_Element_Offset;
   use type Videolib.Tracks.Track_Kind;

   package TS renames Videolib.Timestamps;

   procedure Decrypt
     (Data   : in out Downloads.Buffer;
      First  : Byte_Offset;
      Key    : Playlists.Vector_16;
      Vector : Playlists.Vector_16;
      Status : out Status_Code)
   is
      Length : constant Byte_Offset := Data.Last - First + 1;
      Keys   : Block_Ciphers.Key_Schedule;
      Chain  : Playlists.Vector_16 := Vector;
   begin
      Status := Malformed;
      if Length < 16 or else Length mod 16 /= 0 then
         return;
      end if;
      Block_Ciphers.Prepare (Keys, Key);
      Block_Ciphers.Decrypt (Keys, Chain, Data.Data (First .. Data.Last));
      declare
         Padding : constant Byte_Offset := Byte_Offset (Data.Data (Data.Last));
      begin
         if Padding in 1 .. 16
           and then (for all K in Data.Last - Padding + 1 .. Data.Last => Byte_Offset (Data.Data (K)) = Padding)
         then
            Data.Last := Data.Last - Padding;
            Status := Ok;
         end if;
      end;
   end Decrypt;

   --  A time as nanoseconds.
   function Converted (Time : TS.Timestamp; Base : TS.Time_Base; Shift : Tick) return TS.Timestamp is
      Value  : Tick;
      Status : Status_Code;
   begin
      if not Time.Known then
         return TS.Unknown;
      end if;
      TS.Rescale (Time.Value, Base, TS.Nanoseconds, Value, Status);
      if Status /= Ok or else abs Value > Tick'Last / 4 then
         return TS.Unknown;
      end if;
      return TS.At_Tick (Value + Shift);
   end Converted;

   procedure Add (Item : in out Content; Packet : Videolib.Packets.Packet; Track : Track_Id; Shift : Tick) is
      Info   : Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
      Mine   : Videolib.Packets.Packet := Packet;
      Finish : TS.Timestamp;
      Base   : constant TS.Time_Base := Info.Time_Base;
   begin
      if Info.PTS.Known and then Info.Duration.Known and then Info.Duration.Value in 0 .. Tick'Last / 8
        and then abs Info.PTS.Value < Tick'Last / 8
      then
         --  Rounded so that the end of one packet is the start of the next.
         Finish := Converted (TS.At_Tick (Info.PTS.Value + Info.Duration.Value), Base, Shift);
      end if;
      Info.PTS := Converted (Info.PTS, Base, Shift);
      Info.DTS := Converted (Info.DTS, Base, Shift);
      Info.Duration :=
        (if Finish.Known and then Info.PTS.Known then TS.At_Tick (Finish.Value - Info.PTS.Value)
         else Converted (Info.Duration, Base, 0));
      Info.Time_Base := TS.Nanoseconds;
      Info.Track := Track;
      Info.Offset_Known := False;
      Info.Index_Known := False;
      Videolib.Packets.Set_Info (Mine, Info);
      Item.Packets.Append (Mine);
      Item.Bytes := Item.Bytes + Videolib.Packets.Size (Mine);
   end Add;

   --  Bare frames of sound.
   procedure Read_Frames (Data : Byte_Array; Item : in out Content; Status : out Status_Code) is
      Next    : Byte_Offset := Data'First;
      Time    : Tick := 0;
      Origin  : Tick := 0;
      Samples : Tick := 0;
      Frame   : Videolib.Sound_Frames.Frame_Info;

      function Four (Place : Byte_Offset; Unit : Tick) return Tick is
        (((Tick (Data (Place)) * Unit + Tick (Data (Place + 1))) * Unit + Tick (Data (Place + 2))) * Unit
         + Tick (Data (Place + 3)));

      --  Tags in front (ID3 2.x); one may hold the time.
      procedure Read_Tag (Past : Byte_Offset) is
         Place : Byte_Offset := Next + 10;
         Size  : Byte_Offset;
         Owner : constant String := "com.apple.streaming.transportStreamTimestamp";
         Wide  : constant Tick := (if Data (Next + 3) >= 4 then 128 else 256);
      begin
         while Place + 10 <= Past and then Data (Place) /= 0 loop
            Size := Byte_Offset (Four (Place + 4, Wide));
            exit when Size > Past - Place - 10;
            if Character'Val (Data (Place)) = 'P' and then Character'Val (Data (Place + 1)) = 'R'
              and then Character'Val (Data (Place + 2)) = 'I' and then Character'Val (Data (Place + 3)) = 'V'
              and then Size = Owner'Length + 9
              and then (for all K in Owner'Range =>
                          Character'Val (Data (Place + 9 + Byte_Offset (K))) = Owner (K))
            then
               Origin := (Four (Place + 10 + Owner'Length + 1, 256) mod 2) * 2 ** 32
                 + Four (Place + 10 + Owner'Length + 5, 256);
               Item.Is_Timed := True;
               Item.Wraps := True;
            end if;
            Place := Place + 10 + Size;
         end loop;
      end Read_Tag;
   begin
      Status := Malformed;
      Item.Is_Timed := False;
      while Data'Last - Next >= 10 and then Character'Val (Data (Next)) = 'I'
        and then Character'Val (Data (Next + 1)) = 'D' and then Character'Val (Data (Next + 2)) = '3'
      loop
         declare
            Past : constant Byte_Offset := Next + 10 + Byte_Offset (Four (Next + 6, 128));
         begin
            if (for some K in Byte_Offset range 6 .. 9 => Data (Next + K) >= 128) or else Past > Data'Last + 1 then
               return;
            end if;
            Read_Tag (Past);
            Next := Past;
         end;
      end loop;
      Origin := Origin * 100_000 / 9;
      while Next <= Data'Last loop
         Frame := Videolib.Sound_Frames.Read (Data (Next .. Byte_Offset'Min (Data'Last, Next + 23)));
         if not Frame.Valid or else Frame.Rate = 0
           or else Next + Byte_Offset (Frame.Bytes) - 1 > Data'Last
         then
            --  What is cut off at the end is left out.
            exit when not Item.Packets.Is_Empty;
            return;
         end if;
         if Item.Packets.Is_Empty then
            Item.Has_Sound := True;
            Item.Sound.Kind := Videolib.Tracks.Audio_Track;
            Item.Sound.Codec := Frame.Codec;
            Item.Sound.Codec_Tag :=
              Ada.Strings.Unbounded.To_Unbounded_String (Videolib.Sound_Frames.Codec_Tag (Frame.Codec));
            Item.Sound.Audio :=
              (Rate_Known     => True,
               Sample_Rate    => Natural_64 (Frame.Rate),
               Channels_Known => Frame.Channels > 0,
               Channels       => Frame.Channels,
               others         => <>);
            if Frame.Header > 0 then
               Item.Sound.Codec_Private.Append (Frame.Setup (1));
               Item.Sound.Codec_Private.Append (Frame.Setup (2));
            end if;
         elsif Frame.Codec /= Item.Sound.Codec or else Natural_64 (Frame.Rate) /= Item.Sound.Audio.Sample_Rate then
            return;
         end if;
         declare
            Packet : Videolib.Packets.Packet;
            Past   : constant Tick := (Samples + Tick (Frame.Samples)) * 1_000_000_000 / Tick (Frame.Rate);
         begin
            Videolib.Packets.Create
              (Packet,
               (PTS           => TS.At_Tick (Time),
                DTS           => TS.At_Tick (Time),
                Duration      => TS.At_Tick (Past - Time),
                Keyframe      => True,
                Random_Access => True,
                others        => <>),
               Data (Next + Byte_Offset (Frame.Header) .. Next + Byte_Offset (Frame.Bytes) - 1),
               Byte_Count (Frame.Bytes), Status);
            if Status /= Ok then
               return;
            end if;
            Add (Item, Packet, 2, Origin);
            Time := Past;
            Samples := Samples + Tick (Frame.Samples);
            Status := Malformed;
         end;
         Next := Next + Byte_Offset (Frame.Bytes);
      end loop;
      Item.Container := Unknown_Container;
      Status := Ok;
   end Read_Frames;

   procedure Read
     (Data   : in out Downloads.Buffer;
      Item   : out Content;
      Status : out Status_Code)
   is
      Reader  : Videolib.Readers.Reader;
      Options : Videolib.Readers.Reader_Options := Videolib.Readers.Default_Options;
      Info    : Videolib.Metadata.Media_Info;
      Shift   : Tick := 0;
      Packet  : Videolib.Packets.Packet;
      Picture : Track_Id := No_Track;
      Sound   : Track_Id := No_Track;
      Bounds  : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Head    : Byte_Array (1 .. 3) := [others => 0];
   begin
      Item := (others => <>);
      if Data.Last < 8 then
         Status := Truncated;
         return;
      end if;
      Head := Data.Data (1 .. 3);
      if Head = [Character'Pos ('I'), Character'Pos ('D'), Character'Pos ('3')]
        or else (Head (1) = 255 and then Head (2) >= 16#E0#) or else (Head (1) = 16#0B# and then Head (2) = 16#77#)
      then
         Read_Frames (Data.Data (1 .. Data.Last), Item, Status);
         return;
      end if;
      File_Indexes.Set_Free (Data.Data (1 .. Data.Last));
      Options.Require_Video := False;
      Options.Include_Audio := True;
      Videolib.Readers.Open_Memory (Reader, Data.Data (1 .. Data.Last), Options, Bounds, Status);
      if Status /= Ok then
         return;
      end if;
      Info := Videolib.Readers.Inspect (Reader);
      Item.Container := Info.Container;
      if Info.Origin.Known then
         Shift := Info.Origin.Value;
         Item.Wraps := True;
      end if;
      if Videolib.Readers.Selected (Reader).Is_Empty then
         --  Nothing that can be decoded; a picture's reason goes first.
         Status := Malformed;
         for T of Info.Tracks loop
            if T.Support /= Ok and then (Status = Malformed or else T.Kind = Videolib.Tracks.Video_Track) then
               Status := T.Support;
            end if;
         end loop;
         Videolib.Readers.Close (Reader);
         return;
      end if;
      for Id of Videolib.Readers.Selected (Reader) loop
         for T of Info.Tracks loop
            if T.Id = Id then
               if T.Encrypted then
                  Status := Protected_Content;
                  Videolib.Readers.Close (Reader);
                  return;
               elsif T.Kind = Videolib.Tracks.Video_Track and then Picture = No_Track then
                  Picture := Id;
                  Item.Picture := T;
                  Item.Has_Picture := True;
               elsif T.Kind = Videolib.Tracks.Audio_Track and then Sound = No_Track then
                  Sound := Id;
                  Item.Sound := T;
                  Item.Has_Sound := True;
               end if;
            end if;
         end loop;
      end loop;
      loop
         Videolib.Readers.Next_Packet (Reader, Packet, Status);
         exit when Status /= Ok;
         if Videolib.Packets.Info (Packet).Track = Picture then
            Add (Item, Packet, 1, Shift);
         elsif Videolib.Packets.Info (Packet).Track = Sound then
            Add (Item, Packet, 2, Shift);
         end if;
      end loop;
      Videolib.Packets.Release (Packet);
      Videolib.Readers.Close (Reader);
      if Status = End_Of_Stream or else (Status = Truncated and then not Item.Packets.Is_Empty) then
         Status := Ok;
      end if;
   end Read;

end Videolib.Internal.Network.Segments;
