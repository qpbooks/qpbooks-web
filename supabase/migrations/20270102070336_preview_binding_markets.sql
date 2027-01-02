-- QP grade and binding markets: retain all existing preview data as original.
alter table public.orders add column binding text not null default 'original' check (binding in ('original','split') and (preview_match or binding='original'));
alter table public.trades add column binding text not null default 'original' check (binding in ('original','split') and (preview_match or binding='original'));
alter table public.preview_orderbook_levels add column binding text not null default 'original' check (binding in ('original','split'));
alter table public.preview_orderbook_levels drop constraint preview_orderbook_levels_pkey, add primary key(book_id,grade,binding,side,price);
grant select(binding) on public.orders,public.trades to authenticated;
grant select(binding) on public.preview_orderbook_levels to anon,authenticated;
create index orders_preview_binding_asks_idx on public.orders(book_id,grade,binding,price,created_at,id) where preview_match and status='open' and side='sell';
create index orders_preview_binding_bids_idx on public.orders(book_id,grade,binding,price desc,created_at,id) where preview_match and status='open' and side='buy';

CREATE OR REPLACE FUNCTION qp_private.sync_orderbook_levels()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare remaining integer; v_preview boolean;
begin
 if tg_op='UPDATE' and (old.preview_match is distinct from new.preview_match or old.binding is distinct from new.binding) then
   raise exception 'Order market mode is immutable';
 end if;
 v_preview := case when tg_op='DELETE' then old.preview_match else new.preview_match end;
 if v_preview then
  if tg_op = 'UPDATE' then
    if (old.book_id,old.grade,old.side,old.price,old.status) is not distinct from
       (new.book_id,new.grade,new.side,new.price,new.status) then
      return new;
    end if;
  end if;
  if tg_op in ('UPDATE','DELETE') then
    if old.status = 'open' then
      update public.preview_orderbook_levels set quantity = quantity - 1
      where book_id=old.book_id and grade=old.grade and binding=old.binding and side=old.side and price=old.price
      returning quantity into remaining;
      if not found then raise exception 'Orderbook level missing'; end if;
      if remaining = 0 then
        delete from public.preview_orderbook_levels
        where book_id=old.book_id and grade=old.grade and binding=old.binding and side=old.side and price=old.price and quantity=0;
      end if;
    end if;
  end if;
  if tg_op in ('INSERT','UPDATE') then
    if new.status = 'open' then
      insert into public.preview_orderbook_levels(book_id,grade,side,price,quantity,binding)
      values(new.book_id,new.grade,new.side,new.price,1,new.binding)
      on conflict (book_id,grade,binding,side,price) do update
      set quantity=public.preview_orderbook_levels.quantity+1;
    end if;
  end if;
  if tg_op='DELETE' then return old; else return new; end if;

 else
  if tg_op = 'UPDATE' then
    if (old.book_id,old.grade,old.side,old.price,old.status) is not distinct from
       (new.book_id,new.grade,new.side,new.price,new.status) then
      return new;
    end if;
  end if;
  if tg_op in ('UPDATE','DELETE') then
    if old.status = 'open' then
      update public.orderbook_levels set quantity = quantity - 1
      where book_id=old.book_id and grade=old.grade and side=old.side and price=old.price
      returning quantity into remaining;
      if not found then raise exception 'Orderbook level missing'; end if;
      if remaining = 0 then
        delete from public.orderbook_levels
        where book_id=old.book_id and grade=old.grade and side=old.side and price=old.price and quantity=0;
      end if;
    end if;
  end if;
  if tg_op in ('INSERT','UPDATE') then
    if new.status = 'open' then
      insert into public.orderbook_levels(book_id,grade,side,price,quantity)
      values(new.book_id,new.grade,new.side,new.price,1)
      on conflict (book_id,grade,side,price) do update
      set quantity=public.orderbook_levels.quantity+1;
    end if;
  end if;
  if tg_op='DELETE' then return old; else return new; end if;

 end if;
end;
$function$;

CREATE OR REPLACE FUNCTION qp_private.place_bound_preview_order(p_book_id uuid, p_grade text, p_side text, p_price integer, p_request_id uuid, p_binding text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 v_uid uuid := auth.uid();
 v_order public.orders%rowtype;
 v_other public.orders%rowtype;
 v_trade public.trades%rowtype;
begin
 if v_uid is null or not exists(select 1 from public.profiles p join auth.users u on u.id=p.id where p.id=v_uid and u.email_confirmed_at is not null) then
   raise exception using errcode='42501',message='Verified member profile required';
 end if;
 if p_binding is null or p_binding not in ('original','split') or p_request_id is null or p_book_id is null or p_grade is null or p_grade not in ('S','A','B') or p_side is null or p_side not in ('buy','sell') or p_price is null or p_price<=0 then
   raise exception using errcode='22023',message='Invalid order details';
 end if;
 if not exists(select 1 from public.books b where b.id=p_book_id) then
   raise exception using errcode='22023',message='Book not found';
 end if;
 -- Serialize matching/cancellation per book and grade. No matching across books/grades.
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('qp-preview:'||p_book_id::text||':'||p_grade,0));
 insert into public.orders(id,book_id,user_id,grade,side,price,status,created_at,preview_match,binding)
 values(p_request_id,p_book_id,v_uid,p_grade,p_side,p_price,'open',pg_catalog.clock_timestamp(),true,p_binding)
 on conflict(id) do nothing returning * into v_order;
 if not found then
   select * into v_order from public.orders o where o.id=p_request_id and o.user_id=v_uid and o.book_id=p_book_id and o.grade=p_grade and o.binding=p_binding and o.side=p_side and o.price=p_price and o.preview_match;
   if not found then raise exception using errcode='22023',message='Invalid request identifier'; end if;
   -- Retry returns the original result; never creates another trade.
   if v_order.status='matched' then
     select * into v_trade from public.trades t where t.preview_match and (t.buy_order_id=v_order.id or t.sell_order_id=v_order.id);
   end if;
 else
   if p_side='buy' then
     select * into v_other from public.orders o
     where o.preview_match and o.status='open' and o.book_id=p_book_id and o.grade=p_grade and o.binding=p_binding
       and o.side='sell' and o.price<=p_price and o.user_id<>v_uid
     order by o.price asc,o.created_at asc,o.id asc limit 1 for update;
   else
     select * into v_other from public.orders o
     where o.preview_match and o.status='open' and o.book_id=p_book_id and o.grade=p_grade and o.binding=p_binding
       and o.side='buy' and o.price>=p_price and o.user_id<>v_uid
     order by o.price desc,o.created_at asc,o.id asc limit 1 for update;
   end if;
   if found then
     -- Existing order determines the execution price. Both orders and trade are committed atomically.
     insert into public.trades(book_id,buyer_id,seller_id,price,grade,inspection_status,preview_match,buy_order_id,sell_order_id,binding)
     values(p_book_id,case when p_side='buy' then v_uid else v_other.user_id end,
       case when p_side='sell' then v_uid else v_other.user_id end,
       v_other.price,p_grade,'pending_photo',true,
       case when p_side='buy' then v_order.id else v_other.id end,
       case when p_side='sell' then v_order.id else v_other.id end,p_binding)
     returning * into v_trade;
     update public.orders set status='matched' where id in(v_order.id,v_other.id);
     v_order.status:='matched';
   end if;
 end if;
 return jsonb_build_object('id',v_order.id,'book_id',v_order.book_id,'grade',v_order.grade,'binding',v_order.binding,'side',v_order.side,'price',v_order.price,'status',v_order.status,'created_at',v_order.created_at,
  'trade_id',v_trade.id,'trade_price',v_trade.price);
end;
$function$;
revoke all on function qp_private.place_bound_preview_order(uuid,text,text,integer,uuid,text) from public,anon,authenticated;
grant execute on function qp_private.place_bound_preview_order(uuid,text,text,integer,uuid,text) to authenticated;
create or replace function qp_private.place_preview_order(p_book_id uuid,p_grade text,p_side text,p_price integer,p_request_id uuid) returns jsonb language sql security definer set search_path='' as $$
select qp_private.place_bound_preview_order(p_book_id,p_grade,p_side,p_price,p_request_id,'original')
$$;
create function public.qp_place_bound_preview_order(p_book_id uuid,p_grade text,p_side text,p_price integer,p_request_id uuid,p_binding text) returns jsonb language sql security invoker set search_path='' as $$
select qp_private.place_bound_preview_order(p_book_id,p_grade,p_side,p_price,p_request_id,p_binding)
$$;
revoke all on function public.qp_place_bound_preview_order(uuid,text,text,integer,uuid,text) from public,anon,authenticated;
grant execute on function public.qp_place_bound_preview_order(uuid,text,text,integer,uuid,text) to authenticated;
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
  select t.id,t.book_id,t.grade,t.binding,t.price,t.inspection_status,t.created_at,t.workflow_updated_at,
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
  select t.id,t.book_id,b.title,t.grade,t.binding,t.price,t.inspection_status,t.created_at,t.workflow_revision,t.workflow_updated_at,t.observed_grade,t.hold_from_status,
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
CREATE OR REPLACE FUNCTION qp_private.operator_trade_queue(p_status text, p_finance text, p_search text, p_page integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_actor uuid:=qp_private.require_operator(); result jsonb; v_search text:=lower(btrim(coalesce(p_search,'')));
begin
 if p_page is null or p_page<0 or p_page>10000 or char_length(v_search)>120
 or (p_status is not null and p_status not in ('pending_photo','awaiting_intake','received','inspecting','inspection_passed','shipped','delivered','on_hold'))
 or (p_finance is not null and p_finance not in ('awaiting_payment','paid','refund_requested','refunded','cancelled','settlement_due','settled')) then
  raise exception using errcode='22023',message='Invalid queue filter';
 end if;
 with snapshots as materialized (
  select t.id,t.book_id,t.grade,t.binding,t.price,t.inspection_status,t.created_at,t.workflow_revision,t.workflow_updated_at,t.observed_grade,t.hold_from_status,
    t.buyer_inspection_fee,t.seller_inspection_fee,t.buyer_shipping_fee,t.fee_policy_revision,t.fee_beta_mode,
    coalesce(f.state,'awaiting_payment') payment_status,
    case when f.settled_at is not null then 'recorded'
      when f.state='paid' and t.inspection_status='delivered' then 'eligible'
      when f.state in ('refund_requested','refunded','cancelled') then 'blocked' else 'not_ready' end settlement_status
  from public.trades t left join qp_private.trade_finance f on f.trade_id=t.id where t.preview_match
 ), filtered as (
  select t.*,b.title from snapshots t join public.books b on b.id=t.book_id
  where (p_status is null or t.inspection_status=p_status)
    and (p_finance is null
      or (p_finance='settlement_due' and t.settlement_status='eligible')
      or (p_finance='settled' and t.settlement_status='recorded')
      or p_finance=t.payment_status)
    and (v_search='' or strpos(lower(b.title),v_search)>0 or strpos(t.id::text,v_search)>0)
 ), page as (
  select * from filtered order by created_at desc,id desc limit 25 offset p_page*25
 ), listed as (
  select t.*,coalesce(p.status,'not_submitted') photo_status,p.attempt photo_attempt,p.submitted_at photo_submitted_at
  from page t left join lateral (select x.status,x.attempt,x.submitted_at from qp_private.trade_photo_batches x where x.trade_id=t.id order by x.attempt desc limit 1) p on true
 ), finances as (
  select jsonb_build_object('total',count(*),'awaiting_payment',count(*) filter(where payment_status='awaiting_payment'),
    'paid',count(*) filter(where payment_status='paid'),'refund_requested',count(*) filter(where payment_status='refund_requested'),
    'refunded',count(*) filter(where payment_status='refunded'),'cancelled',count(*) filter(where payment_status='cancelled'),
    'settlement_due',count(*) filter(where settlement_status='eligible'),'settled',count(*) filter(where settlement_status='recorded')) as info from snapshots
 )
 select jsonb_build_object(
  'counts',coalesce((select jsonb_object_agg(inspection_status,n) from (select inspection_status,count(*) as n from snapshots group by inspection_status) c),'{}'::jsonb),
  'active_counts',coalesce((select jsonb_object_agg(inspection_status,n) from (select inspection_status,count(*) as n from snapshots where payment_status='paid' group by inspection_status) c),'{}'::jsonb),
  'finance_counts',(select info from finances),'total',(select count(*) from filtered),'page',p_page,
  'rows',coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id desc) from listed x),'[]'::jsonb)
 ) into result;
 return result;
end $function$;
