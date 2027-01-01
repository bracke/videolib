with Ada.Streams.Stream_IO;
with Videolib.Capabilities;
with Videolib.Decoders;
with Videolib.Encoders;
with Videolib.Formats;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Tracks;
with Videolib.Testing.Support;
with Videolib_Fixtures.Coded;
with Videolib_Fixtures.Interop;

--  A build without the formats that patents may cover: they are recognised, never decoded and never claimed.
--  The tests of the decoders are in the bodies for builds that have them (tests/src/patented).
package body Videolib.Testing.Test_AVC is

   use Videolib.Testing.Support;
   use type Videolib.Capabilities.Support_Level;
   use type Videolib_Fixtures.Interop.Codec;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M40 formats left out of the build"));

   type Container_List is array (Positive range <>) of Container_Kind;
   type Codec_List is array (Positive range <>) of Codec_Id;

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
               Videolib.Readers.Close (R);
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

   --  Every codec that is left out is refused by the decoder and the encoder and never claimed.
   procedure Every_Codec (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Capabilities;
   begin
      Check (not Patented_Formats, "the build without the patented formats");
      for Codec in Codec_Id loop
         Check (Is_Patented_Format (Codec)
                = (Codec in AVC | VP9 | VC1 | ProRes | VC3 | AAC | Opus | TrueHD | AMR_WB | WMA_Pro | WMA_Lossless
                     | WMA_Voice), Codec'Image & " is one of them or not");
         if Is_Patented_Format (Codec) then
            for Kind in Container_Kind loop
               Check (Binding_Support (Kind, Codec) in Optional | Planned | Unsupported
                      and then Verified_Profile (Kind, Codec) = "", Codec'Image & " is not claimed in " & Kind'Image);
            end loop;
            Check (not Videolib.Encoders.Can_Encode (Codec), Codec'Image & " is not encoded");
         end if;
      end loop;
      Check (Container_Support (RCV) = Optional, "files that hold only VC-1");
      for Codec of Codec_List'[AVC, VP9, VC1, ProRes, VC3] loop
         declare
            D     : Videolib.Decoders.Decoder;
            Track : Videolib.Tracks.Track_Info;
            S     : Status_Code;
         begin
            Track.Kind := Videolib.Tracks.Video_Track;
            Track.Codec := Codec;
            Track.Support := Ok;
            Videolib.Decoders.Configure (D, Track, Matroska, Defaults, S);
            Check_Status (S, Unsupported_Codec, Codec'Image & " decoder");
         end;
      end loop;
   end Every_Codec;

   --  Pictures that are left out keep a file from opening; sound that is left out does not.
   procedure Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Seen : array (Codec_Id) of Natural := [others => 0];
   begin
      for Item of Videolib_Fixtures.Coded.Cases loop
         declare
            Data : constant Byte_Array := Load ("../coded/" & Item.Name.all);
            R    : Videolib.Readers.Reader;
            Info : Videolib.Metadata.Media_Info;
            S    : Status_Code;
         begin
            Videolib.Readers.Open_Memory
              (R, Data, (Videolib.Readers.Default_Options with delta Require_Video => False), Defaults, S);
            Check_Status (S, Ok, Item.Name.all & ": its tracks can be read");
            Info := Videolib.Readers.Inspect (R);
            if not Info.Tracks.Is_Empty
              and then Videolib.Capabilities.Is_Patented_Format (Info.Tracks.First_Element.Codec)
            then
               Seen (Info.Tracks.First_Element.Codec) := @ + 1;
               Videolib.Formats.Probe_Memory (Data, Info, S);
               Check_Status (S, Unsupported_Codec, Item.Name.all & ": probe");
               Videolib.Readers.Close (R);
               Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options, Defaults, S);
               Check_Status (S, Unsupported_Codec, Item.Name.all & ": reader");
            end if;
         end;
      end loop;
      for Codec of Codec_List'[AVC, VP9, ProRes, VC3] loop
         Check (Seen (Codec) > 0, "files of " & Codec'Image);
      end loop;
   end Files;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Left_Out'Access, "M13-01 M40-01 a build without H.264 refuses it and says so");
      Register_Routine (T, Every_Codec'Access, "M40-01 M40-02 the formats left out are refused and not advertised");
      Register_Routine (T, Files'Access, "M40-01 files with pictures that are left out are refused");
   end Register_Tests;

end Videolib.Testing.Test_AVC;
