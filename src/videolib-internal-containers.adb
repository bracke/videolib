with Ada.Unchecked_Deallocation;

package body Videolib.Internal.Containers is

   use type Ada.Streams.Stream_Element_Offset;

   procedure Free_Object is new Ada.Unchecked_Deallocation (Demuxer'Class, Demuxer_Access);

   procedure Free (D : in out Demuxer_Access) is
   begin
      if D /= null then
         D.Close;
         Free_Object (D);
      end if;
   end Free;

   --  Take bytes from Env.Unpacked, as many as there are.
   procedure Read_Unpacked (Env : Environment; Offset : Byte_Count; Buffer : out Byte_Array; Last : out Byte_Offset)
   is
      From : constant Byte_Count := Offset - Unpacked_Base;
      Size : constant Byte_Count := (if Env.Unpacked.Is_Null then 0 else Env.Unpacked.Length);
   begin
      Last := Buffer'First - 1;
      if From < Size then
         Last := Last + Byte_Offset (Byte_Count'Min (Buffer'Length, Size - From));
         Buffer (Buffer'First .. Last) :=
           Env.Unpacked.Data (1 + Byte_Offset (From) .. Byte_Offset (From) + (Last - Buffer'First + 1));
      end if;
      Buffer (Last + 1 .. Buffer'Last) := [others => 0];
   end Read_Unpacked;

   procedure Read_Exact
     (Env    : in out Environment;
      Offset : Byte_Count;
      Buffer : out Byte_Array;
      Status : out Status_Code) is
   begin
      Status := Ok;
      Work_Budget.Charge (Env.Work, Natural_64 (Buffer'Length) + 1, Status);
      if Status /= Ok then
         return;
      end if;
      if Offset >= Unpacked_Base then
         declare
            Last : Byte_Offset;
         begin
            Read_Unpacked (Env, Offset, Buffer, Last);
            Status := (if Last = Buffer'Last then Ok else End_Of_Stream);
         end;
      else
         Videolib.Sources.Read_Exact_At (Env.Source.all, Offset, Buffer, Status);
      end if;
   end Read_Exact;

   procedure Read_Some
     (Env    : in out Environment;
      Offset : Byte_Count;
      Buffer : out Byte_Array;
      Last   : out Byte_Offset;
      Status : out Status_Code) is
   begin
      Last := Buffer'First - 1;
      Status := Ok;
      Work_Budget.Charge (Env.Work, Natural_64 (Buffer'Length) + 1, Status);
      if Status /= Ok then
         return;
      end if;
      if Offset >= Unpacked_Base then
         Read_Unpacked (Env, Offset, Buffer, Last);
      else
         Videolib.Sources.Read_At (Env.Source.all, Offset, Buffer, Last, Status);
      end if;
   end Read_Some;

   procedure Read_Available
     (Env    : in out Environment;
      Offset : Byte_Count;
      Buffer : out Byte_Array;
      Last   : out Byte_Offset;
      Status : out Status_Code)
   is
      Got : Byte_Offset;
   begin
      Read_Some (Env, Offset, Buffer, Last, Status);
      while Status = Ok and then Last in Buffer'First .. Buffer'Last - 1 loop
         Read_Some (Env, Offset + Byte_Count (Last - Buffer'First + 1), Buffer (Last + 1 .. Buffer'Last), Got, Status);
         exit when Got <= Last;
         Last := Got;
      end loop;
      if Status = Need_Input and then Last >= Buffer'First then
         Status := Ok;
      end if;
   end Read_Available;

   procedure Read_Payload
     (Env     : in out Environment;
      Offset  : Byte_Count;
      Length  : Byte_Count;
      Storage : out Buffers.Shared_Buffer;
      Status  : out Status_Code) is
   begin
      Storage := Buffers.Null_Buffer;
      if Length > Env.Bounds.Max_Packet_Bytes then
         Videolib.Diagnostics.Add (Env.Diagnostics, Videolib.Diagnostics.Packet_Limit,
                                   Detail => "packet larger than Max_Packet_Bytes",
                                   Offset => Long_Long_Integer (Offset));
         Status := Over_Limit;
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, Length, Status);
      if Status /= Ok then
         return;
      end if;
      Read_Exact (Env, Offset, Storage.Data.all, Status);
      if Status /= Ok then
         Storage.Clear;
      end if;
   end Read_Payload;

   function Clean_Text (Env : in out Environment; Text : String) return String is
      Max     : constant Natural := Natural (Byte_Count'Min (Env.Bounds.Max_Metadata_Field, 2 ** 24));
      Result  : String (1 .. Natural'Min (Text'Length, Max) * 3 + 3);
      Length  : Natural := 0;
      I       : Natural := Text'First;
      Changed : Boolean := False;

      procedure Put (C : Character) is
      begin
         Length := Length + 1;
         Result (Length) := C;
      end Put;

      procedure Put_Replacement is
      begin
         Put (Character'Val (16#EF#));
         Put (Character'Val (16#BF#));
         Put (Character'Val (16#BD#));
         Changed := True;
      end Put_Replacement;
   begin
      while I <= Text'Last and then Length + 4 <= Max loop
         declare
            B    : constant Natural := Character'Pos (Text (I));
            Need : Natural;
            Code : Natural;
            Ok   : Boolean := True;
         begin
            if B < 16#80# then
               if B = 0 then
                  --  NUL ends a C-style string padding; it is not kept.
                  exit;
               end if;
               Put (Text (I));
               I := I + 1;
            else
               if B in 16#C2# .. 16#DF# then
                  Need := 1;
                  Code := B mod 32;
               elsif B in 16#E0# .. 16#EF# then
                  Need := 2;
                  Code := B mod 16;
               elsif B in 16#F0# .. 16#F4# then
                  Need := 3;
                  Code := B mod 8;
               else
                  Need := 0;
                  Code := 0;
                  Ok := False;
               end if;
               if Ok and then I + Need > Text'Last then
                  Ok := False;
               end if;
               if Ok then
                  for K in 1 .. Need loop
                     declare
                        C : constant Natural := Character'Pos (Text (I + K));
                     begin
                        if C not in 16#80# .. 16#BF# then
                           Ok := False;
                        else
                           Code := Code * 64 + C mod 64;
                        end if;
                     end;
                  end loop;
               end if;
               --  Reject overlong forms, surrogates and values past U+10FFFF.
               if Ok and then ((Need = 2 and then Code < 16#800#) or else (Need = 3 and then Code < 16#1_0000#)
                               or else Code in 16#D800# .. 16#DFFF# or else Code > 16#10_FFFF#)
               then
                  Ok := False;
               end if;
               if Ok then
                  for K in 0 .. Need loop
                     Put (Text (I + K));
                  end loop;
                  I := I + Need + 1;
               else
                  Put_Replacement;
                  I := I + 1;
               end if;
            end if;
         end;
      end loop;
      if I <= Text'Last and then Character'Pos (Text (I)) /= 0 then
         Videolib.Diagnostics.Add (Env.Diagnostics, Videolib.Diagnostics.Field_Truncated, Videolib.Diagnostics.Warning,
                                   "metadata field truncated");
      end if;
      if Changed then
         Videolib.Diagnostics.Add (Env.Diagnostics, Videolib.Diagnostics.Invalid_Utf8_Replaced,
                                   Videolib.Diagnostics.Warning, "invalid UTF-8 replaced");
      end if;
      return Result (1 .. Length);
   end Clean_Text;

end Videolib.Internal.Containers;
