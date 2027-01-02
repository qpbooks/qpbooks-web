-- QP BOOKS: transaction-only end-to-end RPC and RLS smoke test.
-- S-grade lifecycle uses split binding; A-grade refund exercises legacy original binding.
-- Run while preview finance has no existing trades: reconciliation asserts all three fixture trades.
-- Creates uniquely identified synthetic fixtures inside an exception subtransaction.
-- Photo rows are temporary storage metadata fixtures, NOT actual image uploads.
-- No actual file, shipment, payment, refund, transfer or member change is performed.
do $$
declare
 b uuid:=gen_random_uuid(); s uuid:=gen_random_uuid(); x uuid:=gen_random_uuid();
 o uuid:=gen_random_uuid(); u uuid:=gen_random_uuid();
 bk uuid:=gen_random_uuid(); hidden uuid:=gen_random_uuid();
 ask_s uuid:=gen_random_uuid(); ask_x uuid:=gen_random_uuid(); ask_a uuid:=gen_random_uuid();
 bid_s uuid:=gen_random_uuid(); bid_a uuid:=gen_random_uuid(); bid_x uuid:=gen_random_uuid();
 own_ask uuid:=gen_random_uuid(); own_bid uuid:=gen_random_uuid(); hidden_req uuid:=gen_random_uuid();
 tid uuid; refund_tid uuid; cancel_tid uuid; batch uuid; batch2 uuid; d jsonb; p public.inspection_fee_policy%rowtype;
 tag text:=substr(replace(b::text,'-',''),1,12);
 initial_counts jsonb; final_counts jsonb;
 front_name text; back_name text; inside_name text;
 expected_buyer bigint; expected_seller bigint; audit jsonb; original_amount bigint; ni jsonb; seller_alert bigint; buyer_alert bigint; latest bigint; nc bigint; p2 jsonb;
begin
 select jsonb_build_object('books',(select count(*) from public.books),'orders',(select count(*) from public.orders),'trades',(select count(*) from public.trades),'finance',(select count(*) from qp_private.trade_finance),'photo_batches',(select count(*) from qp_private.trade_photo_batches),'photo_objects',(select count(*) from storage.objects where bucket_id='qp-trade-photos'),'shipping',(select count(*) from qp_private.trade_shipping),'finance_events',(select count(*) from qp_private.trade_finance_events),'workflow_events',(select count(*) from qp_private.operator_trade_events)) into initial_counts;
 begin
  select * into strict p from public.inspection_fee_policy where id=1;
  insert into auth.users(id,email,email_confirmed_at,aud,role,is_anonymous) values
   (b,'qp-e2e-b-'||tag||'@example.invalid',now(),'authenticated','authenticated',false),
   (s,'qp-e2e-s-'||tag||'@example.invalid',now(),'authenticated','authenticated',false),
   (x,'qp-e2e-x-'||tag||'@example.invalid',now(),'authenticated','authenticated',false),
   (o,'qp-e2e-o-'||tag||'@example.invalid',now(),'authenticated','authenticated',false),
   (u,'qp-e2e-u-'||tag||'@example.invalid',null,'authenticated','authenticated',false);
  insert into public.profiles(id,nickname) values(b,'B-'||tag),(s,'S-'||tag),(x,'X-'||tag),(o,'O-'||tag),(u,'U-'||tag);
  insert into qp_private.operator_accounts(user_id) values(o);
  insert into public.books(id,title,category,sub_category,year_tag,book_type,academy,catalog_visible) values
   (bk,'QP-E2E-'||tag,'수능','수학','2027','기출','QP TEST',true),
   (hidden,'QP-E2E-HIDDEN-'||tag,'수능','수학','2027','기출','QP TEST',false);
  execute 'set local role authenticated';
  perform set_config('request.jwt.claim.sub',u::text,true);
  begin perform public.qp_place_bound_preview_order(bk,'S','buy',25000,gen_random_uuid(),'split');raise exception 'unverified user allowed';exception when insufficient_privilege then null;end;
  perform set_config('request.jwt.claim.sub',s::text,true);
  d:=public.qp_place_bound_preview_order(bk,'S','sell',25000,ask_s,'split');
  if d->>'status' is distinct from 'open' then raise exception 'open sell failed %',d;end if;
  d:=public.qp_place_bound_preview_order(bk,'S','sell',25000,ask_s,'split');
  if d->>'id' is distinct from ask_s::text or d->>'status' is distinct from 'open' then raise exception 'open retry failed';end if;
  d:=public.qp_place_preview_order(bk,'A','sell',19000,ask_a);
  perform set_config('request.jwt.claim.sub',x::text,true);
  d:=public.qp_place_bound_preview_order(bk,'S','sell',27000,ask_x,'split');
  -- A public book exposes only aggregated price/quantity, not user identities.
  execute 'reset role';execute 'set local role anon';
  if (select quantity from public.preview_orderbook_levels where book_id=bk and grade='S' and binding='split' and side='sell' and price=25000) is distinct from 1 then raise exception 'public aggregate missing';end if;
  begin perform public.qp_place_bound_preview_order(bk,'S','buy',26000,gen_random_uuid(),'split');raise exception 'anon order allowed';exception when insufficient_privilege then null;end;
  execute 'reset role';execute 'set local role authenticated';perform set_config('request.jwt.claim.sub',b::text,true);
  if exists(select 1 from public.orders where id in(ask_s,ask_x,ask_a)) then raise exception 'seller orders visible to buyer';end if;
  d:=public.qp_place_preview_order(bk,'B','sell',12000,own_ask);
  d:=public.qp_place_preview_order(bk,'B','buy',15000,own_bid);
  if d->>'status' is distinct from 'open' then raise exception 'self-match or cross-grade match occurred %',d;end if;
  d:=public.qp_cancel_order(own_bid);if d->>'status' is distinct from 'cancelled' then raise exception 'cancel open order failed';end if;
  d:=public.qp_cancel_order(own_ask);
  begin perform public.qp_cancel_order(ask_s);raise exception 'cancel other seller allowed';exception when insufficient_privilege then null;end;
  d:=public.qp_place_bound_preview_order(bk,'S','buy',28000,bid_s,'split');
  tid:=(d->>'trade_id')::uuid;
  if d->>'status' is distinct from 'matched' or tid is null or (d->>'trade_price')::int is distinct from 25000 then raise exception 'price priority or cross-grade match failed %',d;end if;
  d:=public.qp_place_bound_preview_order(bk,'S','buy',28000,bid_s,'split');
  if d->>'trade_id' is distinct from tid::text then raise exception 'matched retry failed';end if;
  begin perform public.qp_cancel_order(bid_s);raise exception 'matched order cancelled';exception when invalid_parameter_value then null;end;
  if exists(select 1 from public.preview_orderbook_levels where book_id=bk and grade='S' and binding='split' and side='sell' and price=25000) then raise exception 'matched ask remains in book';end if;
  if (select quantity from public.preview_orderbook_levels where book_id=bk and grade='S' and binding='split' and side='sell' and price=27000) is distinct from 1 then raise exception 'other ask incorrectly removed';end if;
  expected_buyer:=25000+p.buyer_lt_30000+p.buyer_shipping_fee;expected_seller:=25000-case when p.beta_mode then 0 else least(25000,p.seller_lt_30000) end;
  d:=public.qp_my_trade_finance(tid);
  if d->>'payment_status' is distinct from 'awaiting_payment' or (d->>'buyer_total')::bigint is distinct from expected_buyer or d ? 'seller_total' then raise exception 'buyer fee snapshot incorrect %',d;end if;
  if has_column_privilege('authenticated','public.trades','seller_id','select') or has_column_privilege('authenticated','public.trades','buyer_id','select') then raise exception 'counterparty id exposed by table grant';end if;
  begin perform public.qp_operator_trade_finance(tid);raise exception 'buyer admin access allowed';exception when insufficient_privilege then null;end;
  begin perform public.qp_operator_trade_queue(null,null,tag,0);raise exception 'buyer finance queue access allowed';exception when insufficient_privilege then null;end;
  perform set_config('request.jwt.claim.sub',o::text,true);
  d:=public.qp_operator_trade_queue('pending_photo','awaiting_payment',tag,0);
  if d->>'total' is distinct from '1' or d->'rows'->0->>'id' is distinct from tid::text or d->'rows'->0 ? 'buyer_id' or d->'rows'->0 ? 'seller_id' then raise exception 'unpaid queue/private projection failed %',d;end if;
  perform set_config('request.jwt.claim.sub',s::text,true);
  begin perform public.qp_seller_begin_trade_photos(tid,0);raise exception 'unpaid photo accepted';exception when invalid_parameter_value then null;end;
  begin perform public.qp_act_trade_finance(tid,0,0,'pay',null);raise exception 'seller pay accepted';exception when insufficient_privilege then null;end;
  perform set_config('request.jwt.claim.sub',x::text,true);
  begin perform public.qp_my_trade_finance(tid);raise exception 'third party finance access';exception when insufficient_privilege then null;end;
  begin perform public.qp_my_trade_shipping(tid);raise exception 'third party shipping access';exception when insufficient_privilege then null;end;
  perform set_config('request.jwt.claim.sub',b::text,true);
  d:=public.qp_act_trade_finance(tid,0,0,'pay',null);
  if d->>'payment_status' is distinct from 'paid' or d->>'revision' is distinct from '1' then raise exception 'payment failed';end if;
  begin perform public.qp_act_trade_finance(tid,0,0,'pay',null);raise exception 'stale payment allowed';exception when serialization_failure then null;end;
  -- Real photo RPC and RLS checks, using never-committed metadata fixtures instead of binary files.
  perform set_config('request.jwt.claim.sub',s::text,true);
  d:=public.qp_seller_begin_trade_photos(tid,0);batch:=(d->>'batch_id')::uuid;
  if d->>'photo_status' is distinct from 'draft' or batch is null then raise exception 'photo draft failed';end if;
  front_name:=tid::text||'/'||batch::text||'/front.jpg';back_name:=tid::text||'/'||batch::text||'/back.jpg';inside_name:=tid::text||'/'||batch::text||'/inside.jpg';
  begin perform public.qp_seller_submit_trade_photos(tid,batch,0);raise exception 'missing required photos submitted';exception when invalid_parameter_value then null;end;
  if not qp_private.photo_can_write(front_name) or not qp_private.photo_can_read(front_name) then raise exception 'seller photo permission failed';end if;
  perform set_config('request.jwt.claim.sub',b::text,true);
  if qp_private.photo_can_write(front_name) or qp_private.photo_can_read(front_name) then raise exception 'buyer photo permission leak';end if;
  perform set_config('request.jwt.claim.sub',o::text,true);
  if qp_private.photo_can_read(front_name) then raise exception 'operator reads unsubmitted draft';end if;
  perform set_config('request.jwt.claim.sub',s::text,true);
  insert into storage.objects(bucket_id,name,owner_id,metadata) values
   ('qp-trade-photos',front_name,s::text,'{"mimetype":"image/jpeg","size":1}'),
   ('qp-trade-photos',back_name,s::text,'{"mimetype":"image/jpeg","size":1}'),
   ('qp-trade-photos',inside_name,s::text,'{"mimetype":"image/jpeg","size":1}');
  d:=public.qp_seller_submit_trade_photos(tid,batch,0);
  if d->>'photo_status' is distinct from 'submitted' or d->>'workflow_revision' is distinct from '1' or jsonb_array_length(d->'files')<>3 then raise exception 'photo submit failed %',d;end if;
  d:=public.qp_seller_submit_trade_photos(tid,batch,0);if d->>'workflow_revision' is distinct from '1' then raise exception 'photo retry duplicated';end if;
  if qp_private.photo_can_write(front_name) then raise exception 'submitted photo editable';end if;
  perform set_config('request.jwt.claim.sub',o::text,true);
  if not qp_private.photo_can_read(front_name) then raise exception 'operator cannot see submitted photo';end if;
  d:=public.qp_operator_transition(tid,1,'request_photo_changes',null,'TEST: 내부 사진 보완');
  if d->>'photo_status' is distinct from 'changes_requested' then raise exception 'photo correction failed';end if;
  perform set_config('request.jwt.claim.sub',s::text,true);
  d:=public.qp_seller_begin_trade_photos(tid,2);batch2:=(d->>'batch_id')::uuid;
  if batch2 is null or batch2=batch or d->>'attempt' is distinct from '2' or d->>'review_note' is distinct from 'TEST: 내부 사진 보완' then raise exception 'photo resubmit draft failed %',d;end if;
  insert into storage.objects(bucket_id,name,owner_id,metadata)
   select 'qp-trade-photos',tid::text||'/'||batch2::text||'/'||v||'.jpg',s::text,'{"mimetype":"image/jpeg","size":1}'::jsonb from unnest(array['front','back','inside']) v;
  d:=public.qp_seller_submit_trade_photos(tid,batch2,2);
  if d->>'workflow_revision' is distinct from '3' then raise exception 'resubmit failed';end if;
  perform set_config('request.jwt.claim.sub',o::text,true);
  d:=public.qp_operator_transition(tid,3,'approve_photo',null,null);
  if d->>'inspection_status' is distinct from 'awaiting_intake' or d->>'workflow_revision' is distinct from '4' then raise exception 'photo approval failed %',d;end if;
  begin perform public.qp_operator_transition(tid,4,'receive',null,null);raise exception 'received without inbound tracking';exception when invalid_parameter_value then null;end;
  perform set_config('request.jwt.claim.sub',s::text,true);
  d:=public.qp_my_trade_shipping(tid);
  if d ? 'address' or d ? 'outbound' then raise exception 'seller shipping privacy leak';end if;
  d:=public.qp_save_trade_shipping(tid,0,4,'inbound','{"carrier":"기타","tracking":"TEST-IN-1234"}');
  perform set_config('request.jwt.claim.sub',b::text,true);
  d:=public.qp_save_trade_shipping(tid,1,4,'address','{"recipient":"TEST","phone":"01000000000","postal_code":"00000","address1":"TEST ROAD 1"}');
  if d ? 'inbound' or d->'address'->>'recipient' is distinct from 'TEST' then raise exception 'buyer shipping privacy failed';end if;
  perform set_config('request.jwt.claim.sub',o::text,true);
  perform public.qp_operator_transition(tid,4,'receive',null,null);
  perform public.qp_operator_transition(tid,5,'start_inspection',null,null);
  begin perform public.qp_operator_transition(tid,6,'pass_inspection','B',null);raise exception 'mismatched grade approved';exception when invalid_parameter_value then null;end;
  d:=public.qp_operator_transition(tid,6,'hold','B','TEST: 등급 불일치 확인');
  if d->>'inspection_status' is distinct from 'on_hold' then raise exception 'hold failed';end if;
  perform public.qp_operator_transition(tid,7,'resume',null,'TEST: 검수 재개');
  perform public.qp_operator_transition(tid,8,'pass_inspection','S',null);
  begin perform public.qp_operator_transition(tid,9,'ship',null,null);raise exception 'shipment without outbound allowed';exception when invalid_parameter_value then null;end;
  d:=public.qp_save_trade_shipping(tid,2,9,'outbound','{"carrier":"기타","tracking":"TEST-OUT-1234"}');
  perform set_config('request.jwt.claim.sub',b::text,true);
  d:=public.qp_my_trade_shipping(tid);if d->>'can_edit_address' is distinct from 'false' then raise exception 'buyer address not locked';end if;
  perform public.qp_act_trade_finance(tid,1,9,'request_refund','TEST: 환불 검토');
  perform set_config('request.jwt.claim.sub',o::text,true);
  begin perform public.qp_operator_transition(tid,9,'ship',null,null);raise exception 'shipment during refund allowed';exception when invalid_parameter_value then null;end;
  d:=public.qp_act_trade_finance(tid,2,9,'reject_refund','TEST: 구매자 거래 진행 요청');
  if d->>'payment_status' is distinct from 'paid' then raise exception 'refund rejection did not resume';end if;
  perform public.qp_operator_transition(tid,9,'ship',null,null);
  begin perform public.qp_act_trade_finance(tid,3,10,'record_settlement',null);raise exception 'settlement before delivery allowed';exception when invalid_parameter_value then null;end;
  perform public.qp_operator_transition(tid,10,'complete_delivery',null,null);
  d:=public.qp_operator_trade_queue('delivered','settlement_due',tag,0);
  if d->>'total' is distinct from '1' or d->'rows'->0->>'id' is distinct from tid::text then raise exception 'settlement queue failed %',d;end if;
  d:=public.qp_act_trade_finance(tid,3,11,'record_settlement',null);
  if d->>'settlement_status' is distinct from 'recorded' or (d->>'settled_amount')::bigint is distinct from expected_seller then raise exception 'settlement incorrect %',d;end if;
  begin perform public.qp_act_trade_finance(tid,4,11,'record_settlement',null);raise exception 'duplicate settlement allowed';exception when invalid_parameter_value then null;end;
  perform set_config('request.jwt.claim.sub',s::text,true);
  d:=public.qp_my_trade_finance(tid);
  if d->>'settlement_status' is distinct from 'recorded' or (d->>'settled_amount')::bigint is distinct from expected_seller or d ? 'buyer_total' then raise exception 'seller settlement projection failed';end if;
  perform set_config('request.jwt.claim.sub',b::text,true);
  d:=public.qp_my_preview_trades();
  if not exists(select 1 from jsonb_array_elements(d) r where r->>'id'=tid::text and r->>'settlement_status'='recorded' and r->>'binding'='split' and r->>'inspection_status'='delivered' and r->>'payment_status'='paid') then raise exception 'buyer trade history incorrect %',d;end if;
  begin perform public.qp_act_trade_finance(tid,4,11,'request_refund','TEST');raise exception 'post-delivery refund allowed';exception when invalid_parameter_value then null;end;
  -- A second real match is refunded. A third real match is cancelled before payment.
  d:=public.qp_place_preview_order(bk,'A','buy',20000,bid_a);refund_tid:=(d->>'trade_id')::uuid;
  if refund_tid is null or d->>'trade_price' is distinct from '19000' then raise exception 'A grade matching failed';end if;
  perform public.qp_act_trade_finance(refund_tid,0,0,'pay',null);
  perform public.qp_act_trade_finance(refund_tid,1,0,'request_refund','TEST: 전액 환불');
  perform set_config('request.jwt.claim.sub',o::text,true);
  d:=public.qp_operator_trade_queue(null,'refund_requested',tag,0);
  if d->>'total' is distinct from '1' or d->'rows'->0->>'id' is distinct from refund_tid::text then raise exception 'refund review queue failed %',d;end if;
  d:=public.qp_act_trade_finance(refund_tid,2,0,'approve_refund','TEST: 승인');
  if d->>'payment_status' is distinct from 'refunded' or (d->>'refund_amount')::bigint is distinct from 19000+p.buyer_lt_30000+p.buyer_shipping_fee then raise exception 'full refund incorrect %',d;end if;
  begin perform public.qp_operator_transition(refund_tid,0,'hold',null,'TEST');raise exception 'refunded workflow continued';exception when invalid_parameter_value then null;end;
  perform set_config('request.jwt.claim.sub',b::text,true);
  d:=public.qp_place_bound_preview_order(bk,'S','buy',28000,bid_x,'split');cancel_tid:=(d->>'trade_id')::uuid;
  if cancel_tid is null or d->>'trade_price' is distinct from '27000' then raise exception 'next ask matching failed';end if;
  d:=public.qp_act_trade_finance(cancel_tid,0,0,'cancel_unpaid',null);
  if d->>'payment_status' is distinct from 'cancelled' then raise exception 'unpaid cancellation failed';end if;
  begin perform public.qp_act_trade_finance(cancel_tid,1,0,'pay',null);raise exception 'cancelled trade paid';exception when invalid_parameter_value then null;end;
  perform set_config('request.jwt.claim.sub',o::text,true);
  d:=public.qp_operator_trade_queue(null,null,tag,0);
  if d->>'total' is distinct from '3' or jsonb_array_length(d->'rows')<>3 then raise exception 'general queue count failed %',d;end if;
  d:=public.qp_operator_trade_queue(null,'refunded',tag,0);
  if d->>'total' is distinct from '1' or d->'rows'->0->>'id' is distinct from refund_tid::text then raise exception 'refunded queue failed';end if;
  d:=public.qp_operator_trade_queue(null,'cancelled',tag,0);
  if d->>'total' is distinct from '1' or d->'rows'->0->>'id' is distinct from cancel_tid::text then raise exception 'cancelled queue failed';end if;
  d:=public.qp_operator_trade_queue(null,'settled',tag,0);
  if d->>'total' is distinct from '1' or d->'rows'->0->>'id' is distinct from tid::text then raise exception 'settled queue failed';end if;
  d:=public.qp_operator_trade_queue(null,'settlement_due',tag,0);if d->>'total' is distinct from '0' then raise exception 'recorded settlement still eligible';end if;
  d:=public.qp_operator_trade_queue('delivered','refund_requested',tag,0);if d->>'total' is distinct from '0' then raise exception 'combined queue filter failed';end if;
  d:=public.qp_operator_trade_queue(null,null,tag,1);if d->>'total' is distinct from '3' or jsonb_array_length(d->'rows')<>0 then raise exception 'pagination failed';end if;
  begin perform public.qp_operator_trade_queue(null,'invalid',tag,0);raise exception 'invalid filter accepted';exception when invalid_parameter_value then null;end;
  if has_function_privilege('anon','public.qp_operator_trade_queue(text,text,text,integer)','execute') then raise exception 'anon execute granted';end if;
  perform set_config('request.jwt.claim.sub',b::text,true);
  -- Hidden product must not admit NEW orders. Existing request retry stays idempotent.
  begin perform public.qp_place_preview_order(hidden,'S','buy',10000,hidden_req);raise exception 'HIDDEN PRODUCT ORDER ACCEPTED';exception when invalid_parameter_value then null;end;
  execute 'reset role';
  update public.books set catalog_visible=false where id=bk;
  execute 'set local role authenticated';perform set_config('request.jwt.claim.sub',b::text,true);
  d:=public.qp_place_bound_preview_order(bk,'S','buy',28000,bid_s,'split');
  if d->>'trade_id' is distinct from tid::text then raise exception 'previous retry after hide failed';end if;
  begin perform public.qp_place_preview_order(bk,'A','buy',10000,gen_random_uuid());raise exception 'new order accepted after hide';exception when invalid_parameter_value then null;end;
  execute 'reset role';
  if (select count(*) from public.trades where id in(tid,cancel_tid) and binding='split')<>2 then raise exception 'split binding not preserved';end if;
  if (select count(*) from public.trades where book_id=bk) is distinct from 3::bigint then raise exception 'duplicate or missing matches';end if;
  -- Test reconciliation against actual event chains before introducing intentional drift.
  execute 'set local role anon';
  begin perform public.qp_operator_preview_finance_audit();raise exception 'anonymous audit allowed';exception when insufficient_privilege then null;end;
  execute 'reset role';execute 'set local role authenticated';
  perform set_config('request.jwt.claim.sub',b::text,true);
  begin perform public.qp_operator_preview_finance_audit();raise exception 'ordinary member audit allowed';exception when insufficient_privilege then null;end;
  perform set_config('request.jwt.claim.sub',s::text,true);
  begin perform public.qp_operator_preview_finance_audit();raise exception 'seller audit allowed';exception when insufficient_privilege then null;end;
  perform set_config('request.jwt.claim.sub',o::text,true);
  audit:=public.qp_operator_preview_finance_audit();
  if (audit->'totals'->>'flagged')::int<>0 or (audit->'totals'->>'trades')::int<>3 or audit->'totals'->>'settled'<>'1' or audit->'totals'->>'refunded'<>'1' or audit->'totals'->>'cancelled'<>'1' then raise exception 'valid trades incorrectly audited %',audit;end if;
  if (audit->'totals'->>'paid_event_amount')::bigint<>expected_buyer+19000+p.buyer_lt_30000+p.buyer_shipping_fee or (audit->'totals'->>'refund_event_amount')::bigint<>19000+p.buyer_lt_30000+p.buyer_shipping_fee or (audit->'totals'->>'settle_event_amount')::bigint<>expected_seller then raise exception 'audit cash totals mismatch %',audit;end if;
  begin perform public.qp_operator_preview_finance_audit(-1);raise exception 'negative page allowed';exception when invalid_parameter_value then null;end;
  execute 'reset role';
  -- Change only fixture values inside the rollback transaction to verify detection.
  update qp_private.trade_finance set buyer_total=buyer_total+1 where trade_id=tid;
  select amount into original_amount from qp_private.trade_finance_events where trade_id=refund_tid and action='approve_refund';
  update qp_private.trade_finance_events set amount=amount+1 where trade_id=refund_tid and action='approve_refund';
  execute 'set local role authenticated';perform set_config('request.jwt.claim.sub',o::text,true);
  audit:=public.qp_operator_preview_finance_audit();
  if audit->'totals'->>'flagged'<>'2' or not exists(select 1 from jsonb_array_elements(audit->'rows') r where r->>'trade_id'=tid::text and (r->'issues') ? 'amount_mismatch') or not exists(select 1 from jsonb_array_elements(audit->'rows') r where r->>'trade_id'=refund_tid::text and (r->'issues') ? 'event_chain') then raise exception 'audit missed injected mismatch %',audit;end if;
  if exists(select 1 from jsonb_array_elements(audit->'rows') r where r ?| array['buyer_id','seller_id','actor_id','memo','note','address','tracking']) then raise exception 'audit exposed private information';end if;
  execute 'reset role';update qp_private.trade_finance set buyer_total=buyer_total-1 where trade_id=tid;
  update qp_private.trade_finance_events set amount=original_amount where trade_id=refund_tid and action='approve_refund';
  update qp_private.trade_finance set revision=revision+1 where trade_id=tid;
  execute 'set local role authenticated';perform set_config('request.jwt.claim.sub',o::text,true);
  audit:=public.qp_operator_preview_finance_audit();
  if not exists(select 1 from jsonb_array_elements(audit->'rows') r where r->>'trade_id'=tid::text and (r->'issues') ? 'event_revision') then raise exception 'audit missed revision mismatch %',audit;end if;
  execute 'reset role';update qp_private.trade_finance set revision=revision-1 where trade_id=tid;
  -- Notification-specific assertions for the same real RPC lifecycle.
  if (select count(*) from qp_private.trade_notifications where trade_id=tid and event_code='matched')<>2 then raise exception 'duplicate or missing match alerts';end if;
  if (select count(*) from qp_private.trade_notifications where trade_id=tid and event_code='photo_submitted')<>4 then raise exception 'photo retry duplicated or missed alert';end if;
  if (select count(*) from qp_private.trade_notifications where trade_id=tid and event_code='settled' and member_id=s)<>1 or exists(select 1 from qp_private.trade_notifications where trade_id=tid and event_code='settled' and member_id<>s) then raise exception 'settlement audience incorrect';end if;
  if not exists(select 1 from qp_private.trade_notifications where trade_id=tid and member_id=b and event_code='photo_wait') or not exists(select 1 from qp_private.trade_notifications where trade_id=tid and member_id=s and event_code='photo_changes') then raise exception 'role-specific photo alert missing';end if;
  if not exists(select 1 from qp_private.trade_notifications where trade_id=tid and member_id=b and event_code='delivered') or not exists(select 1 from qp_private.trade_notifications where trade_id=refund_tid and member_id=b and event_code='refunded') or not exists(select 1 from qp_private.trade_notifications where trade_id=cancel_tid and member_id=x and event_code='cancelled') then raise exception 'workflow/finance alert missing';end if;
  select id into seller_alert from qp_private.trade_notifications where trade_id=tid and member_id=s and event_code='matched';
  select id into buyer_alert from qp_private.trade_notifications where trade_id=tid and member_id=b and event_code='matched';
  if has_table_privilege('authenticated','qp_private.trade_notifications','select') or has_table_privilege('authenticated','qp_private.trade_notifications','update') or has_table_privilege('authenticated','qp_private.trade_notifications','insert') or has_function_privilege('authenticated','qp_private.emit_trade_notification()','execute') then raise exception 'private notification permissions leaked';end if;
  execute 'set local role anon';
  begin perform public.qp_my_trade_notifications();raise exception 'anonymous list allowed';exception when insufficient_privilege then null;end;
  begin perform public.qp_read_trade_notifications(buyer_alert,null);raise exception 'anonymous mark allowed';exception when insufficient_privilege then null;end;
  execute 'reset role';execute 'set local role authenticated';
  perform set_config('request.jwt.claim.sub',u::text,true);
  begin perform public.qp_my_trade_notifications();raise exception 'unverified list allowed';exception when insufficient_privilege then null;end;
  perform set_config('request.jwt.claim.sub',o::text,true);
  ni:=public.qp_my_trade_notifications();
  if jsonb_array_length(ni->'rows')<>0 then raise exception 'operator sees member inbox';end if;
  perform set_config('request.jwt.claim.sub',x::text,true);
  ni:=public.qp_my_trade_notifications();
  if jsonb_array_length(ni->'rows')<>2 or exists(select 1 from jsonb_array_elements(ni->'rows') r where r->>'trade_id'<>cancel_tid::text) then raise exception 'unrelated account notification scope incorrect %',ni;end if;
  ni:=public.qp_read_trade_notifications(buyer_alert,null);
  if ni->>'updated'<>'0' then raise exception 'foreign read mutation allowed';end if;
  perform set_config('request.jwt.claim.sub',b::text,true);
  ni:=public.qp_my_trade_notifications();
  nc:=(ni->>'unread_count')::bigint;
  if nc<10 or exists(select 1 from jsonb_array_elements(ni->'rows') r where (r->>'side')<>'buy' or r ?| array['buyer_id','seller_id','member_id','actor_id','note','memo','address','tracking','amount']) then raise exception 'buyer projection mismatch %',ni;end if;
  ni:=public.qp_read_trade_notifications(seller_alert,null);
  if ni->>'updated'<>'0' then raise exception 'buyer could mark seller alert';end if;
  ni:=public.qp_read_trade_notifications(buyer_alert,null);
  if ni->>'updated'<>'1' then raise exception 'single read did not update';end if;
  ni:=public.qp_read_trade_notifications(buyer_alert,null);
  if ni->>'updated'<>'0' then raise exception 'read not idempotent';end if;
  ni:=public.qp_my_trade_notifications(null,true);
  if (ni->>'unread_count')::bigint<>nc-1 or exists(select 1 from jsonb_array_elements(ni->'rows') r where r->>'read_at' is not null) then raise exception 'unread filter/count mismatch';end if;
  latest:=(ni->>'latest_id')::bigint;
  execute 'reset role';
  -- Add more notices through actual match RPCs. Restore test catalog visibility temporarily.
  update public.books set catalog_visible=true where id=bk;
  execute 'set local role authenticated';
  for i in 1..7 loop
    perform set_config('request.jwt.claim.sub',s::text,true);
    perform public.qp_place_preview_order(bk,'B','sell',13000,gen_random_uuid());
    perform set_config('request.jwt.claim.sub',b::text,true);
    perform public.qp_place_preview_order(bk,'B','buy',13000,gen_random_uuid());
  end loop;
  ni:=public.qp_my_trade_notifications();
  if jsonb_array_length(ni->'rows')<>20 or ni->>'next_cursor' is null then raise exception 'first page failed %',ni;end if;
  p2:=public.qp_my_trade_notifications((ni->>'next_cursor')::bigint,false);
  if jsonb_array_length(p2->'rows')=0 or exists(select 1 from jsonb_array_elements(ni->'rows') a join jsonb_array_elements(p2->'rows') other on a->>'id'=other->>'id') then raise exception 'pagination gap/duplicate';end if;
  ni:=public.qp_read_trade_notifications(null,latest);
  if (ni->>'updated')::bigint<>nc-1 then raise exception 'bulk read boundary mismatch %',ni;end if;
  ni:=public.qp_my_trade_notifications(null,true);
  if ni->>'unread_count'<>'7' or jsonb_array_length(ni->'rows')<>7 then raise exception 'new alerts incorrectly read %',ni;end if;
  perform set_config('request.jwt.claim.sub',s::text,true);
  ni:=public.qp_my_trade_notifications();
  if (ni->>'unread_count')::bigint<10 or exists(select 1 from jsonb_array_elements(ni->'rows') r where r->>'side'<>'sell' or r->>'read_at' is not null) then raise exception 'seller inbox incorrectly mutated';end if;
  execute 'reset role';
  raise exception using errcode='QPT01',message='Roll back all successful fixtures';
 exception when sqlstate 'QPT01' then null;
 end;
 select jsonb_build_object('books',(select count(*) from public.books),'orders',(select count(*) from public.orders),'trades',(select count(*) from public.trades),'finance',(select count(*) from qp_private.trade_finance),'photo_batches',(select count(*) from qp_private.trade_photo_batches),'photo_objects',(select count(*) from storage.objects where bucket_id='qp-trade-photos'),'shipping',(select count(*) from qp_private.trade_shipping),'finance_events',(select count(*) from qp_private.trade_finance_events),'workflow_events',(select count(*) from qp_private.operator_trade_events)) into final_counts;
 if exists(select 1 from qp_private.trade_notifications where member_id in(b,s,x,o,u)) or exists(select 1 from auth.users where id in(b,s,x,o,u)) or exists(select 1 from public.books where id in(bk,hidden)) or exists(select 1 from storage.objects where name like coalesce(tid::text,'MISSING')||'/%') then raise exception 'fixture rollback failed';end if;
 -- Other concurrent users could change global counts; assert only fixture identities in live DB.
 raise notice 'Initial: %, final: %',initial_counts,final_counts;
end $$;
select 'PASS: split binding delivery and cancellation; original A refund; operator-only reconciliation, totals, injected amount/event/revision mismatches, privacy; isolated alerts, role-specific events, read/retry, paging, read boundary, rollback; 3 matched trades (delivered+settled, refunded, unpaid cancelled); price/grade/idempotency, anonymity, photo metadata/RLS & revision, inspection hold/resume, shipping gates, refund hold, rollback; hidden book gate; operator financial queue and pagination' result,
 (select count(*) from public.books) books,(select count(*) from public.orders) orders,(select count(*) from public.trades) trades,(select count(*) from qp_private.trade_finance) finance_rows,(select count(*) from storage.objects where bucket_id='qp-trade-photos') photo_objects;
