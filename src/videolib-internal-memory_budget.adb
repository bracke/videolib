package body Videolib.Internal.Memory_Budget is

   protected body Ledger is

      procedure Set_Limit (Value : Byte_Count) is
      begin
         Max := Value;
      end Set_Limit;

      procedure Reserve (Bytes : Byte_Count; Status : out Status_Code) is
      begin
         if Fail_Pending then
            if Fail_Skip = 0 then
               Fail_Pending := False;
               Refusals := Refusals + 1;
               Status := Out_Of_Memory;
               return;
            end if;
            Fail_Skip := Fail_Skip - 1;
         end if;
         if Bytes > Max or else Used > Max - Bytes then
            Refusals := Refusals + 1;
            Status := Over_Limit;
         else
            Used := Used + Bytes;
            High := Byte_Count'Max (High, Used);
            Grants := Grants + 1;
            Status := Ok;
         end if;
      end Reserve;

      procedure Release (Bytes : Byte_Count) is
      begin
         --  Releasing more than is charged is a programming defect.
         if Bytes > Used then
            raise Program_Error with "memory account released more than charged";
         end if;
         Used := Used - Bytes;
      end Release;

      procedure Inject (Skip : Natural) is
      begin
         Fail_Pending := True;
         Fail_Skip := Skip;
      end Inject;

      function Live return Byte_Count is (Used);
      function Peak return Byte_Count is (High);
      function Limit return Byte_Count is (Max);
      function Granted return Natural_64 is (Grants);
      function Refused return Natural_64 is (Refusals);
   end Ledger;

   function Create (Limit : Byte_Count) return Account is
      Result : constant Account := (Shared => Ledgers.Create);
   begin
      Result.Shared.Get.Set_Limit (Limit);
      return Result;
   end Create;

   function Is_Active (Item : Account) return Boolean is (not Item.Shared.Is_Null);

   procedure Reserve (Item : Account; Bytes : Byte_Count; Status : out Status_Code) is
   begin
      if Item.Shared.Is_Null then
         Status := Invalid_State;
      else
         Item.Shared.Get.Reserve (Bytes, Status);
      end if;
   end Reserve;

   procedure Release (Item : Account; Bytes : Byte_Count) is
   begin
      if not Item.Shared.Is_Null and then Bytes > 0 then
         Item.Shared.Get.Release (Bytes);
      end if;
   end Release;

   function Live (Item : Account) return Byte_Count is
     (if Item.Shared.Is_Null then 0 else Item.Shared.Get.Live);

   function Peak (Item : Account) return Byte_Count is
     (if Item.Shared.Is_Null then 0 else Item.Shared.Get.Peak);

   function Limit (Item : Account) return Byte_Count is
     (if Item.Shared.Is_Null then 0 else Item.Shared.Get.Limit);

   procedure Counts (Item : Account; Granted : out Natural_64; Refused : out Natural_64) is
   begin
      if Item.Shared.Is_Null then
         Granted := 0;
         Refused := 0;
      else
         Granted := Item.Shared.Get.Granted;
         Refused := Item.Shared.Get.Refused;
      end if;
   end Counts;

   procedure Tighten (Item : Account; New_Limit : Byte_Count) is
   begin
      if not Item.Shared.Is_Null and then New_Limit < Item.Shared.Get.Limit then
         Item.Shared.Get.Set_Limit (New_Limit);
      end if;
   end Tighten;

   procedure Inject_Failure (Item : Account; Skip : Natural) is
   begin
      if not Item.Shared.Is_Null then
         Item.Shared.Get.Inject (Skip);
      end if;
   end Inject_Failure;

end Videolib.Internal.Memory_Budget;
