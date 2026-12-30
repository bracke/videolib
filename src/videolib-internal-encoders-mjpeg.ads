with Interfaces;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Picture_Samples;

--  Motion JPEG: every picture a baseline JFIF image. The planes keep their subsampling (4:1:0 becomes 4:2:0); their
--  samples are brought to what JFIF prescribes, full range and the matrix of BT.601, and to 8 bits. RGB becomes 4:4:4.
--  Coefficients come from an integer transform, so that every machine writes the same bytes; jpeglib codes them. As
--  many pictures as there are tasks are encoded at the same time, so that packets come up to that many pictures later.
package Videolib.Internal.Encoders.MJPEG is

   type MJPEG_Encoder is new Video_Encoder with private;

   overriding procedure Configure
     (Coder  : in out MJPEG_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code);

   overriding procedure Encode
     (Coder  : in out MJPEG_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Coder  : in out MJPEG_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code);

   overriding procedure Close (Coder : in out MJPEG_Encoder);

   overriding function Uses_Workers (Coder : MJPEG_Encoder) return Boolean is (True);

private

   use Interfaces;

   package Samples renames Videolib.Internal.Picture_Samples;

   --  What samples of up to 16 bits become.
   type Level_Table is array (Unsigned_16 range <>) of Integer_32;
   type Level_Access is access Level_Table;

   type Quantiser is array (0 .. 63) of Integer_32;

   --  How colours of another matrix become those of BT.601, in units of 1/65536.
   type Mixing is record
      Needed                             : Boolean := False;
      Y_Cb, Y_Cr, Cb_Cb, Cb_Cr, Cr_Cb, Cr_Cr : Integer_32 := 0;
   end record;

   --  A picture under way.
   type Cell is tagged;
   type Cell_Access is access Cell;
   type Cell_Array is array (Positive range <>) of Cell_Access;
   type Cells_Access is access Cell_Array;

   type MJPEG_Encoder is new Video_Encoder with record
      Account  : Memory_Budget.Account;
      Reserved : Byte_Count := 0;
      Shape    : Samples.Shape;
      Width    : Positive := 1;
      Height   : Positive := 1;
      Log2_H   : Natural := 0;   --  of the image
      Log2_V   : Natural := 0;
      Quality  : Positive := 90;
      Smaller  : Boolean := False;
      Luma     : Level_Access;
      Chroma   : Level_Access;
      Mix      : Mixing;
      Luma_Q   : Quantiser := [others => 1];
      Chroma_Q : Quantiser := [others => 1];
      Cells    : Cells_Access;
      Filled   : Natural := 0;
      Number   : Natural_64 := 0;
   end record;

end Videolib.Internal.Encoders.MJPEG;
