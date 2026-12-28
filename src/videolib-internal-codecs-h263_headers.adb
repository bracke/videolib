with Interfaces;

package body Videolib.Internal.Codecs.H263_Headers is

   use Interfaces;
   use MPEG4_Bits;
   use MPEG4_Headers;

   type Size is record
      Width, Height : Natural;
   end record;

   --  Source formats 1 to 5, and those of Sorenson from code 2 on.
   Standard_Sizes : constant array (1 .. 5) of Size :=
     [(128, 96), (176, 144), (352, 288), (704, 576), (1_408, 1_152)];
   Sorenson_Sizes : constant array (2 .. 6) of Size := [(352, 288), (176, 144), (128, 96), (320, 240), (160, 120)];

   --  Pixel aspect ratios (Table 5).
   Aspects : constant array (1 .. 5) of Size := [(1, 1), (12, 11), (10, 11), (16, 11), (40, 33)];

   procedure Read_Header
     (S      : in out MPEG4_Bits.Bit_Source;
      Form   : Dialect;
      Item   : in out Picture_Header;
      Found  : out Boolean;
      Report : out MPEG4_Headers.Fault_Report)
   is
      Next   : Picture_Header :=
        (Known => True, Width => Item.Width, Height => Item.Height, Aspect_Known => Item.Aspect_Known,
         Aspect_Width => Item.Aspect_Width, Aspect_Height => Item.Aspect_Height, Modes => Item.Modes,
         Own_Clock => Item.Own_Clock, others => <>);

      procedure Refuse (Text : String) is
      begin
         if Report.Fault = None then
            Report := (Not_Supported, Text & [1 .. Report.Reason'Length - Text'Length => ' ']);
         end if;
      end Refuse;

      procedure Damage (Text : String) is
      begin
         if Report.Fault = None then
            Report := (Damaged, Text & [1 .. Report.Reason'Length - Text'Length => ' ']);
         end if;
      end Damage;

      procedure Set_Aspect (Width, Height : Natural) is
      begin
         Next.Aspect_Known := Width > 0 and then Height > 0;
         if Next.Aspect_Known then
            Next.Aspect_Width := Width;
            Next.Aspect_Height := Height;
         end if;
      end Set_Aspect;

      --  A pixel aspect ratio code, Extra having the ratio of code 15.
      procedure Read_Aspect (Code : Natural) is
         Width : Natural;
      begin
         if Code = 15 then
            Width := Read (S, 8);
            Set_Aspect (Width, Read (S, 8));
         elsif Code in Aspects'Range then
            Set_Aspect (Aspects (Code).Width, Aspects (Code).Height);
         else
            Next.Aspect_Known := False;
         end if;
      end Read_Aspect;

      procedure Set_Size (Format : Natural) is
      begin
         if Format in Standard_Sizes'Range then
            Next.Width := Standard_Sizes (Format).Width;
            Next.Height := Standard_Sizes (Format).Height;
            Set_Aspect (12, 11);
         else
            Damage ("reserved picture format");
         end if;
      end Set_Size;

      --  PLUSPTYPE and what depends on it, up to the quantizer.
      procedure Read_Extended is
         Update : constant Natural := Read (S, 3);
         Format : Natural := 0;
         Kind   : Natural;
      begin
         if Update > 1 or else (Update = 0 and then not Item.Known) then
            Damage ("incomplete extended header");
            return;
         elsif Update = 1 then
            Next.Modes := (others => <>);
            Format := Read (S, 3);
            Next.Own_Clock := Flag (S);
            Next.Modes.Free_Vectors := Flag (S);
            if Flag (S) then
               Refuse ("arithmetic coding");
            end if;
            Next.Modes.Overlapped := Flag (S);
            Next.Modes.Advanced_Intra := Flag (S);
            Next.Modes.Filtered := Flag (S);
            Next.Modes.Slices := Flag (S);
            if Flag (S) then
               Refuse ("reference picture selection");
            end if;
            if Flag (S) then
               Refuse ("independent segments");
            end if;
            Next.Modes.Two_Tables := Flag (S);
            Next.Modes.Fine_Quantizer := Flag (S);
            Skip (S, 4);
         end if;
         Kind := Read (S, 3);
         case Kind is
            when 0      => Next.Intra := True;
            when 1      => null;
            when 2      => Next.Twin := Improved;
            when 3 .. 5 => Refuse ("scalability");
            when others =>
               if Form = ZyGo and then Kind = 7 then
                  --  An intra picture coded in a way of its own, which nobody described.
                  Refuse ("ZyGo's own intra pictures");
               else
                  Damage ("reserved picture type");
               end if;
         end case;
         if Flag (S) then
            Refuse ("reference picture resampling");
         end if;
         if Flag (S) then
            Refuse ("reduced-resolution update");
         end if;
         Next.Rounding := Read (S, 1);
         Skip (S, 3);
         Next.Multipoint := Flag (S);
         if Next.Multipoint then
            Skip (S, 2);
         end if;
         if Update = 1 then
            if Format = 6 then
               declare
                  Aspect : constant Natural := Read (S, 4);
               begin
                  Next.Width := 4 * (Read (S, 9) + 1);
                  Skip (S, 1);
                  Next.Height := 4 * Read (S, 9);
                  Read_Aspect (Aspect);
               end;
            else
               Set_Size (Format);
            end if;
            if Next.Own_Clock then
               Skip (S, 8);
            end if;
         end if;
         if Next.Own_Clock then
            Next.Time := Next.Time + 256 * Read (S, 2);
         end if;
         if Update = 1 then
            if Next.Modes.Free_Vectors and then not Flag (S) then
               Skip (S, 1);
            end if;
            if Next.Modes.Slices then
               Next.Modes.Rectangular := Flag (S);
               Skip (S, 1);
            end if;
         end if;
         Next.Quantizer := Read (S, 5);
      end Read_Extended;

      --  The second byte of an Intel header, and its own picture sizes.
      procedure Read_Intel_Extension is
         Format : constant Natural := Read (S, 3);
      begin
         Skip (S, 2);
         Next.Modes.Filtered := Flag (S);
         Skip (S, 1);
         if Flag (S) then
            Next.Twin := Plain_Intel;
         end if;
         Skip (S, 10);
         if Format = 6 then
            declare
               Aspect : constant Natural := Read (S, 4);
            begin
               --  The size to show: the container knows the coded one.
               Skip (S, 19);
               Next.Width := 0;
               Next.Height := 0;
               Read_Aspect (Aspect);
            end;
         elsif Format in 1 .. 5 then
            Set_Size (Format);
         else
            Damage ("reserved picture format");
         end if;
      end Read_Intel_Extension;

      procedure Read_Standard is
         Format : Natural;
      begin
         Next.Time := Read (S, 8);
         if not Flag (S) or else Flag (S) then
            Damage ("not an H.263 picture");
            return;
         end if;
         Skip (S, 3);
         Format := Read (S, 3);
         if Format = 7 and then Form /= Intel then
            Read_Extended;
         else
            Next.Modes := (others => <>);
            Next.Own_Clock := False;
            Next.Intra := not Flag (S);
            Next.Modes.Long_Vectors := Flag (S);
            if Flag (S) then
               Refuse ("arithmetic coding");
            end if;
            Next.Modes.Overlapped := Flag (S);
            if Flag (S) then
               Next.Twin := Plain;
            end if;
            if Format = 7 then
               Read_Intel_Extension;
            elsif Format = 6 and then Form = Standard then
               --  Used by some encoders for sizes that only the container knows.
               Next.Width := 0;
               Next.Height := 0;
            else
               Set_Size (Format);
            end if;
            Next.Quantizer := Read (S, 5);
            Next.Multipoint := Flag (S);
            if Next.Multipoint then
               Skip (S, 2);
            end if;
         end if;
         if Next.Intra then
            --  A twin is only possible in predicted pictures.
            Next.Twin := No_Twin;
         end if;
         if Next.Twin /= No_Twin then
            Next.Twin_Time := Read (S, (if Next.Own_Clock then 5 else 3));
            Next.Twin_Scale := 5 + Read (S, 2);
         end if;
      end Read_Standard;

      procedure Read_Sorenson is
         Format : Natural;
         Kind   : Natural;
      begin
         Next.Sized_Levels := Read (S, 5) = Natural'(1);
         Next.Time := Read (S, 8);
         Next.Modes := (others => <>);
         Format := Read (S, 3);
         case Format is
            when 0 | 1 =>
               Next.Width := Read (S, 8 * (Format + 1));
               Next.Height := Read (S, 8 * (Format + 1));
            when Sorenson_Sizes'Range =>
               Next.Width := Sorenson_Sizes (Format).Width;
               Next.Height := Sorenson_Sizes (Format).Height;
            when others =>
               Damage ("reserved picture format");
         end case;
         Kind := Read (S, 2);
         Next.Intra := Kind = 0;
         Next.Disposable := Kind = 2;
         if Kind = 3 then
            Damage ("reserved picture type");
         end if;
         Skip (S, 1);
         Next.Quantizer := Read (S, 5);
      end Read_Sorenson;
   begin
      Report := (others => <>);
      Align (S);
      loop
         if Form = Sorenson then
            --  17 bits and a version of 0 or 1.
            Found := Peek (S, 21) = 2 ** 4;
            exit when Found;
         else
            Found := Peek (S, 22) = 2 ** 5;
            exit when Found;
         end if;
         if Left (S) < 32 then
            return;
         end if;
         Skip (S, 8);
      end loop;
      if Form = Sorenson then
         Skip (S, 17);
         Read_Sorenson;
      else
         Skip (S, 22);
         Read_Standard;
      end if;
      --  PEI and PSUPP.
      while not S.Overrun and then Flag (S) loop
         Skip (S, 8);
      end loop;
      if S.Overrun or else Next.Quantizer = 0
        or else (Form = Sorenson and then (Next.Width = 0 or else Next.Height = 0))
      then
         Damage ("damaged picture header");
      end if;
      if Report.Fault = None then
         Item := Next;
      end if;
   end Read_Header;

end Videolib.Internal.Codecs.H263_Headers;
