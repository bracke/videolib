with Ada.Containers.Indefinite_Vectors;

--  Ogg files (RFC 3533) taken apart into pages, and put together again.
package Videolib_Fixtures.Ogg is

   package Page_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, Byte_Array, Ada.Streams."=");

   --  The pages of a file, which must be whole.
   function Split (File : Byte_Array) return Page_Vectors.Vector;

   --  Put pages together.
   --  @param Pages The pages.
   --  @param Seal Whether each gets its right checksum again.
   function Join (Pages : Page_Vectors.Vector; Seal : Boolean := True) return Byte_Array;

   --  A damaged file with right checksums on every page that is whole, so that a reader takes the damage in.
   --  @param File The file, any bytes.
   --  @return The file with the checksums.
   function Resealed (File : Byte_Array) return Byte_Array;

   --  The number of the stream that a page belongs to.
   function Serial (Page : Byte_Array) return Interfaces.Unsigned_32;

   --  The page as one of another stream.
   function With_Serial (Page : Byte_Array; Number : Interfaces.Unsigned_32) return Byte_Array;

   --  The place in number that a page has in its stream.
   function Sequence (Page : Byte_Array) return Interfaces.Unsigned_32;

   --  Whether a page begins a stream.
   function Begins (Page : Byte_Array) return Boolean;

   --  One page that holds whole packets.
   --  @param Number The stream.
   --  @param Order The place in number of the page.
   --  @param Granule Its position.
   --  @param First, Last Whether it begins or ends the stream.
   --  @param Data A packet, shorter than 65025 bytes.
   function Page
     (Number, Order : Interfaces.Unsigned_32; Granule : Interfaces.Unsigned_64; First, Last : Boolean;
      Data : Byte_Array) return Byte_Array;

end Videolib_Fixtures.Ogg;
