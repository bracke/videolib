with Videolib.Internal.Containers.IVF;

--  @summary
--  RCV demultiplexer: VC-1 pictures behind each other.
--  @description
--  SMPTE ST 421 Annex L: a head with STRUCT_C, the picture size and STRUCT_B, then pictures of all profiles, each with
--  its size, a mark for key pictures and a time in milliseconds. Test files of VC-1 have this form. Packets, seeks and
--  the index are those of IVF files.
package Videolib.Internal.Containers.RCV is

   type RCV_Demuxer is new IVF.IVF_Demuxer with null record;

   overriding procedure Open
     (D      : in out RCV_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code);

end Videolib.Internal.Containers.RCV;
