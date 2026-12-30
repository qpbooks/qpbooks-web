do $test$
declare
 b uuid:=gen_random_uuid(); admin_id uuid:=gen_random_uuid(); seller uuid:=gen_random_uuid(); buyer uuid:=gen_random_uuid(); stranger uuid:=gen_random_uuid();
 sell_order uuid:=gen_random_uuid(); buy_order uuid:=gen_random_uuid(); tid uuid; r jsonb; own jsonb; policy jsonb; base_revision integer; base_beta boolean;
begin
 select revision,beta_mode into base_revision,base_beta from public.inspection_fee_policy where id=1;
 begin
  insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values
   (admin_id,admin_id||'@qp-admin-test.invalid',now(),'{}'),(seller,seller||'@qp-admin-test.invalid',now(),'{}'),
   (buyer,buyer||'@qp-admin-test.invalid',now(),'{}'),(stranger,stranger||'@qp-admin-test.invalid',now(),'{"role":"admin"}');
  insert into public.profiles(id,nickname) values(admin_id,'qa-'||left(admin_id::text,12)),(seller,'qs-'||left(seller::text,12)),(buyer,'qb-'||left(buyer::text,12)),(stranger,'qx-'||left(stranger::text,12));
  insert into public.books(id,title,category,sub_category,year_tag,book_type,academy) values(b,'QP operator rollback verification','수능','수학','2027','교재','테스트');
  insert into qp_private.operator_accounts(user_id) values(admin_id);
  perform set_config('request.jwt.claim.sub',seller::text,true);
  perform public.qp_place_preview_order(b,'A','sell',25000,sell_order);
  perform set_config('request.jwt.claim.sub',buyer::text,true);
  r:=public.qp_place_preview_order(b,'A','buy',25000,buy_order);tid:=(r->>'trade_id')::uuid;
  if tid is null or (select workflow_revision from public.trades where id=tid)<>0 then raise exception 'fixture not matched'; end if;
  if public.qp_is_operator() then raise exception 'ordinary member has operator rights'; end if;
  begin perform public.qp_operator_list_trades(null,'',0);raise exception 'ordinary list allowed';exception when sqlstate '42501' then null;end;
  begin perform public.qp_operator_trade_log(tid);raise exception 'ordinary audit allowed';exception when sqlstate '42501' then null;end;
  begin perform public.qp_operator_transition(tid,0,'approve_photo',null,null);raise exception 'ordinary update allowed';exception when sqlstate '42501' then null;end;
  begin perform public.qp_operator_update_fee_policy(base_revision,false,3500,array[1000,2000,3000,4000],array[1000,2000,3000,4000]);raise exception 'ordinary fee update allowed';exception when sqlstate '42501' then null;end;
  perform set_config('request.jwt.claim.sub',stranger::text,true);
  if public.qp_is_operator() or public.qp_my_preview_trades()<>'[]'::jsonb then raise exception 'metadata spoof or trade leak'; end if;
  perform set_config('request.jwt.claim.sub',admin_id::text,true);
  if not public.qp_is_operator() then raise exception 'operator not recognized'; end if;
  r:=public.qp_operator_list_trades('pending_photo',tid::text,0);
  if (r->>'total')::int<>1 or r->'rows'->0->>'id'<>tid::text or r->'rows'->0 ? 'buyer_id' or r->'rows'->0 ? 'seller_id' then raise exception 'operator listing failed or includes participant IDs'; end if;
  begin perform public.qp_operator_transition(tid,0,'ship',null,null);raise exception 'skip allowed';exception when sqlstate '22023' then null;end;
  -- Private photo workflow now guards approval. Independent downstream fixture starts after photo review.
  begin perform public.qp_operator_transition(tid,0,'approve_photo',null,'사진 확인 테스트');raise exception 'approval without evidence allowed';exception when sqlstate '22023' then null;end;
  update public.trades set inspection_status='awaiting_intake',workflow_revision=1,workflow_updated_at=clock_timestamp() where id=tid;
  begin perform public.qp_operator_transition(tid,0,'receive',null,null);raise exception 'stale update allowed';exception when sqlstate '40001' then null;end;
  perform public.qp_operator_transition(tid,1,'receive',null,null);
  perform public.qp_operator_transition(tid,2,'start_inspection',null,null);
  begin perform public.qp_operator_transition(tid,3,'pass_inspection','B',null);raise exception 'mismatched grade passed';exception when sqlstate '22023' then null;end;
  begin perform public.qp_operator_transition(tid,3,'hold','B',null);raise exception 'hold without reason allowed';exception when sqlstate '22023' then null;end;
  r:=public.qp_operator_transition(tid,3,'hold','B','등급 차이 테스트');
  if r->>'inspection_status'<>'on_hold' or (select hold_from_status from public.trades where id=tid)<>'inspecting' then raise exception 'hold did not preserve stage'; end if;
  begin perform public.qp_operator_transition(tid,4,'ship',null,null);raise exception 'held trade shipped';exception when sqlstate '22023' then null;end;
  perform public.qp_operator_transition(tid,4,'resume',null,'재검수 테스트');
  perform public.qp_operator_transition(tid,5,'pass_inspection','A','정상 검수 테스트');
  perform public.qp_operator_transition(tid,6,'ship',null,null);
  r:=public.qp_operator_transition(tid,7,'complete_delivery',null,null);
  if r->>'inspection_status'<>'delivered' or (r->>'workflow_revision')::int<>8 or jsonb_array_length(public.qp_operator_trade_log(tid))<>7 then raise exception 'workflow or audit invalid'; end if;
  begin perform public.qp_operator_transition(tid,8,'hold',null,'완료 거래');raise exception 'completed trade mutable';exception when sqlstate '22023' then null;end;
  begin perform public.qp_operator_update_fee_policy(base_revision,true,3500,array[2000,1000,3000,4000],array[1000,2000,3000,4000]);raise exception 'invalid tier allowed';exception when sqlstate '22023' then null;end;
  policy:=public.qp_operator_update_fee_policy(base_revision,false,3500,array[1100,2100,3100,4100],array[1000,2000,3000,4000]);
  if (policy->>'revision')::int<>base_revision+1 or (policy->>'beta_mode')::boolean or (select count(*) from qp_private.operator_fee_events where policy_revision=base_revision+1)<>1 then raise exception 'fee policy or audit invalid';end if;
  begin perform public.qp_operator_update_fee_policy(base_revision,true,3500,array[1000,2000,3000,4000],array[1000,2000,3000,4000]);raise exception 'stale fee update allowed';exception when sqlstate '40001' then null;end;
  if not exists(select from public.trades where id=tid and fee_policy_revision=base_revision and fee_beta_mode=base_beta and inspection_status='delivered') then raise exception 'fee revision changed on old trade'; end if;
  perform set_config('request.jwt.claim.sub',buyer::text,true);
  own:=public.qp_my_preview_trades();
  if not exists(select from jsonb_array_elements(own) item where item->>'id'=tid::text and item->>'inspection_status'='delivered' and item->>'observed_grade'='A' and not item ? 'memo' and not item ? 'actor_id') then raise exception 'customer status unsafe or absent';end if;
  perform set_config('request.jwt.claim.sub',admin_id::text,true);
  update qp_private.operator_accounts set enabled=false where user_id=admin_id;
  if public.qp_is_operator() then raise exception 'disabled operator still active';end if;
  begin perform public.qp_operator_list_trades(null,'',0);raise exception 'disabled access allowed';exception when sqlstate '42501' then null;end;
  if has_table_privilege('authenticated','qp_private.operator_accounts','SELECT') or has_table_privilege('authenticated','qp_private.operator_accounts','INSERT') or has_table_privilege('authenticated','qp_private.operator_trade_events','SELECT') or has_table_privilege('authenticated','public.trades','UPDATE') or has_function_privilege('anon','public.qp_operator_transition(uuid,integer,text,text,text)','EXECUTE') or has_function_privilege('anon','public.qp_operator_list_trades(text,text,integer)','EXECUTE') then raise exception 'unsafe grants';end if;
  raise exception using errcode='ZX003',message='PASS rollback admin test';
 exception when sqlstate 'ZX003' then null;
 end;
 if exists(select from public.books where id=b) or exists(select from auth.users where id in(admin_id,seller,buyer,stranger)) or (select revision from public.inspection_fee_policy where id=1)<>base_revision then raise exception 'rollback failed';end if;
end
$test$;
select 'PASS: deny ordinary and spoofed users, allowed operator, state transitions, stale writes, hold and grade validation, audit, fee policy, privacy, rollback' as verification,
(select count(*) from qp_private.operator_accounts) as operators,
(select count(*) from public.orders) as orders_remaining,
(select count(*) from public.trades) as trades_remaining,
(select revision from public.inspection_fee_policy where id=1) as fee_revision,
(select beta_mode from public.inspection_fee_policy where id=1) as beta_mode;