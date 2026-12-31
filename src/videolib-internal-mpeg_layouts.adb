with Ada.Streams;

package body Videolib.Internal.MPEG_Layouts is

   use type Ada.Streams.Stream_Element_Offset;

   Sync_Byte : constant := 16#47#;

   type Stride_List is array (Positive range <>) of Positive;
   Strides : constant Stride_List := [188, 192, 204];

   --  Packets that must follow one another when the file does not start with one.
   Many : constant := 8;

   procedure Find (Head : Byte_Array; Layout : out File_Layout; Answer : out Verdict) is

      function At_Index (Index : Natural) return Natural is (Natural (Head (Head'First + Byte_Offset (Index))));

      --  The sync bytes in a row from Start on; Whole when nothing but the end stopped them.
      function Run (Start, Stride : Natural; Whole : out Boolean) return Natural is
         Place  : Natural := Start;
         Result : Natural := 0;
      begin
         Whole := True;
         while Place < Head'Length loop
            if At_Index (Place) /= Sync_Byte then
               Whole := False;
               exit;
            end if;
            Result := Result + 1;
            Place := Place + Stride;
         end loop;
         return Result;
      end Run;

      --  Files of bare pictures: zeros, a start code, and what a sequence begins with.
      procedure Find_Pictures is
         Place : Natural := 0;

         --  Whether a sequence parameter set starts here.
         function Is_Set (Index : Natural) return Boolean is
           (At_Index (Index) in 16#27# | 16#47# | 16#67#
            and then Index + 3 < Head'Length
            and then At_Index (Index + 1) in 66 | 77 | 88 | 100 | 110 | 122 | 244 | 44 | 83 | 86 | 118 | 128
            and then At_Index (Index + 2) mod 4 = 0
            and then At_Index (Index + 3) in 9 .. 62);
      begin
         while Place < Head'Length and then At_Index (Place) = 0 loop
            Place := Place + 1;
         end loop;
         if Place = Head'Length then
            Answer := (if Place in 1 .. 63 then Perhaps else Absent);
            return;
         elsif Place < 2 or else At_Index (Place) /= 1 then
            return;
         elsif Place + 9 > Head'Length then
            Answer := Perhaps;
            return;
         end if;
         Layout.First := 0;
         Place := Place + 1;
         if At_Index (Place) = 16#B3# then
            --  sequence_header: size, aspect ratio, picture rate and marker bit.
            if (At_Index (Place + 1) > 0 or else At_Index (Place + 2) >= 16)
              and then (At_Index (Place + 2) mod 16 > 0 or else At_Index (Place + 3) > 0)
              and then At_Index (Place + 4) / 16 in 1 .. 14 and then At_Index (Place + 4) mod 16 in 1 .. 8
              and then At_Index (Place + 7) / 32 mod 2 = 1
            then
               Layout.Kind := MPEG_Pictures;
               Answer := Found;
            end if;
         elsif At_Index (Place) = 16#0F# then
            --  The sequence header of VC-1: the profile, and chroma of 4:2:0.
            if At_Index (Place + 1) / 64 = 3 and then At_Index (Place + 1) / 2 mod 4 = 1 then
               Layout.Kind := VC1_Pictures;
               Answer := Found;
            end if;
         elsif Is_Set (Place) then
            Layout.Kind := AVC_Pictures;
            Answer := Found;
         elsif (At_Index (Place) = 9 and then At_Index (Place + 1) mod 32 = 16) or else At_Index (Place) = 6 then
            --  An access unit delimiter, or supplemental messages, as scalable video has them first; a parameter set
            --  comes behind them.
            while At_Index (Place) in 6 | 9 loop
               Place := Place + 3;
               while Place < Head'Length
                 and then not (At_Index (Place) = 1 and then At_Index (Place - 1) = 0 and then At_Index (Place - 2) = 0)
               loop
                  Place := Place + 1;
               end loop;
               Place := Place + 1;
               if Place + 4 > Head'Length then
                  Answer := Perhaps;
                  return;
               end if;
            end loop;
            if Is_Set (Place) then
               Layout.Kind := AVC_Pictures;
               Answer := Found;
            end if;
         end if;
      end Find_Pictures;

      Whole : Boolean;
      Count : Natural;
   begin
      Layout := (others => <>);
      Answer := Absent;
      if Head'Length = 0 then
         Answer := Perhaps;
         return;
      end if;
      if Head'Length >= 4 and then At_Index (0) = 0 and then At_Index (1) = 0 and then At_Index (2) = 1
        and then At_Index (3) = 16#BA#
      then
         Layout.Kind := Packs;
         Answer := Found;
         return;
      end if;
      --  A file that starts with a packet.
      for Stride of Strides loop
         declare
            Lead : constant Natural := (if Stride = 192 then 4 else 0);
         begin
            Count := Run (Lead, Stride, Whole);
            if Count >= 3 then
               Layout := (Transport, Stride, Lead, 0);
               Answer := Found;
               return;
            elsif Whole and then (Count > 0 or else Stride = 192) then
               Answer := Perhaps;
            end if;
         end;
      end loop;
      Find_Pictures;
      if Answer = Found then
         return;
      end if;
      --  One that was cut anywhere.
      for Stride of Strides loop
         for Start in 1 .. Stride - 1 loop
            exit when Start + Stride * (Many - 1) >= Head'Length;
            Count := Run (Start, Stride, Whole);
            if Count >= Many then
               Layout := (Transport, Stride, (if Stride = 192 then 4 else 0), 0);
               Layout.First := Byte_Count (if Start >= Layout.Lead then Start - Layout.Lead else Start + Stride - 4);
               Answer := Found;
               return;
            end if;
         end loop;
      end loop;
   end Find;

end Videolib.Internal.MPEG_Layouts;
