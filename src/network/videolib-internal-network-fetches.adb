with Ada.Streams;
with Ada.Strings.Fixed;
with Http_Client.Errors;
with Http_Client.Headers;
with Http_Client.Requests;
with Http_Client.Transports.TCP;
with Http_Client.Types;
with Http_Client.URI;
with Interfaces;
with Videolib.Internal.Network.Addresses;
with Videolib.Internal.Network.Values;

package body Videolib.Internal.Network.Fetches is

   package Rules renames Videolib.Network.Rules;

   use Ada.Strings.Unbounded;
   use type Ada.Real_Time.Time;
   use type Ada.Streams.Stream_Element_Offset;
   use type Http_Client.Errors.Result_Status;

   package Net renames Http_Client;

   --  What a failure of the HTTP client means here.
   function Meaning (S : Net.Errors.Result_Status) return Status_Code is
     (case S is
         when Net.Errors.Ok                                                              => Ok,
         when Net.Errors.Incomplete_Message                                              => Truncated,
         when Net.Errors.Timeout                                                         => Timed_Out,
         when Net.Errors.Cancelled                                                       => Cancelled,
         when Net.Errors.Response_Too_Large | Net.Errors.Header_Too_Large                => Over_Limit,
         when Net.Errors.Invalid_URI | Net.Errors.Invalid_Header | Net.Errors.Invalid_Request => Invalid_Argument,
         when others                                                                     => Io_Error);

   --  Whether trying again may help.
   function Passing (S : Status_Code) return Boolean is (S in Io_Error | Timed_Out | Truncated);

   --  The number that Text is; False when it is none.
   procedure Get_Number (Text : String; Value : out Byte_Count; Good : out Boolean) is
   begin
      Value := 0;
      Good := Text'Length in 1 .. 18 and then (for all C of Text => C in '0' .. '9');
      if Good then
         for C of Text loop
            Value := Value * 10 + Byte_Count (Character'Pos (C) - Character'Pos ('0'));
         end loop;
      end if;
   end Get_Number;

   --  "bytes 100-199/1000" or "bytes 100-199/*".
   procedure Get_Range
     (Text : String; First, Total : out Byte_Count; Has_Total : out Boolean; Good : out Boolean)
   is
      use Ada.Strings.Fixed;
      Start : constant String := "bytes ";
      Dash  : constant Natural := Index (Text, "-");
      Slash : constant Natural := Index (Text, "/");
      Last  : Byte_Count;
   begin
      First := 0;
      Total := 0;
      Has_Total := False;
      Good := Text'Length > Start'Length and then Head (Text, Start'Length) = Start
        and then Dash > Text'First + Start'Length and then Slash > Dash;
      if Good then
         Get_Number (Text (Text'First + Start'Length .. Dash - 1), First, Good);
      end if;
      if Good then
         Get_Number (Text (Dash + 1 .. Slash - 1), Last, Good);
         Good := Good and then Last >= First;
      end if;
      if Good and then Text (Slash + 1 .. Text'Last) /= "*" then
         Get_Number (Text (Slash + 1 .. Text'Last), Total, Good);
         Good := Good and then Total > Last;
         Has_Total := Good;
      end if;
   end Get_Range;

   --  Connect and ask for the bytes from Item.Next on.
   procedure Connect (Item : in out Fetch; Status : out Status_Code) is
      Address : Unbounded_String := Item.Address;
      From    : Unbounded_String := Item.Parent;
      Options : Net.Response_Streams.Streaming_Options := Net.Response_Streams.Default_Streaming_Options;
      Partial : constant Boolean := Item.Next > 0 or else Item.Has_Stop;
      Ignored : Net.Errors.Result_Status;
   begin
      Options.Max_Body_Size_64 := Interfaces.Unsigned_64 (Byte_Count'Last);
      Options.Read_Buffer_Size := 65_536;
      Options.Timeouts :=
        (Connect => Net.Transports.TCP.Timeout_Milliseconds (Integer'Min (Item.Set.Connect_Limit, 3_600) * 1_000),
         Read    => Net.Transports.TCP.Timeout_Milliseconds (Integer'Min (Item.Set.Stall_Limit, 3_600) * 1_000),
         Write   => Net.Transports.TCP.Timeout_Milliseconds (Integer'Min (Item.Set.Stall_Limit, 3_600) * 1_000));
      --  The client keeps those of encrypted connections apart.
      Options.TLS.Timeouts := Options.Timeouts;
      for Hop in 0 .. Item.Set.Max_Redirects loop
         if Videolib.Limits.Is_Cancelled (Item.Token) then
            Status := Cancelled;
            return;
         elsif Addresses.Scheme (To_String (Address)) not in "http" | "https"
           or else not Rules.Allowed (Item.Set, To_String (Address), To_String (Item.Origin), To_String (From))
         then
            Status := Invalid_Argument;
            return;
         end if;
         declare
            Where   : Net.URI.URI_Reference;
            Request : Net.Requests.Request;
            Headers : Net.Headers.Header_List := Net.Headers.Empty;
            S       : Net.Errors.Result_Status := Net.URI.Parse (To_String (Address), Where);

            function Image (Value : Byte_Count) return String is
              (Ada.Strings.Fixed.Trim (Value'Image, Ada.Strings.Both));
         begin
            if S = Net.Errors.Ok and then Partial then
               S := Net.Headers.Set
                 (Headers, "Range",
                  "bytes=" & Image (Item.Next) & "-" & (if Item.Has_Stop then Image (Item.Stop - 1) else ""));
            end if;
            if S = Net.Errors.Ok then
               --  Offsets count the bytes of the resource as it is stored.
               S := Net.Headers.Set (Headers, "Accept-Encoding", "identity");
            end if;
            if S = Net.Errors.Ok then
               S := Net.Requests.Create (Net.Types.GET, Where, Request, Headers);
            end if;
            if S = Net.Errors.Ok then
               S := Net.Response_Streams.Open (Request, Item.Stream, Options);
            end if;
            if S /= Net.Errors.Ok then
               Status := Meaning (S);
               return;
            end if;
         end;
         declare
            Code    : constant Net.Types.Status_Code := Net.Response_Streams.Status_Code (Item.Stream);
            Headers : constant Net.Headers.Header_List := Net.Response_Streams.Headers (Item.Stream);
            Tag     : constant String := Net.Headers.Get (Headers, "ETag");
            Version : constant String :=
              (if Tag'Length > 1 and then Tag (Tag'First) = '"' then Tag
               else Net.Headers.Get (Headers, "Last-Modified"));
            First, Total : Byte_Count;
            Has_Total    : Boolean;
            Good         : Boolean;
         begin
            Item.Date := To_Unbounded_String (Net.Headers.Get (Headers, "Date"));
            if Code in 301 | 302 | 303 | 307 | 308 and then Net.Headers.Contains (Headers, "Location") then
               From := Address;
               Address := To_Unbounded_String
                 (Addresses.Resolve (To_String (Address), Net.Headers.Get (Headers, "Location")));
               Ignored := Net.Response_Streams.Close (Item.Stream);
            elsif Code not in 200 | 206 then
               Ignored := Net.Response_Streams.Close (Item.Stream);
               Status := (if Code >= 500 or else Code in 408 | 429 then Io_Error else Unreadable);
               return;
            else
               if Net.Headers.Contains (Headers, "Content-Encoding")
                 and then Net.Headers.Get (Headers, "Content-Encoding") /= "identity"
               then
                  Status := Unsupported_Feature;
               elsif Item.Tried > 0 and then Version /= To_String (Item.Mark) then
                  --  Another version of the resource: what was read does not go with it.
                  Status := Integrity_Error;
               elsif Code = 206 then
                  Get_Range (Net.Headers.Get (Headers, "Content-Range"), First, Total, Has_Total, Good);
                  Status := (if Good and then First = Item.Next then Ok else Malformed);
                  if Status = Ok then
                     Item.Ranges := True;
                     Item.Has_Total := Has_Total;
                     Item.Total := Total;
                  end if;
               else
                  Get_Number (Net.Headers.Get (Headers, "Content-Length"), Item.Total, Item.Has_Total);
                  Item.Ranges := Net.Headers.Get (Headers, "Accept-Ranges") = "bytes";
                  --  The whole resource from its start.
                  Status := (if Item.Next = 0 then Ok else Not_Seekable);
               end if;
               if Status = Ok then
                  if Item.Has_Total and then (not Item.Has_Stop or else Item.Stop > Item.Total) then
                     Item.Has_Stop := True;
                     Item.Stop := Item.Total;
                  end if;
                  Item.Final := Address;
                  Item.Mark := To_Unbounded_String (Version);
                  Item.Spent := Ada.Real_Time.Time_Span_Zero;
                  Item.Got := 0;
                  Item.Active := True;
               else
                  Ignored := Net.Response_Streams.Close (Item.Stream);
               end if;
               return;
            end if;
         end;
      end loop;
      Status := Over_Limit;
   end Connect;

   --  Connect, trying again as often as the rules allow.
   procedure Connect_Again (Item : in out Fetch; Status : in out Status_Code) is
      Ignored : Net.Errors.Result_Status;
   begin
      while Passing (Status) and then Item.Tried < Item.Set.Retries loop
         Ignored := Net.Response_Streams.Close (Item.Stream);
         Item.Active := False;
         Item.Tried := Item.Tried + 1;
         --  A little longer every time, listening for a cancellation.
         for K in 1 .. 5 * Integer'Min (Item.Tried, 10) loop
            exit when Videolib.Limits.Is_Cancelled (Item.Token);
            delay 0.05;
         end loop;
         Connect (Item, Status);
      end loop;
      if Status /= Ok then
         Close (Item);
      end if;
   end Connect_Again;

   procedure Open
     (Item    : in out Fetch;
      Address : String;
      Set     : Videolib.Network.Rules.Rule_Set;
      Status  : out Videolib.Status_Code;
      Origin  : String := "";
      Parent  : String := "";
      From    : Videolib.Byte_Count := 0;
      Count   : Videolib.Byte_Count := 0;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token) is
   begin
      Close (Item);
      if Count > Byte_Count'Last - From then
         Status := Invalid_Argument;
         return;
      end if;
      Item.Set := Set;
      Item.Token := Token;
      Item.Address := To_Unbounded_String (Address);
      Item.Origin := To_Unbounded_String (if Origin = "" then Address else Origin);
      Item.Parent := To_Unbounded_String (Parent);
      Item.Final := Item.Address;
      Item.Mark := Null_Unbounded_String;
      Item.Next := From;
      Item.Has_Stop := Count > 0;
      Item.Stop := From + Count;
      Item.Has_Total := False;
      Item.Total := 0;
      Item.Ranges := False;
      Item.Tried := 0;
      Connect (Item, Status);
      if Passing (Status) then
         --  Nothing was read yet, so any version will do.
         for Turn in 1 .. Set.Retries loop
            exit when not Passing (Status) or else Videolib.Limits.Is_Cancelled (Token);
            delay 0.1 * Turn;
            Connect (Item, Status);
         end loop;
      end if;
      if Status /= Ok then
         Close (Item);
      end if;
   end Open;

   procedure Read
     (Item   : in out Fetch;
      Buffer : out Videolib.Byte_Array;
      Last   : out Videolib.Byte_Offset;
      Status : out Videolib.Status_Code)
   is
      use type Ada.Real_Time.Time_Span;
      Wanted : Byte_Offset;
      Result : Net.Errors.Result_Status;
      Asked  : Ada.Real_Time.Time;
      Window : constant Ada.Real_Time.Time_Span := Ada.Real_Time.Seconds (Integer'Min (Item.Set.Stall_Limit, 3_600));
   begin
      Last := Buffer'First - 1;
      if not Item.Active then
         Status := Invalid_State;
         return;
      end if;
      loop
         if Videolib.Limits.Is_Cancelled (Item.Token) then
            Close (Item);
            Status := Cancelled;
            return;
         elsif Buffer'Length = 0 or else (Item.Has_Stop and then Item.Next >= Item.Stop) then
            Status := Ok;
            return;
         end if;
         Wanted := Buffer'Length;
         if Item.Has_Stop then
            Wanted := Byte_Offset (Byte_Count'Min (Byte_Count (Wanted), Item.Stop - Item.Next));
         end if;
         Asked := Ada.Real_Time.Clock;
         Result := Net.Response_Streams.Read_Some
           (Item.Stream, Buffer (Buffer'First .. Buffer'First + Wanted - 1), Last);
         if Result = Net.Errors.Ok and then Last >= Buffer'First then
            declare
               Count : constant Byte_Count := Byte_Count (Last - Buffer'First + 1);
            begin
               Item.Next := Item.Next + Count;
               Item.Got := Item.Got + Count;
               Item.Spent := Item.Spent + (Ada.Real_Time.Clock - Asked);
               Status := Ok;
               if Item.Spent < Window then
                  return;
               elsif Item.Got >= Byte_Count (Item.Set.Least_Speed) * Byte_Count (Item.Set.Stall_Limit) then
                  Item.Spent := Ada.Real_Time.Time_Span_Zero;
                  Item.Got := 0;
                  --  It goes well again: what failed earlier no longer counts.
                  Item.Tried := 0;
                  return;
               end if;
               --  Too slow: the transfer ends, and what came last is not given out.
               Close (Item);
               Last := Buffer'First - 1;
               Status := Timed_Out;
               return;
            end;
         elsif Result in Net.Errors.Ok | Net.Errors.End_Of_Stream then
            if not Item.Has_Stop then
               --  Its size was not known: this is the end.
               Last := Buffer'First - 1;
               Status := Ok;
               return;
            end if;
            Status := Truncated;
         else
            --  The client reports a wait that was too long as a failed read. On Windows, GNAT.Sockets makes the limits
            --  of sockets half a second shorter.
            Status := (if Result = Net.Errors.Read_Failed
                         and then Ada.Real_Time.Clock - Asked >= Window - Ada.Real_Time.Milliseconds (600)
                       then Timed_Out else Meaning (Result));
         end if;
         Last := Buffer'First - 1;
         if not Passing (Status) or else not Item.Ranges or else Length (Item.Mark) = 0
           or else Item.Tried >= Item.Set.Retries
         then
            Close (Item);
            return;
         end if;
         Connect_Again (Item, Status);
         if Status /= Ok then
            return;
         end if;
      end loop;
   end Read;

   procedure Close (Item : in out Fetch) is
      Ignored : Net.Errors.Result_Status;
   begin
      if Net.Response_Streams.Is_Open (Item.Stream) then
         Ignored := Net.Response_Streams.Close (Item.Stream);
      end if;
      Item.Active := False;
   end Close;

   function Is_Open (Item : Fetch) return Boolean is (Item.Active);
   function Final_Address (Item : Fetch) return String is (To_String (Item.Final));
   function Size_Known (Item : Fetch) return Boolean is (Item.Has_Total);
   function Size (Item : Fetch) return Videolib.Byte_Count is (Item.Total);
   function Serves_Ranges (Item : Fetch) return Boolean is (Item.Ranges);
   function Position (Item : Fetch) return Videolib.Byte_Count is (Item.Next);
   function Two_Digits (Value : Natural) return String is
     [Character'Val (Character'Pos ('0') + Value / 10), Character'Val (Character'Pos ('0') + Value mod 10)];

   procedure Get_Date (Item : Fetch; Time : out Videolib.Tick; Known : out Boolean) is
      Text  : constant String := To_String (Item.Date);
      Month : Natural;
   begin
      --  Sun, 06 Nov 1994 08:49:37 GMT (RFC 9110, 5.6.7); the older forms are no longer sent.
      Time := 0;
      Known := Text'Length = 29 and then Text (4) = ',' and then Text (27 .. 29) = "GMT";
      if Known then
         Month := Ada.Strings.Fixed.Index ("JanFebMarAprMayJunJulAugSepOctNovDec", Text (9 .. 11));
         Known := Month mod 3 = 1;
         if Known then
            Values.Get_Date
              (Text (13 .. 16) & "-" & Two_Digits (Month / 3 + 1)
               & "-" & Text (6 .. 7) & "T" & Text (18 .. 25) & "Z", Time, Known);
         end if;
      end if;
   end Get_Date;

   function Version (Item : Fetch) return String is (To_String (Item.Mark));

end Videolib.Internal.Network.Fetches;
