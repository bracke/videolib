with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

--  @summary
--  What an RTSP server offers, in the words of SDP (RFC 8866; RFC 2326 appendix C).
package Videolib.Internal.Network.Descriptions is

   use Ada.Strings.Unbounded;

   type Media_Kind is (Pictures, Sound, Other);

   --  Payload formats: RFC 6184, 2250, 6416, 3640 and 3551.
   type Payload_Form is (Unknown, AVC, MPEG_Video, MPEG4_Video, MPEG_Sound, AAC_Units, AAC_LATM, Mu_Law, A_Law);

   --  One medium.
   --  @field Kind What it is.
   --  @field Form How its packets are filled.
   --  @field Number The payload type.
   --  @field Rate Ticks per second of its clock.
   --  @field Channels The channels of sound; 0 when not told.
   --  @field Parameters The format's parameters, as in the text.
   --  @field Control What names it in requests.
   type Medium is record
      Kind       : Media_Kind := Other;
      Form       : Payload_Form := Unknown;
      Number     : Natural := 0;
      Rate       : Natural := 0;
      Channels   : Natural := 0;
      Parameters : Unbounded_String;
      Control    : Unbounded_String;
   end record;
   package Medium_Vectors is new Ada.Containers.Vectors (Positive, Medium);

   --  @field Title The name of the session.
   --  @field Control What names everything in requests; empty for the address itself.
   --  @field Has_Length Whether it ends.
   --  @field Length Its length in nanoseconds.
   --  @field Media The media.
   type Description is record
      Title      : Unbounded_String;
      Control    : Unbounded_String;
      Has_Length : Boolean := False;
      Length     : Videolib.Tick := 0;
      Media      : Medium_Vectors.Vector;
   end record;

   --  Read a description; Status is Ok, Unknown_Format or Over_Limit.
   procedure Read (Text : String; Result : out Description; Status : out Videolib.Status_Code);

   --  The value of a parameter such as "config"; empty without it. Names are compared without regard to case.
   function Parameter (List, Name : String) return String;

   --  The bytes that hexadecimal digits write; none when they are not such digits.
   function From_Hexadecimal (Text : String) return Videolib.Byte_Array;

   --  The bytes that base 64 writes; none when it is not that.
   function From_Base_64 (Text : String) return Videolib.Byte_Array;

   function To_Base_64 (Text : String) return String;

   --  Read "npt=1.5-10", "npt=now-" or "npt=0-". Good is False for other clocks.
   procedure Get_Range
     (Text : String; First : out Videolib.Tick; Has_First : out Boolean; Last : out Videolib.Tick;
      Has_Last, Good : out Boolean);

end Videolib.Internal.Network.Descriptions;
