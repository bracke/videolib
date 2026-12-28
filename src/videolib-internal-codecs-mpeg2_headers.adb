package body Videolib.Internal.Codecs.MPEG2_Headers is

   use MPEG4_Bits;
   use MPEG4_Headers;

   --  frame_rate_code (Table 6-4).
   type Rate is record
      Numerator, Denominator : Positive;
   end record;
   Rates : constant array (Positive range 1 .. 8) of Rate :=
     [(24_000, 1_001), (24, 1), (25, 1), (30_000, 1_001), (30, 1), (50, 1), (60_000, 1_001), (60, 1)];

   --  pel_aspect_ratio of MPEG-1: the height of a sample in units of 1 / 10000 of its width.
   Sample_Heights : constant array (Positive range 1 .. 14) of Positive :=
     [10_000, 6_735, 7_031, 7_615, 8_055, 8_437, 8_935, 9_157, 9_815, 10_255, 10_695, 10_950, 11_575, 12_015];

   --  A report of what is wrong, with its reason.
   function Problem (Fault : Header_Fault; Reason : String) return Fault_Report is
     (Fault => Fault, Reason => Reason & [1 .. 40 - Reason'Length => ' ']);

   procedure Read_Matrix (S : in out Bit_Source; Item : out MPEG2_Tables.Weight_Matrix; Valid : in out Boolean) is
   begin
      Item := [others => 0];
      for Place of MPEG2_Tables.Zigzag_Scan loop
         Item (Place) := Read (S, 8);
         Valid := Valid and then Item (Place) > 0;
      end loop;
   end Read_Matrix;

   procedure Read_Sequence (S : in out Bit_Source; Item : out Sequence; Report : out Fault_Report) is
      Code  : Natural;
      Valid : Boolean := True;
   begin
      Report := (others => <>);
      Item := (others => <>);
      Item.Width := Read (S, 12);
      Item.Height := Read (S, 12);
      Item.Aspect_Code := Read (S, 4);
      Code := Read (S, 4);
      if Code in Rates'Range then
         Item.Rate_Numerator := Rates (Code).Numerator;
         Item.Rate_Denominator := Rates (Code).Denominator;
      end if;
      --  bit_rate_value, marker_bit, vbv_buffer_size_value, constrained_parameters_flag.
      Skip (S, 30);
      if Flag (S) then
         Read_Matrix (S, Item.Matrices (0), Valid);
         Item.Matrices (2) := Item.Matrices (0);
      end if;
      if Flag (S) then
         Read_Matrix (S, Item.Matrices (1), Valid);
         Item.Matrices (3) := Item.Matrices (1);
      end if;
      Item.Known := True;
      if S.Overrun or else Item.Width = 0 or else Item.Height = 0 or else not Valid then
         Item.Known := False;
         Report := Problem (Damaged, "damaged sequence header");
      end if;
   end Read_Sequence;

   procedure Read_Group (S : in out Bit_Source; Closed : out Boolean) is
   begin
      Skip (S, 25);
      Closed := Flag (S);
   end Read_Group;

   procedure Read_Picture (S : in out Bit_Source; Item : out Picture_Header; Report : out Fault_Report) is
      Kind : Natural;

      procedure Read_Codes (Direction : Natural) is
         Code : Natural;
      begin
         Item.Full_Sample (Direction) := Flag (S);
         Code := Read (S, 3);
         Item.Codes (Direction) := [others => Code];
      end Read_Codes;
   begin
      Report := (others => <>);
      Item := (others => <>);
      Skip (S, 10);
      Kind := Read (S, 3);
      Skip (S, 16);
      case Kind is
         when 1      => Item.Kind := Intra;
         when 2      => Item.Kind := Predicted;
         when 3      => Item.Kind := Bidirectional;
         when 4      => Item.Kind := DC_Only;
         when others =>
            Report := Problem (Damaged, "unknown picture type");
            return;
      end case;
      if Item.Kind in Predicted | Bidirectional then
         Read_Codes (0);
      end if;
      if Item.Kind = Bidirectional then
         Read_Codes (1);
      end if;
      if S.Overrun then
         Report := Problem (Damaged, "damaged picture header");
      end if;
   end Read_Picture;

   ---------------------------------------------------------------------------------------------------------------
   --  Extensions (Table 6-2).

   procedure Read_Sequence_Extension (S : in out Bit_Source; Item : in out Sequence; Report : in out Fault_Report) is
      Chroma                 : Natural;
      Numerator, Denominator : Natural;
   begin
      Item.Extended := True;
      Skip (S, 8);
      Item.Progressive := Flag (S);
      Chroma := Read (S, 2);
      Item.Width := Item.Width mod 4_096 + 4_096 * Read (S, 2);
      Item.Height := Item.Height mod 4_096 + 4_096 * Read (S, 2);
      --  bit_rate_extension, marker_bit, vbv_buffer_size_extension.
      Skip (S, 21);
      Item.Low_Delay := Flag (S);
      Numerator := Read (S, 2);
      Denominator := Read (S, 5);
      Item.Rate_Numerator := Item.Rate_Numerator * (Numerator + 1);
      Item.Rate_Denominator := Item.Rate_Denominator * (Denominator + 1);
      Item.Half_Chroma := Chroma = 2;
      if S.Overrun or else Chroma = 0 then
         Report := Problem (Damaged, "damaged sequence extension");
      elsif Chroma = 3 then
         --  No profile has it.
         Report := Problem (Not_Supported, "4:4:4 chroma");
      end if;
   end Read_Sequence_Extension;

   procedure Read_Display_Extension (S : in out Bit_Source; Item : in out Sequence) is
      use Videolib.Colour;
      Colour : Colour_Description;
      Width  : Natural;
      Height : Natural;
   begin
      Skip (S, 3);
      if Flag (S) then
         Colour.Primaries := Primaries_From_Code (Read (S, 8));
         Colour.Transfer := Transfer_From_Code (Read (S, 8));
         Colour.Matrix := Matrix_From_Code (Read (S, 8));
         if Colour.Primaries /= Unknown_Primaries then
            Colour.Primaries_Source := From_Codec;
         end if;
         if Colour.Transfer /= Unknown_Transfer then
            Colour.Transfer_Source := From_Codec;
         end if;
         if Colour.Matrix /= Unknown_Matrix then
            Colour.Matrix_Source := From_Codec;
         end if;
      end if;
      Width := Read (S, 14);
      Skip (S, 1);
      Height := Read (S, 14);
      if not S.Overrun then
         Item.Colour := Colour;
         Item.Display_Width := Width;
         Item.Display_Height := Height;
      end if;
   end Read_Display_Extension;

   procedure Read_Matrices (S : in out Bit_Source; Item : in out Sequence; Report : in out Fault_Report) is
      Valid   : Boolean := True;
      Read_In : Matrix_Set := Item.Matrices;
   begin
      if Flag (S) then
         Read_Matrix (S, Read_In (0), Valid);
         Read_In (2) := Read_In (0);
      end if;
      if Flag (S) then
         Read_Matrix (S, Read_In (1), Valid);
         Read_In (3) := Read_In (1);
      end if;
      if Flag (S) then
         Read_Matrix (S, Read_In (2), Valid);
      end if;
      if Flag (S) then
         Read_Matrix (S, Read_In (3), Valid);
      end if;
      if S.Overrun or else not Valid then
         Report := Problem (Damaged, "damaged quantization matrix");
      else
         Item.Matrices := Read_In;
      end if;
   end Read_Matrices;

   procedure Read_Coding_Extension
     (S : in out Bit_Source; Picture : in out Picture_Header; Report : in out Fault_Report)
   is
      Structure : Natural;
   begin
      Picture.Extended := True;
      Picture.Full_Sample := [others => False];
      for Direction in Picture.Codes'Range loop
         for Component in Code_Pair'Range loop
            Picture.Codes (Direction) (Component) := Read (S, 4);
         end loop;
      end loop;
      Picture.DC_Precision := Read (S, 2);
      Structure := Read (S, 2);
      Picture.Top_First := Flag (S);
      Picture.Frame_Only := Flag (S);
      Picture.Concealment := Flag (S);
      Picture.Other_Scale := Flag (S);
      Picture.Other_Coefficients := Flag (S);
      Picture.Other_Scan := Flag (S);
      Picture.Repeat_First := Flag (S);
      Skip (S, 1);
      Picture.Progressive := Flag (S);
      if S.Overrun or else Structure = 0 or else Picture.Kind = DC_Only then
         Report := Problem (Damaged, "damaged picture coding extension");
         return;
      end if;
      Picture.Structure := (case Structure is when 1 => Top_Field, when 2 => Bottom_Field, when others => Whole_Frame);
      if Picture.Structure /= Whole_Frame then
         Picture.Frame_Only := False;
      end if;
   end Read_Coding_Extension;

   procedure Read_Extension
     (S             : in out Bit_Source;
      Item          : in out Sequence;
      Picture       : in out Picture_Header;
      After_Picture : Boolean;
      Report        : out Fault_Report)
   is
      Kind : constant Natural := Read (S, 4);
   begin
      Report := (others => <>);
      case Kind is
         when 1 =>
            if Item.Known and then not After_Picture then
               Read_Sequence_Extension (S, Item, Report);
            end if;
         when 2 =>
            if not After_Picture then
               Read_Display_Extension (S, Item);
            end if;
         when 3 =>
            if After_Picture then
               Read_Matrices (S, Item, Report);
            end if;
         when 5 | 9 | 10 =>
            Report := Problem (Not_Supported, "scalable coding");
         when 8 =>
            if After_Picture then
               Read_Coding_Extension (S, Picture, Report);
            end if;
         when others =>
            --  Copyright, pan and scan, camera parameters and what is reserved.
            null;
      end case;
   end Read_Extension;

   ---------------------------------------------------------------------------------------------------------------

   procedure Sample_Aspect (Item : Sequence; Width, Height : out Natural) is

      function Divisor (A, B : Positive_64) return Positive_64 is
         X : Natural_64 := Natural_64 (A);
         Y : Natural_64 := Natural_64 (B);
         Z : Natural_64;
      begin
         while Y > 0 loop
            Z := X mod Y;
            X := Y;
            Y := Z;
         end loop;
         return Positive_64 (X);
      end Divisor;

      --  Width : Height is A : B.
      procedure Set (A, B : Positive_64) is
         Common : constant Positive_64 := Divisor (A, B);
      begin
         Width := Natural (A / Common);
         Height := Natural (B / Common);
      end Set;

      --  A picture of A : B covers the display.
      procedure Set_Display (A, B : Positive_64) is
         Whole : constant Boolean := Item.Display_Width = 0 or else Item.Display_Height = 0;
      begin
         Set (A * Positive_64 (if Whole then Item.Height else Item.Display_Height),
              B * Positive_64 (if Whole then Item.Width else Item.Display_Width));
      end Set_Display;

   begin
      Width := 0;
      Height := 0;
      if Item.Width = 0 or else Item.Height = 0 then
         return;
      elsif not Item.Extended then
         if Item.Aspect_Code in Sample_Heights'Range then
            Set (10_000, Positive_64 (Sample_Heights (Item.Aspect_Code)));
         end if;
      else
         case Item.Aspect_Code is
            when 1      => Set (1, 1);
            when 2      => Set_Display (4, 3);
            when 3      => Set_Display (16, 9);
            when 4      => Set_Display (221, 100);
            when others => null;
         end case;
      end if;
   end Sample_Aspect;

end Videolib.Internal.Codecs.MPEG2_Headers;
