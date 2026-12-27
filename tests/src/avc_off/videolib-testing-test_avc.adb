with Ada.Streams.Stream_IO;
with Videolib.Capabilities;
with Videolib.Decoders;
with Videolib.Formats;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Tracks;
with Videolib.Testing.Support;
with Videolib_Fixtures.Interop;

--  A build without the AVC decoder: the format is recognised, never decoded and never claimed.
--  The tests of the decoder are in the body for builds that have it (tests/src/avc).
package body Videolib.Testing.Test_AVC is

   use Videolib.Testing.Support;
   use type Videolib.Capabilities.Support_Level;
   use type Videolib_Fixtures.Interop.Codec;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M13 AVC left out of the build"));

   type Container_List is array (Positive range <>) of Container_Kind;

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;

   function Load (Name : String) return Byte_Array is
      File : Ada.Streams.Stream_IO.File_Type;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, "fixtures/interop/" & Name);
      declare
         Result : Byte_Array (1 .. Byte_Offset (Ada.Streams.Stream_IO.Size (File)));
         Last   : Byte_Offset;
      begin
         Ada.Streams.Stream_IO.Read (File, Result, Last);
         Ada.Streams.Stream_IO.Close (File);
         return Result (1 .. Last);
      end;
   end Load;

   procedure Left_Out (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Files : Natural := 0;
   begin
      for Item of Videolib_Fixtures.Interop.Cases loop
         if Item.Kind = Videolib_Fixtures.Interop.AVC_Codec then
            Files := Files + 1;
            declare
               Data : constant Byte_Array := Load (Item.Name.all);
               R    : Videolib.Readers.Reader;
               P    : Videolib.Playback.Session;
               Info : Videolib.Metadata.Media_Info;
               S    : Status_Code;
            begin
               Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options, Defaults, S);
               Check_Status (S, Unsupported_Codec, Item.Name.all & ": reader");
               Videolib.Playback.Open_Memory (P, Data, S);
               Check_Status (S, Unsupported_Codec, Item.Name.all & ": playback");
               Videolib.Formats.Probe_Memory (Data, Info, S);
               Check_Status (S, Unsupported_Codec, Item.Name.all & ": probe");
            end;
         end if;
      end loop;
      Check (Files = 4, "AVC samples");
      for Kind of Container_List'[AVI, Matroska, MP4, QuickTime] loop
         Check (not Videolib.Capabilities.Is_Supported (Kind, AVC)
                and then Videolib.Capabilities.Binding_Support (Kind, AVC) = Videolib.Capabilities.Optional
                and then Videolib.Capabilities.Verified_Profile (Kind, AVC) = "",
                Kind'Image & ": AVC is an option that this build leaves out");
      end loop;
      declare
         D     : Videolib.Decoders.Decoder;
         Track : Videolib.Tracks.Track_Info;
         S     : Status_Code;
      begin
         Track.Kind := Videolib.Tracks.Video_Track;
         Track.Codec := AVC;
         Track.Support := Ok;
         Videolib.Decoders.Configure (D, Track, MP4, Defaults, S);
         Check_Status (S, Unsupported_Codec, "decoder");
      end;
   end Left_Out;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Left_Out'Access, "M13-01 a build without the AVC decoder refuses AVC and says so");
   end Register_Tests;

end Videolib.Testing.Test_AVC;
