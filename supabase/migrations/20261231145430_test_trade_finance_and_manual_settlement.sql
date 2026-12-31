-- TEST ONLY: no payment provider, card, bank, external transfer, or real financial transaction.
create table qp_private.trade_finance (
 trade_id uuid primary key references public.trades(id) on delete cascade,
 revision integer not null check (revision > 0),
 state text not null check (state in ('paid','refund_requested','refunded','cancelled')),
 buyer_total bigint not null check (buyer_total > 0),
 seller_total bigint not null check (seller_total >= 0 and seller_total <= buyer_total),
 paid_at timestamptz, cancelled_at timestamptz,
 refund_requested_at timestamptz, refund_reason text check (char_length(refund_reason)<=300),
 refund_resolved_at timestamptz, refund_note text check (char_length(refund_note)<=300),
 refunded_at timestamptz, settled_at timestamptz,
 check ((state='cancelled' and paid_at is null and cancelled_at is not null) or (state<>'cancelled' and paid_at is not null and cancelled_at is null)),
 check (state<>'refund_requested' or (refund_requested_at is not null and refund_resolved_at is null and refund_reason is not null)),
 check ((state='refunded')=(refunded_at is not null)),
 check (settled_at is null or state='paid')
);
create table qp_private.trade_finance_events (
 trade_id uuid not null references public.trades(id) on delete cascade,
 revision integer not null check (revision>0), actor_id uuid not null,
 action text not null check (action in ('pay','cancel_unpaid','request_refund','approve_refund','reject_refund','operator_refund','record_settlement')),
 previous_state text not null, next_state text not null,
 amount bigint not null check(amount>=0), note text check(char_length(note)<=300), created_at timestamptz not null default clock_timestamp(),
 primary key(trade_id,revision)
);
alter table qp_private.trade_finance enable row level security;
alter table qp_private.trade_finance_events enable row level security;
revoke all on qp_private.trade_finance,qp_private.trade_finance_events from public,anon,authenticated;

-- Non-exposed helpers; no direct execution by end users.
create function qp_private.preview_trade_paid(p_trade_id uuid) returns boolean language sql stable set search_path='' as $$
 select exists(select 1 from qp_private.trade_finance f where f.trade_id=p_trade_id and f.state='paid')
$$;
revoke all on function qp_private.preview_trade_paid(uuid) from public,anon,authenticated;

create function qp_private.finance_snapshot(t public.trades,viewer text) returns jsonb language plpgsql stable set search_path='' as $$
declare f qp_private.trade_finance%rowtype; state text; settlement text; pre_ship boolean; buyer_total bigint; seller_total bigint; result jsonb; events jsonb;
begin
 select * into f from qp_private.trade_finance where trade_id=t.id;
 state:=coalesce(f.state,'awaiting_payment');
 buyer_total:=t.price::bigint+t.buyer_inspection_fee+t.buyer_shipping_fee;
 seller_total:=t.price::bigint-t.seller_inspection_fee;
 pre_ship:=t.inspection_status in ('pending_photo','awaiting_intake','received','inspecting','inspection_passed','on_hold');
 settlement:=case when f.settled_at is not null then 'recorded' when state='paid' and t.inspection_status='delivered' then 'eligible' when state in ('refund_requested','refunded','cancelled') then 'blocked' else 'not_ready' end;
 result:=jsonb_build_object('trade_id',t.id,'test_only',true,'role',viewer,'revision',coalesce(f.revision,0),'workflow_revision',t.workflow_revision,'trade_status',t.inspection_status,'payment_status',state,'settlement_status',settlement,'price',t.price,'fee_beta_mode',t.fee_beta_mode,'fee_policy_revision',t.fee_policy_revision,'paid_at',f.paid_at,'cancelled_at',f.cancelled_at,'refunded_at',f.refunded_at);
 if viewer in ('buyer','operator') then
  result:=result||jsonb_build_object('buyer_inspection_fee',t.buyer_inspection_fee,'buyer_shipping_fee',t.buyer_shipping_fee,'buyer_total',buyer_total,'refund_amount',case when state='refunded' then buyer_total else 0 end,'refund_requested_at',f.refund_requested_at,'refund_reason',f.refund_reason,'refund_resolved_at',f.refund_resolved_at,'refund_note',f.refund_note,
    'can_pay',viewer='buyer' and state='awaiting_payment' and t.inspection_status='pending_photo' and buyer_total is not null,
    'can_cancel',viewer='buyer' and state='awaiting_payment' and t.inspection_status='pending_photo',
    'can_request_refund',viewer='buyer' and state='paid' and pre_ship and f.settled_at is null);
 end if;
 if viewer in ('seller','operator') then
  result:=result||jsonb_build_object('seller_inspection_fee',t.seller_inspection_fee,'seller_total',seller_total,'settled_at',f.settled_at,'settled_amount',case when f.settled_at is not null then seller_total else 0 end);
 end if;
 if viewer='operator' then
  select coalesce(jsonb_agg(to_jsonb(q) order by q.revision desc),'[]'::jsonb) into events from (select e.revision,e.action,e.previous_state,e.next_state,e.amount,e.note,e.created_at from qp_private.trade_finance_events e where e.trade_id=t.id order by e.revision desc limit 50) q;
  result:=result||jsonb_build_object('can_resolve_refund',state='refund_requested' and pre_ship,'can_operator_refund',state='paid' and pre_ship and f.settled_at is null,'can_record_settlement',settlement='eligible','events',events);
 end if;
 return result;
end $$;
revoke all on function qp_private.finance_snapshot(public.trades,text) from public,anon,authenticated;

create function qp_private.get_trade_finance(p_trade_id uuid,p_operator boolean) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare t public.trades%rowtype; uid uuid:=auth.uid(); viewer text;
begin
 if p_operator is true then
  perform qp_private.require_operator();viewer:='operator';select * into t from public.trades where id=p_trade_id and preview_match;
 else
  if not qp_private.photo_verified_member() then raise exception using errcode='42501',message='Verified trade member required';end if;
  select * into t from public.trades where id=p_trade_id and preview_match and (buyer_id=uid or seller_id=uid);
  if found then viewer:=case when t.buyer_id=uid then 'buyer' else 'seller' end;end if;
 end if;
 if t.id is null then raise exception using errcode='42501',message='Trade finance access required';end if;
 return qp_private.finance_snapshot(t,viewer);
end $$;
revoke all on function qp_private.get_trade_finance(uuid,boolean) from public,anon,authenticated;
grant execute on function qp_private.get_trade_finance(uuid,boolean) to authenticated;

-- Single lock order: lock trade, then financial record. Amounts are computed from immutable fee snapshot, never client input.
create function qp_private.act_trade_finance(p_trade_id uuid,p_expected_revision integer,p_expected_workflow integer,p_action text,p_note text) returns jsonb language plpgsql security definer set search_path='' as $$
declare t public.trades%rowtype; f qp_private.trade_finance%rowtype; actor uuid:=auth.uid(); viewer text; old_state text; next_state text; v_note text:=nullif(btrim(coalesce(p_note,'')),''); pre_ship boolean; buyer_total bigint; seller_total bigint; v_amount bigint:=0; v_rev integer;
begin
 if p_trade_id is null or p_expected_revision is null or p_expected_revision<0 or p_expected_workflow is null or p_expected_workflow<0 or p_action is null or p_action not in ('pay','cancel_unpaid','request_refund','approve_refund','reject_refund','operator_refund','record_settlement') or char_length(coalesce(v_note,''))>300 or (v_note is not null and v_note ~ '[[:cntrl:]]') then raise exception using errcode='22023',message='Invalid finance action';end if;
 if p_action in ('approve_refund','reject_refund','operator_refund','record_settlement') then
  actor:=qp_private.require_operator();viewer:='operator';select * into t from public.trades where id=p_trade_id and preview_match for update;
 else
  if not qp_private.photo_verified_member() then raise exception using errcode='42501',message='Verified buyer required';end if;
  viewer:='buyer';select * into t from public.trades where id=p_trade_id and preview_match and buyer_id=actor for update;
 end if;
 if t.id is null then raise exception using errcode='42501',message='Trade finance access required';end if;
 select * into f from qp_private.trade_finance where trade_id=t.id;
 if p_expected_revision<>coalesce(f.revision,0) or p_expected_workflow<>t.workflow_revision then raise exception using errcode='40001',message='Finance or trade status changed; refresh';end if;
 old_state:=coalesce(f.state,'awaiting_payment');next_state:=old_state;v_rev:=coalesce(f.revision,0)+1;
 buyer_total:=t.price::bigint+t.buyer_inspection_fee+t.buyer_shipping_fee;seller_total:=t.price::bigint-t.seller_inspection_fee;
 if t.fee_policy_revision is null or buyer_total is null or seller_total is null or seller_total<0 or buyer_total<=0 then raise exception using errcode='22023',message='Fee snapshot required';end if;
 pre_ship:=t.inspection_status in ('pending_photo','awaiting_intake','received','inspecting','inspection_passed','on_hold');
 if p_action='pay' and old_state='awaiting_payment' and t.inspection_status='pending_photo' then
  next_state:='paid';v_amount:=buyer_total;v_note:=null;
  insert into qp_private.trade_finance(trade_id,revision,state,buyer_total,seller_total,paid_at) values(t.id,v_rev,next_state,buyer_total,seller_total,clock_timestamp());
 elsif p_action='cancel_unpaid' and old_state='awaiting_payment' and t.inspection_status='pending_photo' then
  next_state:='cancelled';v_note:=null;
  insert into qp_private.trade_finance(trade_id,revision,state,buyer_total,seller_total,cancelled_at) values(t.id,v_rev,next_state,buyer_total,seller_total,clock_timestamp());
 elsif p_action='request_refund' and old_state='paid' and pre_ship and f.settled_at is null then
  if v_note is null then raise exception using errcode='22023',message='Refund reason required';end if;
  next_state:='refund_requested';v_amount:=buyer_total;
  update qp_private.trade_finance set revision=v_rev,state=next_state,refund_requested_at=clock_timestamp(),refund_reason=v_note,refund_resolved_at=null,refund_note=null where trade_id=t.id;
 elsif p_action in ('approve_refund','reject_refund') and old_state='refund_requested' and pre_ship and f.settled_at is null then
  if v_note is null then raise exception using errcode='22023',message='Operator resolution note required';end if;
  next_state:=case when p_action='approve_refund' then 'refunded' else 'paid' end;v_amount:=case when next_state='refunded' then buyer_total else 0 end;
  update qp_private.trade_finance set revision=v_rev,state=next_state,refund_resolved_at=clock_timestamp(),refund_note=v_note,refunded_at=case when next_state='refunded' then clock_timestamp() else null end where trade_id=t.id;
 elsif p_action='operator_refund' and old_state='paid' and pre_ship and f.settled_at is null then
  if v_note is null then raise exception using errcode='22023',message='Operator refund reason required';end if;
  next_state:='refunded';v_amount:=buyer_total;
  update qp_private.trade_finance set revision=v_rev,state=next_state,refund_requested_at=null,refund_reason=null,refund_resolved_at=clock_timestamp(),refund_note=v_note,refunded_at=clock_timestamp() where trade_id=t.id;
 elsif p_action='record_settlement' and old_state='paid' and t.inspection_status='delivered' and f.settled_at is null then
  v_amount:=seller_total;v_note:=null;
  update qp_private.trade_finance set revision=v_rev,settled_at=clock_timestamp() where trade_id=t.id;
 else raise exception using errcode='22023',message='Finance action is not available for this trade';end if;
 insert into qp_private.trade_finance_events(trade_id,revision,actor_id,action,previous_state,next_state,amount,note) values(t.id,v_rev,actor,p_action,old_state,next_state,v_amount,v_note);
 return qp_private.finance_snapshot(t,viewer);
end $$;
revoke all on function qp_private.act_trade_finance(uuid,integer,integer,text,text) from public,anon,authenticated;
grant execute on function qp_private.act_trade_finance(uuid,integer,integer,text,text) to authenticated;

create function public.qp_my_trade_finance(p_trade_id uuid) returns jsonb language sql stable set search_path='' as $$ select qp_private.get_trade_finance(p_trade_id,false) $$;
create function public.qp_operator_trade_finance(p_trade_id uuid) returns jsonb language sql stable set search_path='' as $$ select qp_private.get_trade_finance(p_trade_id,true) $$;
create function public.qp_act_trade_finance(p_trade_id uuid,p_expected_revision integer,p_expected_workflow integer,p_action text,p_note text) returns jsonb language sql set search_path='' as $$ select qp_private.act_trade_finance(p_trade_id,p_expected_revision,p_expected_workflow,p_action,p_note) $$;
revoke all on function public.qp_my_trade_finance(uuid),public.qp_operator_trade_finance(uuid),public.qp_act_trade_finance(uuid,integer,integer,text,text) from public,anon,authenticated;
grant execute on function public.qp_my_trade_finance(uuid),public.qp_operator_trade_finance(uuid),public.qp_act_trade_finance(uuid,integer,integer,text,text) to authenticated;

-- Older clients cannot bypass payment/refund gates. Trade row lock serializes with financial actions.
create function qp_private.guard_test_finance_workflow() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.preview_match and old.inspection_status is distinct from new.inspection_status and not qp_private.preview_trade_paid(new.id) then raise exception using errcode='22023',message='Test payment or refund resolution required before workflow';end if;
 return new;
end $$;
revoke all on function qp_private.guard_test_finance_workflow() from public,anon,authenticated;
create trigger qp_guard_test_finance_workflow before update of inspection_status on public.trades for each row execute function qp_private.guard_test_finance_workflow();

-- Photo batches and shipment edits use the same paid-only gate, including direct older RPC calls.
create function qp_private.guard_test_finance_related_write() returns trigger language plpgsql security definer set search_path='' as $$
declare is_preview boolean;
begin
 select t.preview_match into is_preview from public.trades t where t.id=new.trade_id for share;
 if is_preview is true and not qp_private.preview_trade_paid(new.trade_id) then raise exception using errcode='22023',message='Test payment or refund resolution required';end if;
 return new;
end $$;
revoke all on function qp_private.guard_test_finance_related_write() from public,anon,authenticated;
create trigger qp_guard_test_finance_photo before insert or update on qp_private.trade_photo_batches for each row execute function qp_private.guard_test_finance_related_write();
create trigger qp_guard_test_finance_shipping before insert or update on qp_private.trade_shipping for each row execute function qp_private.guard_test_finance_related_write();
CREATE OR REPLACE FUNCTION qp_private.photo_can_write(p_name text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_trade uuid; v_batch uuid; v_status text;
begin
 if not qp_private.photo_path_valid(p_name) or not qp_private.photo_verified_member() then return false; end if;
 v_trade:=split_part(p_name,'/',1)::uuid; v_batch:=split_part(p_name,'/',2)::uuid;
 select t.inspection_status into v_status from public.trades t where t.id=v_trade and t.preview_match and t.seller_id=auth.uid() for share;
 if not found or v_status<>'pending_photo' or not qp_private.preview_trade_paid(v_trade) then return false; end if;
 return exists(select 1 from qp_private.trade_photo_batches b where b.id=v_batch and b.trade_id=v_trade and b.status='draft');
end $function$;

CREATE OR REPLACE FUNCTION qp_private.photo_info(p_trade_id uuid, p_seller boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare t public.trades%rowtype; b qp_private.trade_photo_batches%rowtype; n text; files jsonb:='[]'::jsonb;
begin
 select * into t from public.trades where id=p_trade_id and preview_match;
 if not found then raise exception using errcode='22023',message='Preview trade not found'; end if;
 select * into b from qp_private.trade_photo_batches where trade_id=t.id order by attempt desc limit 1;
 if b.id is not null and (p_seller or b.status<>'draft') then files:=qp_private.photo_batch_files(t.id,b.id); end if;
 if p_seller and b.status in ('draft','changes_requested') then
  select review_note into n from qp_private.trade_photo_batches where trade_id=t.id and status='changes_requested' order by attempt desc limit 1;
 elsif not p_seller and b.status='changes_requested' then n:=b.review_note; end if;
 return jsonb_build_object('trade_id',t.id,'trade_status',t.inspection_status,'workflow_revision',t.workflow_revision,'photo_status',coalesce(b.status,'not_submitted'),
  'batch_id',case when p_seller or b.status<>'draft' then b.id else null end,'attempt',b.attempt,'files',files,'review_note',n,'submitted_at',b.submitted_at,'reviewed_at',b.reviewed_at,
  'can_edit',p_seller and qp_private.preview_trade_paid(t.id) and t.inspection_status='pending_photo' and coalesce(b.status,'not_submitted') in ('not_submitted','draft','changes_requested'));
end $function$;

CREATE OR REPLACE FUNCTION qp_private.shipping_snapshot(t public.trades, viewer text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare s qp_private.trade_shipping%rowtype; result jsonb; address_open boolean;
begin
 select * into s from qp_private.trade_shipping where trade_id=t.id;
 address_open := qp_private.preview_trade_paid(t.id) and t.inspection_status in ('pending_photo','awaiting_intake','received','inspecting','inspection_passed') and s.outbound_tracking is null;
 result := jsonb_build_object('trade_id',t.id,'trade_status',t.inspection_status,'workflow_revision',t.workflow_revision,'revision',coalesce(s.revision,0),'role',viewer,'test_only',true);
 if viewer in ('buyer','operator') then
  result := result || jsonb_build_object('address',case when s.recipient is not null then jsonb_build_object('recipient',s.recipient,'phone',s.phone,'postal_code',s.postal_code,'address1',s.address1,'address2',s.address2,'updated_at',s.address_updated_at) else null end,
     'outbound',case when s.outbound_tracking is not null then jsonb_build_object('carrier',s.outbound_carrier,'tracking',s.outbound_tracking,'updated_at',s.outbound_updated_at) else null end,
     'can_edit_address',viewer='buyer' and address_open);
 end if;
 if viewer in ('seller','operator') then
  result := result || jsonb_build_object('inbound',case when s.inbound_tracking is not null then jsonb_build_object('carrier',s.inbound_carrier,'tracking',s.inbound_tracking,'updated_at',s.inbound_updated_at) else null end,
     'can_edit_inbound',viewer='seller' and qp_private.preview_trade_paid(t.id) and t.inspection_status='awaiting_intake');
 end if;
 if viewer='operator' then
  result := result || jsonb_build_object('can_edit_outbound',qp_private.preview_trade_paid(t.id) and t.inspection_status='inspection_passed' and s.recipient is not null,'can_receive',qp_private.preview_trade_paid(t.id) and s.inbound_tracking is not null,'can_ship',qp_private.preview_trade_paid(t.id) and s.recipient is not null and s.outbound_tracking is not null);
 end if;
 return result;
end $function$;

CREATE OR REPLACE FUNCTION qp_private.my_preview_trades()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_uid uuid := auth.uid(); v_rows jsonb;
begin
 if v_uid is null then raise exception using errcode='42501',message='Sign in required'; end if;
 select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id desc),'[]'::jsonb) into v_rows
 from (
  select t.id,t.book_id,t.grade,t.price,t.inspection_status,t.created_at,t.workflow_updated_at,
   case when t.inspection_status in ('inspection_passed','shipped','delivered') then t.observed_grade else null end as observed_grade,t.fee_policy_revision,t.fee_beta_mode,
   case when t.buyer_id=v_uid then t.buyer_inspection_fee else t.seller_inspection_fee end as inspection_fee,
   case when t.fee_policy_revision is null then null when t.buyer_id=v_uid then t.buyer_shipping_fee else 0 end as shipping_fee,
   case when t.fee_policy_revision is null then null when t.buyer_id=v_uid then t.price::bigint+t.buyer_inspection_fee+t.buyer_shipping_fee else t.price::bigint-t.seller_inspection_fee end as settled_amount,
   case when t.buyer_id=v_uid then 'buy' else 'sell' end as side,t.workflow_revision,
   case when t.buyer_id=v_uid and p.status='draft' then 'not_submitted' else coalesce(p.status,'not_submitted') end as photo_status,
   case when t.seller_id=v_uid then p.attempt else null end as photo_attempt,
   case when t.seller_id=v_uid and p.status in ('changes_requested','draft') then coalesce(p.review_note,(select x.review_note from qp_private.trade_photo_batches x where x.trade_id=t.id and x.status='changes_requested' order by x.attempt desc limit 1)) else null end as photo_review_note,
   coalesce(f.state,'awaiting_payment') as payment_status,
   case when f.settled_at is not null then 'recorded' when f.state='paid' and t.inspection_status='delivered' then 'eligible' when f.state in ('refund_requested','refunded','cancelled') then 'blocked' else 'not_ready' end as settlement_status
  from public.trades t left join qp_private.trade_finance f on f.trade_id=t.id left join lateral(select x.status,x.attempt,x.review_note from qp_private.trade_photo_batches x where x.trade_id=t.id order by x.attempt desc limit 1) p on true where t.preview_match and (t.buyer_id=v_uid or t.seller_id=v_uid)
  order by t.created_at desc,t.id desc limit 100
 ) x;
 return v_rows;
end;
$function$;

CREATE OR REPLACE FUNCTION qp_private.operator_list_trades(p_status text, p_search text, p_page integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_actor uuid:=qp_private.require_operator(); result jsonb; v_search text:=lower(btrim(coalesce(p_search,'')));
begin
 if p_page is null or p_page<0 or p_page>10000 or char_length(v_search)>120 or (p_status is not null and p_status not in ('pending_photo','awaiting_intake','received','inspecting','inspection_passed','shipped','delivered','on_hold')) then
  raise exception using errcode='22023',message='Invalid filter';
 end if;
 with filtered as (
  select t.id,t.book_id,b.title,t.grade,t.price,t.inspection_status,t.created_at,t.workflow_revision,t.workflow_updated_at,t.observed_grade,t.hold_from_status,
    t.buyer_inspection_fee,t.seller_inspection_fee,t.buyer_shipping_fee,t.fee_policy_revision,t.fee_beta_mode,
    coalesce(p.status,'not_submitted') as photo_status,p.attempt as photo_attempt,p.submitted_at as photo_submitted_at,
    coalesce(f.state,'awaiting_payment') as payment_status,
    case when f.settled_at is not null then 'recorded' when f.state='paid' and t.inspection_status='delivered' then 'eligible' when f.state in ('refund_requested','refunded','cancelled') then 'blocked' else 'not_ready' end as settlement_status
  from public.trades t join public.books b on t.book_id=b.id left join qp_private.trade_finance f on f.trade_id=t.id
  left join lateral (select x.status,x.attempt,x.submitted_at from qp_private.trade_photo_batches x where x.trade_id=t.id order by x.attempt desc limit 1) p on true
  where t.preview_match and (p_status is null or t.inspection_status=p_status)
    and (v_search='' or strpos(lower(b.title),v_search)>0 or strpos(t.id::text,v_search)>0)
 ), page as (select * from filtered order by created_at desc,id desc limit 25 offset p_page*25)
 select jsonb_build_object(
  'counts',coalesce((select jsonb_object_agg(inspection_status,n) from (select inspection_status,count(*) as n from public.trades where preview_match group by inspection_status) c),'{}'::jsonb),
  'total',(select count(*) from filtered),
  'page',p_page,
  'rows',coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id desc) from page x),'[]'::jsonb)
 ) into result;
 return result;
end;
$function$;

