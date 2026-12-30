-- Run as administrative DB role; all fixtures and policy changes are rolled back.
do $test$
declare
 b uuid:=gen_random_uuid(); seller uuid:=gen_random_uuid(); buyer uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
 s uuid; o uuid; r jsonb; prev jsonb; t uuid; first_trade uuid; c record; own jsonb;
begin
 begin
  insert into auth.users(id,email,email_confirmed_at) values(seller,seller||'@qp-fee-test.invalid',now()),(buyer,buyer||'@qp-fee-test.invalid',now()),(outsider,outsider||'@qp-fee-test.invalid',now());
  insert into public.profiles(id,nickname) values(seller,'qs-'||left(seller::text,12)),(buyer,'qb-'||left(buyer::text,12)),(outsider,'qo-'||left(outsider::text,12));
  insert into public.books(id,title,category,sub_category,year_tag,book_type,academy) values(b,'QP fee rollback verification','수능','수학','2027','교재','테스트');
  for c in select * from (values(9999,1000),(10000,2000),(29999,2000),(30000,3000),(49999,3000),(50000,4000)) as expected(price,fee) loop
   s:=gen_random_uuid(); o:=gen_random_uuid();
   perform set_config('request.jwt.claim.sub',seller::text,true);
   perform public.qp_place_preview_order(b,'A','sell',c.price,s);
   perform set_config('request.jwt.claim.sub',buyer::text,true);
   r:=public.qp_place_preview_order(b,'A','buy',c.price+1,o);
   t:=(r->>'trade_id')::uuid;
   if r->>'status'<>'matched' or (r->>'trade_price')::integer<>c.price then raise exception 'wrong matched price %',r; end if;
   if not exists(select from public.trades where id=t and buyer_inspection_fee=c.fee and seller_inspection_fee=0 and buyer_shipping_fee=3500 and fee_policy_revision=1 and fee_beta_mode) then raise exception 'fee boundary invalid %',c.price; end if;
   own:=public.qp_my_preview_trades();
   if not exists(select from jsonb_array_elements(own) row where row->>'id'=t::text and (row->>'inspection_fee')::int=c.fee and (row->>'settled_amount')::bigint=c.price+c.fee+3500 and row->>'side'='buy' and not row ? 'seller_id') then raise exception 'buyer breakdown invalid'; end if;
   perform set_config('request.jwt.claim.sub',seller::text,true);
   own:=public.qp_my_preview_trades();
   if not exists(select from jsonb_array_elements(own) row where row->>'id'=t::text and (row->>'inspection_fee')::int=0 and (row->>'shipping_fee')::int=0 and (row->>'settled_amount')::bigint=c.price and row->>'side'='sell' and not row ? 'buyer_id') then raise exception 'seller breakdown invalid'; end if;
   if first_trade is null then first_trade:=t; end if;
  end loop;
  -- Temporary policy update inside rollback: older transactions must keep original fees.
  update public.inspection_fee_policy set beta_mode=false where id=1;
  if (select revision from public.inspection_fee_policy where id=1)<>2 then raise exception 'policy revision not incremented'; end if;
  s:=gen_random_uuid(); o:=gen_random_uuid();
  perform set_config('request.jwt.claim.sub',seller::text,true);
  perform public.qp_place_preview_order(b,'B','sell',25000,s);
  perform set_config('request.jwt.claim.sub',buyer::text,true);
  r:=public.qp_place_preview_order(b,'B','buy',25000,o);
  t:=(r->>'trade_id')::uuid;
  if not exists(select from public.trades where id=t and buyer_inspection_fee=2000 and seller_inspection_fee=2000 and buyer_shipping_fee=3500 and fee_policy_revision=2 and not fee_beta_mode) then raise exception 'nonbeta fee invalid'; end if;
  prev:=public.qp_place_preview_order(b,'B','buy',25000,o);
  if prev->>'trade_id' is distinct from t::text then raise exception 'retry created new trade'; end if;
  if not exists(select from public.trades where id=first_trade and buyer_inspection_fee=1000 and seller_inspection_fee=0 and fee_policy_revision=1 and fee_beta_mode) then raise exception 'old trade was repriced'; end if;
  begin update public.trades set buyer_inspection_fee=999 where id=first_trade; raise exception 'snapshot mutation allowed'; exception when sqlstate '22023' then null; end;
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  if public.qp_my_preview_trades()<>'[]'::jsonb then raise exception 'third-party trade disclosed'; end if;
  if not has_table_privilege('anon','public.inspection_fee_policy','SELECT') or has_table_privilege('anon','public.inspection_fee_policy','UPDATE') or has_table_privilege('authenticated','public.inspection_fee_policy','UPDATE') or has_table_privilege('authenticated','public.trades','UPDATE') then raise exception 'unsafe fee permissions'; end if;
  raise exception using errcode='ZX002',message='PASS: rollback fee fixtures';
 exception when sqlstate 'ZX002' then null;
 end;
 if exists(select from public.books where id=b) or exists(select from auth.users where id in(seller,buyer,outsider)) then raise exception 'fixture rollback failed'; end if;
end
$test$;
select 'PASS: boundaries, actual matched price, beta waiver, standard fee, buyer/seller totals, snapshot, retry, permissions and rollback' as verification, (select revision from public.inspection_fee_policy where id=1) as revision, (select beta_mode from public.inspection_fee_policy where id=1) as beta_mode,(select count(*) from public.orders) as orders_remaining,(select count(*) from public.trades) as trades_remaining;