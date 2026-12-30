with Ada.Containers.Vectors;

package Videolib.Internal.Network.File_Indexes is

   --  @summary
   --  The indexes by which DASH divides one file into segments.
   --  @description
   --  An MP4 file has segment index boxes (ISO/IEC 14496-12, sidx), a WebM file the Cues element. Both are read from
   --  bytes in memory that begin at a known place in the file.


   --  A piece of the file.
   --  @field First Its first byte.
   --  @field Count Its length; 0 for up to the end of the file.
   --  @field Time Its start in units of the index's scale.
   --  @field Length Its duration in those units; 0 when it is not known, as for the last one of WebM.
   --  @field Nested Whether it is another index and not media.
   type Piece is record
      First  : Videolib.Byte_Count := 0;
      Count  : Videolib.Byte_Count := 0;
      Time   : Videolib.Natural_64 := 0;
      Length : Videolib.Natural_64 := 0;
      Nested : Boolean := False;
   end record;

   --  Pieces in order.
   package Piece_Vectors is new Ada.Containers.Vectors (Positive, Piece);

   --  The most pieces of one index.
   Max_Pieces : constant := 100_000;

   --  Read the first segment index box in some bytes, passing over other boxes.
   --  @param Data The bytes, beginning with a box.
   --  @param Origin The place of the first byte in the file.
   --  @param Scale Units per second.
   --  @param Pieces The pieces.
   --  @param Start The place of the box in the file.
   --  @param Need When Status is Need_Input, how many bytes from Origin on are needed.
   --  @param Status Ok; Need_Input; Unknown_Format when media comes before any index, or these are no boxes;
   --  Malformed; or Over_Limit.
   procedure Read_Boxes
     (Data   : Videolib.Byte_Array;
      Origin : Videolib.Byte_Count;
      Scale  : out Videolib.Natural_64;
      Pieces : out Piece_Vectors.Vector;
      Start  : out Videolib.Byte_Count;
      Need   : out Videolib.Byte_Count;
      Status : out Videolib.Status_Code);

   --  Read the Cues element of a WebM file.
   --  @param Head The file's first bytes, at least up to the end of the Info element; else the scale is taken as
   --  milliseconds.
   --  @param Cues The bytes of the element.
   --  @param Scale Units per second.
   --  @param Pieces The pieces; the last goes to the end of the file.
   --  @param Status Ok, Unknown_Format, Malformed or Over_Limit.
   procedure Read_Cues
     (Head   : Videolib.Byte_Array;
      Cues   : Videolib.Byte_Array;
      Scale  : out Videolib.Natural_64;
      Pieces : out Piece_Vectors.Vector;
      Status : out Videolib.Status_Code);

   --  Prepare the beginning of a WebM file with some clusters behind it to be read alone: its size becomes unknown, and
   --  the list of places, which lie elsewhere now, is blanked. Other data is left as it is.
   --  @param Data The beginning of the file, up to the last cluster wanted.
   procedure Set_Free (Data : in out Videolib.Byte_Array);

end Videolib.Internal.Network.File_Indexes;
