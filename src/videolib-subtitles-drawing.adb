with Ada.Unchecked_Deallocation;
with Ada.Strings.Unbounded;
with Videolib.Metadata;

package body Videolib.Subtitles.Drawing is

   use type Byte;
   use type Byte_Offset;

   function Active_Text (Item : Painter; Time : Tick; Limit : Positive) return String is
      use Ada.Strings.Unbounded;
      Result : Unbounded_String;
   begin
      if Item.Kind = Script_Source then
         for Index of Scripts.Active (Item.Script, Time) loop
            exit when Length (Result) >= Limit;
            declare
               Line : constant String := Scripts.Plain_Text (Item.Script, Index);
               Last : Integer;
            begin
               if Line'Length > 0 then
                  if Length (Result) > 0 then
                     Append (Result, ASCII.LF);
                  end if;
                  Last := Line'First - 1 + Natural'Min (Line'Length, Limit - Length (Result));
                  while Last < Line'Last and then Last >= Line'First
                    and then Character'Pos (Line (Last + 1)) in 128 .. 191
                  loop
                     Last := Last - 1;
                  end loop;
                  Append (Result, Line (Line'First .. Last));
                  exit when Last < Line'Last;
               end if;
            end;
         end loop;
      end if;
      return To_String (Result);
   end Active_Text;

   function Default_Options return Drawing_Options is ((others => <>));

   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Sample_Access);

   overriding procedure Finalize (Item : in out Painter) is
   begin
      Free (Item.Shown.Samples);
      Item.Is_Ready := False;
   end Finalize;

   --  Drop what was drawn and where, because it may look different now.
   procedure Forget (Item : in out Painter) is
   begin
      Item.Placed.Clear;
      Item.Is_Ready := False;
   end Forget;

   procedure Clear (Item : in out Painter) is
   begin
      Item.Kind := Nothing;
      Item.Script := Videolib.Subtitles.Scripts.Empty;
      Item.Pictures := Videolib.Subtitles.Pictures.Empty;
      Forget (Item);
      Item.Diag := Videolib.Diagnostics.Empty;
   end Clear;

   procedure Use_Script
     (Item : in out Painter; Source : Videolib.Subtitles.Scripts.Script; Use_Its_Fonts : Boolean := True)
   is
      Good : Boolean;
   begin
      Clear (Item);
      Item.Kind := Script_Source;
      Item.Script := Source;
      if Use_Its_Fonts then
         for I in 1 .. Videolib.Subtitles.Scripts.Font_Count (Source) loop
            --  One that is no font is as good as absent; the text then says which font it misses.
            Videolib.Internal.Font_Sets.Add_Memory
              (Item.Fonts, Videolib.Subtitles.Scripts.Font_Data (Source, I), Good);
         end loop;
      end if;
   end Use_Script;

   procedure Use_Pictures (Item : in out Painter; Source : Videolib.Subtitles.Pictures.Picture_Track) is
   begin
      Clear (Item);
      Item.Kind := Picture_Source;
      Item.Pictures := Source;
   end Use_Pictures;

   function Has_Source (Item : Painter) return Boolean is (Item.Kind /= Nothing);

   procedure Add_Font (Item : in out Painter; Data : Byte_Array; Status : out Status_Code) is
      Good : Boolean;
   begin
      Videolib.Internal.Font_Sets.Add_Memory (Item.Fonts, Data, Good);
      Forget (Item);
      Status := (if Good then Ok else Malformed);
   end Add_Font;

   procedure Add_Fonts_In (Item : in out Painter; Path : String) is
   begin
      Videolib.Internal.Font_Sets.Add_Folder (Item.Fonts, Path);
      Forget (Item);
   end Add_Fonts_In;

   procedure Add_System_Fonts (Item : in out Painter) is
   begin
      Videolib.Internal.Font_Sets.Add_System_Folders (Item.Fonts);
      Forget (Item);
   end Add_System_Fonts;

   function Font_Count (Item : Painter) return Natural is (Videolib.Internal.Font_Sets.Count (Item.Fonts));

   function Diagnostics (Item : Painter) return Videolib.Diagnostics.Diagnostic_List is (Item.Diag);

   function Changes_Between (Item : Painter; Earlier, Later : Tick) return Boolean is
      Change : Tick := 0;
      Found  : Boolean := False;
   begin
      case Item.Kind is
         when Nothing =>
            return False;
         when Script_Source =>
            Videolib.Subtitles.Scripts.Next_Change (Item.Script, Earlier, Change, Found);
            return (Found and then Change <= Later)
              or else (Later > Earlier
                       and then (for some I of Videolib.Subtitles.Scripts.Active (Item.Script, Earlier) =>
                                   Videolib.Subtitles.Scripts.Animated (Item.Script, I)));
         when Picture_Source =>
            Videolib.Subtitles.Pictures.Next_Change (Item.Pictures, Earlier, Change, Found);
            return Found and then Change <= Later;
      end case;
   end Changes_Between;

   --  A sample of a colour laid over another. Whole is 255 times the alpha of both together, Under the alpha below.
   function Mixed (Old, Value : Byte; Alpha, Under, Whole : Natural) return Byte is
     (Byte ((Natural (Value) * Alpha * 255 + Natural (Old) * Under * (255 - Alpha) + Whole / 2) / Whole));

   procedure Blend (Picture : in out Layer; X, Y : Natural; Red, Green, Blue, Alpha : Byte) is
      Place : constant Byte_Offset := 4 * (Byte_Offset (Y) * Byte_Offset (Picture.Width) + Byte_Offset (X)) + 1;
      A     : constant Natural := Natural (Alpha);
      Under : Natural;
      Whole : Natural;
   begin
      if A = 0 then
         return;
      end if;
      Picture.First_X := Natural'Min (Picture.First_X, X);
      Picture.First_Y := Natural'Min (Picture.First_Y, Y);
      Picture.Last_X := Integer'Max (Picture.Last_X, X);
      Picture.Last_Y := Integer'Max (Picture.Last_Y, Y);
      declare
         S : Byte_Array renames Picture.Samples.all;
      begin
         Under := Natural (S (Place + 3));
         if Under = 0 or else A = 255 then
            S (Place .. Place + 3) := [Red, Green, Blue, Alpha];
         else
            Whole := A * 255 + Under * (255 - A);
            S (Place) := Mixed (S (Place), Red, A, Under, Whole);
            S (Place + 1) := Mixed (S (Place + 1), Green, A, Under, Whole);
            S (Place + 2) := Mixed (S (Place + 2), Blue, A, Under, Whole);
            S (Place + 3) := Byte ((Whole + 127) / 255);
         end if;
      end;
   end Blend;

   --  Lay a layer over a picture of its size.
   procedure Lay_Over (Picture : in out Imagelib.Image; Source : Layer) is
      Place : Natural;
      From  : Byte_Offset;
      A     : Natural;
      Under : Natural;
      Whole : Natural;
   begin
      for Y in Source.First_Y .. Source.Last_Y loop
         for X in Source.First_X .. Source.Last_X loop
            Place := 4 * (Y * Source.Width + X);
            From := Byte_Offset (Place) + 1;
            A := Natural (Source.Samples (From + 3));
            if A = 255 then
               for I in 0 .. 3 loop
                  Picture.Pixels.Replace_Element (Place + I, Source.Samples (From + Byte_Offset (I)));
               end loop;
            elsif A > 0 then
               Under := Natural (Picture.Pixels.Element (Place + 3));
               Whole := A * 255 + Under * (255 - A);
               for I in 0 .. 2 loop
                  Picture.Pixels.Replace_Element
                    (Place + I, Mixed (Picture.Pixels.Element (Place + I), Source.Samples (From + Byte_Offset (I)),
                                       A, Under, Whole));
               end loop;
               Picture.Pixels.Replace_Element (Place + 3, Byte ((Whole + 127) / 255));
            end if;
         end loop;
      end loop;
   end Lay_Over;

   --  Make the layer clear and of a size.
   procedure Prepare (Item : in out Layer; Width, Height : Positive) is
   begin
      if Item.Samples = null or else Item.Width /= Width or else Item.Height /= Height then
         Free (Item.Samples);
         Item.Width := Width;
         Item.Height := Height;
         Item.Samples := new Byte_Array'(1 .. 4 * Byte_Offset (Width) * Byte_Offset (Height) => 0);
      else
         for Y in Item.First_Y .. Item.Last_Y loop
            declare
               Row : constant Byte_Offset := 4 * Byte_Offset (Y) * Byte_Offset (Width);
            begin
               Item.Samples (Row + 4 * Byte_Offset (Item.First_X) + 1 .. Row + 4 * Byte_Offset (Item.Last_X + 1)) :=
                 [others => 0];
            end;
         end loop;
      end if;
      Item.First_X := Natural'Last;
      Item.First_Y := Natural'Last;
      Item.Last_X := -1;
      Item.Last_Y := -1;
   end Prepare;

   procedure Draw
     (Item    : in out Painter;
      Time    : Tick;
      Picture : in out Imagelib.Image;
      Drawn   : out Boolean;
      Status  : out Status_Code;
      Options : Drawing_Options := Default_Options)
   is
      use type Ada.Strings.Unbounded.Unbounded_String;

      --  Whether what was drawn last looks as it has to now.
      function Is_Same return Boolean is
        (Item.Is_Ready and then Item.Shown.Width = Picture.Width and then Item.Shown.Height = Picture.Height
         and then Item.Ready_Way.Text = Options.Text
         and then Item.Ready_Way.Default_Font = Options.Default_Font
         and then Item.Ready_Way.Text_Scale = Options.Text_Scale
         and then Item.Ready_Way.Forced_Only = Options.Forced_Only
         and then Item.Ready_Way.Video_Height = Options.Video_Height
         and then not Changes_Between (Item, Tick'Min (Time, Item.Ready_Time), Tick'Max (Time, Item.Ready_Time)));
   begin
      Drawn := False;
      Status := Ok;
      if Videolib.Limits.Is_Cancelled (Options.Token) then
         Status := Cancelled;
         return;
      elsif Picture.Width = 0 or else Picture.Height = 0 or else Item.Kind = Nothing then
         return;
      end if;
      if not Is_Same then
         Item.Is_Ready := False;
         Prepare (Item.Shown, Picture.Width, Picture.Height);
         if Item.Kind = Picture_Source then
            Draw_Pictures (Item, Time, Item.Shown, Drawn, Options);
         elsif not Options.Forced_Only then
            Draw_Script (Item, Time, Item.Shown, Drawn, Status, Options);
         end if;
         if Status = Cancelled then
            return;
         end if;
         Item.Ready_Time := Time;
         Item.Ready_Way := Options;
         Item.Ready_Way.Token := Videolib.Limits.No_Token;
         Item.Ready_Drawn := Drawn;
         Item.Ready_Status := Status;
         Item.Is_Ready := True;
      end if;
      Drawn := Item.Ready_Drawn;
      Status := Item.Ready_Status;
      if Drawn and then Status = Ok then
         Lay_Over (Picture, Item.Shown);
      end if;
   end Draw;

   procedure Load_Track
     (Item    : in out Painter;
      Reader  : in out Videolib.Readers.Reader;
      Track   : Track_Id;
      Status  : out Status_Code;
      Service : Positive := 1;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
   is
      Found  : Boolean;
      Kind   : constant Codec_Id :=
        Videolib.Metadata.Find_Track (Videolib.Readers.Inspect (Reader), Track, Found).Codec;
      Script : Videolib.Subtitles.Scripts.Script;
      Track_Pictures : Videolib.Subtitles.Pictures.Picture_Track;
   begin
      Clear (Item);
      if not Found then
         Status := Invalid_Argument;
      elsif Kind in Picture_Subtitle_Codec then
         Videolib.Subtitles.Pictures.Load_Track
           (Reader, Track, Track_Pictures, Status, Service => Service, Bounds => Bounds, Token => Token);
         if Status = Ok then
            Use_Pictures (Item, Track_Pictures);
         end if;
      else
         Videolib.Subtitles.Scripts.Load_Track
           (Reader, Track, Script, Status, Service => Service, Bounds => Bounds, Token => Token);
         if Status = Ok then
            Videolib.Subtitles.Scripts.Add_Fonts (Reader, Script, Status, Bounds);
         end if;
         if Status = Ok then
            Use_Script (Item, Script);
         end if;
      end if;
   end Load_Track;

   procedure Load_File
     (Item    : in out Painter;
      Path    : String;
      Track   : Track_Id;
      Status  : out Status_Code;
      Service : Positive := 1;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
   is
      Reader : Videolib.Readers.Reader;
   begin
      Clear (Item);
      Videolib.Readers.Open_File (Reader, Path, (Require_Video => False, Token => Token, others => <>), Bounds,
                                  Status);
      if Status = Ok then
         Load_Track (Item, Reader, Track, Status, Service, Bounds, Token);
      end if;
      Videolib.Readers.Close (Reader);
   end Load_File;

   procedure Draw_Script
     (Item    : in out Painter;
      Time    : Tick;
      Picture : in out Layer;
      Drawn   : out Boolean;
      Status  : in out Status_Code;
      Options : Drawing_Options) is separate;

   procedure Draw_Pictures
     (Item    : in out Painter;
      Time    : Tick;
      Picture : in out Layer;
      Drawn   : out Boolean;
      Options : Drawing_Options) is separate;

end Videolib.Subtitles.Drawing;
