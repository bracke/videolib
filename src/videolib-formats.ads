with Ada.Strings.Unbounded;
with Videolib.Limits;
with Videolib.Metadata;

package Videolib.Formats is

   --  @summary
   --  Bounded, extension-independent container detection and one-call probing.
   --  @description
   --  Detect looks only at the first bytes and decodes no payload. A format is recognised only by its
   --  signature with enough structure checked to avoid coincidental matches: RIFF with the AVI form, an EBML
   --  header whose DocType is "matroska" or "webm", an ISO BMFF ftyp box (QuickTime when the major brand is
   --  "qt  ") or a QuickTime top-level atom sequence, the GIF signature, DKIF version 0 with a 32-byte
   --  header, the YUV4MPEG2 tag, an Ogg page, the signature of Flash video version 1, the header of an ASF file,
   --  the first fields of an RCV file, and the packets of MPEG transport and program streams. When the bytes end
   --  before a decision is possible Detect answers Need_Input, not Unknown_Format.

   --  The number of bytes Detect needs at most to decide (more help only EBML headers with long fields).
   Detect_Window : constant := 4_096;

   --  Recognise a container from its first bytes.
   --  @param Data The first bytes of the input (up to Detect_Window are examined).
   --  @param Kind The container when Status is Ok; Unknown_Container otherwise.
   --  @param Status Ok, Need_Input (too few bytes to decide) or Unknown_Format.
   procedure Detect (Data : Byte_Array; Kind : out Container_Kind; Status : out Status_Code);

   --  The container conventionally associated with a file name extension, as a caller hint only:
   --  detection never depends on it.
   --  @param Extension The extension with or without the dot, any case ("mkv", ".MP4").
   --  @return The usual container, or Unknown_Container.
   function Extension_Hint (Extension : String) return Container_Kind;

   --  Names of file types, such as extensions.
   type Name_List is array (Positive range <>) of Ada.Strings.Unbounded.Unbounded_String;

   --  The file name extensions of the video files videolib reads, for file dialogs and file associations. They
   --  follow Videolib.Capabilities, and so the formats this build has. Extensions of sound or subtitle files in
   --  the same containers (mka, m4a, mks) are left out. A file with a listed extension may still hold video that
   --  is not supported: Probe_File tells.
   --  @return The extensions, lower case without the dot, each once.
   function Supported_Extensions return Name_List;

   --  Whether Supported_Extensions holds an extension.
   --  @param Extension The extension with or without the dot, any case.
   --  @return True for the listed extensions.
   function Is_Supported_Extension (Extension : String) return Boolean;

   --  The internet media types (MIME types) of the containers videolib reads, with the common unregistered
   --  names beside the registered ones. Y4M and IVF have none. As for extensions, a listed type is no promise
   --  that a given file plays.
   --  @return The media types, lower case, each once.
   function Supported_Media_Types return Name_List;

   --  Whether videolib demultiplexes a container kind at all (see Videolib.Capabilities for codecs).
   --  @param Kind The container.
   --  @return True for the demultiplexed containers.
   function Is_Demultiplexed (Kind : Container_Kind) return Boolean is (Kind in Demuxed_Container);

   --  Open a file, describe it and close it.
   --  @param Path The file.
   --  @param Info The description when Status is Ok.
   --  @param Status As for Videolib.Readers.Open_File.
   --  @param Bounds The limits.
   procedure Probe_File
     (Path   : String;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code;
      Bounds : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits);

   --  Describe bytes held in memory.
   --  @param Data The bytes.
   --  @param Info The description when Status is Ok.
   --  @param Status As for Videolib.Readers.Open_Memory.
   --  @param Bounds The limits.
   procedure Probe_Memory
     (Data   : Byte_Array;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code;
      Bounds : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits);

end Videolib.Formats;
