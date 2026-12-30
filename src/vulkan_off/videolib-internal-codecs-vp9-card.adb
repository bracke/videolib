--  For builds without VIDEOLIB_VULKAN: Codec.Card is always null, so that nothing but Open is ever of use.
package body Videolib.Internal.Codecs.VP9.Card is

   procedure Open
     (Codec : in out VP9_Decoder; Room : out Boolean; Reason : out Ada.Strings.Unbounded.Unbounded_String) is
   begin
      Codec.Card := null;
      Room := True;
      Reason := Ada.Strings.Unbounded.To_Unbounded_String ("this build does not use graphics cards");
   end Open;

   procedure Close (Codec : in out VP9_Decoder) is null;
   function Fits (Codec : VP9_Decoder) return Boolean is (False);
   procedure Decode_Picture (Codec : in out VP9_Decoder; Data : Byte_Array; Header_Bytes : Positive) is null;

   procedure Fetch
     (Codec : in out VP9_Decoder; Index : Buffer_Index; Samples : out System.Address; Status : out Status_Code)
   is
      pragma Unreferenced (Codec, Index);
   begin
      Samples := System.Null_Address;
      Status := Io_Error;
   end Fetch;

   procedure Hand_Out
     (Codec   : in out VP9_Decoder;
      Index   : Buffer_Index;
      Samples : System.Address;
      Output  : Videolib.Pixel_Formats.Frame_Layout;
      Storage : Buffers.Shared_Buffer) is null;

end Videolib.Internal.Codecs.VP9.Card;
