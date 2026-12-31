-- Test-only shipping metadata. NEVER expose the table through the Data API.
create table qp_private.trade_shipping (
 trade_id uuid primary key references public.trades(id) on delete cascade,
 revision integer not null default 0 check (revision >= 0),
 recipient text, phone text, postal_code text, address1 text, address2 text,
 address_updated_at timestamptz,
 inbound_carrier text, inbound_tracking text, inbound_updated_at timestamptz,
 outbound_carrier text, outbound_tracking text, outbound_updated_at timestamptz,
 check ((recipient is null and phone is null and postal_code is null and address1 is null and address2 is null and address_updated_at is null) or
        (recipient is not null and char_length(recipient) between 1 and 50 and phone is not null and phone ~ '^[0-9]{9,11}$' and postal_code is not null and postal_code ~ '^[0-9]{5}$' and address1 is not null and char_length(address1) between 3 and 200 and address2 is not null and char_length(address2) <= 120 and address_updated_at is not null)),
 check ((inbound_carrier is null and inbound_tracking is null and inbound_updated_at is null) or (inbound_carrier is not null and inbound_tracking is not null and inbound_tracking ~ '^[A-Za-z0-9-]{4,40}$' and inbound_updated_at is not null)),
 check ((outbound_carrier is null and outbound_tracking is null and outbound_updated_at is null) or (outbound_carrier is not null and outbound_tracking is not null and outbound_tracking ~ '^[A-Za-z0-9-]{4,40}$' and outbound_updated_at is not null))
);
alter table qp_private.trade_shipping enable row level security;
revoke all on qp_private.trade_shipping from public, anon, authenticated;

-- Internal projection: callers must first authorize the trade and role. Seller never receives buyer PII or outbound number.
create function qp_private.shipping_snapshot(t public.trades, viewer text)
returns jsonb language plpgsql stable set search_path = '' as $$
declare s qp_private.trade_shipping%rowtype; result jsonb; address_open boolean;
begin
 select * into s from qp_private.trade_shipping where trade_id=t.id;
 address_open := t.inspection_status in ('pending_photo','awaiting_intake','received','inspecting','inspection_passed') and s.outbound_tracking is null;
 result := jsonb_build_object('trade_id',t.id,'trade_status',t.inspection_status,'workflow_revision',t.workflow_revision,'revision',coalesce(s.revision,0),'role',viewer,'test_only',true);
 if viewer in ('buyer','operator') then
  result := result || jsonb_build_object('address',case when s.recipient is not null then jsonb_build_object('recipient',s.recipient,'phone',s.phone,'postal_code',s.postal_code,'address1',s.address1,'address2',s.address2,'updated_at',s.address_updated_at) else null end,
     'outbound',case when s.outbound_tracking is not null then jsonb_build_object('carrier',s.outbound_carrier,'tracking',s.outbound_tracking,'updated_at',s.outbound_updated_at) else null end,
     'can_edit_address',viewer='buyer' and address_open);
 end if;
 if viewer in ('seller','operator') then
  result := result || jsonb_build_object('inbound',case when s.inbound_tracking is not null then jsonb_build_object('carrier',s.inbound_carrier,'tracking',s.inbound_tracking,'updated_at',s.inbound_updated_at) else null end,
     'can_edit_inbound',viewer='seller' and t.inspection_status='awaiting_intake');
 end if;
 if viewer='operator' then
  result := result || jsonb_build_object('can_edit_outbound',t.inspection_status='inspection_passed' and s.recipient is not null,'can_receive',s.inbound_tracking is not null,'can_ship',s.recipient is not null and s.outbound_tracking is not null);
 end if;
 return result;
end $$;
revoke all on function qp_private.shipping_snapshot(public.trades,text) from public,anon,authenticated;

create function qp_private.get_trade_shipping(p_trade_id uuid,p_operator boolean)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare t public.trades%rowtype; viewer text; uid uuid:=auth.uid();
begin
 if p_operator is true then
  perform qp_private.require_operator(); viewer:='operator';
  select * into t from public.trades where id=p_trade_id and preview_match;
 else
  if not qp_private.photo_verified_member() then raise exception using errcode='42501',message='Verified trade member required'; end if;
  select * into t from public.trades where id=p_trade_id and preview_match and (buyer_id=uid or seller_id=uid);
  if found then viewer:=case when t.buyer_id=uid then 'buyer' else 'seller' end; end if;
 end if;
 if t.id is null then raise exception using errcode='42501',message='Trade shipping access required'; end if;
 return qp_private.shipping_snapshot(t,viewer);
end $$;
revoke all on function qp_private.get_trade_shipping(uuid,boolean) from public,anon,authenticated;
grant execute on function qp_private.get_trade_shipping(uuid,boolean) to authenticated;

create function qp_private.save_trade_shipping(p_trade_id uuid,p_expected_revision integer,p_expected_workflow integer,p_kind text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare t public.trades%rowtype; s qp_private.trade_shipping%rowtype; uid uuid:=auth.uid(); viewer text;
 v_recipient text; v_phone text; v_postal text; v_address1 text; v_address2 text; v_carrier text; v_tracking text;
begin
 if p_trade_id is null or p_expected_revision is null or p_expected_revision<0 or p_expected_workflow is null or p_expected_workflow<0 or p_kind is null or p_kind not in ('address','inbound','outbound') or p_payload is null or jsonb_typeof(p_payload)<>'object' or octet_length(p_payload::text)>2500 then
  raise exception using errcode='22023',message='Invalid shipping request'; end if;
 if p_kind='outbound' then
  perform qp_private.require_operator(); viewer:='operator';
  select * into t from public.trades where id=p_trade_id and preview_match for update;
 else
  if not qp_private.photo_verified_member() then raise exception using errcode='42501',message='Verified trade member required'; end if;
  viewer:=case p_kind when 'address' then 'buyer' else 'seller' end;
  select * into t from public.trades where id=p_trade_id and preview_match and ((p_kind='address' and buyer_id=uid) or (p_kind='inbound' and seller_id=uid)) for update;
 end if;
 if t.id is null then raise exception using errcode='42501',message='Trade shipping access required'; end if;
 select * into s from qp_private.trade_shipping where trade_id=t.id;
 if p_expected_revision<>coalesce(s.revision,0) or p_expected_workflow<>t.workflow_revision then raise exception using errcode='40001',message='Shipping or trade changed; refresh'; end if;
 if p_kind='address' then
  if t.inspection_status not in ('pending_photo','awaiting_intake','received','inspecting','inspection_passed') or s.outbound_tracking is not null then raise exception using errcode='22023',message='Address is locked'; end if;
  v_recipient:=btrim(coalesce(p_payload->>'recipient','')); v_phone:=regexp_replace(btrim(coalesce(p_payload->>'phone','')),'[ -]','','g'); v_postal:=btrim(coalesce(p_payload->>'postal_code','')); v_address1:=btrim(coalesce(p_payload->>'address1',''));v_address2:=btrim(coalesce(p_payload->>'address2',''));
  if char_length(v_recipient) not between 1 and 50 or v_phone !~ '^[0-9]{9,11}$' or v_postal !~ '^[0-9]{5}$' or char_length(v_address1) not between 3 and 200 or char_length(v_address2)>120 or concat(v_recipient,v_address1,v_address2) ~ '[[:cntrl:]]' then
   raise exception using errcode='22023',message='Invalid address fields'; end if;
  insert into qp_private.trade_shipping(trade_id,revision,recipient,phone,postal_code,address1,address2,address_updated_at) values(t.id,1,v_recipient,v_phone,v_postal,v_address1,v_address2,clock_timestamp())
  on conflict(trade_id) do update set revision=trade_shipping.revision+1,recipient=excluded.recipient,phone=excluded.phone,postal_code=excluded.postal_code,address1=excluded.address1,address2=excluded.address2,address_updated_at=excluded.address_updated_at;
 else
  v_carrier:=btrim(coalesce(p_payload->>'carrier',''));v_tracking:=btrim(coalesce(p_payload->>'tracking',''));
  if p_kind='inbound' and t.inspection_status<>'awaiting_intake' then raise exception using errcode='22023',message='Inbound entry is closed'; end if;
  if p_kind='outbound' and (t.inspection_status<>'inspection_passed' or s.recipient is null) then raise exception using errcode='22023',message='Inspection and buyer address required'; end if;
  -- Clearing an unsent outbound label reopens the buyer address. No clearing after shipment.
  if p_kind='outbound' and v_carrier='' and v_tracking='' then
   if s.outbound_tracking is not null then update qp_private.trade_shipping set revision=revision+1,outbound_carrier=null,outbound_tracking=null,outbound_updated_at=null where trade_id=t.id; end if;
   return qp_private.shipping_snapshot(t,viewer);
  end if;
  if v_carrier not in ('CJ대한통운','한진택배','롯데택배','우체국택배','로젠택배','CU 편의점택배','GS25 편의점택배','기타') or v_tracking !~ '^[A-Za-z0-9-]{4,40}$' then raise exception using errcode='22023',message='Invalid carrier or tracking'; end if;
  if p_kind='inbound' then
   insert into qp_private.trade_shipping(trade_id,revision,inbound_carrier,inbound_tracking,inbound_updated_at) values(t.id,1,v_carrier,v_tracking,clock_timestamp())
   on conflict(trade_id) do update set revision=trade_shipping.revision+1,inbound_carrier=excluded.inbound_carrier,inbound_tracking=excluded.inbound_tracking,inbound_updated_at=excluded.inbound_updated_at;
  else
   update qp_private.trade_shipping set revision=revision+1,outbound_carrier=v_carrier,outbound_tracking=v_tracking,outbound_updated_at=clock_timestamp() where trade_id=t.id;
  end if;
 end if;
 return qp_private.shipping_snapshot(t,viewer);
end $$;
revoke all on function qp_private.save_trade_shipping(uuid,integer,integer,text,jsonb) from public,anon,authenticated;
grant execute on function qp_private.save_trade_shipping(uuid,integer,integer,text,jsonb) to authenticated;

-- Public RPC wrappers use invoker rights. Private procedures perform all ownership/role checks.
create function public.qp_my_trade_shipping(p_trade_id uuid) returns jsonb language sql stable set search_path = '' as $$ select qp_private.get_trade_shipping(p_trade_id,false) $$;
create function public.qp_operator_trade_shipping(p_trade_id uuid) returns jsonb language sql stable set search_path = '' as $$ select qp_private.get_trade_shipping(p_trade_id,true) $$;
create function public.qp_save_trade_shipping(p_trade_id uuid,p_expected_revision integer,p_expected_workflow integer,p_kind text,p_payload jsonb) returns jsonb language sql set search_path = '' as $$ select qp_private.save_trade_shipping(p_trade_id,p_expected_revision,p_expected_workflow,p_kind,p_payload) $$;
revoke all on function public.qp_my_trade_shipping(uuid),public.qp_operator_trade_shipping(uuid),public.qp_save_trade_shipping(uuid,integer,integer,text,jsonb) from public,anon,authenticated;
grant execute on function public.qp_my_trade_shipping(uuid),public.qp_operator_trade_shipping(uuid),public.qp_save_trade_shipping(uuid,integer,integer,text,jsonb) to authenticated;

-- All workflow callers (including older clients) must meet prerequisite logistics records.
create function qp_private.guard_preview_shipping_transition() returns trigger language plpgsql security definer set search_path = '' as $$
begin
 if new.preview_match and old.inspection_status='awaiting_intake' and new.inspection_status='received' then
  if not exists(select 1 from qp_private.trade_shipping where trade_id=new.id and inbound_tracking is not null) then raise exception using errcode='22023',message='Inbound tracking required before receipt'; end if;
 elsif new.preview_match and old.inspection_status='inspection_passed' and new.inspection_status='shipped' then
  if not exists(select 1 from qp_private.trade_shipping where trade_id=new.id and recipient is not null and outbound_tracking is not null) then raise exception using errcode='22023',message='Buyer address and outbound tracking required before shipment'; end if;
 end if;
 return new;
end $$;
revoke all on function qp_private.guard_preview_shipping_transition() from public,anon,authenticated;
create trigger qp_guard_preview_shipping_transition before update of inspection_status on public.trades for each row execute function qp_private.guard_preview_shipping_transition();
