with Videolib.Frames;
with Videolib.Metadata;
with Videolib.Tracks;

package body Videolib.Thumbnails is


   package TS renames Videolib.Timestamps;

   --  The requested time of a policy, in nanoseconds.
   procedure Target_Of
     (Reader  : Videolib.Readers.Reader;
      Request : Thumbnail_Request;
      Target  : out Tick;
      Status  : out Status_Code)
   is
   begin
      Target := 0;
      case Request.Policy is
         when First_Frame =>
            Status := Ok;
         when At_Time =>
            Target := Request.Time;
            Status := Ok;
         when At_Fraction =>
            if Request.Numerator > Natural_64 (Request.Denominator) then
               Status := Invalid_Argument;
               return;
            end if;
            declare
               Duration : constant TS.Timestamp := Videolib.Readers.Inspect (Reader).Duration;
               Base     : TS.Time_Base;
            begin
               if not Duration.Known or else Duration.Value < 0 then
                  Status := Timestamp_Unavailable;
                  return;
               end if;
               if Request.Numerator = 0 then
                  Status := Ok;
                  return;
               end if;
               --  Duration x N / D floored, exactly: the duration as ticks of N / D nanoseconds, rescaled to
               --  nanoseconds (a time base is in seconds: N / (D x 10^9)).
               Base := TS.Make (Positive_64 (Request.Numerator), Request.Denominator * 1_000_000_000);
               TS.Rescale (Duration.Value, Base, TS.Nanoseconds, Target, Status);
               if Status /= Ok then
                  Status := Invalid_Argument;
               end if;
            end;
      end case;
   exception
      when Constraint_Error =>
         --  D x 10^9 does not fit: the fraction is too fine to express.
         Status := Invalid_Argument;
   end Target_Of;

   procedure Extract
     (Item    : in out Videolib.Seeking.Navigator;
      Reader  : in out Videolib.Readers.Reader;
      Decoder : in out Videolib.Decoders.Decoder;
      Request : Thumbnail_Request;
      Image   : out Imagelib.Image;
      Report  : out Thumbnail_Report;
      Status  : out Status_Code;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
   is
      Frame  : Videolib.Frames.Frame;
      Target : Tick;
      Placed : Videolib.Readers.Seek_Result;
   begin
      Image := (Width => 0, Height => 0, Pixels => <>);
      Report := (others => <>);
      Target_Of (Reader, Request, Target, Status);
      if Status /= Ok then
         return;
      end if;
      if Request.Policy = First_Frame then
         Videolib.Seeking.Step_Forward (Item, Reader, Decoder, Frame, Status, Bounds, Token);
         Report.Exact := True;
      else
         Report.Requested := TS.At_Tick (Target);
         Videolib.Seeking.Seek_Frame (Item, Reader, Decoder, Target, Request.Mode, Frame, Placed, Status, Bounds,
                                      Token);
         Report.Exact := Placed.Exact;
      end if;
      if Status /= Ok then
         return;
      end if;
      Report.Actual := Videolib.Seeking.Frame_Time (Frame);
      Report.Time_Status := (if Report.Actual.Known then Ok else Timestamp_Unavailable);
      if Videolib.Limits.Is_Cancelled (Token) then
         Status := Cancelled;
         return;
      end if;
      if not Request.Filters.Is_Empty then
         declare
            Chain : Videolib.Filters.Chain;
         begin
            Videolib.Filters.Configure (Chain, Request.Filters, Status, Bounds, Token, Workers => 1);
            if Status = Ok then
               Videolib.Filters.Push (Chain, Frame, Status);
            end if;
            if Status = Ok then
               Videolib.Filters.Finish (Chain, Status);
            end if;
            if Status = Ok then
               Videolib.Filters.Pull (Chain, Frame, Status);
            end if;
            if Status /= Ok then
               return;
            end if;
         end;
      end if;
      Videolib.Rendering.Render (Frame, Image, Report.Render, Status, Request.Render, Bounds);
      if Status /= Ok then
         Image := (Width => 0, Height => 0, Pixels => <>);
      end if;
   end Extract;

   --  Open the media with Open_Reader, configure the default video track and extract.
   generic
      with procedure Open_Reader (Reader : in out Videolib.Readers.Reader; Status : out Status_Code);
   procedure Extract_Opened
     (Request : Thumbnail_Request;
      Image   : out Imagelib.Image;
      Report  : out Thumbnail_Report;
      Status  : out Status_Code;
      Bounds  : Videolib.Limits.Limit_Set;
      Token   : Videolib.Limits.Cancellation_Token);

   procedure Extract_Opened
     (Request : Thumbnail_Request;
      Image   : out Imagelib.Image;
      Report  : out Thumbnail_Report;
      Status  : out Status_Code;
      Bounds  : Videolib.Limits.Limit_Set;
      Token   : Videolib.Limits.Cancellation_Token)
   is
      Reader  : Videolib.Readers.Reader;
      Decoder : Videolib.Decoders.Decoder;
      Item    : Videolib.Seeking.Navigator;
      Found   : Boolean;
      Video   : Videolib.Track_Id;
   begin
      Image := (Width => 0, Height => 0, Pixels => <>);
      Report := (others => <>);
      Open_Reader (Reader, Status);
      if Status /= Ok then
         Videolib.Readers.Close (Reader);
         return;
      end if;
      Video := Videolib.Readers.Selected_Video (Reader);
      if Video = Videolib.No_Track then
         Videolib.Readers.Close (Reader);
         Status := Unsupported_Codec;
         return;
      end if;
      declare
         Track : constant Videolib.Tracks.Track_Info :=
           Videolib.Metadata.Find_Track (Videolib.Readers.Inspect (Reader), Video, Found);
      begin
         if Found then
            --  One picture is wanted: helpers would start on pictures nobody needs.
            Videolib.Decoders.Configure
              (Decoder, Track, Videolib.Readers.Container (Reader), Bounds, Status, Token, Workers => 1);
         else
            Status := Unsupported_Codec;
         end if;
      end;
      if Status = Ok then
         Extract (Item, Reader, Decoder, Request, Image, Report, Status, Bounds, Token);
      end if;
      Videolib.Seeking.Forget (Item);
      Videolib.Decoders.Close (Decoder);
      Videolib.Readers.Close (Reader);
   end Extract_Opened;

   procedure Extract_Memory
     (Data    : Byte_Array;
      Request : Thumbnail_Request;
      Image   : out Imagelib.Image;
      Report  : out Thumbnail_Report;
      Status  : out Status_Code;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
   is
      procedure Open_Reader (Reader : in out Videolib.Readers.Reader; Status : out Status_Code) is
      begin
         Videolib.Readers.Open_Memory (Reader, Data, Videolib.Readers.Default_Options, Bounds, Status);
      end Open_Reader;
      procedure Run is new Extract_Opened (Open_Reader);
   begin
      Run (Request, Image, Report, Status, Bounds, Token);
   end Extract_Memory;

   procedure Extract_File
     (Path    : String;
      Request : Thumbnail_Request;
      Image   : out Imagelib.Image;
      Report  : out Thumbnail_Report;
      Status  : out Status_Code;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
   is
      procedure Open_Reader (Reader : in out Videolib.Readers.Reader; Status : out Status_Code) is
      begin
         Videolib.Readers.Open_File (Reader, Path, Videolib.Readers.Default_Options, Bounds, Status);
      end Open_Reader;
      procedure Run is new Extract_Opened (Open_Reader);
   begin
      Run (Request, Image, Report, Status, Bounds, Token);
   end Extract_File;

end Videolib.Thumbnails;
