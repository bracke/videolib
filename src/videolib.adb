with Ada.Characters.Handling;

package body Videolib is

   function Lower (Image : String) return String renames Ada.Characters.Handling.To_Lower;

   function Status_Image (Status : Status_Code) return String is (Lower (Status_Code'Image (Status)));

   function Codec_Image (Codec : Codec_Id) return String is (Lower (Codec_Id'Image (Codec)));

   function Container_Image (Kind : Container_Kind) return String is (Lower (Container_Kind'Image (Kind)));

end Videolib;
