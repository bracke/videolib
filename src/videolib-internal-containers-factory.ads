--  @summary
--  Creates the demultiplexer for a container kind, or null when there is none.
package Videolib.Internal.Containers.Factory is

   function Create (Kind : Container_Kind) return Demuxer_Access;

end Videolib.Internal.Containers.Factory;
