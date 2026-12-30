package Videolib.Network is

   --  @summary
   --  Video over the network: files over HTTP, HTTP Live Streaming, MPEG-DASH and RTSP.
   --  @description
   --  These packages fetch what the others play: a source for one file (Files), and packet feeds for streams in
   --  segments (Streams) and for cameras (RTSP_Streams). Nothing else in videolib opens a connection. Connections go
   --  only to addresses that the caller gives, or that a playlist or manifest opened by the caller names, and only as
   --  far as the caller's rules allow (Videolib.Network.Rules).


end Videolib.Network;
