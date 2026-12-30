with AUnit.Test_Cases;
with Videolib.Testing.Test_AVI;
with Videolib.Testing.Test_FFV1;
with Videolib.Testing.Test_GIF;
with Videolib.Testing.Test_Interop;
with Videolib.Testing.Test_Audio;
with Videolib.Testing.Test_Unified_Audio;
with Videolib.Testing.Test_Matroska;
with Videolib.Testing.Test_MP4;
with Videolib.Testing.Test_Rendering;
with Videolib.Testing.Test_Filters;
with Videolib.Testing.Test_Seeking;
with Videolib.Testing.Test_Playback;
with Videolib.Testing.Test_Players;
with Videolib.Testing.Test_Streams;
with Videolib.Testing.Test_Ogg_Flash;
with Videolib.Testing.Test_MXF;
with Videolib.Testing.Test_Professional;
with Videolib.Testing.Test_Windows;
with Videolib.Testing.Test_Encoders;
with Videolib.Testing.Test_Lossy_Encoders;
with Videolib.Testing.Test_Writing;
with Videolib.Testing.Test_Styled;
with Videolib.Testing.Test_Subtitles;
with Videolib.Testing.Test_VP8;
with Videolib.Testing.Test_VP9;
with Videolib.Testing.Test_AVC;
with Videolib.Testing.Test_Cards;
with Videolib.Testing.Test_Coded;
with Videolib.Testing.Test_Parallel;
with Videolib.Testing.Test_Network_Files;
with Videolib.Testing.Test_Playlists;
with Videolib.Testing.Test_Manifests;
with Videolib.Testing.Test_Network_Streams;
with Videolib.Testing.Test_Live_Streams;
with Videolib.Testing.Test_RTSP;
with Videolib.Testing.Test_Feeds;
with Videolib.Testing.Test_Core;
with Videolib.Testing.Test_Recognition;
with Videolib.Testing.Test_Robustness;
with Videolib.Testing.Test_Foundation;
with Videolib.Testing.Test_Y4M;

package body Videolib.Testing.Suite is

   procedure Add (Suite : AUnit.Test_Suites.Access_Test_Suite; Item : AUnit.Test_Cases.Test_Case_Access) is
   begin
      Suite.Add_Test (Item);
   end Add;

   function All_Tests return AUnit.Test_Suites.Access_Test_Suite is
      Result : constant AUnit.Test_Suites.Access_Test_Suite := AUnit.Test_Suites.New_Suite;
   begin
      Add (Result, new Videolib.Testing.Test_Foundation.Test);
      Add (Result, new Videolib.Testing.Test_Core.Test);
      Add (Result, new Videolib.Testing.Test_Recognition.Test);
      Add (Result, new Videolib.Testing.Test_Robustness.Test);
      Add (Result, new Videolib.Testing.Test_Y4M.Test);
      Add (Result, new Videolib.Testing.Test_AVI.Test);
      Add (Result, new Videolib.Testing.Test_GIF.Test);
      Add (Result, new Videolib.Testing.Test_Matroska.Test);
      Add (Result, new Videolib.Testing.Test_MP4.Test);
      Add (Result, new Videolib.Testing.Test_Rendering.Test);
      Add (Result, new Videolib.Testing.Test_Seeking.Test);
      Add (Result, new Videolib.Testing.Test_Filters.Test);
      Add (Result, new Videolib.Testing.Test_Playback.Test);
      Add (Result, new Videolib.Testing.Test_Players.Test);
      Add (Result, new Videolib.Testing.Test_Subtitles.Test);
      Add (Result, new Videolib.Testing.Test_Ogg_Flash.Test);
      Add (Result, new Videolib.Testing.Test_Windows.Test);
      Add (Result, new Videolib.Testing.Test_MXF.Test);
      Add (Result, new Videolib.Testing.Test_Professional.Test);
      Add (Result, new Videolib.Testing.Test_Styled.Test);
      Add (Result, new Videolib.Testing.Test_FFV1.Test);
      Add (Result, new Videolib.Testing.Test_VP8.Test);
      Add (Result, new Videolib.Testing.Test_VP9.Test);
      Add (Result, new Videolib.Testing.Test_AVC.Test);
      Add (Result, new Videolib.Testing.Test_Cards.Test);
      Add (Result, new Videolib.Testing.Test_Coded.Test);
      Add (Result, new Videolib.Testing.Test_Streams.Test);
      Add (Result, new Videolib.Testing.Test_Interop.Test);
      Add (Result, new Videolib.Testing.Test_Audio.Test);
      Add (Result, new Videolib.Testing.Test_Unified_Audio.Test);
      Add (Result, new Videolib.Testing.Test_Parallel.Test);
      Add (Result, new Videolib.Testing.Test_Network_Files.Test_Case);
      Add (Result, new Videolib.Testing.Test_Playlists.Test_Case);
      Add (Result, new Videolib.Testing.Test_Manifests.Test_Case);
      Add (Result, new Videolib.Testing.Test_Network_Streams.Test_Case);
      Add (Result, new Videolib.Testing.Test_Live_Streams.Test_Case);
      Add (Result, new Videolib.Testing.Test_RTSP.Test_Case);
      Add (Result, new Videolib.Testing.Test_Feeds.Test_Case);
      Add (Result, new Videolib.Testing.Test_Writing.Test_Case);
      Add (Result, new Videolib.Testing.Test_Encoders.Test_Case);
      Add (Result, new Videolib.Testing.Test_Lossy_Encoders.Test_Case);
      return Result;
   end All_Tests;

end Videolib.Testing.Suite;
