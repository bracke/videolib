with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with Interfaces;

--  @summary
--  The text of RTSP requests and answers (RFC 2326).
package Videolib.Internal.Network.RTSP_Messages is

   use Ada.Strings.Unbounded;

   type Header is record
      Name  : Unbounded_String;   --  in lower case
      Value : Unbounded_String;
   end record;
   package Header_Vectors is new Ada.Containers.Vectors (Positive, Header);

   --  A message.
   --  @field Good Whether it could be read.
   --  @field Code The status of an answer; 0 for a request.
   --  @field Method What a request asks for.
   --  @field Headers The headers.
   --  @field Body_Bytes The length of the body that follows.
   type Message is record
      Good       : Boolean := False;
      Code       : Natural := 0;
      Method     : Unbounded_String;
      Headers    : Header_Vectors.Vector;
      Body_Bytes : Natural := 0;
   end record;

   --  Read everything before the empty line.
   function Read (Text : String) return Message;

   --  The value of a header, in lower case here; empty without it. Which counts those of the same name.
   function Value (Item : Message; Name : String; Which : Positive := 1) return String;

   --  A field such as "client_port=5000-5001" of a list with semicolons, without its name; Found tells whether it is
   --  there, for fields without a value.
   procedure Get_Field (List, Name : String; Value : out Unbounded_String; Found : out Boolean);

   --  Two numbers with a dash between them; the second is one more when only one is there. Good is False for others.
   procedure Get_Pair (Text : String; First, Second : out Natural; Good : out Boolean);

   --  What RTP-Info tells of a stream.
   type Start_Point is record
      Has_Sequence : Boolean := False;
      Sequence     : Interfaces.Unsigned_16 := 0;
      Has_Stamp    : Boolean := False;
      Stamp        : Interfaces.Unsigned_32 := 0;
   end record;

   --  Find a stream in RTP-Info: by the end of its address, or else by its place among Total.
   function Find_Start (Text, Control : String; Place, Total : Positive) return Start_Point;

   --  Seconds as RTSP writes them, from nanoseconds.
   function Seconds_Image (Value : Videolib.Tick) return String;

end Videolib.Internal.Network.RTSP_Messages;
