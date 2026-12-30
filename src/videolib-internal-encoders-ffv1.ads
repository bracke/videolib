with Interfaces;
with Videolib.Internal.Buffers;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Picture_Samples;

--  FFV1 version 3 (RFC 9043), micro version 4, with every slice protected by a CRC: YCbCr of any subsampling frames
--  have, gray and RGB, 8 to 16 bits, with or without alpha. Fast uses Golomb-Rice codes for 8-bit samples; Normal the
--  range coder and Best also contexts that look at more neighbours. The slices are encoded in parallel; the packets do
--  not depend on how many tasks do it.
package Videolib.Internal.Encoders.FFV1 is

   type FFV1_Encoder is new Video_Encoder with private;

   overriding procedure Configure
     (Coder  : in out FFV1_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code);

   overriding procedure Encode
     (Coder  : in out FFV1_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Coder  : in out FFV1_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code);

   overriding procedure Close (Coder : in out FFV1_Encoder);

   overriding function Uses_Workers (Coder : FFV1_Encoder) return Boolean is (True);

private

   use Interfaces;

   package Samples renames Videolib.Internal.Picture_Samples;

   Context_Size : constant := 32;

   subtype Slot is Natural range 0 .. 2;   --  Y; Cb and Cr; alpha

   type State_Array is array (Natural range <>) of Unsigned_8;
   type State_Access is access State_Array;

   --  What is known of the Golomb-Rice codes of a context (section 3.8.2.4).
   type Rice_State is record
      Drift     : Integer := 0;
      Error_Sum : Integer := 4;
      Bias      : Integer := 0;
      Count     : Integer := 1;
   end record;

   type Rice_Array is array (Natural range <>) of Rice_State;
   type Rice_Access is access Rice_Array;

   type Slot_States is array (Slot) of State_Access;
   type Slot_Rice is array (Slot) of Rice_Access;

   --  A line of coded samples with its borders: two on the left, one on the right.
   type Line is array (Integer range <>) of Integer;
   type Line_Access is access Line;
   type Lines is array (Samples.Component, 0 .. 2) of Line_Access;

   --  Bytes being written.
   type Output is record
      Data : Buffers.Byte_Array_Access;
      Fill : Byte_Offset := 0;
   end record;

   --  A slice: where it is, its contexts and its bytes.
   type Slice is record
      X, Y, Width, Height : Natural := 0;
      Column, Row         : Natural := 0;
      States              : Slot_States;
      Rice                : Slot_Rice;
      Rows                : Lines;
      Bytes               : Output;
   end record;

   type Slice_Array is array (Natural range <>) of Slice;
   type Slice_Access is access Slice_Array;

   type Quantiser is array (Unsigned_8) of Integer;
   type Quantisers is array (0 .. 4) of Quantiser;

   type FFV1_Encoder is new Video_Encoder with record
      Account  : Memory_Budget.Account;
      Reserved : Byte_Count := 0;
      Shape    : Samples.Shape;
      Bits     : Positive := 8;
      Golomb   : Boolean := False;
      Tables   : Quantisers;
      Contexts : Positive := 1;
      Columns  : Positive := 1;
      Rows     : Positive := 1;
      Slices   : Slice_Access;
      Interval : Positive := 1;
      Number   : Natural_64 := 0;
   end record;

end Videolib.Internal.Encoders.FFV1;
