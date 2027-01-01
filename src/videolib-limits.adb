package body Videolib.Limits is

   function Is_Valid (Set : Limit_Set) return Boolean is
     (Set.Max_Side <= Hard_Maxima.Max_Side
      and then Set.Max_Frame_Pixels <= Hard_Maxima.Max_Frame_Pixels
      and then Set.Max_Session_Memory <= Hard_Maxima.Max_Session_Memory
      and then Set.Max_Packet_Bytes <= Hard_Maxima.Max_Packet_Bytes
      and then Set.Max_Compressed_Queue_Bytes <= Hard_Maxima.Max_Compressed_Queue_Bytes
      and then Set.Max_Output_Queue_Frames <= Hard_Maxima.Max_Output_Queue_Frames
      and then Set.Max_Reference_Frames <= Hard_Maxima.Max_Reference_Frames
      and then Set.Max_Packet_Queue <= Hard_Maxima.Max_Packet_Queue
      and then Set.Max_Tracks <= Hard_Maxima.Max_Tracks
      and then Set.Max_Metadata_Bytes <= Hard_Maxima.Max_Metadata_Bytes
      and then Set.Max_Metadata_Field <= Hard_Maxima.Max_Metadata_Field
      and then Set.Max_Parse_Depth <= Hard_Maxima.Max_Parse_Depth
      and then Set.Max_Index_Entries <= Hard_Maxima.Max_Index_Entries
      and then Set.Max_Probe_Read_Bytes <= Hard_Maxima.Max_Probe_Read_Bytes
      and then Set.Max_Seek_Scan_Bytes <= Hard_Maxima.Max_Seek_Scan_Bytes
      and then Set.Max_Seek_Scan_Packets <= Hard_Maxima.Max_Seek_Scan_Packets
      and then Set.Max_Workers <= Hard_Maxima.Max_Workers
      and then Set.Max_Events <= Hard_Maxima.Max_Events
      and then Set.Max_Work_Units <= Hard_Maxima.Max_Work_Units
      and then Set.Max_Subtitle_Bytes <= Hard_Maxima.Max_Subtitle_Bytes
      and then Set.Max_Picture_Subtitle_Bytes <= Hard_Maxima.Max_Picture_Subtitle_Bytes
      and then Set.Max_Font_Bytes <= Hard_Maxima.Max_Font_Bytes
      and then Set.Max_Cues <= Hard_Maxima.Max_Cues
      and then Set.Max_Cue_Bytes <= Hard_Maxima.Max_Cue_Bytes);

   function Tighten (Current, Requested : Limit_Set) return Limit_Set is
     (Regular_Only               => Current.Regular_Only or Requested.Regular_Only,
      Max_Side                   => Positive'Min (Current.Max_Side, Requested.Max_Side),
      Max_Frame_Pixels           => Positive_64'Min (Current.Max_Frame_Pixels, Requested.Max_Frame_Pixels),
      Max_Session_Memory         => Byte_Count'Min (Current.Max_Session_Memory, Requested.Max_Session_Memory),
      Max_Packet_Bytes           => Byte_Count'Min (Current.Max_Packet_Bytes, Requested.Max_Packet_Bytes),
      Max_Compressed_Queue_Bytes =>
        Byte_Count'Min (Current.Max_Compressed_Queue_Bytes, Requested.Max_Compressed_Queue_Bytes),
      Max_Output_Queue_Frames    =>
        Positive'Min (Current.Max_Output_Queue_Frames, Requested.Max_Output_Queue_Frames),
      Max_Reference_Frames       => Positive'Min (Current.Max_Reference_Frames, Requested.Max_Reference_Frames),
      Max_Packet_Queue           => Positive'Min (Current.Max_Packet_Queue, Requested.Max_Packet_Queue),
      Max_Tracks                 => Positive'Min (Current.Max_Tracks, Requested.Max_Tracks),
      Max_Metadata_Bytes         => Byte_Count'Min (Current.Max_Metadata_Bytes, Requested.Max_Metadata_Bytes),
      Max_Metadata_Field         => Byte_Count'Min (Current.Max_Metadata_Field, Requested.Max_Metadata_Field),
      Max_Parse_Depth            => Positive'Min (Current.Max_Parse_Depth, Requested.Max_Parse_Depth),
      Max_Index_Entries          => Natural_64'Min (Current.Max_Index_Entries, Requested.Max_Index_Entries),
      Max_Probe_Read_Bytes       => Byte_Count'Min (Current.Max_Probe_Read_Bytes, Requested.Max_Probe_Read_Bytes),
      Max_Seek_Scan_Bytes        => Byte_Count'Min (Current.Max_Seek_Scan_Bytes, Requested.Max_Seek_Scan_Bytes),
      Max_Seek_Scan_Packets      =>
        Natural_64'Min (Current.Max_Seek_Scan_Packets, Requested.Max_Seek_Scan_Packets),
      Max_Workers                => Positive'Min (Current.Max_Workers, Requested.Max_Workers),
      Max_Events                 => Positive'Min (Current.Max_Events, Requested.Max_Events),
      Max_Work_Units             => Natural_64'Min (Current.Max_Work_Units, Requested.Max_Work_Units),
      Max_Subtitle_Bytes         => Byte_Count'Min (Current.Max_Subtitle_Bytes, Requested.Max_Subtitle_Bytes),
      Max_Picture_Subtitle_Bytes =>
        Byte_Count'Min (Current.Max_Picture_Subtitle_Bytes, Requested.Max_Picture_Subtitle_Bytes),
      Max_Font_Bytes             => Byte_Count'Min (Current.Max_Font_Bytes, Requested.Max_Font_Bytes),
      Max_Cues                   => Positive'Min (Current.Max_Cues, Requested.Max_Cues),
      Max_Cue_Bytes              => Byte_Count'Min (Current.Max_Cue_Bytes, Requested.Max_Cue_Bytes));

   function New_Token return Cancellation_Token is ((Flag => Flags.Create));

   function No_Token return Cancellation_Token is ((Flag => <>));

   procedure Cancel (Token : Cancellation_Token) is
   begin
      if not Token.Flag.Is_Null then
         Token.Flag.Get.Set := True;
      end if;
   end Cancel;

   function Is_Cancelled (Token : Cancellation_Token) return Boolean is
     (not Token.Flag.Is_Null and then Token.Flag.Get.Set);

   function Is_Active (Token : Cancellation_Token) return Boolean is (not Token.Flag.Is_Null);

end Videolib.Limits;
