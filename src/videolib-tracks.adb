with Ada.Characters.Handling;

package body Videolib.Tracks is

   function Kind_Image (Kind : Track_Kind) return String is
     (Ada.Characters.Handling.To_Lower (Track_Kind'Image (Kind)));

end Videolib.Tracks;
