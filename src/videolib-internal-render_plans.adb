with Videolib.Pixel_Formats;

package body Videolib.Internal.Render_Plans is

   use Videolib.Colour;
   use Videolib.Diagnostics;
   use Videolib.Pixel_Formats;
   use Videolib.Rendering;

   function Tap_For
     (P : Natural; Shift : Natural; Where : Siting; Count : Positive; Filter : Videolib.Rendering.Chroma_Filter)
      return Tap
   is
      K    : constant Natural := P / 2;
      Last : constant Natural := Count - 1;
   begin
      if Shift = 0 then
         return (I0 => P, I1 => P, W0 => 4, W1 => 0);
      elsif Shift = 2 then
         declare
            Own  : constant Natural := P / 4;
            --  How many quarters of a chroma sample the position lies behind sample Own; between them a centred
            --  position is rounded away from the sample's own place.
            Past : constant Integer :=
              (case Where is
                  when Cosited_First  => P mod 4,
                  when Centred        => (case P mod 4 is when 0 => -1, when 1 => 0, when 2 => 0, when others => 1),
                  when Cosited_Second => P mod 4 - 3);
         begin
            if Filter = Nearest_Chroma or else Past = 0 then
               return (I0 => Own, I1 => Own, W0 => 4, W1 => 0);
            elsif Past > 0 then
               return (I0 => Own, I1 => Natural'Min (Own + 1, Last), W0 => 4 - Past, W1 => Past);
            else
               return (I0 => (if Own = 0 then 0 else Own - 1), I1 => Own, W0 => -Past, W1 => 4 + Past);
            end if;
         end;
      elsif Filter = Nearest_Chroma then
         return (I0 => K, I1 => K, W0 => 4, W1 => 0);
      end if;
      case Where is
         when Cosited_First =>
            if P mod 2 = 0 then
               return (I0 => K, I1 => K, W0 => 4, W1 => 0);
            else
               return (I0 => K, I1 => Natural'Min (K + 1, Last), W0 => 2, W1 => 2);
            end if;
         when Centred =>
            if P mod 2 = 0 then
               return (I0 => (if K = 0 then 0 else K - 1), I1 => K, W0 => 1, W1 => 3);
            else
               return (I0 => K, I1 => Natural'Min (K + 1, Last), W0 => 3, W1 => 1);
            end if;
         when Cosited_Second =>
            if P mod 2 = 1 then
               return (I0 => K, I1 => K, W0 => 4, W1 => 0);
            else
               return (I0 => (if K = 0 then 0 else K - 1), I1 => K, W0 => 2, W1 => 2);
            end if;
      end case;
   end Tap_For;

   procedure Sitings (Location : Videolib.Colour.Chroma_Location; Across, Down : out Siting) is
   begin
      case Location is
         when Unknown_Location | Left_Location =>
            Across := Cosited_First;
            Down := Centred;
         when Center_Location =>
            Across := Centred;
            Down := Centred;
         when Top_Left_Location =>
            Across := Cosited_First;
            Down := Cosited_First;
         when Top_Location =>
            Across := Centred;
            Down := Cosited_First;
         when Bottom_Left_Location =>
            Across := Cosited_First;
            Down := Cosited_Second;
         when Bottom_Location =>
            Across := Centred;
            Down := Cosited_Second;
      end case;
   end Sitings;

   --  The frame's metadata with the caller's values in place of its own.
   function Overridden (Own : Colour_Description; Caller : Colour_Description) return Colour_Description is
      R : Colour_Description := Own;
   begin
      if Caller.Sample_Range /= Unknown_Range then
         R.Sample_Range := Caller.Sample_Range;
         R.Range_Source := From_Caller;
      end if;
      if Caller.Matrix /= Unknown_Matrix then
         R.Matrix := Caller.Matrix;
         R.Matrix_Source := From_Caller;
      end if;
      if Caller.Primaries /= Unknown_Primaries then
         R.Primaries := Caller.Primaries;
         R.Primaries_Source := From_Caller;
      end if;
      if Caller.Transfer /= Unknown_Transfer then
         R.Transfer := Caller.Transfer;
         R.Transfer_Source := From_Caller;
      end if;
      if Caller.Location /= Unknown_Location then
         R.Location := Caller.Location;
         R.Location_Source := From_Caller;
      end if;
      return R;
   end Overridden;

   procedure Fail (Report : in out Render_Report; Code : Diagnostic_Code; Detail : String) is
   begin
      Add (Report.Diagnostics, Code, Error, Detail);
   end Fail;

   procedure Prepare
     (Info    : Videolib.Frames.Frame_Info;
      Options : Videolib.Rendering.Render_Options;
      Wide    : Boolean;
      Item    : in out Plan;
      Report  : in out Videolib.Rendering.Render_Report;
      Status  : out Status_Code)
   is
      Format : constant Pixel_Format := Info.Layout.Format;
      Is_RGB : constant Boolean := not Is_YCbCr (Format);
   begin
      Status := Ok;
      Item.Mapped := False;
      if Info.Interlaced then
         if Options.Interlace = Refuse_Interlaced then
            Fail (Report, Render_Interlaced, "interlaced picture: deinterlace it first (Videolib.Filters)");
            Status := Unsupported_Feature;
            return;
         end if;
         Add (Report.Diagnostics, Render_Interlaced, Warning, "interlaced picture rendered with interleaved fields");
      end if;

      --  Colour.
      Item.Desc := Overridden (Info.Colour, Options.Colour);
      Item.Desc := Resolve (Item.Desc, Info.Layout.Height, Is_RGB, Report.Diagnostics);
      if Is_HDR (Item.Desc.Transfer) and then not Wide then
         case Options.HDR is
            when Refuse_HDR =>
               Fail (Report, Render_HDR, "HDR transfer refused by the caller");
               Status := Unsupported_Feature;
               return;
            when Keep_HDR =>
               Add (Report.Diagnostics, Render_HDR, Warning, "HDR transfer rendered without tone mapping");
            when Tone_Map_HDR =>
               Item.Mapped := True;
               Add (Report.Diagnostics, Render_HDR, Information, "HDR transfer tone mapped to standard range");
               if Item.Desc.Primaries = Unknown_Primaries then
                  Item.Desc.Primaries := BT2020_Primaries;
                  Item.Desc.Primaries_Source := Assumed;
                  Add (Report.Diagnostics, Colour_Assumed, Information, "primaries: BT.2020 assumed");
               end if;
               Tone_Curves.Prepare
                 (Item.Curve, Item.Desc.Transfer, Item.Desc.Primaries,
                  Tone_Curves.Peak_Of (Item.Desc.Transfer, Info.Light));
         end case;
      end if;
      if Item.Desc.Primaries not in Unknown_Primaries | BT709_Primaries
        and then not (Item.Mapped and then Tone_Curves.Converts (Item.Desc.Primaries))
      then
         Add (Report.Diagnostics, Render_Primaries_Kept, Information, "primaries kept: no gamut conversion");
      end if;
      declare
         --  A gray picture has no colour differences: only its range matters.
         For_Prepare : Colour_Description := Item.Desc;
      begin
         if Is_Gray (Format) then
            For_Prepare.Matrix := BT601_Matrix;
         end if;
         Prepare (For_Prepare, Info.Layout.Bit_Depth, True, Item.Conv, Status,
                  Peak => (if Wide then 65_535 elsif Item.Mapped then Tone_Curves.Highest_Code
                           else 255));
      end;
      if Status /= Ok then
         Fail (Report, Colour_Unsupported, "matrix coefficients not converted");
         Status := Unsupported_Feature;
         return;
      end if;
      Report.Colour := Item.Desc;
   end Prepare;

end Videolib.Internal.Render_Plans;
