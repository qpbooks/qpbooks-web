
-- Evidence photos are private, distinct from publicly visible catalog covers.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('qp-trade-photos','qp-trade-photos',false,5242880,array['image/jpeg']);
create table qp_private.trade_photo_batches(
 id uuid primary key default gen_random_uuid(),
 trade_id uuid not null references public.trades(id) on delete restrict,
 attempt integer not null check(attempt>0),
 status text not null default 'draft' check(status in ('draft','submitted','changes_requested','approved')),
 created_at timestamptz not null default clock_timestamp(),
 submitted_at timestamptz,
 reviewed_at timestamptz,
 reviewed_by uuid,
 review_note text check(review_note is null or char_length(review_note) between 1 and 500),
 unique(trade_id,attempt),
 check ((status='draft' and submitted_at is null and reviewed_at is null and reviewed_by is null and review_note is null)
  or (status='submitted' and submitted_at is not null and reviewed_at is null and reviewed_by is null and review_note is null)
  or (status='changes_requested' and submitted_at is not null and reviewed_at is not null and reviewed_by is not null and review_note is not null)
  or (status='approved' and submitted_at is not null and reviewed_at is not null and reviewed_by is not null and review_note is null))
);
create unique index trade_photo_one_open_batch_idx on qp_private.trade_photo_batches(trade_id) where status in ('draft','submitted');
alter table qp_private.trade_photo_batches enable row level security;
revoke all on qp_private.trade_photo_batches from public,anon,authenticated;

create or replace function qp_private.photo_verified_member()
returns boolean language sql stable security definer set search_path to '' as $$
 select auth.uid() is not null and exists(select 1 from auth.users u join public.profiles p on p.id=u.id where u.id=auth.uid() and u.email_confirmed_at is not null and not u.is_anonymous)
$$;
-- Path structure is trade UUID / version UUID / one of four fixed JPEG slots.
create or replace function qp_private.photo_path_valid(p_name text)
returns boolean language sql immutable set search_path to '' as $$
 select coalesce(p_name ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/(front|back|inside|damage)[.]jpg$',false)
$$;
create or replace function qp_private.photo_can_read(p_name text)
returns boolean language plpgsql stable security definer set search_path to '' as $$
declare v_trade uuid; v_batch uuid;
begin
 if not qp_private.photo_path_valid(p_name) or not qp_private.photo_verified_member() then return false; end if;
 v_trade:=split_part(p_name,'/',1)::uuid; v_batch:=split_part(p_name,'/',2)::uuid;
 return exists(select 1 from qp_private.trade_photo_batches b join public.trades t on t.id=b.trade_id
 where b.id=v_batch and b.trade_id=v_trade and t.preview_match
 and (t.seller_id=auth.uid() or (b.status<>'draft' and qp_private.operator_allowed())));
end $$;
-- Lock the trade against a concurrent submission, hold, or review.
-- Draft objects are replaceable only via Storage API removal and new insert; no update/upsert policy.
create or replace function qp_private.photo_can_write(p_name text)
returns boolean language plpgsql volatile security definer set search_path to '' as $$
declare v_trade uuid; v_batch uuid; v_status text;
begin
 if not qp_private.photo_path_valid(p_name) or not qp_private.photo_verified_member() then return false; end if;
 v_trade:=split_part(p_name,'/',1)::uuid; v_batch:=split_part(p_name,'/',2)::uuid;
 select t.inspection_status into v_status from public.trades t where t.id=v_trade and t.preview_match and t.seller_id=auth.uid() for share;
 if not found or v_status<>'pending_photo' then return false; end if;
 return exists(select 1 from qp_private.trade_photo_batches b where b.id=v_batch and b.trade_id=v_trade and b.status='draft');
end $$;
create policy qp_trade_photo_read on storage.objects for select to authenticated
 using(bucket_id='qp-trade-photos' and qp_private.photo_can_read(name));
create policy qp_trade_photo_insert on storage.objects for insert to authenticated
 with check(bucket_id='qp-trade-photos' and qp_private.photo_can_write(name));
create policy qp_trade_photo_delete_draft on storage.objects for delete to authenticated
 using(bucket_id='qp-trade-photos' and qp_private.photo_can_write(name));

-- Only actual Storage API objects in the exact, authorized batch are returned.
create or replace function qp_private.photo_batch_files(p_trade_id uuid,p_batch_id uuid)
returns jsonb language sql stable set search_path to '' as $$
 select coalesce(jsonb_agg(jsonb_build_object('slot',s.slot,'path',o.name) order by s.n),'[]'::jsonb)
 from (values('front',1),('back',2),('inside',3),('damage',4)) s(slot,n)
 join storage.objects o on o.bucket_id='qp-trade-photos' and o.name=p_trade_id::text||'/'||p_batch_id::text||'/'||s.slot||'.jpg'
$$;
create or replace function qp_private.photo_required_present(p_trade_id uuid,p_batch_id uuid)
returns boolean language sql stable set search_path to '' as $$
 select count(*)=3 from storage.objects o where o.bucket_id='qp-trade-photos'
 and o.name=any(array[p_trade_id::text||'/'||p_batch_id::text||'/front.jpg',p_trade_id::text||'/'||p_batch_id::text||'/back.jpg',p_trade_id::text||'/'||p_batch_id::text||'/inside.jpg'])
$$;
create or replace function qp_private.photo_info(p_trade_id uuid,p_seller boolean)
returns jsonb language plpgsql stable set search_path to '' as $$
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
  'can_edit',p_seller and t.inspection_status='pending_photo' and coalesce(b.status,'not_submitted') in ('not_submitted','draft','changes_requested'));
end $$;
create or replace function qp_private.seller_get_trade_photos(p_trade_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
 if not qp_private.photo_verified_member() or not exists(select 1 from public.trades t where t.id=p_trade_id and t.preview_match and t.seller_id=auth.uid()) then
  raise exception using errcode='42501',message='Seller photo access required';
 end if;
 return qp_private.photo_info(p_trade_id,true);
end $$;
create or replace function qp_private.seller_begin_trade_photos(p_trade_id uuid,p_expected_revision integer)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare t public.trades%rowtype; b qp_private.trade_photo_batches%rowtype;
begin
 if not qp_private.photo_verified_member() then raise exception using errcode='42501',message='Verified seller required'; end if;
 select * into t from public.trades where id=p_trade_id and preview_match and seller_id=auth.uid() for update;
 if not found then raise exception using errcode='42501',message='Seller photo access required'; end if;
 if p_expected_revision is null or p_expected_revision<>t.workflow_revision then raise exception using errcode='40001',message='Trade state changed; refresh'; end if;
 if t.inspection_status<>'pending_photo' then raise exception using errcode='22023',message='Photo submission is not open'; end if;
 select * into b from qp_private.trade_photo_batches where trade_id=t.id order by attempt desc limit 1;
 if b.status='draft' then return qp_private.photo_info(t.id,true); end if;
 if b.id is not null and b.status<>'changes_requested' then raise exception using errcode='22023',message='A photo batch already awaits review'; end if;
 insert into qp_private.trade_photo_batches(trade_id,attempt) values(t.id,coalesce(b.attempt,0)+1);
 return qp_private.photo_info(t.id,true);
end $$;
create or replace function qp_private.seller_submit_trade_photos(p_trade_id uuid,p_batch_id uuid,p_expected_revision integer)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare t public.trades%rowtype; b qp_private.trade_photo_batches%rowtype; updated public.trades%rowtype;
begin
 if not qp_private.photo_verified_member() then raise exception using errcode='42501',message='Verified seller required'; end if;
 select * into t from public.trades where id=p_trade_id and preview_match and seller_id=auth.uid() for update;
 if not found then raise exception using errcode='42501',message='Seller photo access required'; end if;
 select * into b from qp_private.trade_photo_batches where trade_id=t.id order by attempt desc limit 1 for update;
 if b.id is null or p_batch_id is distinct from b.id then raise exception using errcode='22023',message='Photo draft not found'; end if;
 if b.status='submitted' then return qp_private.photo_info(t.id,true); end if; -- idempotent repeated submit
 if p_expected_revision is null or p_expected_revision<>t.workflow_revision then raise exception using errcode='40001',message='Trade state changed; refresh'; end if;
 if t.inspection_status<>'pending_photo' or b.status<>'draft' then raise exception using errcode='22023',message='Photo submission is not open'; end if;
 if not qp_private.photo_required_present(t.id,b.id) then raise exception using errcode='22023',message='Required photos are missing'; end if;
 update qp_private.trade_photo_batches set status='submitted',submitted_at=clock_timestamp() where id=b.id;
 update public.trades set workflow_revision=workflow_revision+1,workflow_updated_at=clock_timestamp() where id=t.id returning * into updated;
 insert into qp_private.operator_trade_events(trade_id,actor_id,action,previous_status,next_status,workflow_revision)
 values(t.id,auth.uid(),'submit_photo',t.inspection_status,t.inspection_status,updated.workflow_revision);
 return qp_private.photo_info(t.id,true);
end $$;
create or replace function qp_private.operator_get_trade_photos(p_trade_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare actor uuid:=qp_private.require_operator();
begin
 return qp_private.photo_info(p_trade_id,false);
end $$;
-- Called from the existing row-locked, revision-checked operator transition RPC.
create or replace function qp_private.review_trade_photo(p_trade_id uuid,p_approve boolean,p_note text)
returns void language plpgsql set search_path to '' as $$
declare actor uuid:=qp_private.require_operator(); b qp_private.trade_photo_batches%rowtype;
begin
 select * into b from qp_private.trade_photo_batches where trade_id=p_trade_id order by attempt desc limit 1 for update;
 if b.id is null or b.status<>'submitted' then raise exception using errcode='22023',message='Seller photos must be submitted first'; end if;
 if p_approve is true then
  if not qp_private.photo_required_present(p_trade_id,b.id) then raise exception using errcode='22023',message='Required photos are missing'; end if;
  update qp_private.trade_photo_batches set status='approved',reviewed_at=clock_timestamp(),reviewed_by=actor where id=b.id;
 elsif p_approve is false and p_note is not null and char_length(btrim(p_note)) between 1 and 500 then
  update qp_private.trade_photo_batches set status='changes_requested',reviewed_at=clock_timestamp(),reviewed_by=actor,review_note=btrim(p_note) where id=b.id;
 else raise exception using errcode='22023',message='Photo correction reason required'; end if;
end $$;

create or replace function public.qp_seller_get_trade_photos(p_trade_id uuid)
returns jsonb language sql stable set search_path to '' as $$ select qp_private.seller_get_trade_photos(p_trade_id) $$;
create or replace function public.qp_seller_begin_trade_photos(p_trade_id uuid,p_expected_revision integer)
returns jsonb language sql set search_path to '' as $$ select qp_private.seller_begin_trade_photos(p_trade_id,p_expected_revision) $$;
create or replace function public.qp_seller_submit_trade_photos(p_trade_id uuid,p_batch_id uuid,p_expected_revision integer)
returns jsonb language sql set search_path to '' as $$ select qp_private.seller_submit_trade_photos(p_trade_id,p_batch_id,p_expected_revision) $$;
create or replace function public.qp_operator_get_trade_photos(p_trade_id uuid)
returns jsonb language sql stable set search_path to '' as $$ select qp_private.operator_get_trade_photos(p_trade_id) $$;
revoke all on function qp_private.photo_verified_member(),qp_private.photo_path_valid(text),qp_private.photo_can_read(text),qp_private.photo_can_write(text),qp_private.photo_batch_files(uuid,uuid),qp_private.photo_required_present(uuid,uuid),qp_private.photo_info(uuid,boolean),qp_private.review_trade_photo(uuid,boolean,text),
 qp_private.seller_get_trade_photos(uuid),qp_private.seller_begin_trade_photos(uuid,integer),qp_private.seller_submit_trade_photos(uuid,uuid,integer),qp_private.operator_get_trade_photos(uuid),
 public.qp_seller_get_trade_photos(uuid),public.qp_seller_begin_trade_photos(uuid,integer),public.qp_seller_submit_trade_photos(uuid,uuid,integer),public.qp_operator_get_trade_photos(uuid) from public,anon,authenticated;
grant execute on function qp_private.photo_can_read(text),qp_private.photo_can_write(text),
 qp_private.seller_get_trade_photos(uuid),qp_private.seller_begin_trade_photos(uuid,integer),qp_private.seller_submit_trade_photos(uuid,uuid,integer),qp_private.operator_get_trade_photos(uuid),
 public.qp_seller_get_trade_photos(uuid),public.qp_seller_begin_trade_photos(uuid,integer),public.qp_seller_submit_trade_photos(uuid,uuid,integer),public.qp_operator_get_trade_photos(uuid) to authenticated;

-- Keep existing RPC signatures and the existing grade + fee protections.
CREATE OR REPLACE FUNCTION qp_private.operator_transition(p_trade_id uuid, p_expected_revision integer, p_action text, p_observed_grade text, p_memo text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
 if p_action='approve_photo' and t.inspection_status='pending_photo' then
   perform qp_private.review_trade_photo(t.id,true,null); v_next:='awaiting_intake';
 elsif p_action='request_photo_changes' and t.inspection_status='pending_photo' then
   if v_note is null then raise exception using errcode='22023',message='Photo correction reason required'; end if;
   perform qp_private.review_trade_photo(t.id,false,v_note); v_next:='pending_photo';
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
  'workflow_updated_at',updated.workflow_updated_at,'observed_grade',updated.observed_grade,
  'photo_status',coalesce((select b.status from qp_private.trade_photo_batches b where b.trade_id=updated.id order by b.attempt desc limit 1),'not_submitted'));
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
    coalesce(p.status,'not_submitted') as photo_status,p.attempt as photo_attempt,p.submitted_at as photo_submitted_at
  from public.trades t join public.books b on t.book_id=b.id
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
   case when t.seller_id=v_uid and p.status in ('changes_requested','draft') then coalesce(p.review_note,(select x.review_note from qp_private.trade_photo_batches x where x.trade_id=t.id and x.status='changes_requested' order by x.attempt desc limit 1)) else null end as photo_review_note
  from public.trades t left join lateral(select x.status,x.attempt,x.review_note from qp_private.trade_photo_batches x where x.trade_id=t.id order by x.attempt desc limit 1) p on true where t.preview_match and (t.buyer_id=v_uid or t.seller_id=v_uid)
  order by t.created_at desc,t.id desc limit 100
 ) x;
 return v_rows;
end;
$function$;
