with Interfaces;
with Videolib.Pixel_Formats;
with Videolib.Internal.Worker_Pools;

--  FFV1 versions 0, 1 and 3 (RFC 9043): YCbCr of any chroma subsampling, gray and RGB, of 8 to 16 bits, with or
--  without alpha, Golomb-Rice and both range coder modes, slices with their footers and CRCs. The parameters of
--  version 3 come from the container's codec private data, those of versions 0 and 1 from every key frame; frame width
--  and height come from the track.
package Videolib.Internal.Codecs.FFV1 is

   type FFV1_Decoder is new Codec_Decoder with private;

   overriding procedure Configure
     (Codec  : in out FFV1_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code);

   overriding procedure Decode
     (Codec  : in out FFV1_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Codec  : in out FFV1_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Reset (Codec : in out FFV1_Decoder; Env : in out Environment);

   overriding procedure Close (Codec : in out FFV1_Decoder);

   --  The slices of a frame are decoded in parallel when a pool is given and their chroma areas are disjoint.
   --  @param Codec The decoder.
   --  @return True.
   overriding function Uses_Workers (Codec : FFV1_Decoder) return Boolean is (True);

   --  The CRC of RFC 9043 section 4.9.3: polynomial 0x104C11DB7, initial value 0, no inversion, most
   --  significant bit first. A configuration record or slice is intact when the CRC of all its bytes is 0.
   --  @param Data The bytes.
   --  @return The CRC remainder.
   function CRC (Data : Byte_Array) return Interfaces.Unsigned_32;

   --  What a state of the range coder becomes after a bit (RFC 9043 section 3.8.1).
   type Transition is array (0 .. 255) of Interfaces.Unsigned_8;

   --  The table for 1 that streams use unless they bring their own.
   Default_Transition : constant Transition :=
     [0,  0,  0,  0,  0,  0,  0,  0, 20, 21, 22, 23, 24, 25, 26, 27,
      28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 37, 38, 39, 40, 41, 42,
      43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 56, 57,
      58, 59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73,
      74, 75, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88,
      89, 90, 91, 92, 93, 94, 94, 95, 96, 97, 98, 99, 100, 101, 102, 103,
      104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 114, 115, 116, 117, 118,
      119, 120, 121, 122, 123, 124, 125, 126, 127, 128, 129, 130, 131, 132, 133, 133,
      134, 135, 136, 137, 138, 139, 140, 141, 142, 143, 144, 145, 146, 147, 148, 149,
      150, 151, 152, 152, 153, 154, 155, 156, 157, 158, 159, 160, 161, 162, 163, 164,
      165, 166, 167, 168, 169, 170, 171, 171, 172, 173, 174, 175, 176, 177, 178, 179,
      180, 181, 182, 183, 184, 185, 186, 187, 188, 189, 190, 190, 191, 192, 194, 194,
      195, 196, 197, 198, 199, 200, 201, 202, 202, 204, 205, 206, 207, 208, 209, 209,
      210, 211, 212, 213, 215, 215, 216, 217, 218, 219, 220, 220, 222, 223, 224, 225,
      226, 227, 227, 229, 229, 230, 231, 232, 234, 234, 235, 236, 237, 238, 239, 240,
      241, 242, 243, 244, 245, 246, 247, 248, 248,  0,  0,  0,  0,  0,  0,  0];

   --  The table for 0 that belongs to a table for 1.
   --  @param One The table for 1.
   --  @return The other.
   function Zero_Of (One : Transition) return Transition;

private

   use Interfaces;

   --  Range coder states (RFC 9043 section 3.8.1): CONTEXT_SIZE = 32 per context.
   Context_Size : constant := 32;

   type State_Array is array (Natural range <>) of Unsigned_8;
   type State_Access is access State_Array;

   --  Golomb-Rice context state (section 3.8.2.4).
   type VLC_State is record
      Drift     : Integer := 0;
      Error_Sum : Integer := 4;
      Bias      : Integer := 0;
      Count     : Integer := 1;
   end record;

   type VLC_Array is array (Natural range <>) of VLC_State;
   type VLC_Access is access VLC_Array;

   --  Quantization table index slots: 0 for Y, 1 for Cb and Cr, 2 for the extra plane (section 3.6).
   type Slot is range 0 .. 2;

   type Slot_States is array (Slot) of State_Access;
   type Slot_VLC is array (Slot) of VLC_Access;
   type Slot_Tables is array (Slot) of Natural;

   --  The context state of one slice raster position, carried from frame to frame until a key frame.
   type Slice_Context is record
      Known  : Boolean := False;
      Width  : Positive := 1;
      Height : Positive := 1;
      Tables : Slot_Tables := [others => 0];
      States : Slot_States := [others => null];
      VLC    : Slot_VLC := [others => null];
      Bytes  : Byte_Count := 0;
   end record;

   type Slice_Context_Array is array (Natural range <>) of Slice_Context;
   type Slice_Context_Access is access Slice_Context_Array;

   type Quant_Table is array (0 .. 255) of Integer;
   type Quant_Set is array (0 .. 4) of Quant_Table;
   Max_Table_Sets : constant := 8;
   type Quant_Sets is array (0 .. Max_Table_Sets - 1) of Quant_Set;
   type Context_Counts is array (0 .. Max_Table_Sets - 1) of Natural;
   type Initial_States is array (0 .. Max_Table_Sets - 1) of State_Access;

   --  The coded samples of one plane of the frame. Those of 16-bit RGB have 17 bits.
   type Sample_Array is array (Natural range <>) of Unsigned_16;
   type Sample_Access is access Sample_Array;
   type Large_Sample_Array is array (Natural range <>) of Unsigned_32;
   type Large_Sample_Access is access Large_Sample_Array;

   --  Y, Cb, Cr and the extra plane.
   type Plane_Index is range 1 .. 4;

   --  Data holds the samples, or Large where they have 17 bits.
   type Plane_Store is record
      Data   : Sample_Access;
      Large  : Large_Sample_Access;
      Width  : Natural := 0;
      Height : Natural := 0;
   end record;

   type Plane_Stores is array (Plane_Index) of Plane_Store;

   type FFV1_Decoder is new Codec_Decoder with record
      Track         : Videolib.Tracks.Track_Info;
      Account       : Memory_Budget.Account;
      Configured    : Boolean := False;
      Has_Key       : Boolean := False;
      --  Whether the parameters are in the key frames: versions 0 and 1.
      In_Frames     : Boolean := False;
      --  Parameters (section 4.2).
      Micro_Version : Natural := 0;
      Coder_Type    : Natural := 0;
      One_State     : Transition := [others => 0];
      Zero_State    : Transition := [others => 0];
      RGB           : Boolean := False;
      Bits          : Positive := 8;
      Chroma_Planes : Boolean := False;
      Log2_H        : Natural := 0;
      Log2_V        : Natural := 0;
      Extra         : Boolean := False;
      Num_H         : Positive := 1;
      Num_V         : Positive := 1;
      Set_Count     : Positive := 1;
      Tables        : Quant_Sets := [others => [others => [others => 0]]];
      Contexts      : Context_Counts := [others => 0];
      Initial       : Initial_States := [others => null];
      Initial_Bytes : Byte_Count := 0;
      EC            : Boolean := False;
      Intra         : Boolean := False;
      --  Frame geometry and storage.
      Width         : Positive := 1;
      Height        : Positive := 1;
      Planes        : Plane_Stores;
      Plane_Bytes   : Byte_Count := 0;
      Slices        : Slice_Context_Access;
      Format        : Videolib.Pixel_Formats.Pixel_Format := Videolib.Pixel_Formats.Gray_8;
      --  How many samples of a row and of a column of Format a coded chroma sample stands for, as shifts.
      Repeat_H      : Natural := 0;
      Repeat_V      : Natural := 0;
      --  The decoder's helper tasks, or null for the serial reference path.
      Workers       : Worker_Pools.Pool_Access := null;
   end record;

end Videolib.Internal.Codecs.FFV1;
