with Jpeglib.Errors;
with Jpeglib.Images;
with Jpeglib.Results;
with Jpeglib.Streams;

package body Videolib_Fixtures.JPEG is

   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;

   function Picture
     (Width, Height   : Positive;
      Frame           : Natural;
      Kind            : Picture_Kind := Colour_Picture;
      Subsampling     : Jpeglib.Encoding.Chroma_Subsampling := Jpeglib.Encoding.Subsampling_420;
      Progressive     : Boolean := False;
      Quality         : Positive := 90;
      Kind_Of_Pattern : Pattern := Gradient) return Byte_Array
   is
      Output  : constant Jpeglib.Streams.Byte_Array_Access :=
        new Jpeglib.Streams.Byte_Array (1 .. Width * Height * 8 + 65_536);
      Target  : aliased Jpeglib.Streams.Fixed_Buffer_Destination;
      Encoder : Jpeglib.Encoding.Encoder;
      Step    : Jpeglib.Results.Result;
      Options : constant Jpeglib.Encoding.Options :=
        (Quality     => Quality,
         Progressive => (if Progressive then Jpeglib.Encoding.Balanced_Progressive
                         else Jpeglib.Encoding.No_Progressive),
         Subsampling => Subsampling,
         --  The Annex K tables lack codes for 12-bit coefficients.
         Optimize_Huffman => Kind = Twelve_Bit_Picture,
         others      => <>);
   begin
      Jpeglib.Streams.Open (Target, Output);
      Jpeglib.Encoding.Initialize (Encoder, Target'Access, Options);
      case Kind is
         when Colour_Picture | Gray_Picture =>
            declare
               Per    : constant Positive := (if Kind = Gray_Picture then 1 else 3);
               Pixels : constant Jpeglib.Streams.Byte_Array_Access :=
                 new Jpeglib.Streams.Byte_Array (1 .. Width * Height * Per);
               View   : Jpeglib.Images.Image_View;
            begin
               for Y in 0 .. Height - 1 loop
                  for X in 0 .. Width - 1 loop
                     for C in 1 .. Per loop
                        Pixels ((Y * Width + X) * Per + C) :=
                          Jpeglib.Byte (Sample (Kind_Of_Pattern, C, X, Y, Frame, Width));
                     end loop;
                  end loop;
               end loop;
               View :=
                 (Descriptor => (Width            => Jpeglib.Image_Width (Width),
                                 Height           => Jpeglib.Image_Height (Height),
                                 Format           => (if Kind = Gray_Picture then Jpeglib.Images.Gray_8
                                                      else Jpeglib.Images.RGB_24),
                                 Stride           => Jpeglib.Row_Stride (Width * Per),
                                 Accessible_Bytes => Jpeglib.Byte_Count (Width * Height * Per)),
                  Storage    => Pixels);
               Step := Jpeglib.Encoding.Encode_Image (Encoder, View);
            end;
         when Twelve_Bit_Picture =>
            declare
               Views : Jpeglib.Encoding.Raw_Component_View_Array (1 .. 3);
            begin
               for C in 1 .. 3 loop
                  declare
                     Storage : constant Jpeglib.Streams.Byte_Array_Access :=
                       new Jpeglib.Streams.Byte_Array (1 .. Width * Height * 2);
                  begin
                     for Y in 0 .. Height - 1 loop
                        for X in 0 .. Width - 1 loop
                           declare
                              Value : constant Natural := Deep_Sample (Kind_Of_Pattern, C, X, Y, Frame, Width, 12);
                              At_I  : constant Positive := (Y * Width + X) * 2 + 1;
                           begin
                              Storage (At_I) := Jpeglib.Byte (Value / 256);
                              Storage (At_I + 1) := Jpeglib.Byte (Value mod 256);
                           end;
                        end loop;
                     end loop;
                     Views (Jpeglib.Component_Index (C)) :=
                       (Width            => Width,
                        Height           => Height,
                        Stride           => Jpeglib.Row_Stride (Width * 2),
                        Accessible_Bytes => Jpeglib.Byte_Count (Width * Height * 2),
                        Storage          => Storage);
                  end;
               end loop;
               Step := Jpeglib.Encoding.Encode_Raw_YCbCr_Twelve_Bit (Encoder, Views);
            end;
      end case;
      if not Jpeglib.Results.Succeeded (Step) then
         raise Program_Error with "jpeglib could not encode a fixture picture: "
           & Jpeglib.Errors.Error_Code'Image (Step.First_Error.Code) & " " & Picture_Kind'Image (Kind)
           & " " & Jpeglib.Encoding.Chroma_Subsampling'Image (Subsampling);
      end if;
      Step := Jpeglib.Encoding.Finish (Encoder);
      if not Jpeglib.Results.Succeeded (Step) then
         raise Program_Error with "jpeglib could not finish a fixture picture";
      end if;
      declare
         Count  : constant Natural := Natural (Jpeglib.Streams.Offset (Target));
         Result : Byte_Array (1 .. Ada.Streams.Stream_Element_Offset (Count));
      begin
         for I in 1 .. Count loop
            Result (Ada.Streams.Stream_Element_Offset (I)) := Byte (Output (I));
         end loop;
         Jpeglib.Encoding.Finalize (Encoder);
         return Result;
      end;
   end Picture;

   function Without_Tables (Picture : Byte_Array) return Byte_Array is
      B : Builder;
      P : Ada.Streams.Stream_Element_Offset := Picture'First + 2;
   begin
      Bytes (B, Picture (Picture'First .. Picture'First + 1));
      while P + 3 <= Picture'Last and then Picture (P) = 16#FF# and then Picture (P + 1) /= 16#DA# loop
         declare
            Length : constant Ada.Streams.Stream_Element_Offset :=
              Ada.Streams.Stream_Element_Offset (Picture (P + 2)) * 256
              + Ada.Streams.Stream_Element_Offset (Picture (P + 3));
         begin
            if Picture (P + 1) /= 16#C4# then
               Bytes (B, Picture (P .. P + 1 + Length));
            end if;
            P := P + 2 + Length;
         end;
      end loop;
      Bytes (B, Picture (P .. Picture'Last));
      return To_Array (B);
   end Without_Tables;

   function With_AVI1 (Picture : Byte_Array; Polarity : Natural) return Byte_Array is
      --  APP0 "AVI1": polarity, reserved, two 32-bit sizes (OpenDML MJPEG); zero sizes.
      Segment : Builder;
   begin
      U8 (Segment, 16#FF#);
      U8 (Segment, 16#E0#);
      U16_BE (Segment, 16);
      Text (Segment, "AVI1");
      U8 (Segment, Polarity);
      U8 (Segment, 0);
      U32_BE (Segment, 0);
      U32_BE (Segment, 0);
      return Picture (Picture'First .. Picture'First + 1) & To_Array (Segment)
        & Picture (Picture'First + 2 .. Picture'Last);
   end With_AVI1;

end Videolib_Fixtures.JPEG;
