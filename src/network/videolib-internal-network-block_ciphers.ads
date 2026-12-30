with Interfaces;
with Videolib.Internal.Network.Playlists;

--  @summary
--  Decryption of whole segments: AES with keys of 128 bits, chained blocks (FIPS 197, NIST SP 800-38A).
--  @description
--  Table lookups make it fast enough for streams of any quality. The time taken may depend on the key, which is
--  acceptable here only because the key of such a stream is sent to everyone who may play it. Nothing else may use it.
package Videolib.Internal.Network.Block_Ciphers is

   type Key_Schedule is private;

   procedure Prepare (Schedule : out Key_Schedule; Key : Playlists.Vector_16);

   --  Decrypt Data in place. Its length has to be a multiple of 16. Vector is the block before the first, and
   --  becomes the last encrypted one.
   procedure Decrypt
     (Schedule : Key_Schedule; Vector : in out Playlists.Vector_16; Data : in out Videolib.Byte_Array)
     with Pre => Data'Length mod 16 = 0;

private

   type Key_Schedule is array (0 .. 43) of Interfaces.Unsigned_32;

end Videolib.Internal.Network.Block_Ciphers;
