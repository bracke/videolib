with Ada.Text_IO;
with Ada.Directories;
with Ada.Real_Time;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with AUnit.Assertions;
with Audiolib.Buffers;
with Videolib.Audio;
with Videolib.Decoders;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Timestamps;
with Videolib.Tracks;

package body Videolib.Testing.Network_Media is

   use AUnit.Assertions;
   use type Ada.Containers.Count_Type;
   use type Ada.Real_Time.Time;
   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Streams.Stream_Element_Offset;
   use type Videolib.Pixel_Formats.Plane_Number;
   use type Videolib.Tracks.Track_Kind;
   function File_Bytes (Path : String) return Network_Servers.Bytes_Access is
      use Ada.Streams.Stream_IO;
      F : File_Type;
   begin
      Open (F, In_File, Path);
      declare
         Data : constant Fillable := new Byte_Array (1 .. Byte_Offset (Size (F)));
         Last : Byte_Offset;
      begin
         Read (F, Data.all, Last);
         Close (F);
         return Network_Servers.Bytes_Access (Data);
      end;
   end File_Bytes;

   function Held (Data : Byte_Array) return Network_Servers.Bytes_Access is
      Copy : constant Fillable := new Byte_Array'(Data);
   begin
      return Network_Servers.Bytes_Access (Copy);
   end Held;

   --  Serve every file of a folder of samples below "/" & Name & "/".
   procedure Serve (Server : in out Network_Servers.Server; Name : String) is
      procedure Add (Item : Ada.Directories.Directory_Entry_Type) is
         Simple : constant String := Ada.Directories.Simple_Name (Item);
      begin
         Server.Put ("/" & Name & "/" & Simple, (Content => File_Bytes (Folder & Name & "/" & Simple), others => <>));
      end Add;
   begin
      Ada.Directories.Search
        (Folder & Name, "", [Ada.Directories.Ordinary_File => True, others => False], Add'Access);
   end Serve;

   ------------------------------------------------------------------------------------------------------------
   --  What a reader gives, decoded

   function Digest (Item : Videolib.Frames.Frame) return GNAT.MD5.Message_Digest is
      Info    : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Item);
      Context : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
   begin
      for P in 1 .. Videolib.Pixel_Formats.Plane_Count (Info.Layout.Format) loop
         declare
            Width  : constant Natural := (if P = 1 then Info.Visible_Width else Info.Visible_Width / 2);
            Height : constant Natural := (if P = 1 then Info.Visible_Height else Info.Visible_Height / 2);
            Row    : Byte_Array (1 .. Byte_Offset (Width));
         begin
            for Y in 0 .. Height - 1 loop
               for X in 0 .. Width - 1 loop
                  Row (Byte_Offset (X + 1)) := Ada.Streams.Stream_Element (Videolib.Frames.Sample (Item, P, X, Y));
               end loop;
               GNAT.MD5.Update (Context, Row);
            end loop;
         end;
      end loop;
      return GNAT.MD5.Digest (Context);
   end Digest;

   --  Read and decode until the end, or until Most pictures.
   procedure Collect (Reader : in out Videolib.Readers.Reader; Result : out Result_Set; Most : Natural := Natural'Last)
   is
      Info    : constant Videolib.Metadata.Media_Info := Videolib.Readers.Inspect (Reader);
      Decoder : Videolib.Decoders.Decoder;
      Player  : Videolib.Audio.Audio_Decoder;
      Packet  : Videolib.Packets.Packet;
      Frame   : Videolib.Frames.Frame;
      Samples : Audiolib.Buffers.Buffer;
      Start   : Tick;
      S       : Status_Code := Ok;
      Limit   : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (100);

      procedure Take_Pictures is
      begin
         loop
            Videolib.Decoders.Receive (Decoder, Frame, S);
            exit when S /= Ok;
            declare
               I : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Frame);
               N : Tick;
            begin
               Videolib.Timestamps.Rescale
                 (I.PTS.Value, I.Time_Base, Videolib.Timestamps.Nanoseconds, N, S);
               Result.Pictures.Append (Unit'(N, 0, I.Visible_Width, Digest (Frame)));
            end;
         end loop;
      end Take_Pictures;
   begin
      Result := (others => <>);
      for T of Info.Tracks loop
         if T.Support /= Ok then
            null;
         elsif T.Kind = Videolib.Tracks.Video_Track then
            Videolib.Decoders.Configure (Decoder, T, Info.Container, Videolib.Limits.Default_Limits, S, Workers => 1);
         else
            Player.Configure (T, S);
         end if;
         Assert (S = Ok or else T.Support /= Ok, "configures " & T.Codec'Image & ": " & S'Image);
      end loop;
      loop
         Videolib.Readers.Next_Packet (Reader, Packet, S);
         if S = Need_Input then
            Assert (Ada.Real_Time.Clock < Limit, "data comes in time");
            delay 0.001;
         else
            exit when S /= Ok;
            declare
               I    : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
               Time : Tick;
            begin
               Videolib.Timestamps.Rescale (I.PTS.Value, I.Time_Base, Videolib.Timestamps.Nanoseconds, Time, S);
               if I.Track = Videolib.Readers.Selected_Video (Reader) then
                  Videolib.Decoders.Submit (Decoder, Packet, S);
                  Assert (S = Ok, "a picture is taken: " & S'Image);
                  Take_Pictures;
                  exit when Natural (Result.Pictures.Length) >= Most;
               else
                  Result.Sound.Append (Unit'(Time, 0, 0, Digest (Videolib.Packets.Payload (Packet))));
                  Player.Decode (Packet, Samples, Start, S);
                  Assert (S in Ok | Need_Input, "sound decodes: " & S'Image);
                  if S = Ok then
                     Result.Samples := Result.Samples + Natural_64 (Samples.Frames);
                     for K in 0 .. Samples.Frames - 1 loop
                        Result.Loudness := Long_Float'Max (Result.Loudness, abs Samples.Normalised_Sample (1, K));
                     end loop;
                  end if;
               end if;
            end;
         end if;
      end loop;
      Result.Status := S;
      if Natural (Result.Pictures.Length) < Most then
         Videolib.Decoders.Drain (Decoder, S);
         Take_Pictures;
      end if;
      Result.Damaged := Videolib.Decoders.Damaged_Pictures (Decoder);
      Videolib.Decoders.Close (Decoder);
   end Collect;

   --  The pictures and the sound of a sample file.
   function Of_File (Name : String) return Result_Set is
      Reader : Videolib.Readers.Reader;
      S      : Status_Code;
      Result : Result_Set;
      Choice : Videolib.Readers.Reader_Options := With_Sound;
   begin
      Choice.Require_Video := False;
      Videolib.Readers.Open_File (Reader, Folder & Name, Choice, Videolib.Limits.Default_Limits, S);
      Assert (S = Ok, "the file " & Name & " opens");
      Collect (Reader, Result);
      Assert (Result.Status = End_Of_Stream, "the file " & Name & " ends");
      Videolib.Readers.Close (Reader);
      return Result;
   end Of_File;

   --  Compare; times may differ by Apart in all, the same for pictures and sound within Slack.
   procedure Compare
     (Got, Wanted : Result_Set; What : String; Slack : Tick := 1_100_000; Missing_Sound : Natural := 0)
   is
      Shift : Tick;
   begin
      Assert (Got.Status = End_Of_Stream, What & " ends with " & Got.Status'Image);
      Assert (Got.Damaged = 0, What & ": damaged pictures" & Got.Damaged'Image);
      Assert (Got.Pictures.Length = Wanted.Pictures.Length,
              What & ": pictures" & Got.Pictures.Length'Image & " of" & Wanted.Pictures.Length'Image);
      Shift := Got.Pictures (1).Time - Wanted.Pictures (1).Time;
      Assert (abs Shift < Second / 10, What & " begins at" & Shift'Image);
      for K in 1 .. Got.Pictures.Last_Index loop
         Assert (Got.Pictures (K).Digest = Wanted.Pictures (K).Digest, What & ": picture" & K'Image & " differs");
         Assert (abs (Got.Pictures (K).Time - Wanted.Pictures (K).Time - Shift) <= Slack,
                 What & ": time of picture" & K'Image & Got.Pictures (K).Time'Image);
      end loop;
      Assert (Natural (Got.Sound.Length) + Missing_Sound = Natural (Wanted.Sound.Length),
              What & ": sound packets" & Got.Sound.Length'Image & " of" & Wanted.Sound.Length'Image);
      for K in 1 .. Got.Sound.Last_Index loop
         Assert (Got.Sound (K).Digest = Wanted.Sound (K).Digest, What & ": sound packet" & K'Image & " differs");
         Assert (abs (Got.Sound (K).Time - Wanted.Sound (K).Time - Shift) <= Slack,
                 What & ": time of sound" & K'Image & Got.Sound (K).Time'Image & Wanted.Sound (K).Time'Image);
      end loop;
      Assert (abs (Got.Loudness - Wanted.Loudness) < 0.01, What & ": the sound decodes alike");
   end Compare;

   procedure Open
     (Stream  : aliased in out Net.Stream; Reader : in out Videolib.Readers.Reader; Address : String;
      Options : Net.Stream_Options := Net.Default_Options; Set : Videolib.Network.Rules.Rule_Set := Quick)
   is
      S : Status_Code;
   begin
      Net.Open (Stream, Address, Set, S, Options);
      Assert (S = Ok, Address & " opens: " & S'Image);
      Videolib.Readers.Open_Feed (Reader, Stream, With_Sound, Videolib.Limits.Default_Limits, S);
      Assert (S = Ok, Address & " is read: " & S'Image);
   end Open;

   --  Everything a stream gives from its start.
   function Of_Stream
     (Address : String; Options : Net.Stream_Options := Net.Default_Options;
      Set     : Videolib.Network.Rules.Rule_Set := Quick) return Result_Set
   is
      Stream : aliased Net.Stream;
      Reader : Videolib.Readers.Reader;
      Result : Result_Set;
   begin
      Open (Stream, Reader, Address, Options, Set);
      Collect (Reader, Result);
      Videolib.Readers.Close (Reader);
      return Result;
   end Of_Stream;

   --  The memory this program occupies, in bytes; 0 where it cannot be learned.
   function Memory_Used return Natural_64 is
      File : Ada.Text_IO.File_Type;
   begin
      if not Ada.Directories.Exists ("/proc/self/statm") then
         return 0;
      end if;
      Ada.Text_IO.Open (File, Ada.Text_IO.In_File, "/proc/self/statm");
      declare
         Line   : constant String := Ada.Text_IO.Get_Line (File);
         First  : constant Natural := Ada.Strings.Fixed.Index (Line, " ") + 1;
         Behind : constant Natural := Ada.Strings.Fixed.Index (Line, " ", First);
      begin
         Ada.Text_IO.Close (File);
         return Natural_64'Value (Line (First .. Behind - 1)) * 4_096;
      end;
   end Memory_Used;

   --  Text without the last line feed.
   function Lines (A, B, C, D, E, F, G, H : String := "") return String is
      use Ada.Strings.Fixed;
      function Line (Value : String) return String is (if Value = "" then "" else Value & (1 * ASCII.LF));
   begin
      return Line (A) & Line (B) & Line (C) & Line (D) & Line (E) & Line (F) & Line (G) & Line (H);
   end Lines;

   function Image (N : Natural) return String is (Ada.Strings.Fixed.Trim (N'Image, Ada.Strings.Both));

end Videolib.Testing.Network_Media;
