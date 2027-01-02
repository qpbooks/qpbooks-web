-- Binding RPC integration: isolated synthetic fixtures, no persistent writes.
do $$
declare
 buyer uuid:=gen_random_uuid(); seller uuid:=gen_random_uuid(); book uuid:=gen_random_uuid();
 original_ask uuid:=gen_random_uuid(); split_bid uuid:=gen_random_uuid(); split_ask uuid:=gen_random_uuid(); extra uuid:=gen_random_uuid(); same_price_split uuid:=gen_random_uuid();
 tag text:=substr(replace(buyer::text,'-',''),1,12); d jsonb; tid uuid;
begin
 begin
  insert into auth.users(id,email,email_confirmed_at,aud,role,is_anonymous) values
  (buyer,'qp-bind-b-'||tag||'@example.invalid',now(),'authenticated','authenticated',false),
  (seller,'qp-bind-s-'||tag||'@example.invalid',now(),'authenticated','authenticated',false);
  insert into public.profiles(id,nickname) values(buyer,'B-'||tag),(seller,'S-'||tag);
  insert into public.books(id,title,category,sub_category,year_tag,book_type,academy,catalog_visible) values(book,'QP-BIND-'||tag,'수능','수학','2027','기출','QP TEST',true);
  execute 'set local role authenticated';
  perform set_config('request.jwt.claim.sub',seller::text,true);
  d:=public.qp_place_preview_order(book,'A','sell',20000,original_ask);
  if d->>'binding' is distinct from 'original' or d->>'status' is distinct from 'open' then raise exception 'legacy original order failed'; end if;
  d:=public.qp_place_bound_preview_order(book,'A','sell',20000,same_price_split,'split');
  if d->>'status' is distinct from 'open' then raise exception 'split same price quote failed'; end if;
  if (select count(*) from public.preview_orderbook_levels where book_id=book and grade='A' and side='sell' and price=20000)<>2 then raise exception 'binding aggregation failed'; end if;
  perform public.qp_cancel_order(same_price_split);
  if (select count(*) from public.preview_orderbook_levels where book_id=book and binding='split')<>0 then raise exception 'split cancellation failed'; end if;
  perform set_config('request.jwt.claim.sub',buyer::text,true);
  d:=public.qp_place_bound_preview_order(book,'A','buy',21000,split_bid,'split');
  if d->>'status' is distinct from 'open' then raise exception 'cross-binding match occurred'; end if;
  begin perform public.qp_place_bound_preview_order(book,'A','buy',21000,split_bid,'original');raise exception 'binding idempotency mismatch accepted';exception when invalid_parameter_value then null;end;
  begin perform public.qp_place_bound_preview_order(book,'A','buy',21000,extra,'invalid');raise exception 'invalid binding accepted';exception when invalid_parameter_value then null;end;
  if (select quantity from public.preview_orderbook_levels where book_id=book and binding='original' and price=20000 and side='sell') is distinct from 1 then raise exception 'original order changed';end if;
  perform set_config('request.jwt.claim.sub',seller::text,true);
  d:=public.qp_place_bound_preview_order(book,'A','sell',19500,split_ask,'split');
  tid:=(d->>'trade_id')::uuid;
  if d->>'status' is distinct from 'matched' or d->>'binding' is distinct from 'split' or (d->>'trade_price')::int is distinct from 21000 then raise exception 'split match failed';end if;
  d:=public.qp_place_bound_preview_order(book,'A','sell',19500,split_ask,'split');
  if (d->>'trade_id')::uuid is distinct from tid then raise exception 'split retry failed';end if;
  if not exists(select 1 from jsonb_array_elements(public.qp_my_preview_trades()) x where x->>'id'=tid::text and x->>'binding'='split') then raise exception 'member binding missing';end if;
  execute 'reset role';execute 'set local role anon';
  if (select quantity from public.preview_orderbook_levels where book_id=book and binding='original' and price=20000 and side='sell') is distinct from 1 then raise exception 'public original aggregate missing';end if;
  if exists(select 1 from public.preview_orderbook_levels where book_id=book and binding='split') then raise exception 'split matched levels remain';end if;
  begin perform public.qp_place_bound_preview_order(book,'A','buy',20000,extra,'split');raise exception 'anonymous order allowed';exception when insufficient_privilege then null;end;
  execute 'reset role';
  if not exists(select 1 from public.trades where id=tid and binding='split') then raise exception 'trade binding not persisted';end if;
  raise exception using errcode='P0002',message='QP_BIND_TEST_ROLLBACK';
 exception when no_data_found then
  if sqlerrm<>'QP_BIND_TEST_ROLLBACK' then raise;end if;
 end;
 if exists(select 1 from public.books where id=book) then raise exception 'fixture rollback failed';end if;
 raise notice 'PASS: original and split quote isolation, price priority, idempotency, cancellation, access control and fixture rollback';
end $$;
