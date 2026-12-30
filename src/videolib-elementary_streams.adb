with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Packet_Bridge;

package body Videolib.Elementary_Streams is

   package Units renames Videolib.Internal.MPEG_Units;
   package TS renames Videolib.Timestamps;

   procedure Start
     (Item   : in out Cutter;
      Form   : Stream_Form;
      Track  : Track_Id;
      Bounds : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits) is
   begin
      Item.Track := Track;
      Item.Form := Form;
      Units.Start
        (Item.Core,
         (case Form is
             when MPEG_Video  => Units.MPEG_Video,
             when MPEG4_Video => Units.MPEG4_Video,
             when AVC_Video   => Units.AVC_Video,
             when MPEG_Sound  => Units.MPEG_Sound,
             when LATM_Sound  => Units.LATM_Sound),
         Videolib.Internal.Memory_Budget.Create (Bounds.Max_Session_Memory), Bounds.Max_Packet_Bytes);
   end Start;

   procedure Prepare (Item : in out Cutter; Setup : Byte_Array; Status : out Status_Code) is
      Bytes : Videolib.Tracks.Byte_Vectors.Vector;
   begin
      for B of Setup loop
         Bytes.Append (B);
      end loop;
      Units.Prepare (Item.Core, Bytes, Status);
   end Prepare;

   procedure Mark (Item : in out Cutter; Time : Tick) is
   begin
      Units.Mark (Item.Core, TS.At_Tick (Time), TS.Unknown, 0);
   end Mark;

   procedure Feed (Item : in out Cutter; Data : Byte_Array; Status : out Status_Code) is
   begin
      Units.Feed (Item.Core, Data, Status);
   end Feed;

   procedure Interrupt (Item : in out Cutter) is
   begin
      Units.Interrupt (Item.Core);
   end Interrupt;

   procedure Take
     (Item   : in out Cutter;
      Final  : Boolean;
      Packet : out Videolib.Packets.Packet;
      Found  : out Boolean;
      Status : out Status_Code)
   is
      Unit : Units.Unit;
      Info : Videolib.Packets.Packet_Info;
   begin
      Packet := Videolib.Packets.Null_Packet;
      Units.Take (Item.Core, Final, Unit, Found, Status);
      if Status /= Ok or else not Found then
         Found := False;
         return;
      end if;
      Info.Track := Item.Track;
      Info.Time_Base := Time_Base;
      Info.PTS := Unit.PTS;
      Info.DTS := Unit.DTS;
      if Unit.Duration > 0 then
         Info.Duration := TS.At_Tick (Tick (Unit.Duration));
      end if;
      Info.Keyframe := Unit.Key;
      Info.Random_Access := Unit.Key;
      Info.Discontinuity := Unit.Broken;
      Packet := Videolib.Internal.Packet_Bridge.Make (Info, Unit.Storage, 1, Byte_Offset (Unit.Size));
   end Take;

   function Is_Known (Item : Cutter) return Boolean is (Units.Shape (Item.Core).Known);

   function Description (Item : Cutter) return Videolib.Tracks.Track_Info is
      Shape : constant Units.Stream_Shape := Units.Shape (Item.Core);
   begin
      return Track : Videolib.Tracks.Track_Info do
         Track.Id := Item.Track;
         Track.Kind :=
           (if Item.Form in MPEG_Video .. AVC_Video then Videolib.Tracks.Video_Track
            else Videolib.Tracks.Audio_Track);
         Track.Codec := Shape.Codec;
         Track.Codec_Tag := Shape.Tag;
         Track.Codec_Private := Shape.Setup;
         Track.Time_Base := Time_Base;
         Track.Support := (if Shape.Known then Ok else Malformed);
         Units.Fill (Track, Shape);
      end return;
   end Description;

   procedure Clear (Item : in out Cutter) is
   begin
      Units.Clear (Item.Core);
   end Clear;

end Videolib.Elementary_Streams;
