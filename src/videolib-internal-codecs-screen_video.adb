with Ada.Characters.Handling;
with Ada.Streams;
with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;
with Videolib.Colour;
with Videolib.Pixel_Formats;
with Videolib.Internal.Buffers;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Packet_Bridge;
with Zlib;

package body Videolib.Internal.Codecs.Screen_Video is

   use Interfaces;
   use Videolib.Diagnostics;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;

   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Byte_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Length_Array, Length_Access);

   --  Appendix C, 16#RRGGBB#.
   Default_Palette : constant Palette :=
     [16#000000#, 16#333333#, 16#666666#, 16#999999#, 16#CCCCCC#, 16#FFFFFF#, 16#330000#, 16#660000#, 16#990000#,
      16#CC0000#, 16#FF0000#, 16#003300#, 16#006600#, 16#009900#, 16#00CC00#, 16#00FF00#, 16#000033#, 16#000066#,
      16#000099#, 16#0000CC#, 16#0000FF#, 16#333300#, 16#666600#, 16#999900#, 16#CCCC00#, 16#FFFF00#, 16#003333#,
      16#006666#, 16#009999#, 16#00CCCC#, 16#00FFFF#, 16#330033#, 16#660066#, 16#990099#, 16#CC00CC#, 16#FF00FF#,
      16#FFFF33#, 16#FFFF66#, 16#FFFF99#, 16#FFFFCC#, 16#FF33FF#, 16#FF66FF#, 16#FF99FF#, 16#FFCCFF#, 16#33FFFF#,
      16#66FFFF#, 16#99FFFF#, 16#CCFFFF#, 16#CCCC33#, 16#CCCC66#, 16#CCCC99#, 16#CCCCFF#, 16#CC33CC#, 16#CC66CC#,
      16#CC99CC#, 16#CCFFCC#, 16#33CCCC#, 16#66CCCC#, 16#99CCCC#, 16#FFCCCC#, 16#999933#, 16#999966#, 16#9999CC#,
      16#9999FF#, 16#993399#, 16#996699#, 16#99CC99#, 16#99FF99#, 16#339999#, 16#669999#, 16#CC9999#, 16#FF9999#,
      16#666633#, 16#666699#, 16#6666CC#, 16#6666FF#, 16#663366#, 16#669966#, 16#66CC66#, 16#66FF66#, 16#336666#,
      16#996666#, 16#CC6666#, 16#FF6666#, 16#333366#, 16#333399#, 16#3333CC#, 16#3333FF#, 16#336633#, 16#339933#,
      16#33CC33#, 16#33FF33#, 16#663333#, 16#993333#, 16#CC3333#, 16#FF3333#, 16#003366#, 16#336600#, 16#660033#,
      16#006633#, 16#330066#, 16#663300#, 16#336699#, 16#669933#, 16#993366#, 16#339966#, 16#663399#, 16#996633#,
      16#6699CC#, 16#99CC66#, 16#CC6699#, 16#66CC99#, 16#9966CC#, 16#CC9966#, 16#99CCFF#, 16#CCFF99#, 16#FF99CC#,
      16#99FFCC#, 16#CC99FF#, 16#FFCC99#, 16#111111#, 16#222222#, 16#444444#, 16#555555#, 16#AAAAAA#, 16#BBBBBB#,
      16#DDDDDD#, 16#EEEEEE#];

   --  A place in a picture or packet, counted from zero.
   function Place (Offset : Natural) return Byte_Offset is (Byte_Offset (Offset) + 1);

   procedure Release_Storage (Codec : in out Screen_Decoder) is
   begin
      Free (Codec.Image);
      Free (Codec.Key_Image);
      Free (Codec.Key_Blocks.Data);
      Free (Codec.Key_Blocks.Lengths);
      Free (Codec.Last_Blocks.Data);
      Free (Codec.Last_Blocks.Lengths);
      if Codec.Reserved > 0 then
         Memory_Budget.Release (Codec.Account, Codec.Reserved);
      end if;
      Codec.Reserved := 0;
      Codec.Has_Reference := False;
   end Release_Storage;

   function Columns (Codec : Screen_Decoder) return Natural is
     ((Codec.Width + Codec.Block_Width - 1) / Codec.Block_Width);
   function Rows (Codec : Screen_Decoder) return Natural is
     ((Codec.Height + Codec.Block_Height - 1) / Codec.Block_Height);

   procedure Allocate (Codec : in out Screen_Decoder; Status : out Status_Code) is
      Pixels : constant Byte_Offset := 3 * Byte_Offset (Codec.Width) * Byte_Offset (Codec.Height);
      Blocks : constant Positive := Columns (Codec) * Rows (Codec);
      Need   : constant Byte_Count :=
        (if Codec.Second then 4 * Byte_Count (Pixels) + 8 * Byte_Count (Blocks) else Byte_Count (Pixels));
   begin
      Release_Storage (Codec);
      Memory_Budget.Reserve (Codec.Account, Need, Status);
      if Status /= Ok then
         return;
      end if;
      Codec.Reserved := Need;
      Codec.Image := new Byte_Array'(1 .. Pixels => 0);
      if Codec.Second then
         Codec.Key_Image := new Byte_Array'(1 .. Pixels => 0);
         Codec.Key_Blocks :=
           (Data => new Byte_Array'(1 .. Pixels => 0), Lengths => new Length_Array'(0 .. Blocks - 1 => 0));
         Codec.Last_Blocks :=
           (Data => new Byte_Array'(1 .. Pixels => 0), Lengths => new Length_Array'(0 .. Blocks - 1 => 0));
      end if;
   exception
      when Storage_Error =>
         Release_Storage (Codec);
         Status := Out_Of_Memory;
   end Allocate;

   overriding procedure Configure
     (Codec  : in out Screen_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code)
   is
      Tag : constant String :=
        Ada.Characters.Handling.To_Upper (Ada.Strings.Unbounded.To_String (Track.Codec_Tag));
   begin
      if Track.Codec /= Videolib.Screen_Video then
         Status := Invalid_Argument;
         return;
      end if;
      Release_Storage (Codec);
      Codec.Track := Track;
      Codec.Account := Env.Account;
      Codec.Second := Tag = "FSV2";
      Codec.Colours := Default_Palette;
      Status := Ok;
   end Configure;

   ---------------------------------------------------------------------------------------------------------------

   --  Expand a compressed block, which goes on from the bytes in Before unless there are none. Length is what it
   --  gives, zero if it is damaged or longer than Target.
   procedure Expand (Coded, Before : Byte_Array; Target : out Byte_Array; Length : out Natural) is
      use type Zlib.Status_Code;
      use type Zlib.Byte;
      Longest_Stored : constant := 65_535;
      Pieces : constant Natural := (Before'Length + Longest_Stored - 1) / Longest_Stored;
      Input  : Zlib.Byte_Array (1 .. Coded'Length + (if Pieces = 0 then 0 else 2 + 5 * Pieces + Before'Length));
      Next   : Positive := 1;
      Code   : Zlib.Status_Code;

      procedure Put (Value : Zlib.Byte) is
      begin
         Input (Next) := Value;
         Next := Next + 1;
      end Put;
   begin
      Target := [others => 0];
      Length := 0;
      if Pieces > 0 then
         --  The bytes before go in front as stored blocks (RFC 1950 and 1951), so the stream is a whole one.
         Put (16#78#);
         Put (16#01#);
         for P in 0 .. Pieces - 1 loop
            declare
               First : constant Byte_Offset := Before'First + Byte_Offset (P * Longest_Stored);
               Size  : constant Natural := Natural'Min (Longest_Stored, Before'Length - P * Longest_Stored);
            begin
               Put (0);
               Put (Zlib.Byte (Size mod 256));
               Put (Zlib.Byte (Size / 256));
               Put (255 - Zlib.Byte (Size mod 256));
               Put (255 - Zlib.Byte (Size / 256));
               for B of Before (First .. First + Byte_Offset (Size) - 1) loop
                  Put (Zlib.Byte (B));
               end loop;
            end;
         end loop;
      end if;
      for B of Coded loop
         Put (Zlib.Byte (B));
      end loop;
      declare
         Output : constant Zlib.Byte_Array :=
           Zlib.Inflate_Limited (Input, Zlib.Zlib_Header, Before'Length + Target'Length, Code);
      begin
         if Code = Zlib.Ok and then Output'Length > Before'Length then
            Length := Output'Length - Before'Length;
            for K in 1 .. Length loop
               Target (Target'First + Byte_Offset (K - 1)) := Byte (Output (Output'First + Before'Length + K - 1));
            end loop;
         end if;
      end;
   end Expand;

   --  Draw what a block holds into Count rows of the picture from Column, Row on. Valid is False if it is too little.
   procedure Draw
     (Codec                     : in out Screen_Decoder;
      Data                      : Byte_Array;
      Coarse                    : Boolean;
      Column, Row, Width, Count : Natural;
      Valid                     : out Boolean)
   is
      Next : Byte_Offset := Data'First;
   begin
      Valid := False;
      for J in Row .. Row + Count - 1 loop
         declare
            To : Byte_Offset := Place (3 * (J * Codec.Width + Column));
         begin
            if not Coarse then
               if Data'Last - Next + 1 < 3 * Byte_Offset (Width) then
                  return;
               end if;
               Codec.Image (To .. To + 3 * Byte_Offset (Width) - 1) :=
                 Data (Next .. Next + 3 * Byte_Offset (Width) - 1);
               Next := Next + 3 * Byte_Offset (Width);
            else
               for I in 1 .. Width loop
                  if Next > Data'Last or else (Data (Next) >= 128 and then Next = Data'Last) then
                     return;
                  elsif Data (Next) >= 128 then
                     declare
                        Value : constant Unsigned_32 :=
                          256 * Unsigned_32 (Data (Next) - 128) + Unsigned_32 (Data (Next + 1));

                        function Widen (Part : Unsigned_32) return Byte is (Byte (8 * (Part mod 32) + Part mod 32 / 4));
                     begin
                        Codec.Image (To .. To + 2) := [Widen (Value), Widen (Value / 32), Widen (Value / 1_024)];
                     end;
                     Next := Next + 2;
                  else
                     declare
                        Value : constant Unsigned_32 := Codec.Colours (Unsigned_8 (Data (Next)));
                     begin
                        Codec.Image (To .. To + 2) :=
                          [Byte (Value mod 256), Byte (Value / 256 mod 256), Byte (Value / 65_536 mod 256)];
                     end;
                     Next := Next + 1;
                  end if;
                  To := To + 3;
               end loop;
            end if;
         end;
      end loop;
      Valid := True;
   end Draw;

   --  Show the picture.
   procedure Show
     (Codec  : in out Screen_Decoder;
      Env    : in out Environment;
      Key    : Boolean;
      Packet : Videolib.Packets.Packet_Info;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      use Videolib.Pixel_Formats;
      use Videolib.Colour;
      V       : Videolib.Tracks.Video_Description renames Codec.Track.Video;
      Output  : Frame_Layout;
      Storage : Buffers.Shared_Buffer;
      Info    : Videolib.Frames.Frame_Info;
      Colours : Colour_Description;
      Line    : constant Byte_Offset := 3 * Byte_Offset (Codec.Width);
   begin
      Compute_Layout (BGR_24, Codec.Width, Codec.Height, 8, 16, Output, Status);
      if Status /= Ok then
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, Output.Total_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      for Row in 0 .. Codec.Height - 1 loop
         declare
            To   : constant Byte_Offset :=
              1 + Byte_Offset (Output.Planes (1).Offset + Byte_Count (Row) * Output.Planes (1).Stride);
            From : constant Byte_Offset := 1 + Byte_Offset (Codec.Height - 1 - Row) * Line;
         begin
            Storage.Data (To .. To + Line - 1) := Codec.Image (From .. From + Line - 1);
         end;
      end loop;
      Colours.Matrix := Identity_Matrix;
      Colours.Matrix_Source := From_Codec;
      Colours.Sample_Range := Full_Range;
      Colours.Range_Source := From_Codec;
      Info.Layout := Output;
      Info.Visible_Width := Codec.Width;
      Info.Visible_Height := Codec.Height;
      Info.Aspect_Known := V.Aspect_Known;
      Info.Sample_Aspect := V.Sample_Aspect;
      Info.Display := V.Display;
      Info.Colour := Merge (Colours, V.Colour, Env.Diagnostics);
      Info.PTS := (if Packet.PTS.Known then Packet.PTS else Packet.DTS);
      Info.Duration := Packet.Duration;
      Info.Time_Base := Packet.Time_Base;
      Info.Keyframe := Key;
      Sink.Emit (Frame_Bridge.Make (Info, Storage));
   end Show;

   ---------------------------------------------------------------------------------------------------------------

   overriding procedure Decode
     (Codec  : in out Screen_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Packet      : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Item);
      Payload     : Buffers.Shared_Buffer;
      Next, Last  : Byte_Offset;
      Valid       : Boolean;
      More_Blocks : Boolean := False;

      procedure Fail (Code : Diagnostic_Code; Text : String; Result : Status_Code) is
      begin
         Codec.Has_Reference := False;
         Add (Env.Diagnostics, Code, Detail => "Screen Video: " & Text);
         Status := Result;
      end Fail;

      function Left return Byte_Offset is (Last - Next + 1);

      --  Valid is False when the packet has ended.
      procedure Read (Bytes : Positive; Value : out Natural) is
      begin
         Value := 0;
         Valid := Valid and then Left >= Byte_Offset (Bytes);
         if Valid then
            for K in 1 .. Bytes loop
               Value := 256 * Value + Natural (Payload.Data (Next));
               Next := Next + 1;
            end loop;
         end if;
      end Read;

      --  A block that begins the compression of another; an empty one makes that one invalid.
      function Held (Store : Block_Store; First : Byte_Offset; Number : Natural) return Byte_Array is
        (Store.Data (First .. First + Byte_Offset (Store.Lengths (Number)) - 1));

      --  Where a block's bytes are kept.
      function Keep (Column, Row : Natural) return Byte_Offset is
        (Place
           (3 * (Row * Codec.Block_Height * Codec.Width
                 + Column * Codec.Block_Width
                   * Natural'Min (Codec.Block_Height, Codec.Height - Row * Codec.Block_Height))));

      --  Read the block at a position of the grid.
      procedure Read_Block (Column, Row : Natural) is
         Number  : constant Natural := Row * Columns (Codec) + Column;
         X       : constant Natural := Column * Codec.Block_Width;
         Y       : constant Natural := Row * Codec.Block_Height;
         Width   : constant Positive := Natural'Min (Codec.Block_Width, Codec.Width - X);
         Height  : constant Positive := Natural'Min (Codec.Block_Height, Codec.Height - Y);
         Start   : Natural := 0;
         Count   : Natural := Height;
         Form    : Natural := 0;
         Size    : Natural;
         Stop    : Byte_Offset;
         Data    : Byte_Array (1 .. 3 * Byte_Offset (Width * Height));
         Length  : Natural;
         --  The block whose bytes the compression goes on from.
         Other   : Natural := Number;
         Other_X : Natural := Column;
         Other_Y : Natural := Row;
      begin
         Read (2, Size);
         Valid := Valid and then Byte_Offset (Size) <= Left;
         if not Valid or else Size = 0 then
            return;
         end if;
         Stop := Next + Byte_Offset (Size) - 1;
         if Codec.Second then
            Read (1, Form);
            --  Three bits of zero, two for the kind of colours, one each for rows and the two ways to go on.
            if Form / 8 not in 0 | 2 or else (Form / 2 mod 2 = 1 and then Form mod 2 = 1) then
               Valid := False;
               return;
            end if;
            if Form / 4 mod 2 = 1 then
               Read (1, Start);
               Read (1, Count);
               Valid := Valid and then Start + Count <= Height;
            end if;
            if Form / 2 mod 2 = 1 then
               Read (1, Other_X);
               Read (1, Other_Y);
               Valid := Valid and then Other_X < Columns (Codec) and then Other_Y < Rows (Codec);
               if Valid then
                  Other := Other_Y * Columns (Codec) + Other_X;
               end if;
            end if;
            Valid := Valid and then (Next <= Stop or else (Count = 0 and then Next = Stop + 1));
            if not Valid then
               return;
            end if;
         end if;
         if Form / 4 mod 2 = 1 then
            --  Rows that are not coded are those of the key picture.
            for J in Y .. Y + Height - 1 loop
               declare
                  First : constant Byte_Offset := Place (3 * (J * Codec.Width + X));
                  Until_Byte : constant Byte_Offset := First + 3 * Byte_Offset (Width) - 1;
               begin
                  Codec.Image (First .. Until_Byte) := Codec.Key_Image (First .. Until_Byte);
               end;
            end loop;
            if Count = 0 then
               Next := Stop + 1;
               return;
            end if;
         end if;
         if Form mod 4 = 0 then
            Expand (Payload.Data (Next .. Stop), [1 .. 0 => 0], Data, Length);
         else
            declare
               Before : constant Byte_Array :=
                 Held
                   ((if Form mod 2 = 1 then Codec.Key_Blocks else Codec.Last_Blocks), Keep (Other_X, Other_Y), Other);
            begin
               if Before'Length = 0 then
                  Length := 0;
               else
                  Expand (Payload.Data (Next .. Stop), Before, Data, Length);
               end if;
            end;
         end if;
         Next := Stop + 1;
         if Length = 0 then
            Valid := False;
            return;
         end if;
         Draw (Codec, Data (1 .. Byte_Offset (Length)), Form / 8 = 2, X, Y + Start, Width, Count, Valid);
         if Valid and then Codec.Second then
            declare
               First : constant Byte_Offset := Keep (Column, Row);
            begin
               Codec.Last_Blocks.Data (First .. First + Byte_Offset (Length) - 1) := Data (1 .. Byte_Offset (Length));
               Codec.Last_Blocks.Lengths (Number) := Length;
            end;
         end if;
      end Read_Block;

      procedure Read_Blocks is
      begin
         for Row in 0 .. Rows (Codec) - 1 loop
            for Column in 0 .. Columns (Codec) - 1 loop
               Read_Block (Column, Row);
               if not Valid then
                  return;
               end if;
            end loop;
         end loop;
      end Read_Blocks;

      --  A palette of its own is 128 colours, compressed as a block of version 1.
      procedure Read_Palette is
         Size   : Natural;
         Data   : Byte_Array (1 .. 3 * 128);
         Length : Natural;
      begin
         Read (2, Size);
         Valid := Valid and then Size > 0 and then Byte_Offset (Size) <= Left;
         if Valid then
            Expand (Payload.Data (Next .. Next + Byte_Offset (Size) - 1), [1 .. 0 => 0], Data, Length);
            Next := Next + Byte_Offset (Size);
            Valid := Length = Data'Length;
         end if;
         if Valid then
            for K in Palette'Range loop
               declare
                  First : constant Byte_Offset := 1 + 3 * Byte_Offset (K);
               begin
                  Codec.Colours (K) :=
                    Unsigned_32 (Data (First)) + 256 * Unsigned_32 (Data (First + 1))
                    + 65_536 * Unsigned_32 (Data (First + 2));
               end;
            end loop;
         end if;
      end Read_Palette;

      Across, Down               : Natural;
      Width, Height              : Natural;
      Block_Width, Block_Height  : Positive;
      Flags                      : Natural := 0;
      Pixels                     : Natural_64;
   begin
      Packet_Bridge.Storage_Of (Item, Payload, Next, Last);
      if Buffers.Is_Null (Payload) or else Last < Next then
         if Codec.Has_Reference then
            Show (Codec, Env, False, Packet, Sink, Status);
         else
            Fail (Codec_Missing_Reference, "an empty packet needs a preceding key picture", Malformed);
         end if;
         return;
      end if;
      Status := Ok;
      Valid := True;
      Read (2, Across);
      Read (2, Down);
      if Codec.Second then
         Read (1, Flags);
      end if;
      Width := Across mod 4_096;
      Height := Down mod 4_096;
      Block_Width := 16 * (Across / 4_096 + 1);
      Block_Height := 16 * (Down / 4_096 + 1);
      if not Valid or else Width = 0 or else Height = 0 or else Flags > 3 then
         Fail (Codec_Bad_Bitstream, "damaged picture header", Malformed);
         return;
      elsif not Packet.Keyframe and then not Codec.Has_Reference then
         Fail (Codec_Missing_Reference, "a predicted picture needs a preceding key picture", Malformed);
         return;
      end if;
      Pixels := Natural_64 (Width) * Natural_64 (Height);
      if Width > Env.Bounds.Max_Side or else Height > Env.Bounds.Max_Side
        or else Pixels > Natural_64 (Env.Bounds.Max_Frame_Pixels)
      then
         Fail (Codec_Bad_Bitstream, "picture larger than the limits allow", Over_Limit);
         return;
      end if;
      if Codec.Width /= Width or else Codec.Height /= Height or else Codec.Block_Width /= Block_Width
        or else Codec.Block_Height /= Block_Height or else Codec.Image = null
      then
         if not Packet.Keyframe then
            Fail (Codec_Bad_Bitstream, "another picture size without a key picture", Malformed);
            return;
         end if;
         Codec.Width := Width;
         Codec.Height := Height;
         Codec.Block_Width := Block_Width;
         Codec.Block_Height := Block_Height;
         Allocate (Codec, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      Work_Budget.Charge (Env.Work, 3 * Pixels * (if Flags >= 2 then 2 else 1), Status);
      if Status /= Ok then
         return;
      end if;
      if Flags mod 2 = 1 then
         Read_Palette;
      end if;
      More_Blocks := Flags >= 2;
      if Valid then
         Read_Blocks;
      end if;
      if Valid and then Codec.Second and then Packet.Keyframe then
         Codec.Key_Image.all := Codec.Image.all;
         Codec.Key_Blocks.Data.all := Codec.Last_Blocks.Data.all;
         Codec.Key_Blocks.Lengths.all := Codec.Last_Blocks.Lengths.all;
      end if;
      if Valid and then More_Blocks then
         Read_Blocks;
      end if;
      if not Valid then
         Fail (Codec_Bad_Bitstream, "damaged picture", Malformed);
         return;
      end if;
      Codec.Has_Reference := True;
      Show (Codec, Env, Packet.Keyframe, Packet, Sink, Status);
   end Decode;

   overriding procedure Flush
     (Codec  : in out Screen_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      pragma Unreferenced (Codec, Env, Sink);
   begin
      Status := Ok;
   end Flush;

   overriding procedure Reset (Codec : in out Screen_Decoder; Env : in out Environment) is
      pragma Unreferenced (Env);
   begin
      Codec.Has_Reference := False;
   end Reset;

   overriding procedure Close (Codec : in out Screen_Decoder) is
   begin
      Release_Storage (Codec);
   end Close;

end Videolib.Internal.Codecs.Screen_Video;
