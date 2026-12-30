with Ada.Strings.Unbounded;
with System;
with Videolib.Internal.Buffers;
with Videolib.Pixel_Formats;

--  VP9 on the graphics card. The decoder reads the uncompressed header and keeps the reference slots as ever; the
--  card gets the whole frame with what that header says, and does the rest, the probabilities included.
private package Videolib.Internal.Codecs.VP9.Card is

   --  Take the video that begins with the key frame of Codec.Header to the card. Codec.Card stays null when that does
   --  not work, and Reason says why; Room is False when the memory limit is why.
   procedure Open
     (Codec : in out VP9_Decoder; Room : out Boolean; Reason : out Ada.Strings.Unbounded.Unbounded_String);

   --  Leave the card; Codec.Card becomes null.
   procedure Close (Codec : in out VP9_Decoder);

   --  Whether a key frame with Codec.Header can go on in the session there is.
   function Fits (Codec : VP9_Decoder) return Boolean;

   --  Decode a frame into Codec.Current; its header has Header_Bytes bytes before the compressed header. A failure,
   --  which a frame larger than the session also is, sets Codec.Card_Broken, and nothing more happens until the card
   --  is left.
   procedure Decode_Picture (Codec : in out VP9_Decoder; Data : Byte_Array; Header_Bytes : Positive);

   --  Wait for the samples of a picture. Malformed says that the card could not decode it, and Io_Error that the card
   --  is broken.
   procedure Fetch
     (Codec : in out VP9_Decoder; Index : Buffer_Index; Samples : out System.Address; Status : out Status_Code);

   --  Make the visible part of these samples the content of a frame: they stay on the card until somebody reads them,
   --  or are copied when there is no memory for that.
   procedure Hand_Out
     (Codec   : in out VP9_Decoder;
      Index   : Buffer_Index;
      Samples : System.Address;
      Output  : Videolib.Pixel_Formats.Frame_Layout;
      Storage : Buffers.Shared_Buffer);

end Videolib.Internal.Codecs.VP9.Card;
