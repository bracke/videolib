with Ada.Strings.Unbounded;
with System;
with Videolib.Pixel_Formats;

--  H.264 on the graphics card. The decoder reads parameter sets and slice headers, marks references and orders the
--  output as ever; the card gets the slices of a picture with what the decoder knows about it, and its samples come
--  back when the picture is output.
private package Videolib.Internal.Codecs.AVC.Card is

   --  Take a sequence to the card. Codec.Card stays null when that does not work, and Reason says why; Room is False
   --  when the memory limit is why.
   procedure Open
     (Codec  : in out AVC_Decoder;
      Next   : Sequence_Parameters;
      Room   : out Boolean;
      Reason : out Ada.Strings.Unbounded.Unbounded_String);

   --  Leave the card; Codec.Card becomes null.
   procedure Close (Codec : in out AVC_Decoder);

   --  Whether the card stopped working.
   function Is_Lost (Codec : AVC_Decoder) return Boolean;

   --  A parameter set changed: tell the card before the next picture. Does nothing without a card.
   procedure Forget_Parameters (Codec : in out AVC_Decoder);

   --  Begin the picture or field Codec.Current, take a slice of it, with the byte of its NAL unit header, and decode
   --  it. A failure sets Codec.Card_Broken, and nothing more happens until the card is left.
   procedure Begin_Picture (Codec : in out AVC_Decoder);
   procedure Add_Slice (Codec : in out AVC_Decoder; Header : Slice_Header; Unit : Byte_Array);
   procedure Finish_Picture (Codec : in out AVC_Decoder);

   --  Wait for the samples of a picture. Malformed says that the card could not decode it, and Io_Error that the card
   --  is broken.
   procedure Fetch
     (Codec : in out AVC_Decoder; Index : Picture_Index; Samples : out System.Address; Status : out Status_Code);

   --  Make the visible part of these samples the content of a frame: they stay on the card until somebody reads them,
   --  or are copied when there is no memory for that.
   procedure Hand_Out
     (Codec   : in out AVC_Decoder;
      Index   : Picture_Index;
      Samples : System.Address;
      Output  : Videolib.Pixel_Formats.Frame_Layout;
      Storage : Buffers.Shared_Buffer);

end Videolib.Internal.Codecs.AVC.Card;
