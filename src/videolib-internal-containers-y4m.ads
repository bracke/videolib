with Ada.Containers.Vectors;
with Videolib.Pixel_Formats;
with Videolib.Timestamps;

--  @summary
--  YUV4MPEG2 demultiplexer.
--  @description
--  Supported subset (docs/FORMAT_SUPPORT.md, docs/STANDARDS.md): the stream header "YUV4MPEG2" with W, H,
--  F, I, A, C and X parameters; progressive (Ip, or I? treated as unknown-progressive); 8-bit chroma
--  modes 420jpeg, 420mpeg2, 420paldv, 420, 422, 444 and mono; the XCOLORRANGE=FULL|LIMITED extension.
--  Each frame is "FRAME", optional parameters, a newline and exactly one picture of the declared size.
--  Interlaced streams (It, Ib, Im) and deeper chroma modes are refused. Frame k has PTS k in the time base
--  Fd/Fn seconds, so timing is exact and never accumulated; an unknown rate gives unknown timestamps.
--  Seeking uses a lazy index of frame header offsets built by reading headers only, bounded by
--  Max_Index_Entries and the work limit.
package Videolib.Internal.Containers.Y4M is

   package Offset_Vectors is new Ada.Containers.Vectors (Natural, Byte_Count);

   type Y4M_Demuxer is new Demuxer with record
      Width, Height : Natural := 0;
      Format        : Videolib.Pixel_Formats.Pixel_Format := Videolib.Pixel_Formats.YUV420_8;
      Rate_Known    : Boolean := False;
      Base          : Videolib.Timestamps.Time_Base := Videolib.Timestamps.Seconds;
      Frame_Bytes   : Byte_Count := 0;
      Header_End    : Byte_Count := 0;
      Next_Offset   : Byte_Count := 0;
      Next_Index    : Natural_64 := 0;
      Index         : Offset_Vectors.Vector;
      Index_Charged : Byte_Count := 0;
      Index_Done    : Boolean := False;
      Account       : Videolib.Internal.Memory_Budget.Account;
   end record;

   overriding procedure Open
     (D      : in out Y4M_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code);

   overriding procedure Next_Packet
     (D      : in out Y4M_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code);

   overriding procedure Seek
     (D      : in out Y4M_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code);

   overriding procedure Close (D : in out Y4M_Demuxer);

end Videolib.Internal.Containers.Y4M;
