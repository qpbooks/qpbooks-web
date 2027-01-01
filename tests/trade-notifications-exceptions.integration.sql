-- Transaction-only integration test. All created members, trades, warnings, holidays,
-- returns, events and financial changes are explicitly rolled back inside a subtransaction.
do $$
declare
 b uuid:=gen_random_uuid(); s uuid:=gen_random_uuid(); o uuid:=gen_random_uuid(); x uuid:=gen_random_uuid(); bk uuid:=gen_random_uuid();
 tag text:=substr(replace(b::text,'-',''),1,12); ids uuid[]:='{}'; tid uuid; d jsonb; q jsonb; a jsonb; before_counts jsonb; after_counts jsonb; old_paid timestamptz:=clock_timestamp()-interval '14 days'; pv int;
begin
 select jsonb_build_object('books',(select count(*) from public.books),'orders',(select count(*) from public.orders),'trades',(select count(*) from public.trades),'profiles',(select count(*) from public.profiles),'case',(select count(*) from qp_private.preview_trade_exceptions),'events',(select count(*) from qp_private.preview_trade_exception_events),'holiday',(select count(*) from qp_private.preview_dispatch_holidays),'finance',(select count(*) from qp_private.trade_finance)) into before_counts;
 begin
  insert into auth.users(id,email,email_confirmed_at,aud,role,is_anonymous) values
  (b,'qp-exception-b-'||tag||'@example.invalid',now(),'authenticated','authenticated',false),
  (s,'qp-exception-s-'||tag||'@example.invalid',now(),'authenticated','authenticated',false),
  (o,'qp-exception-o-'||tag||'@example.invalid',now(),'authenticated','authenticated',false),
  (x,'qp-exception-x-'||tag||'@example.invalid',now(),'authenticated','authenticated',false);
  insert into public.profiles(id,nickname) values(b,'B-'||tag),(s,'S-'||tag),(o,'O-'||tag),(x,'X-'||tag);
  insert into qp_private.operator_accounts(user_id) values(o);
  insert into public.books(id,title,category,sub_category,year_tag,book_type,academy,catalog_visible) values(bk,'QP-EXCEPT-'||tag,'수능','수학','2027','기출','QP TEST',true);
  if not qp_private.preview_holiday_active('2027-01-01') or qp_private.preview_work_seconds('2027-01-01 09:00+09','2027-01-01 17:00+09')<>0 then raise exception 'published calendar failed';end if;
  if qp_private.preview_work_seconds('2027-01-08 15:00+09','2027-01-11 15:00+09')<>86400 then raise exception 'weekend calculation failed';end if;
  if qp_private.preview_add_work_seconds('2027-01-08 15:00+09',172800) is distinct from '2027-01-12 15:00+09'::timestamptz then raise exception 'weekend due date failed';end if;
  execute 'set local role authenticated';perform set_config('request.jwt.claim.sub',o::text,true);
  q:=public.qp_operator_preview_holidays(2027);
  if jsonb_array_length(q)<>24 or q->0->>'published' is distinct from 'true' or q->0->>'revision' is distinct from '0' then raise exception 'published holidays list failed %',q;end if;
  d:=public.qp_operator_preview_set_holiday('2027-01-01','TEST correction',false,0);
  if d->>'active' is distinct from 'false' then raise exception 'published override failed';end if;
  d:=public.qp_operator_preview_set_holiday('2027-01-01','TEST correction',true,1);
  d:=public.qp_operator_preview_set_holiday('2027-01-11','TEST calendar fixture',true,0);
  if d->>'revision' is distinct from '1' then raise exception 'holiday creation failed';end if;
  begin perform public.qp_operator_preview_set_holiday('2027-01-11','TEST duplicate',true,0);raise exception 'stale holiday allowed';exception when serialization_failure then null;end;
  execute 'reset role';
  if qp_private.preview_add_work_seconds('2027-01-08 15:00+09',172800) is distinct from '2027-01-13 15:00+09'::timestamptz then raise exception 'holiday exclusion failed';end if;
  execute 'set local role authenticated';perform set_config('request.jwt.claim.sub',o::text,true);
  d:=public.qp_operator_preview_set_holiday('2027-01-11','TEST calendar fixture',false,1);
  if d->>'active' is distinct from 'false' then raise exception 'holiday deactivation failed';end if;
  -- Create 7 paid preview trades through real order and finance RPCs.
  for i in 1..7 loop
    perform set_config('request.jwt.claim.sub',s::text,true);
    d:=public.qp_place_preview_order(bk,'A','sell',15000,gen_random_uuid());
    perform set_config('request.jwt.claim.sub',b::text,true);
    d:=public.qp_place_preview_order(bk,'A','buy',15000,gen_random_uuid());
    tid:=(d->>'trade_id')::uuid;if tid is null then raise exception 'match failed %',d;end if;
    ids:=array_append(ids,tid);
    d:=public.qp_act_trade_finance(tid,0,0,'pay',null);
    if d->>'payment_status' is distinct from 'paid' then raise exception 'payment fixture failed';end if;
  end loop;
  execute 'reset role';
  update qp_private.trade_finance set paid_at=old_paid where trade_id=any(ids);
  -- Paused photo review: seller submitted an hour after payment.
  insert into qp_private.trade_photo_batches(trade_id,attempt,status,submitted_at) values(ids[5],1,'submitted',old_paid+interval '1 hour');
  -- Resolved photos; simulate test intake-ready states and verified manual inbound tracking.
  update public.trades set inspection_status='awaiting_intake' where id in(ids[6],ids[7]);
  insert into qp_private.trade_shipping(trade_id,inbound_carrier,inbound_tracking,inbound_updated_at) values
   (ids[6],'기타','TEST-IN-0006',now()),(ids[7],'기타','TEST-IN-0007',now());
  -- Check both no policy access and wrong identity access.
  execute 'set local role anon';
  begin perform public.qp_operator_preview_exception_queue('all',tag,0);raise exception 'anon queue allowed';exception when insufficient_privilege then null;end;
  execute 'reset role';execute 'set local role authenticated';perform set_config('request.jwt.claim.sub',x::text,true);
  begin perform public.qp_operator_preview_exception_detail(ids[1]);raise exception 'nonoperator detail allowed';exception when insufficient_privilege then null;end;
  begin perform public.qp_operator_preview_exception_action(ids[1],0,0,1,'record_warning','{"note":"TEST","confirmed":true,"exceptions_checked":true}');raise exception 'nonoperator warning allowed';exception when insufficient_privilege then null;end;
  begin perform public.qp_operator_preview_set_holiday('2027-01-12','TEST',true,0);raise exception 'nonoperator holiday allowed';exception when insufficient_privilege then null;end;
  if has_table_privilege('authenticated','qp_private.preview_trade_exceptions','select') or has_table_privilege('authenticated','qp_private.preview_trade_exception_events','insert') then raise exception 'private table grant leak';end if;
  perform set_config('request.jwt.claim.sub',o::text,true);
  q:=public.qp_operator_preview_exception_queue('dispatch',tag,0);
  if q->>'total' is distinct from '7' or (q->'rows'->0) ? 'seller_id' or (q->'rows'->0) ? 'buyer_id' then raise exception 'queue projection failed %',q;end if;
  q:=public.qp_operator_preview_exception_queue('due',tag,0);
  if q->>'total' is distinct from '6' then raise exception 'due-only filter failed %',q;end if;
  d:=public.qp_operator_preview_exception_detail(ids[5]);
  if d->>'dispatch_status' is distinct from 'photo_wait' or (d->'actions') ? 'record_warning' or (d->'clock'->>'elapsed_seconds')::bigint>3600 then raise exception 'photo wait incorrectly counted %',d;end if;
  begin perform public.qp_operator_preview_exception_action(ids[5],0,0,1,'record_warning','{"note":"TEST paused","confirmed":true,"exceptions_checked":true}');raise exception 'photo-wait warning allowed';exception when invalid_parameter_value then null;end;
  for i in 1..4 loop
   d:=public.qp_operator_preview_exception_detail(ids[i]);
   if d->>'dispatch_status' is distinct from 'due_review' or not ((d->'actions') ? 'record_warning') then raise exception 'overdue detection failed %',d;end if;
   if i=1 then
    begin perform public.qp_operator_preview_exception_action(ids[i],0,0,1,'record_warning','{"note":"TEST missing confirmed","confirmed":true}');raise exception 'missing exception check allowed';exception when invalid_parameter_value then null;end;
   end if;
   d:=public.qp_operator_preview_exception_action(ids[i],0,0,1,'record_warning','{"note":"TEST no actual pickup verified","confirmed":true,"exceptions_checked":true}');
   if d->>'trade_status' is distinct from 'on_hold' or (d->>'test_warning_count')::int<>i or (d->'dispatch'->>'warning_ordinal')::int<>i or d->'dispatch'->>'recommendation' is distinct from (array['warning','restrict_7_days','restrict_30_days','permanent_review'])[i] then raise exception 'warning count/hold failed %',d;end if;
   if i=1 then
    begin perform public.qp_operator_transition(ids[i],1,'resume',null,'TEST legacy bypass');raise exception 'warning resume allowed';exception when invalid_parameter_value then null;end;
    begin perform public.qp_operator_preview_exception_action(ids[i],0,0,1,'record_warning','{"note":"TEST retry","confirmed":true,"exceptions_checked":true}');raise exception 'stale duplicate allowed';exception when serialization_failure then null;end;
    begin perform public.qp_operator_preview_exception_action(ids[i],1,1,1,'test_refund','{"note":"TEST missing check","confirmed":true}');raise exception 'refund without parcel confirmation';exception when invalid_parameter_value then null;end;
    d:=public.qp_operator_preview_exception_action(ids[i],1,1,1,'test_refund','{"note":"TEST preview cancellation","confirmed":true,"refund_checked":true}');
    if d->>'payment_status' is distinct from 'refunded' then raise exception 'test refund failed %',d;end if;
   end if;
  end loop;
  d:=public.qp_operator_preview_exception_action(ids[4],1,1,1,'reverse_warning','{"note":"TEST exemption after review","confirmed":true}');
  if d->>'test_warning_count' is distinct from '3' or d->>'dispatch_status' is distinct from 'exempt' then raise exception 'warning reversal/count failed';end if;
  -- No profile penalty field was ever updated.
  execute 'reset role';select penalty_count into pv from public.profiles where id=s;if coalesce(pv,0)<>0 then raise exception 'actual penalty changed';end if;
  execute 'set local role authenticated';perform set_config('request.jwt.claim.sub',o::text,true);
  -- A timestamp alone or a changed tracking number cannot establish dispatch.
  d:=public.qp_operator_preview_exception_detail(ids[6]);
  a:=jsonb_build_object('note','TEST accepted by carrier','confirmed',true,'accepted_at',to_char((old_paid+interval '1 hour') at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'),'carrier','기타','tracking','TEST-IN-WRONG','shipping_revision',d->'inbound'->'revision');
  begin perform public.qp_operator_preview_exception_action(ids[6],0,0,1,'confirm_dispatch',a);raise exception 'wrong tracking acceptance allowed';exception when invalid_parameter_value then null;end;
  d:=public.qp_operator_preview_exception_action(ids[6],0,0,1,'confirm_dispatch',a||jsonb_build_object('tracking','TEST-IN-0006'));
  if d->>'dispatch_status' is distinct from 'accepted' or (d->'actions') ? 'record_warning' then raise exception 'on-time dispatch classified incorrectly %',d;end if;
  -- Inspection: existing transition takes intake and starts physical inspection.
  d:=public.qp_operator_transition(ids[7],0,'receive',null,null);
  d:=public.qp_operator_transition(ids[7],1,'start_inspection',null,null);
  begin perform public.qp_operator_preview_exception_action(ids[7],0,2,1,'reject_inspection','{"note":"TEST invalid grade","confirmed":true,"reason":"grade_mismatch","grade":"A","payer":"seller"}');raise exception 'same grade rejection allowed';exception when invalid_parameter_value then null;end;
  d:=public.qp_operator_preview_exception_action(ids[7],0,2,1,'reject_inspection','{"note":"TEST grading mismatch","confirmed":true,"reason":"grade_mismatch","grade":"B","payer":"seller"}');
  if d->>'inspection_state' is distinct from 'return_pending' or d->>'trade_status' is distinct from 'on_hold' or d->'inspection'->>'grade' is distinct from 'B' then raise exception 'reject failed %',d;end if;
  begin perform public.qp_operator_transition(ids[7],3,'resume',null,'TEST bypass');raise exception 'inspection rejection resume allowed';exception when invalid_parameter_value then null;end;
  begin perform public.qp_operator_preview_exception_action(ids[7],1,3,1,'record_return','{"note":"TEST return too early","confirmed":true,"carrier":"기타","tracking":"TEST-RETURN-1"}');raise exception 'return before refund allowed';exception when invalid_parameter_value then null;end;
  d:=public.qp_operator_preview_exception_action(ids[7],1,3,1,'test_refund','{"note":"TEST full refund","confirmed":true,"refund_checked":true}');
  if d->>'payment_status' is distinct from 'refunded' then raise exception 'inspection refund failed %',d;end if;
  begin perform public.qp_operator_preview_exception_action(ids[7],2,3,2,'record_return','{"note":"TEST bad tracking","confirmed":true,"carrier":"기타","tracking":"1234567890"}');raise exception 'real-looking tracking allowed';exception when invalid_parameter_value then null;end;
  d:=public.qp_operator_preview_exception_action(ids[7],2,3,2,'record_return','{"note":"TEST virtual return","confirmed":true,"carrier":"기타","tracking":"TEST-RETURN-1"}');
  if d->>'inspection_state' is distinct from 'return_sent' then raise exception 'return send failed %',d;end if;
  q:=public.qp_operator_preview_exception_queue('return',tag,0);if q->>'total' is distinct from '1' then raise exception 'return queue incorrect %',q;end if;
  d:=public.qp_operator_preview_exception_action(ids[7],3,3,2,'complete_return','{"note":"TEST virtual delivery complete","confirmed":true}');
  if d->>'inspection_state' is distinct from 'return_complete' or jsonb_array_length(d->'events')<>4 then raise exception 'return completion / audit failed %',d;end if;
  q:=public.qp_operator_preview_exception_queue('return',tag,0);if q->>'total' is distinct from '0' then raise exception 'closed return still pending';end if;
  execute 'reset role';
  if (select count(*) from qp_private.trade_notifications where trade_id=ids[1] and event_code='refunded')<>2 then raise exception 'exception refund notice duplicate/missing';end if;
  if not exists(select 1 from qp_private.trade_notifications where trade_id=ids[1] and member_id=s and event_code='dispatch_warning') or exists(select 1 from qp_private.trade_notifications where trade_id=ids[1] and member_id=b and event_code='dispatch_warning') then raise exception 'warning notification scope incorrect';end if;
  if not exists(select 1 from qp_private.trade_notifications where trade_id=ids[4] and member_id=s and event_code='warning_reversed') then raise exception 'reversal notice missing';end if;
  if (select count(*) from qp_private.trade_notifications where trade_id=ids[6] and event_code='dispatch_confirmed')<>2 then raise exception 'dispatch notice missing';end if;
  if (select count(*) from qp_private.trade_notifications where trade_id=ids[7] and event_code='inspection_rejected')<>2 or not exists(select 1 from qp_private.trade_notifications where trade_id=ids[7] and member_id=s and event_code='return_sent') or not exists(select 1 from qp_private.trade_notifications where trade_id=ids[7] and member_id=s and event_code='return_complete') or exists(select 1 from qp_private.trade_notifications where trade_id=ids[7] and member_id=b and event_code in('return_sent','return_complete')) then raise exception 'inspection/return notices incorrect';end if;
  raise exception using errcode='P0001',message='QP_PREVIEW_EXCEPTION_ROLLBACK';
 exception when raise_exception then if sqlerrm<>'QP_PREVIEW_EXCEPTION_ROLLBACK' then raise;end if;end;
 execute 'reset role';
 select jsonb_build_object('books',(select count(*) from public.books),'orders',(select count(*) from public.orders),'trades',(select count(*) from public.trades),'profiles',(select count(*) from public.profiles),'case',(select count(*) from qp_private.preview_trade_exceptions),'events',(select count(*) from qp_private.preview_trade_exception_events),'holiday',(select count(*) from qp_private.preview_dispatch_holidays),'finance',(select count(*) from qp_private.trade_finance)) into after_counts;
 if exists(select 1 from qp_private.trade_notifications where member_id in(b,s,o,x)) then raise exception 'notification fixture rollback failed';end if;
 if after_counts is distinct from before_counts then raise exception 'fixture rollback counts mismatch % %',before_counts,after_counts;end if;
end $$;
select 'PASS: exception notifications scoped and deduplicated; preview exception integration, fixtures rolled back' as result;
