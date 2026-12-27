--  Test access to a reader that also opens media without a playable video track, so that demultiplexers can be
--  checked with tracks the library does not decode. Not part of the library.
package Videolib.Readers.Testing is

   --  Let the next Open of a reader accept media without a playable video track; it stays so for the reader.
   --  @param Item The reader; Closed.
   procedure Accept_Any_Tracks (Item : in out Reader);

end Videolib.Readers.Testing;
