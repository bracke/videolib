with Videolib;
with Videolib.Encoders;
with Videolib.Frames;

--  Pictures for the encoders and what they make of them. The digests are those of streams of which FFmpeg 6.1.1 was
--  seen to decode what it should: the source where nothing may be lost, else what videolib decodes
--  (tools/bin/confirm_encoders, docs/TESTING.md).
package Videolib_Fixtures.Encoded is

   type Text is access constant String;

   Scene_Width  : constant := 320;
   Scene_Height : constant := 240;
   Scene_Frames : constant := 12;

   --  A Y4M file at 25 pictures per second, 4:2:0: a shaded background with fine grain, on which a striped disc moves.
   function Scene return Byte_Array;

   --  The files of Videolib_Fixtures.FFV1 whose pictures are encoded: one of every sample layout.
   type Case_Numbers is array (Positive range <>) of Positive;
   function Layout_Cases return Case_Numbers;

   --  What is done with each of them.
   type Way is (Rice, Ranges, Large, Raw);
   function Settings_Of (Item : Way) return Videolib.Encoders.Encoder_Settings;

   --  What is done with the scene.
   type Scene_Case is record
      Name      : Text;
      Settings  : Videolib.Encoders.Encoder_Settings;
      Container : Videolib.Container_Kind;
      Digest    : Text;
   end record;
   type Scene_Case_Array is array (Positive range <>) of Scene_Case;
   function Scene_Cases return Scene_Case_Array;

   --  What the lossy encoders do with the scene. They calculate with floating point, in which processors and libraries
   --  differ, so there are no digests; the names begin with that of the codec.
   function Lossy_Cases return Scene_Case_Array;

   --  The digest of a layout's streams, in the order of Way.
   function Layout_Digest (Number : Positive) return String;

   --  Decode Source, a file, and encode its pictures.
   --  @param Target The file to write; "" for none. A container that cannot hold the stream is no error: Stored tells.
   --  @param Digest The MD5 of the setup and the packets, each with its length.
   procedure Encode
     (Source    : Byte_Array;
      Settings  : Videolib.Encoders.Encoder_Settings;
      Container : Videolib.Container_Kind;
      Target    : String;
      Digest    : out String;
      Pictures  : out Natural;
      Stored    : out Boolean;
      Status    : out Videolib.Status_Code;
      Workers   : Positive := 4)
     with Pre => Digest'Length = 32;

   --  Several digests as one.
   function Together (Digests : String) return String;

   --  A Y4M file at 25 pictures per second in 4:2:0 of any size: shapes that move, grain that changes, and another
   --  picture altogether from the one with the number Cut.
   function Moving (Width, Height, Frames : Positive; Cut : Natural := 0) return Byte_Array;

   --  Decode the pictures of a file held in memory, one after the other.
   procedure Decode
     (Source : Byte_Array;
      Each   : not null access procedure (Picture : Videolib.Frames.Frame);
      Status : out Videolib.Status_Code);

   function Contents (Path : String) return Byte_Array;

end Videolib_Fixtures.Encoded;
