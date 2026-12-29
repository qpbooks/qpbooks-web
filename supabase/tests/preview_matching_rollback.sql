-- Tests are isolated in a subtransaction and deliberately rolled back. Run as an administrative DB role on a test project.
do $test$
declare
 b uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); u uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
 legacy uuid:=gen_random_uuid(); s1 uuid:=gen_random_uuid(); s2 uuid:=gen_random_uuid(); s3 uuid:=gen_random_uuid();
 buyer uuid:=gen_random_uuid(); selfbid uuid:=gen_random_uuid(); wronggrade uuid:=gen_random_uuid();
 ask_b uuid:=gen_random_uuid(); bid_b uuid:=gen_random_uuid();
 r jsonb; retried jsonb; own jsonb; trade uuid;
begin
 begin
  insert into auth.users(id,email,email_confirmed_at) values (a,a||'@qp-test.invalid',now()),(u,u||'@qp-test.invalid',now()),(outsider,outsider||'@qp-test.invalid',now());
  insert into public.profiles(id,nickname) values (a,'qa-'||left(a::text,12)),(u,'qb-'||left(u::text,12)),(outsider,'qc-'||left(outsider::text,12));
  insert into public.books(id,title,category,sub_category,year_tag,book_type,academy) values(b,'QP rollback verification','수능','수학','2027','교재','테스트');
  perform set_config('request.jwt.claim.sub',a::text,true);
  perform public.qp_place_order(b,'A','sell',1000,legacy);
  perform public.qp_place_preview_order(b,'A','sell',15000,s1);
  perform public.qp_place_preview_order(b,'A','sell',14500,s2);
  perform public.qp_place_preview_order(b,'A','sell',14500,s3);
  if (select quantity from public.preview_orderbook_levels where book_id=b and grade='A' and side='sell' and price=14500) is distinct from 2 then raise exception 'preview quantity not 2'; end if;
  if (select count(*) from public.orderbook_levels where book_id=b)<>1 then raise exception 'legacy isolation failed'; end if;
  r:=public.qp_place_preview_order(b,'A','buy',16000,selfbid);
  if r->>'status'<>'open' then raise exception 'self match not blocked'; end if;
  perform public.qp_cancel_order(selfbid);
  perform set_config('request.jwt.claim.sub',u::text,true);
  r:=public.qp_place_preview_order(b,'S','buy',16000,wronggrade);
  if r->>'status'<>'open' then raise exception 'grade isolation failed'; end if;
  r:=public.qp_place_preview_order(b,'A','buy',16000,buyer);
  trade:=(r->>'trade_id')::uuid;
  if r->>'status'<>'matched' or (r->>'trade_price')::int<>14500 or trade is null then raise exception 'price priority failed: %',r; end if;
  if (select sell_order_id from public.trades where id=trade) is distinct from s2 then raise exception 'time priority failed'; end if;
  if (select quantity from public.preview_orderbook_levels where book_id=b and grade='A' and side='sell' and price=14500) is distinct from 1 then raise exception 'matched quote did not decrement'; end if;
  retried:=public.qp_place_preview_order(b,'A','buy',16000,buyer);
  if retried->>'trade_id' is distinct from trade::text or (select count(*) from public.trades where book_id=b)<>1 then raise exception 'retry produced duplicate'; end if;
  begin perform public.qp_cancel_order(buyer); raise exception 'matched cancellation allowed'; exception when sqlstate '22023' then null; end;
  begin perform public.qp_cancel_order(s1); raise exception 'foreign cancellation allowed'; exception when sqlstate '42501' then null; end;
  own:=public.qp_my_preview_trades();
  if jsonb_array_length(own)<>1 or own->0->>'side'<>'buy' or (own->0 ? 'seller_id') or (own->0 ? 'buyer_id') then raise exception 'buyer data or anonymity incorrect'; end if;
  perform public.qp_place_preview_order(b,'B','buy',20000,bid_b);
  perform set_config('request.jwt.claim.sub',a::text,true);
  r:=public.qp_place_preview_order(b,'B','sell',19000,ask_b);
  if r->>'status'<>'matched' or (r->>'trade_price')::int<>20000 then raise exception 'resting buy execution price failed'; end if;
  own:=public.qp_my_preview_trades();
  if jsonb_array_length(own)<>2 or own->0->>'side'<>'sell' then raise exception 'seller trade list incorrect'; end if;
  perform public.qp_cancel_order(s1);
  if exists(select from public.preview_orderbook_levels where book_id=b and grade='A' and side='sell' and price=15000) then raise exception 'cancel did not remove quote'; end if;
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  if public.qp_my_preview_trades()<>'[]'::jsonb then raise exception 'third party trade disclosed'; end if;
  if has_function_privilege('anon','public.qp_place_preview_order(uuid,text,text,integer,uuid)','EXECUTE') or has_function_privilege('anon','public.qp_my_preview_trades()','EXECUTE') or has_column_privilege('authenticated','public.trades','buyer_id','SELECT') or has_column_privilege('authenticated','public.trades','seller_id','SELECT') or has_table_privilege('authenticated','public.preview_orderbook_levels','INSERT') then raise exception 'ACL unsafe'; end if;
  raise exception using errcode='ZX001',message='PASS: rollback fixtures';
 exception when sqlstate 'ZX001' then null;
 end;
 if exists(select from public.books where id=b) or exists(select from auth.users where id in (a,u,outsider)) then raise exception 'fixture rollback failed'; end if;
end $test$;
select 'PASS: price/time priority, grade/mode isolation, self-trade prevention, retry, cancel, own trades, ACL and fixture rollback' as verification,
(select count(*) from public.orders) as order_count,
(select count(*) from public.trades) as trade_count,
(select count(*) from public.preview_orderbook_levels) as preview_levels;