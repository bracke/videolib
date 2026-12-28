--  @summary
--  AAC in LATM multiplex elements, the form that DVB broadcasts use.
--  @description
--  ISO/IEC 14496-3 section 1.7 (AudioMuxElement with muxConfigPresent 1): the configuration that comes with the sound,
--  and the payloads, which start at any bit. One program with one layer; the object types that the AAC decoder knows.
--  The syntax was learnt from FFmpeg's decoder, since the standard is not freely available; no code was copied.
package Videolib.Internal.LATM is

   --  Bytes before an AudioMuxElement in the LOAS stream: 11 bits of sync word and 13 bits of length.
   Header_Bytes : constant := 3;

   --  The length of the element whose LOAS header starts Data.
   --  @param Data At least Header_Bytes bytes.
   --  @return The bytes that follow the header; 0 when no header starts here.
   function Element_Bytes (Data : Byte_Array) return Natural;

   Max_Setup : constant := 64;

   --  The StreamMuxConfig in force.
   --  @field Known Whether one was read.
   --  @field Frames Payloads in each element.
   --  @field Setup The AudioSpecificConfig, from its first byte on.
   --  @field Setup_Bits Its length in bits.
   --  @field Rate Samples per second.
   --  @field Samples Samples of each channel in a payload.
   --  @field Channels The channels; 0 when the configuration lists them itself.
   type Mux_Config is record
      Known      : Boolean := False;
      Frames     : Positive range 1 .. 64 := 1;
      Setup      : Byte_Array (1 .. Max_Setup) := [others => 0];
      Setup_Bits : Natural := 0;
      Rate       : Natural := 0;
      Samples    : Positive := 1_024;
      Channels   : Natural := 0;
   end record;

   --  A payload within an element.
   --  @field First_Bit Its first bit, counted from 0 at the start of the element.
   --  @field Bytes Its length.
   type Payload is record
      First_Bit : Natural := 0;
      Bytes     : Natural := 0;
   end record;
   type Payload_List is array (Positive range 1 .. 64) of Payload;

   --  What reading an element found.
   --  @enum Good Its payloads.
   --  @enum No_Config It refers to a configuration that did not come yet.
   --  @enum Damaged It contradicts itself.
   --  @enum Unsupported It uses several programs or layers, or another codec than AAC.
   type Outcome is (Good, No_Config, Damaged, Unsupported);

   --  Read an AudioMuxElement.
   --  @param Data The element without its LOAS header.
   --  @param Config The configuration in force; replaced when the element brings one.
   --  @param List The payloads.
   --  @param Count How many there are.
   --  @param Result What was found.
   procedure Read_Element
     (Data   : aliased Byte_Array;
      Config : in out Mux_Config;
      List   : out Payload_List;
      Count  : out Natural;
      Result : out Outcome);

   --  Copy a payload to whole bytes.
   --  @param Data The element.
   --  @param From The payload, which lies within Data.
   --  @param Into As many bytes as the payload has.
   procedure Copy (Data : Byte_Array; From : Payload; Into : out Byte_Array);

end Videolib.Internal.LATM;
