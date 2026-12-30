--  For builds without VIDEOLIB_VULKAN: Codec.Card is always null, so that nothing but Open is ever of use.
package body Videolib.Internal.Codecs.AVC.Card is

   procedure Open
     (Codec  : in out AVC_Decoder;
      Next   : Sequence_Parameters;
      Room   : out Boolean;
      Reason : out Ada.Strings.Unbounded.Unbounded_String)
   is
      pragma Unreferenced (Next);
   begin
      Codec.Card := null;
      Room := True;
      Reason := Ada.Strings.Unbounded.To_Unbounded_String ("this build does not use graphics cards");
   end Open;

   procedure Close (Codec : in out AVC_Decoder) is null;
   function Is_Lost (Codec : AVC_Decoder) return Boolean is (False);
   procedure Forget_Parameters (Codec : in out AVC_Decoder) is null;
   procedure Begin_Picture (Codec : in out AVC_Decoder) is null;
   procedure Add_Slice (Codec : in out AVC_Decoder; Header : Slice_Header; Unit : Byte_Array) is null;
   procedure Finish_Picture (Codec : in out AVC_Decoder) is null;

   procedure Fetch
     (Codec : in out AVC_Decoder; Index : Picture_Index; Samples : out System.Address; Status : out Status_Code)
   is
      pragma Unreferenced (Codec, Index);
   begin
      Samples := System.Null_Address;
      Status := Io_Error;
   end Fetch;

   procedure Hand_Out
     (Codec   : in out AVC_Decoder;
      Index   : Picture_Index;
      Samples : System.Address;
      Output  : Videolib.Pixel_Formats.Frame_Layout;
      Storage : Buffers.Shared_Buffer) is null;

end Videolib.Internal.Codecs.AVC.Card;
