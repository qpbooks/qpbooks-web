-- Shared, public-readable pricing policy. Only trusted database administrators can change it.
create table public.inspection_fee_policy (
  id smallint primary key default 1 check(id=1),
  revision integer not null default 1 check(revision>0),
  beta_mode boolean not null default true,
  buyer_shipping_fee integer not null default 3500 check(buyer_shipping_fee>=0),
  buyer_lt_10000 integer not null default 1000 check (buyer_lt_10000>=0),
  buyer_lt_30000 integer not null default 2000 check (buyer_lt_30000>=0),
  buyer_lt_50000 integer not null default 3000 check (buyer_lt_50000>=0),
  buyer_gte_50000 integer not null default 4000 check (buyer_gte_50000>=0),
  seller_lt_10000 integer not null default 1000 check (seller_lt_10000>=0),
  seller_lt_30000 integer not null default 2000 check (seller_lt_30000>=0),
  seller_lt_50000 integer not null default 3000 check (seller_lt_50000>=0),
  seller_gte_50000 integer not null default 4000 check (seller_gte_50000>=0),
  check (buyer_lt_10000<=buyer_lt_30000 and buyer_lt_30000<=buyer_lt_50000 and buyer_lt_50000<=buyer_gte_50000),
  check (seller_lt_10000<=seller_lt_30000 and seller_lt_30000<=seller_lt_50000 and seller_lt_50000<=seller_gte_50000)
);
alter table public.inspection_fee_policy enable row level security;
revoke all on public.inspection_fee_policy from public,anon,authenticated;
grant select on public.inspection_fee_policy to anon,authenticated;
create policy inspection_fee_policy_read on public.inspection_fee_policy for select to anon,authenticated using (id=1);
insert into public.inspection_fee_policy(id) values(1);

create function qp_private.bump_fee_revision() returns trigger
language plpgsql set search_path='' as $revision$
begin
  new.revision := old.revision+1;
  return new;
end;
$revision$;
revoke all on function qp_private.bump_fee_revision() from public,anon,authenticated;
create trigger qp_bump_fee_revision before update on public.inspection_fee_policy
for each row execute function qp_private.bump_fee_revision();

-- Preserve fees in each new TEST trade at the actual matched price.
-- Previously matched records remain without a snapshot rather than retroactively assigning fees.
alter table public.trades
 add column buyer_inspection_fee integer,
 add column seller_inspection_fee integer,
 add column buyer_shipping_fee integer,
 add column fee_policy_revision integer,
 add column fee_beta_mode boolean,
 add constraint trades_fee_snapshot_valid check (
  (fee_policy_revision is null and buyer_inspection_fee is null and seller_inspection_fee is null and buyer_shipping_fee is null and fee_beta_mode is null)
  or
  (fee_policy_revision is not null and fee_policy_revision>0 and buyer_inspection_fee is not null and buyer_inspection_fee>=0
   and seller_inspection_fee is not null and seller_inspection_fee>=0 and seller_inspection_fee<=price
   and buyer_shipping_fee is not null and buyer_shipping_fee>=0 and fee_beta_mode is not null
   and (not fee_beta_mode or seller_inspection_fee=0))
 );

create function qp_private.capture_preview_trade_fees() returns trigger
language plpgsql set search_path='' as $fees$
declare cfg public.inspection_fee_policy%rowtype;
begin
  if not new.preview_match then return new; end if;
  select * into strict cfg from public.inspection_fee_policy where id=1;
  new.buyer_inspection_fee := case when new.price<10000 then cfg.buyer_lt_10000 when new.price<30000 then cfg.buyer_lt_30000 when new.price<50000 then cfg.buyer_lt_50000 else cfg.buyer_gte_50000 end;
  new.seller_inspection_fee := case when cfg.beta_mode then 0 else case when new.price<10000 then cfg.seller_lt_10000 when new.price<30000 then cfg.seller_lt_30000 when new.price<50000 then cfg.seller_lt_50000 else cfg.seller_gte_50000 end end;
  if new.seller_inspection_fee>new.price then raise exception using errcode='22023',message='Seller settlement would be negative'; end if;
  new.buyer_shipping_fee := cfg.buyer_shipping_fee;
  new.fee_policy_revision := cfg.revision;
  new.fee_beta_mode := cfg.beta_mode;
  return new;
end;
$fees$;
revoke all on function qp_private.capture_preview_trade_fees() from public,anon,authenticated;
create trigger qp_capture_preview_trade_fees before insert on public.trades
 for each row execute function qp_private.capture_preview_trade_fees();

-- A fee policy change must not rewrite a matched trade's agreed amounts.
create function qp_private.protect_trade_fee_snapshot() returns trigger
language plpgsql set search_path='' as $immutable$
begin
 if old.fee_policy_revision is not null and
  (new.price,new.buyer_inspection_fee,new.seller_inspection_fee,new.buyer_shipping_fee,new.fee_policy_revision,new.fee_beta_mode) is distinct from
  (old.price,old.buyer_inspection_fee,old.seller_inspection_fee,old.buyer_shipping_fee,old.fee_policy_revision,old.fee_beta_mode) then
  raise exception using errcode='22023',message='Matched trade fee snapshot is immutable';
 end if;
 return new;
end;
$immutable$;
revoke all on function qp_private.protect_trade_fee_snapshot() from public,anon,authenticated;
create trigger qp_protect_trade_fee_snapshot before update on public.trades
for each row execute function qp_private.protect_trade_fee_snapshot();

-- Role-specific fee snapshot, never counterpart identity, returned only by the existing own-trades RPC.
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
  select t.id,t.book_id,t.grade,t.price,t.inspection_status,t.created_at,t.fee_policy_revision,t.fee_beta_mode,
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
