with Ada.Strings.Unbounded;

package body Videolib_Fixtures.AVI_Set is

   use AVI;
   use Ada.Strings.Unbounded;

   function Video_Chunk (Data : Builder; Stream : Natural := 0) return Chunk is
     ((Stream => Stream, Data => Data, Key => True));

   function MJPEG_Stream (Width, Height : Positive) return AVI.Stream is
     ((Kind => Video, Compression => "MJPG", Width => Width, Height => Height, Rate => 25, Scale => 1,
       others => <>));

   function Pictures
     (Frames      : Positive;
      Kind        : JPEG.Picture_Kind := JPEG.Colour_Picture;
      Subsampling : Jpeglib.Encoding.Chroma_Subsampling := Jpeglib.Encoding.Subsampling_420;
      Progressive : Boolean := False;
      Width       : Positive := 16;
      Height      : Positive := 16) return AVI.Chunk_Vectors.Vector
   is
      Result : Chunk_Vectors.Vector;
   begin
      for F in 0 .. Frames - 1 loop
         Result.Append (Video_Chunk (From (JPEG.Picture (Width, Height, F, Kind, Subsampling, Progressive))));
      end loop;
      return Result;
   end Pictures;

   function RGB24_Bottom_Up return Byte_Array is
      Chunks : Chunk_Vectors.Vector;
   begin
      for F in 0 .. 2 loop
         Chunks.Append (Video_Chunk (DIB_Frame (5, 3, 24, F)));
      end loop;
      return Build_Bytes
        ([1 => (Kind => Video, RGB => True, Bit_Count => 24, Width => 5, Height => 3, Rate => 10, others => <>)],
         Chunks,
         (Index => Relative_Idx1, Junk_Bytes => 3, Title => To_Unbounded_String ("rgb fixture"), others => <>));
   end RGB24_Bottom_Up;

   function RGB32_Top_Down return Byte_Array is
      Chunks : Chunk_Vectors.Vector;
   begin
      for F in 0 .. 1 loop
         Chunks.Append (Video_Chunk (DIB_Frame (4, -2, 32, F)));
      end loop;
      return Build_Bytes
        ([1 => (Kind => Video, RGB => True, Bit_Count => 32, Width => 4, Height => -2, Rate => 30_000,
                Scale => 1_001, others => <>)],
         Chunks, (Index => Absolute_Idx1, others => <>));
   end RGB32_Top_Down;

   function YUY2_No_Index return Byte_Array is
      Chunks : Chunk_Vectors.Vector;
   begin
      for F in 0 .. 2 loop
         Chunks.Append (Video_Chunk (YUY2_Frame (8, 4, F)));
      end loop;
      return Build_Bytes
        ([1 => (Kind => Video, Compression => "YUY2", Bit_Count => 16, Width => 8, Height => 4, others => <>)],
         Chunks, (Index => No_Index, Rec_Lists => True, others => <>));
   end YUY2_No_Index;

   function Planar_420 (Swap : Boolean) return Byte_Array is
      Chunks : Chunk_Vectors.Vector;
   begin
      for F in 0 .. 1 loop
         Chunks.Append (Video_Chunk (I420_Frame (5, 3, F, Swap)));
      end loop;
      return Build_Bytes
        ([1 => (Kind => Video, Compression => (if Swap then "YV12" else "I420"), Bit_Count => 12, Width => 5,
                Height => 3, others => <>)],
         Chunks, (Index => Relative_Idx1, others => <>));
   end Planar_420;

   function MJPEG_With_Audio return Byte_Array is
      Chunks : Chunk_Vectors.Vector;
      Audio  : Builder;
      Video  : AVI.Stream := MJPEG_Stream (32, 16);
   begin
      for I in 0 .. 440 loop
         U8 (Audio, I mod 256);
      end loop;
      Video.Start := 2;
      Video.Aspect_X := 16;
      Video.Aspect_Y := 9;
      Video.Name := To_Unbounded_String ("camera");
      for F in 0 .. 3 loop
         if F = 2 then
            --  A dropped frame: an empty chunk takes a tick.
            Chunks.Append (Chunk'(Stream => 0, Data => (others => <>), Key => True));
         end if;
         Chunks.Append (Video_Chunk (From (JPEG.Picture (32, 16, F))));
         Chunks.Append (Chunk'(Stream => 1, Data => Audio, Key => True));
      end loop;
      return Build_Bytes
        ([Video,
          (Kind => AVI.Audio, Sample_Size => 1, Scale => 1, Rate => 11_025, Format_Tag => 1, Channels => 1,
           Sample_Rate => 11_025, Bits => 8, others => <>)],
         Chunks, (Index => Relative_Idx1, others => <>));
   end MJPEG_With_Audio;

   function MJPEG_Progressive_OpenDML return Byte_Array is
   begin
      return Build_Bytes
        ([1 => MJPEG_Stream (24, 16)],
         Pictures (3, Subsampling => Jpeglib.Encoding.Subsampling_422, Progressive => True, Width => 24),
         (Index => OpenDML, Split_At => 3, others => <>));
   end MJPEG_Progressive_OpenDML;

   function MJPEG_Without_Tables return Byte_Array is
      Chunks : Chunk_Vectors.Vector;
   begin
      for F in 0 .. 2 loop
         Chunks.Append (Video_Chunk (From (JPEG.Without_Tables (JPEG.Picture (16, 16, F)))));
      end loop;
      return Build_Bytes ([1 => MJPEG_Stream (16, 16)], Chunks, (Index => Relative_Idx1, others => <>));
   end MJPEG_Without_Tables;

end Videolib_Fixtures.AVI_Set;
