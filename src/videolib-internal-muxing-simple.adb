with Interfaces;
with Videolib.Colour;
with Videolib.Pixel_Formats;

package body Videolib.Internal.Muxing.Simple is

   use Interfaces;
   use type Byte_Offset;
   use type Videolib.Colour.Colour_Range;
   use type Videolib.Colour.Chroma_Location;
   use type Videolib.Colour.Value_Source;
   use type Videolib.Pixel_Formats.Pixel_Format;
   use type Videolib.Tracks.Scan_Type;

   subtype List_Type is Byte_Lists.Byte_List;

   ---------------------------------------------------------------------------------------------------------------
   --  IVF

   function IVF_Support (Track : Stream) return Status_Code is
     (if Track.Form.Codec in VP8 | VP9 then Ok else Unsupported_Codec);

   overriding procedure Start
     (Item   : in out IVF_Muxer;
      Target : in out Videolib.Outputs.Output;
      About  : Movie;
      Tracks : Stream_Vectors.Vector;
      Status : out Status_Code)
   is
      pragma Unreferenced (About);
      Track : Stream renames Tracks.First_Element.all;
      Base  : constant Videolib.Timestamps.Time_Base := Track.Info.Time_Base;
      List  : List_Type;
   begin
      Item.Tracks := Tracks;
      Item.Count := 0;
      Item.Base :=
        (if Base.Denominator < 1_000_000_000 and then Base.Numerator < 2 ** 31 then Base else (1, 90_000));
      List.Add_Text ("DKIF");
      List.Add_LE (0, 2);
      List.Add_LE (32, 2);
      List.Add_Text (if Track.Form.Codec = VP8 then "VP80" else "VP90");
      List.Add_LE (Unsigned_64 (Track.Info.Video.Coded_Width) mod 65_536, 2);
      List.Add_LE (Unsigned_64 (Track.Info.Video.Coded_Height) mod 65_536, 2);
      List.Add_LE (Unsigned_64 (Item.Base.Denominator), 4);
      List.Add_LE (Unsigned_64 (Item.Base.Numerator), 4);
      List.Add_Zeros (8);
      Send (Target, List, Status);
   end Start;

   overriding procedure Put
     (Item   : in out IVF_Muxer;
      Target : in out Videolib.Outputs.Output;
      Index  : Positive;
      Packet : Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      pragma Unreferenced (Index);
      Info : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
      List : List_Type;

      procedure Store (Data : Byte_Array) is
      begin
         List.Add (Data);
      end Store;
   begin
      List.Add_LE (Unsigned_64 (Videolib.Packets.Size (Packet)), 4);
      List.Add_LE (Unsigned_64 (Tick'Max (Convert (Info.PTS.Value, Info.Time_Base, Item.Base), 0)), 8);
      Videolib.Packets.Read_Payload (Packet, Store'Access);
      Item.Count := Item.Count + 1;
      Send (Target, List, Status);
   end Put;

   overriding procedure Finish
     (Item : in out IVF_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code)
   is
      List : List_Type;
   begin
      Status := Ok;
      if Videolib.Outputs.Can_Rewrite (Target) then
         List.Add_LE (Unsigned_64 (Item.Count) mod 2 ** 32, 4);
         Videolib.Outputs.Rewrite (Target, 24, List.Data, Status);
      end if;
   end Finish;

   ---------------------------------------------------------------------------------------------------------------
   --  YUV4MPEG2

   function Y4M_Support (Track : Stream) return Status_Code is
      V : Videolib.Tracks.Video_Description renames Track.Info.Video;
   begin
      if Track.Form.Codec /= Raw_Video or else not V.Format_Known then
         return Unsupported_Codec;
      elsif V.Raw_Bottom_Up or else V.Raw_Row_Alignment /= 1 or else V.Scan = Videolib.Tracks.Interlaced
        or else V.Native_Format not in Videolib.Pixel_Formats.Gray_8 | Videolib.Pixel_Formats.YUV420_8
                                         | Videolib.Pixel_Formats.YUV422_8 | Videolib.Pixel_Formats.YUV444_8
                                         | Videolib.Pixel_Formats.YUYV_422
      then
         return Unsupported_Feature;
      end if;
      return Ok;
   end Y4M_Support;

   function Image (Value : Positive_64) return String is
      Text : constant String := Value'Image;
   begin
      return Text (Text'First + 1 .. Text'Last);
   end Image;

   overriding procedure Start
     (Item   : in out Y4M_Muxer;
      Target : in out Videolib.Outputs.Output;
      About  : Movie;
      Tracks : Stream_Vectors.Vector;
      Status : out Status_Code)
   is
      pragma Unreferenced (About);
      V    : Videolib.Tracks.Video_Description renames Tracks.First_Element.Info.Video;
      List : List_Type;
   begin
      Item.Tracks := Tracks;
      Item.Period := Period_Of (Tracks.First_Element.all);
      Item.Count := 0;
      Item.Picture.Clear;
      List.Add_Text
        ("YUV4MPEG2 W" & Image (Positive_64 (V.Coded_Width)) & " H" & Image (Positive_64 (V.Coded_Height)) & " F"
         & Image (Item.Period.Denominator) & ":" & Image (Item.Period.Numerator) & " Ip"
         & (if V.Aspect_Known
            then " A" & Image (V.Sample_Aspect.Numerator) & ":" & Image (V.Sample_Aspect.Denominator) else "")
         & " C"
         & (case V.Native_Format is
               when Videolib.Pixel_Formats.Gray_8   => "mono",
               when Videolib.Pixel_Formats.YUV444_8 => "444",
               when Videolib.Pixel_Formats.YUV420_8 =>
                  (if V.Colour.Location_Source /= Videolib.Colour.From_Container then "420jpeg"
                   elsif V.Colour.Location = Videolib.Colour.Left_Location then "420mpeg2"
                   elsif V.Colour.Location = Videolib.Colour.Top_Left_Location then "420paldv" else "420jpeg"),
               when others                          => "422")
         & (if V.Colour.Range_Source /= Videolib.Colour.From_Container then ""
            elsif V.Colour.Sample_Range = Videolib.Colour.Full_Range then " XCOLORRANGE=FULL"
            else " XCOLORRANGE=LIMITED")
         & Character'Val (10));
      Send (Target, List, Status);
   end Start;

   overriding procedure Put
     (Item   : in out Y4M_Muxer;
      Target : in out Videolib.Outputs.Output;
      Index  : Positive;
      Packet : Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      pragma Unreferenced (Index);
      V      : Videolib.Tracks.Video_Description renames Item.Tracks.First_Element.Info.Video;
      Info   : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
      Time   : constant Tick := Convert (Info.PTS.Value, Info.Time_Base, Item.Period);
      Next   : List_Type;
      Width  : constant Byte_Offset := Byte_Offset (V.Coded_Width);
      Height : constant Byte_Offset := Byte_Offset (V.Coded_Height);
      Half   : constant Byte_Offset := (Width + 1) / 2;

      procedure Store (Data : Byte_Array) is
         Luma   : constant Byte_Offset := Width * Height;
         Chroma : constant Byte_Offset := Half * ((Height + 1) / 2);
      begin
         case V.Native_Format is
            when Videolib.Pixel_Formats.YUYV_422 =>
               if Data'Length /= 4 * Half * Height then
                  Status := Malformed;
                  return;
               end if;
               for Y in 0 .. Height - 1 loop
                  for X in 0 .. Width - 1 loop
                     Next.Add ([1 => Data (Data'First + 4 * Half * Y + 2 * X)]);
                  end loop;
               end loop;
               for Part in Byte_Offset range 0 .. 1 loop
                  for Y in 0 .. Height - 1 loop
                     for X in 0 .. Half - 1 loop
                        Next.Add ([1 => Data (Data'First + 4 * Half * Y + 4 * X + 1 + 2 * Part)]);
                     end loop;
                  end loop;
               end loop;
            when Videolib.Pixel_Formats.YUV420_8 =>
               if Data'Length /= Luma + 2 * Chroma then
                  Status := Malformed;
               elsif V.Raw_Swap_Chroma then
                  Next.Add (Data (Data'First .. Data'First + Luma - 1));
                  Next.Add (Data (Data'First + Luma + Chroma .. Data'Last));
                  Next.Add (Data (Data'First + Luma .. Data'First + Luma + Chroma - 1));
               else
                  Next.Add (Data);
               end if;
            when others =>
               if Data'Length /= Luma + (if V.Native_Format = Videolib.Pixel_Formats.Gray_8 then 0
                                         elsif V.Native_Format = Videolib.Pixel_Formats.YUV444_8 then 2 * Luma
                                         else 2 * Half * Height)
               then
                  Status := Malformed;
               else
                  Next.Add (Data);
               end if;
         end case;
      end Store;

      procedure Write (Picture : List_Type) is
         Head : List_Type;
      begin
         Head.Add_Text ("FRAME" & Character'Val (10));
         Send (Target, Head, Status);
         if Status = Ok then
            Send (Target, Picture, Status);
         end if;
         Item.Count := Item.Count + 1;
      end Write;
   begin
      Status := Ok;
      Videolib.Packets.Read_Payload (Packet, Store'Access);
      if Status = Ok and then Time - Item.Count > 1_000_000 then
         Status := Unsupported_Feature;
      end if;
      --  A picture is shown until the next one comes; the first one also stands for the time before it.
      while Status = Ok and then Item.Count < Time loop
         Write (if Item.Picture.Length = 0 then Next else Item.Picture);
      end loop;
      if Status = Ok then
         Write (Next);
         Item.Picture.Clear;
         Item.Picture.Add_List (Next);
      end if;
   end Put;

   overriding procedure Finish
     (Item : in out Y4M_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code)
   is
      pragma Unreferenced (Target);
   begin
      Item.Picture.Clear;
      Status := Ok;
   end Finish;

   ---------------------------------------------------------------------------------------------------------------
   --  GIF

   function GIF_Support (Track : Stream) return Status_Code is
     (if Track.Form.Codec = GIF_Animation then Ok else Unsupported_Codec);

   overriding procedure Start
     (Item   : in out GIF_Muxer;
      Target : in out Videolib.Outputs.Output;
      About  : Movie;
      Tracks : Stream_Vectors.Vector;
      Status : out Status_Code)
   is
      pragma Unreferenced (Item, About);
      List : List_Type;
   begin
      List.Add_Vector (Tracks.First_Element.Info.Codec_Private);
      Send (Target, List, Status);
   end Start;

   overriding procedure Put
     (Item   : in out GIF_Muxer;
      Target : in out Videolib.Outputs.Output;
      Index  : Positive;
      Packet : Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      pragma Unreferenced (Item, Index);
      List : List_Type;

      procedure Store (Data : Byte_Array) is
      begin
         List.Add (Data);
      end Store;
   begin
      Videolib.Packets.Read_Payload (Packet, Store'Access);
      Send (Target, List, Status);
   end Put;

   overriding procedure Finish
     (Item : in out GIF_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code)
   is
      pragma Unreferenced (Item);
      List : List_Type;
   begin
      List.Add ([1 => 16#3B#]);
      Send (Target, List, Status);
   end Finish;

end Videolib.Internal.Muxing.Simple;
