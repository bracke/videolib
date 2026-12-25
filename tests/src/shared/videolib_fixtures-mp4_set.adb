with Videolib_Fixtures.JPEG;
with Videolib_Fixtures.VP8;

package body Videolib_Fixtures.MP4_Set is

   use MP4;

   function To_Builder (Data : Byte_Array) return Builder is
      B : Builder;
   begin
      Bytes (B, Data);
      return B;
   end To_Builder;

   function MOV_Raw_RGB return Fixture is
      T : Track_Spec;
      M : Movie_Spec;
   begin
      T.Sample_Entry := Visual_Entry ("raw ", 5, 3, 24);
      T.Timescale := 600;
      T.Chunks.Append (2);
      for I in 0 .. 3 loop
         T.Samples.Append (MP4.Sample'(Data => RGB_Frame (5, 3, I), Duration => 20, Composition => 0, Sync => True));
      end loop;
      M.Brand := "qt  ";
      M.Moov_First := False;
      M.Tracks.Append (T);
      return Build (M);
   end MOV_Raw_RGB;

   function MP4_MJPEG_Audio return Fixture is
      V    : Track_Spec;
      A    : Track_Spec;
      M    : Movie_Spec;
      Pasp : Builder;
      Offsets : constant array (0 .. 4) of Integer := [0, 2, -1, 1, 0];
   begin
      U32_BE (Pasp, 16);
      U32_BE (Pasp, 9);
      V.Sample_Entry := Visual_Entry ("jpeg", 32, 16, Children => Box ("pasp", Pasp));
      V.Timescale := 25;
      V.Composition := True;
      V.Ctts_Version := 1;
      V.Wide_Offsets := True;
      V.Matrix := (0, 1, -1, 0);
      V.Chunks.Append (2);
      V.Edits.Append (Edit'(Duration => 40, Media_Time => -1, Rate => 16#1_0000#));
      V.Edits.Append (Edit'(Duration => 200, Media_Time => 0, Rate => 16#1_0000#));
      for I in 0 .. 4 loop
         V.Samples.Append (MP4.Sample'(Data => To_Builder (JPEG.Picture (32, 16, I)), Duration => 1,
                            Composition => Offsets (I) + 1, Sync => I mod 3 = 0));
      end loop;
      A.Handler := "soun";
      A.Sample_Entry := Sound_Entry ("sowt", 1, 16, 8_000);
      A.Timescale := 8_000;
      A.Number := 2;
      A.Sizes := Compact_8;
      A.Language := "dan";
      A.Chunks.Append (3);
      for I in 0 .. 8 loop
         declare
            B : Builder;
         begin
            for K in 0 .. 9 + I mod 4 loop
               U8 (B, (I * 17 + K * 5) mod 256);
            end loop;
            A.Samples.Append (MP4.Sample'(Data => B, Duration => 160, Composition => 0, Sync => True));
         end;
      end loop;
      M.Brand := "isom";
      M.Tracks.Append (V);
      M.Tracks.Append (A);
      return Build (M);
   end MP4_MJPEG_Audio;

   function MP4_VP8_Plain return Fixture is
      T : Track_Spec;
      M : Movie_Spec;
   begin
      T.Sample_Entry := Visual_Entry ("vp08", 48, 32, Children => VP_Configuration (0, 2, 2, 2, False));
      T.Timescale := 1000;
      T.Chunks.Append (4);
      for I in VP8.Packet_Index loop
         T.Samples.Append
           (MP4.Sample'(Data => To_Builder (VP8.Frame (VP8.Plain, 48, 32, I)),
             Duration => (if I = VP8.Packet_Index'Last then 33 else VP8.Millisecond (I + 1) - VP8.Millisecond (I)),
             Composition => 0, Sync => VP8.Is_Key (VP8.Plain, I)));
      end loop;
      M.Brand := "mp42";
      M.Tracks.Append (T);
      return Build (M);
   end MP4_VP8_Plain;

end Videolib_Fixtures.MP4_Set;
