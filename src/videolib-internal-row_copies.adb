with Ada.Unchecked_Conversion;

procedure Videolib.Internal.Row_Copies (Source : Sample_Array; Target : out Byte_Array) is
   pragma Assert (Sample_Array'Component_Size = 8, "8-bit samples are stored one per byte");
   subtype Source_Row is Sample_Array (Source'Range);
   subtype Target_Row is Byte_Array (Target'Range);
   function To_Bytes is new Ada.Unchecked_Conversion (Source_Row, Target_Row);
begin
   Target := To_Bytes (Source);
end Videolib.Internal.Row_Copies;
