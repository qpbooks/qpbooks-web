-- Operator access is deny-by-default. No operator is enrolled by this migration.
create table qp_private.operator_accounts (
 user_id uuid primary key references auth.users(id) on delete cascade,
 enabled boolean not null default true,
 created_at timestamptz not null default now()
);
alter table qp_private.operator_accounts enable row level security;
revoke all on qp_private.operator_accounts from public,anon,authenticated,service_role;

alter table public.trades
 add column workflow_revision integer not null default 0 check(workflow_revision>=0),
 add column workflow_updated_at timestamptz,
 add column observed_grade text check(observed_grade is null or observed_grade in ('S','A','B')),
 add column hold_from_status text,
 add constraint trades_preview_workflow_status check (not preview_match or inspection_status in ('pending_photo','awaiting_intake','received','inspecting','inspection_passed','shipped','delivered','on_hold')),
 add constraint trades_preview_hold_state check (not preview_match or
  (inspection_status='on_hold' and hold_from_status is not null and hold_from_status in ('pending_photo','awaiting_intake','received','inspecting','inspection_passed'))
  or (inspection_status<>'on_hold' and hold_from_status is null)),
 add constraint trades_preview_verified_grade check(not preview_match or inspection_status not in ('inspection_passed','shipped','delivered') or (observed_grade is not null and observed_grade=grade));
create index trades_preview_status_date_idx on public.trades(inspection_status,created_at desc,id desc) where preview_match;
create index trades_preview_date_idx on public.trades(created_at desc,id desc) where preview_match;
create index trades_book_idx on public.trades(book_id);

create table qp_private.operator_trade_events (
 id bigint generated always as identity primary key,
 trade_id uuid not null references public.trades(id) on delete restrict,
 actor_id uuid not null,
 action text not null,
 previous_status text not null,
 next_status text not null,
 observed_grade text,
 memo text,
 workflow_revision integer not null,
 created_at timestamptz not null default clock_timestamp(),
 unique(trade_id,workflow_revision)
);
alter table qp_private.operator_trade_events enable row level security;
revoke all on qp_private.operator_trade_events from public,anon,authenticated,service_role;
create table qp_private.operator_fee_events (
 id bigint generated always as identity primary key,
 actor_id uuid not null,
 policy_revision integer not null unique,
 previous_policy jsonb not null,
 next_policy jsonb not null,
 created_at timestamptz not null default clock_timestamp()
);
alter table qp_private.operator_fee_events enable row level security;
revoke all on qp_private.operator_fee_events from public,anon,authenticated,service_role;

create function qp_private.operator_allowed() returns boolean
language sql stable security definer set search_path='' as $f$
 select auth.uid() is not null and exists(
   select 1 from qp_private.operator_accounts a join auth.users u on u.id=a.user_id
   join public.profiles p on p.id=u.id
   where a.user_id=auth.uid() and a.enabled and u.email_confirmed_at is not null and not u.is_anonymous
 )
$f$;
revoke all on function qp_private.operator_allowed() from public,anon,authenticated,service_role;
grant execute on function qp_private.operator_allowed() to authenticated;

create function qp_private.require_operator() returns uuid
language plpgsql stable set search_path='' as $f$
begin
 if not qp_private.operator_allowed() then raise exception using errcode='42501',message='Operator access required'; end if;
 return auth.uid();
end;
$f$;
revoke all on function qp_private.require_operator() from public,anon,authenticated,service_role;

create function public.qp_is_operator() returns boolean
language sql stable security invoker set search_path='' as $f$
 select qp_private.operator_allowed()
$f$;
revoke all on function public.qp_is_operator() from public,anon,authenticated,service_role;
grant execute on function public.qp_is_operator() to authenticated;

create function qp_private.operator_list_trades(p_status text,p_search text,p_page integer)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare v_actor uuid:=qp_private.require_operator(); result jsonb; v_search text:=lower(btrim(coalesce(p_search,'')));
begin
 if p_page is null or p_page<0 or p_page>10000 or char_length(v_search)>120 or (p_status is not null and p_status not in ('pending_photo','awaiting_intake','received','inspecting','inspection_passed','shipped','delivered','on_hold')) then
  raise exception using errcode='22023',message='Invalid filter';
 end if;
 with filtered as (
  select t.id,t.book_id,b.title,t.grade,t.price,t.inspection_status,t.created_at,t.workflow_revision,t.workflow_updated_at,t.observed_grade,t.hold_from_status,
    t.buyer_inspection_fee,t.seller_inspection_fee,t.buyer_shipping_fee,t.fee_policy_revision,t.fee_beta_mode
  from public.trades t join public.books b on t.book_id=b.id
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
$f$;
revoke all on function qp_private.operator_list_trades(text,text,integer) from public,anon,authenticated,service_role;
grant execute on function qp_private.operator_list_trades(text,text,integer) to authenticated;
create function public.qp_operator_list_trades(p_status text,p_search text,p_page integer)
returns jsonb language sql stable security invoker set search_path='' as $f$
 select qp_private.operator_list_trades(p_status,p_search,p_page)
$f$;
revoke all on function public.qp_operator_list_trades(text,text,integer) from public,anon,authenticated,service_role;
grant execute on function public.qp_operator_list_trades(text,text,integer) to authenticated;

create function qp_private.operator_trade_log(p_trade_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare v_actor uuid:=qp_private.require_operator(); result jsonb;
begin
 if not exists (select 1 from public.trades t where t.id=p_trade_id and t.preview_match) then raise exception using errcode='22023',message='Preview trade not found'; end if;
 select coalesce(jsonb_agg(to_jsonb(x) order by x.workflow_revision desc),'[]'::jsonb) into result from(
  select e.action,e.previous_status,e.next_status,e.observed_grade,e.memo,e.workflow_revision,e.created_at
  from qp_private.operator_trade_events e where e.trade_id=p_trade_id order by e.workflow_revision desc limit 100
 ) x;
 return result;
end;
$f$;
revoke all on function qp_private.operator_trade_log(uuid) from public,anon,authenticated,service_role;
grant execute on function qp_private.operator_trade_log(uuid) to authenticated;
create function public.qp_operator_trade_log(p_trade_id uuid)
returns jsonb language sql stable security invoker set search_path='' as $f$
 select qp_private.operator_trade_log(p_trade_id)
$f$;
revoke all on function public.qp_operator_trade_log(uuid) from public,anon,authenticated,service_role;
grant execute on function public.qp_operator_trade_log(uuid) to authenticated;

create function qp_private.operator_transition(p_trade_id uuid,p_expected_revision integer,p_action text,p_observed_grade text,p_memo text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare
 actor uuid:=qp_private.require_operator(); t public.trades%rowtype; updated public.trades%rowtype;
 v_next text; v_hold text; v_observed text; v_note text:=nullif(btrim(coalesce(p_memo,'')),'');
begin
 if p_trade_id is null or p_expected_revision is null or p_expected_revision<0 or p_action is null or char_length(coalesce(v_note,''))>500
   or (p_observed_grade is not null and p_observed_grade not in ('S','A','B')) then
   raise exception using errcode='22023',message='Invalid action values';
 end if;
 select * into t from public.trades where id=p_trade_id and preview_match for update;
 if not found then raise exception using errcode='22023',message='Preview trade not found'; end if;
 if t.workflow_revision<>p_expected_revision then raise exception using errcode='40001',message='Trade state changed; refresh'; end if;
 v_observed:=t.observed_grade;
 if p_observed_grade is not null and not (t.inspection_status='inspecting' and p_action in ('pass_inspection','hold')) then
   raise exception using errcode='22023',message='Physical grade only during inspection';
 end if;
 if p_action='approve_photo' and t.inspection_status='pending_photo' then v_next:='awaiting_intake';
 elsif p_action='receive' and t.inspection_status='awaiting_intake' then v_next:='received';
 elsif p_action='start_inspection' and t.inspection_status='received' then v_next:='inspecting';
 elsif p_action='pass_inspection' and t.inspection_status='inspecting' then
   if p_observed_grade is null or p_observed_grade<>t.grade then raise exception using errcode='22023',message='Requested grade must match observed grade; hold mismatches'; end if;
   v_observed:=p_observed_grade; v_next:='inspection_passed';
 elsif p_action='ship' and t.inspection_status='inspection_passed' then v_next:='shipped';
 elsif p_action='complete_delivery' and t.inspection_status='shipped' then v_next:='delivered';
 elsif p_action='hold' and t.inspection_status in ('pending_photo','awaiting_intake','received','inspecting','inspection_passed') then
   if v_note is null then raise exception using errcode='22023',message='Hold reason required'; end if;
   v_next:='on_hold'; v_hold:=t.inspection_status;
   if p_observed_grade is not null then v_observed:=p_observed_grade; end if;
 elsif p_action='resume' and t.inspection_status='on_hold' then
   if v_note is null then raise exception using errcode='22023',message='Resume reason required'; end if;
   v_next:=t.hold_from_status;
 else raise exception using errcode='22023',message='Invalid transition';
 end if;
 update public.trades set inspection_status=v_next,hold_from_status=v_hold,
  observed_grade=v_observed,workflow_revision=t.workflow_revision+1,workflow_updated_at=clock_timestamp()
 where id=t.id returning * into updated;
 insert into qp_private.operator_trade_events(trade_id,actor_id,action,previous_status,next_status,observed_grade,memo,workflow_revision)
 values(t.id,actor,p_action,t.inspection_status,updated.inspection_status,p_observed_grade,v_note,updated.workflow_revision);
 return jsonb_build_object('id',updated.id,'inspection_status',updated.inspection_status,'workflow_revision',updated.workflow_revision,
  'workflow_updated_at',updated.workflow_updated_at,'observed_grade',updated.observed_grade);
end;
$f$;
revoke all on function qp_private.operator_transition(uuid,integer,text,text,text) from public,anon,authenticated,service_role;
grant execute on function qp_private.operator_transition(uuid,integer,text,text,text) to authenticated;
create function public.qp_operator_transition(p_trade_id uuid,p_expected_revision integer,p_action text,p_observed_grade text,p_memo text)
returns jsonb language sql security invoker set search_path='' as $f$
 select qp_private.operator_transition(p_trade_id,p_expected_revision,p_action,p_observed_grade,p_memo)
$f$;
revoke all on function public.qp_operator_transition(uuid,integer,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.qp_operator_transition(uuid,integer,text,text,text) to authenticated;

create function qp_private.operator_update_fee_policy(p_expected_revision integer,p_beta_mode boolean,p_shipping integer,p_buyer_fees integer[],p_seller_fees integer[])
returns jsonb language plpgsql security definer set search_path='' as $f$
declare actor uuid:=qp_private.require_operator(); old_policy public.inspection_fee_policy%rowtype; new_policy public.inspection_fee_policy%rowtype;
begin
 if p_expected_revision is null or p_beta_mode is null or p_shipping is null or p_shipping<0 or p_shipping>1000000
 or p_buyer_fees is null or p_seller_fees is null or cardinality(p_buyer_fees)<>4 or cardinality(p_seller_fees)<>4
 or array_ndims(p_buyer_fees)<>1 or array_ndims(p_seller_fees)<>1 or array_lower(p_buyer_fees,1)<>1 or array_lower(p_seller_fees,1)<>1
 or exists(select 1 from unnest(p_buyer_fees||p_seller_fees) f where f is null or f<0 or f>1000000)
 or not (p_buyer_fees[1]<=p_buyer_fees[2] and p_buyer_fees[2]<=p_buyer_fees[3] and p_buyer_fees[3]<=p_buyer_fees[4])
 or not (p_seller_fees[1]<=p_seller_fees[2] and p_seller_fees[2]<=p_seller_fees[3] and p_seller_fees[3]<=p_seller_fees[4]) then
  raise exception using errcode='22023',message='Invalid fee policy';
 end if;
 select * into strict old_policy from public.inspection_fee_policy where id=1 for update;
 if old_policy.revision<>p_expected_revision then raise exception using errcode='40001',message='Fee policy changed; refresh'; end if;
 if (old_policy.beta_mode,old_policy.buyer_shipping_fee,array[old_policy.buyer_lt_10000,old_policy.buyer_lt_30000,old_policy.buyer_lt_50000,old_policy.buyer_gte_50000],array[old_policy.seller_lt_10000,old_policy.seller_lt_30000,old_policy.seller_lt_50000,old_policy.seller_gte_50000]) is not distinct from (p_beta_mode,p_shipping,p_buyer_fees,p_seller_fees) then
  return to_jsonb(old_policy);
 end if;
 update public.inspection_fee_policy set beta_mode=p_beta_mode,buyer_shipping_fee=p_shipping,
  buyer_lt_10000=p_buyer_fees[1],buyer_lt_30000=p_buyer_fees[2],buyer_lt_50000=p_buyer_fees[3],buyer_gte_50000=p_buyer_fees[4],
  seller_lt_10000=p_seller_fees[1],seller_lt_30000=p_seller_fees[2],seller_lt_50000=p_seller_fees[3],seller_gte_50000=p_seller_fees[4]
 where id=1 returning * into new_policy;
 insert into qp_private.operator_fee_events(actor_id,policy_revision,previous_policy,next_policy)
 values(actor,new_policy.revision,to_jsonb(old_policy),to_jsonb(new_policy));
 return to_jsonb(new_policy);
end;
$f$;
revoke all on function qp_private.operator_update_fee_policy(integer,boolean,integer,integer[],integer[]) from public,anon,authenticated,service_role;
grant execute on function qp_private.operator_update_fee_policy(integer,boolean,integer,integer[],integer[]) to authenticated;
create function public.qp_operator_update_fee_policy(p_expected_revision integer,p_beta_mode boolean,p_shipping integer,p_buyer_fees integer[],p_seller_fees integer[])
returns jsonb language sql security invoker set search_path='' as $f$
 select qp_private.operator_update_fee_policy(p_expected_revision,p_beta_mode,p_shipping,p_buyer_fees,p_seller_fees)
$f$;
revoke all on function public.qp_operator_update_fee_policy(integer,boolean,integer,integer[],integer[]) from public,anon,authenticated,service_role;
grant execute on function public.qp_operator_update_fee_policy(integer,boolean,integer,integer[],integer[]) to authenticated;

-- Participants see only the safe status and confirmed grade of their own trades, not internal notes.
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
   case when t.buyer_id=v_uid then 'buy' else 'sell' end as side
  from public.trades t where t.preview_match and (t.buyer_id=v_uid or t.seller_id=v_uid)
  order by t.created_at desc,t.id desc limit 100
 ) x;
 return v_rows;
end;
$function$;
