-- Isolated opt-in TEST matching; previous quote-only orders remain unaffected.
alter table public.orders add column preview_match boolean not null default false;
alter table public.trades
  add column preview_match boolean not null default false,
  add column buy_order_id uuid references public.orders(id),
  add column sell_order_id uuid references public.orders(id),
  add constraint trades_preview_order_pair_check check (
    not preview_match or (buy_order_id is not null and sell_order_id is not null
      and buy_order_id<>sell_order_id and buyer_id is not null and seller_id is not null and buyer_id<>seller_id and price>0)
  ),
  add constraint trades_buy_order_unique unique(buy_order_id),
  add constraint trades_sell_order_unique unique(sell_order_id);

create index orders_preview_asks_idx on public.orders(book_id,grade,price asc,created_at,id) where preview_match and status='open' and side='sell';
create index orders_preview_bids_idx on public.orders(book_id,grade,price desc,created_at,id) where preview_match and status='open' and side='buy';
create index trades_preview_buyer_idx on public.trades(buyer_id,created_at desc) where preview_match;
create index trades_preview_seller_idx on public.trades(seller_id,created_at desc) where preview_match;

create table public.preview_orderbook_levels (
 book_id uuid not null references public.books(id),
 grade text not null check (grade in ('S','A','B')),
 side text not null check (side in ('buy','sell')),
 price integer not null check(price>0),
 quantity integer not null check(quantity>=0),
 primary key(book_id,grade,side,price)
);
alter table public.preview_orderbook_levels enable row level security;
revoke all on public.preview_orderbook_levels from public,anon,authenticated;
grant select on public.preview_orderbook_levels to anon,authenticated;
create policy preview_levels_read on public.preview_orderbook_levels for select to anon,authenticated using(quantity>0);

-- For anonymity: ordinary participants can read safe trade fields under existing RLS,
-- never other participants' IDs or order IDs. Side is supplied by the own-trades RPC.
revoke select on public.trades from public,anon,authenticated;
grant select(id,book_id,price,inspection_status,created_at,grade,preview_match) on public.trades to authenticated;

create or replace function qp_private.sync_orderbook_levels()
returns trigger language plpgsql set search_path='' as $sync$
declare remaining integer; v_preview boolean;
begin
 if tg_op='UPDATE' and old.preview_match is distinct from new.preview_match then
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
      where book_id=old.book_id and grade=old.grade and side=old.side and price=old.price
      returning quantity into remaining;
      if not found then raise exception 'Orderbook level missing'; end if;
      if remaining = 0 then
        delete from public.preview_orderbook_levels
        where book_id=old.book_id and grade=old.grade and side=old.side and price=old.price and quantity=0;
      end if;
    end if;
  end if;
  if tg_op in ('INSERT','UPDATE') then
    if new.status = 'open' then
      insert into public.preview_orderbook_levels(book_id,grade,side,price,quantity)
      values(new.book_id,new.grade,new.side,new.price,1)
      on conflict (book_id,grade,side,price) do update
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
$sync$;

CREATE OR REPLACE FUNCTION qp_private.cancel_market_order(p_order_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid uuid := auth.uid();
  v_order public.orders%rowtype;
begin
  if v_uid is null or p_order_id is null then raise exception using errcode='42501',message='Sign in required'; end if;
  select * into v_order from public.orders o where o.id=p_order_id and o.user_id=v_uid;
  if not found then raise exception using errcode='42501',message='Order not found or not owned by caller'; end if;
  if v_order.preview_match then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('qp-preview:'||v_order.book_id::text||':'||v_order.grade,0));
  end if;
  update public.orders o set status='cancelled'
  where o.id=p_order_id and o.user_id=v_uid and o.status='open'
  returning * into v_order;
  if not found then
    select * into v_order from public.orders o where o.id=p_order_id and o.user_id=v_uid;
    if not found then raise exception using errcode='42501',message='Order not found or not owned by caller'; end if;
    if v_order.status<>'cancelled' then raise exception using errcode='22023',message='Order cannot be cancelled'; end if;
  end if;
  return jsonb_build_object('id',v_order.id,'book_id',v_order.book_id,'grade',v_order.grade,'side',v_order.side,'price',v_order.price,'status',v_order.status,'created_at',v_order.created_at);
end;
$function$;

create function qp_private.place_preview_order(p_book_id uuid,p_grade text,p_side text,p_price integer,p_request_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $match$
declare
 v_uid uuid := auth.uid();
 v_order public.orders%rowtype;
 v_other public.orders%rowtype;
 v_trade public.trades%rowtype;
begin
 if v_uid is null or not exists(select 1 from public.profiles p join auth.users u on u.id=p.id where p.id=v_uid and u.email_confirmed_at is not null) then
   raise exception using errcode='42501',message='Verified member profile required';
 end if;
 if p_request_id is null or p_book_id is null or p_grade is null or p_grade not in ('S','A','B') or p_side is null or p_side not in ('buy','sell') or p_price is null or p_price<=0 then
   raise exception using errcode='22023',message='Invalid order details';
 end if;
 if not exists(select 1 from public.books b where b.id=p_book_id) then
   raise exception using errcode='22023',message='Book not found';
 end if;
 -- Serialize matching/cancellation per book and grade. No matching across books/grades.
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('qp-preview:'||p_book_id::text||':'||p_grade,0));
 insert into public.orders(id,book_id,user_id,grade,side,price,status,created_at,preview_match)
 values(p_request_id,p_book_id,v_uid,p_grade,p_side,p_price,'open',pg_catalog.clock_timestamp(),true)
 on conflict(id) do nothing returning * into v_order;
 if not found then
   select * into v_order from public.orders o where o.id=p_request_id and o.user_id=v_uid and o.book_id=p_book_id and o.grade=p_grade and o.side=p_side and o.price=p_price and o.preview_match;
   if not found then raise exception using errcode='22023',message='Invalid request identifier'; end if;
   -- Retry returns the original result; never creates another trade.
   if v_order.status='matched' then
     select * into v_trade from public.trades t where t.preview_match and (t.buy_order_id=v_order.id or t.sell_order_id=v_order.id);
   end if;
 else
   if p_side='buy' then
     select * into v_other from public.orders o
     where o.preview_match and o.status='open' and o.book_id=p_book_id and o.grade=p_grade
       and o.side='sell' and o.price<=p_price and o.user_id<>v_uid
     order by o.price asc,o.created_at asc,o.id asc limit 1 for update;
   else
     select * into v_other from public.orders o
     where o.preview_match and o.status='open' and o.book_id=p_book_id and o.grade=p_grade
       and o.side='buy' and o.price>=p_price and o.user_id<>v_uid
     order by o.price desc,o.created_at asc,o.id asc limit 1 for update;
   end if;
   if found then
     -- Existing order determines the execution price. Both orders and trade are committed atomically.
     insert into public.trades(book_id,buyer_id,seller_id,price,grade,inspection_status,preview_match,buy_order_id,sell_order_id)
     values(p_book_id,case when p_side='buy' then v_uid else v_other.user_id end,
       case when p_side='sell' then v_uid else v_other.user_id end,
       v_other.price,p_grade,'pending_photo',true,
       case when p_side='buy' then v_order.id else v_other.id end,
       case when p_side='sell' then v_order.id else v_other.id end)
     returning * into v_trade;
     update public.orders set status='matched' where id in(v_order.id,v_other.id);
     v_order.status:='matched';
   end if;
 end if;
 return jsonb_build_object('id',v_order.id,'book_id',v_order.book_id,'grade',v_order.grade,'side',v_order.side,'price',v_order.price,'status',v_order.status,'created_at',v_order.created_at,
  'trade_id',v_trade.id,'trade_price',v_trade.price);
end;
$match$;
revoke all on function qp_private.place_preview_order(uuid,text,text,integer,uuid) from public,anon,authenticated;
grant execute on function qp_private.place_preview_order(uuid,text,text,integer,uuid) to authenticated;

create function public.qp_place_preview_order(p_book_id uuid,p_grade text,p_side text,p_price integer,p_request_id uuid)
returns jsonb language sql security invoker set search_path='' as $rpc$
 select qp_private.place_preview_order(p_book_id,p_grade,p_side,p_price,p_request_id)
$rpc$;
revoke all on function public.qp_place_preview_order(uuid,text,text,integer,uuid) from public,anon,authenticated;
grant execute on function public.qp_place_preview_order(uuid,text,text,integer,uuid) to authenticated;

create function qp_private.my_preview_trades()
returns jsonb language plpgsql security definer set search_path='' stable as $trades$
declare v_uid uuid := auth.uid(); v_rows jsonb;
begin
 if v_uid is null then raise exception using errcode='42501',message='Sign in required'; end if;
 select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id desc),'[]'::jsonb) into v_rows
 from (
  select t.id,t.book_id,t.grade,t.price,t.inspection_status,t.created_at,
   case when t.buyer_id=v_uid then 'buy' else 'sell' end as side
  from public.trades t where t.preview_match and (t.buyer_id=v_uid or t.seller_id=v_uid)
  order by t.created_at desc,t.id desc limit 100
 ) x;
 return v_rows;
end;
$trades$;
revoke all on function qp_private.my_preview_trades() from public,anon,authenticated;
grant execute on function qp_private.my_preview_trades() to authenticated;
create function public.qp_my_preview_trades()
returns jsonb language sql security invoker set search_path='' stable as $rpc$
 select qp_private.my_preview_trades()
$rpc$;
revoke all on function public.qp_my_preview_trades() from public,anon,authenticated;
grant execute on function public.qp_my_preview_trades() to authenticated;
