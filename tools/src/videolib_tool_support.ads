with Interfaces;
with Videolib;
with Videolib.Layers;
with Videolib.Limits;
with Videolib_Fixtures;

--  Helpers shared by the videolib tools.
package Videolib_Tool_Support is

   --  The repository root (the directory holding videolib.gpr), found from the current directory upward,
   --  or "" when there is none.
   function Root return String;

   --  Sixteen lowercase hexadecimal digits.
   function Hex (Value : Interfaces.Unsigned_64) return String;

   --  A decimal image without the leading blank.
   function Image (Value : Long_Long_Integer) return String;

   procedure Write_Bytes (Path : String; Data : Videolib_Fixtures.Byte_Array);

   --  The manifest row of catalogue fixture Index, as tests/fixtures/MANIFEST.md lists it.
   function Manifest_Row (Index : Positive) return String;

   --  Open Data, decode every packet of the default video track and drain. Frames is the number of frames
   --  received; Status the first status that ended the run (End_Of_Stream when all went well). With Exercise,
   --  every frame is also rendered to RGBA, and at the end the reader seeks back to the start and reads one
   --  packet (the full open-demux-decode-seek-render path); their statuses do not change Status.
   --  Layers chooses the views of a stream that has several.
   procedure Decode_All
     (Data     : Videolib_Fixtures.Byte_Array;
      Bounds   : Videolib.Limits.Limit_Set;
      Frames   : out Natural;
      Status   : out Videolib.Status_Code;
      Exercise : Boolean := False;
      Workers  : Positive := 1;
      Layers   : Videolib.Layers.Layer_Choice := (others => <>));

   --  The path of the fixture manifest below Root.
   function Manifest_Path return String;

end Videolib_Tool_Support;
