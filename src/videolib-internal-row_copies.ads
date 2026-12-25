--  @summary
--  Copying a row of 8-bit samples into frame bytes as one block.
--  @description
--  Codecs keep 8-bit planes as arrays of their own 8-bit modular type; frames store Stream_Element bytes. Both
--  are 8 bits wide and every bit pattern is a valid value of either, so a row is copied by reinterpreting the
--  source row as bytes (one block move) rather than element by element. Lengths and component sizes are
--  checked.
generic
   type Index is range <>;
   type Element is mod <>;
   type Sample_Array is array (Index range <>) of Element;
procedure Videolib.Internal.Row_Copies (Source : Sample_Array; Target : out Byte_Array)
with Pre => Source'Length = Target'Length and then Element'Modulus = 256;
