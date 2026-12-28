with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Headers;

--  @summary
--  Picture headers of Rec. ITU-T H.263 and of the formats that Intel, ZyGo and Sorenson made of it.
package Videolib.Internal.Codecs.H263_Headers is

   type Dialect is (Standard, Intel, ZyGo, Sorenson);

   --  A second picture between the reference and this one, coded with it: not one, that of Annex G, the same with
   --  Intel's codes, or that of Annex M.
   type Twin_Mode is (No_Twin, Plain, Plain_Intel, Improved);

   --  Optional modes. They stay on until a header changes them.
   --  Long_Vectors: Annex D without PLUSPTYPE. Free_Vectors: Annex D with it. Overlapped: Annex F. Advanced_Intra:
   --  Annex I. Filtered: Annex J. Slices, Rectangular: Annex K. Two_Tables: Annex S. Fine_Quantizer: Annex T.
   type Mode_Set is record
      Long_Vectors   : Boolean := False;
      Free_Vectors   : Boolean := False;
      Overlapped     : Boolean := False;
      Advanced_Intra : Boolean := False;
      Filtered       : Boolean := False;
      Slices         : Boolean := False;
      Rectangular    : Boolean := False;
      Two_Tables     : Boolean := False;
      Fine_Quantizer : Boolean := False;
   end record;

   type Picture_Header is record
      Known         : Boolean := False;
      Intra         : Boolean := False;
      --  No later picture refers to this one.
      Disposable    : Boolean := False;
      Width, Height : Natural := 0;
      Aspect_Known  : Boolean := False;
      Aspect_Width  : Positive := 1;
      Aspect_Height : Positive := 1;
      Modes         : Mode_Set;
      --  The time in ticks of the picture clock, modulo 256, or 1024 for a clock of the stream's own.
      Time          : Natural range 0 .. 1_023 := 0;
      Own_Clock     : Boolean := False;
      Rounding      : Natural range 0 .. 1 := 0;
      Quantizer     : Natural range 0 .. 31 := 0;
      Multipoint    : Boolean := False;
      Twin          : Twin_Mode := No_Twin;
      --  TRB: ticks from the reference to the twin; DBQUANT as the numerator of its quantizer's scale in quarters.
      Twin_Time     : Natural range 0 .. 31 := 0;
      Twin_Scale    : Positive range 5 .. 8 := 5;
      --  Sorenson's levels of 7 or 11 bits.
      Sized_Levels  : Boolean := False;
   end record;

   --  Read a picture header from the start code on, looking for that at each byte. Item holds the header before it.
   --  Found is False if there is no start code.
   procedure Read_Header
     (S      : in out MPEG4_Bits.Bit_Source;
      Form   : Dialect;
      Item   : in out Picture_Header;
      Found  : out Boolean;
      Report : out MPEG4_Headers.Fault_Report);

end Videolib.Internal.Codecs.H263_Headers;
