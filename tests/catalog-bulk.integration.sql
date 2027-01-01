-- Transaction-only test; no real catalog, user or audit event is changed.
do $$
declare op uuid:=gen_random_uuid(); member uuid:=gen_random_uuid(); tag text:=substr(gen_random_uuid()::text,1,8);
 base jsonb; second jsonb; invalid jsonb; result jsonb; before_count bigint; after_count bigint; before_events bigint; after_events bigint;
begin
 select count(*) into before_count from public.books;
 select count(*) into before_events from qp_private.operator_catalog_events;
 begin
  insert into auth.users(id,email,email_confirmed_at,aud,role,is_anonymous) values
   (op,'qp-bulk-op-'||tag||'@example.invalid',now(),'authenticated','authenticated',false),
   (member,'qp-bulk-member-'||tag||'@example.invalid',now(),'authenticated','authenticated',false);
  insert into public.profiles(id,nickname) values(op,'BULKOP-'||tag),(member,'BULKUSER-'||tag);
  insert into qp_private.operator_accounts(user_id) values(op);
  base:=jsonb_build_object('title','QP-BULK-'||tag,'category','수능','sub_category','수학','year_tag','2027','book_type','기출','academy','QP TEST','instructor','TEST','aliases','[]'::jsonb,'catalog_visible',true,'cover_path','not-allowed.jpg');
  second:=base||jsonb_build_object('title','QP-BULK-2-'||tag);
  invalid:=base||jsonb_build_object('title','');
  execute 'set local role anon';
  begin perform public.qp_operator_catalog_duplicate_checks(jsonb_build_array(base));raise exception 'anon read allowed';exception when insufficient_privilege then null;end;
  begin perform public.qp_operator_catalog_import_batch(jsonb_build_array(base));raise exception 'anon write allowed';exception when insufficient_privilege then null;end;
  execute 'reset role';execute 'set local role authenticated';
  perform set_config('request.jwt.claim.sub',member::text,true);
  begin perform public.qp_operator_catalog_duplicate_checks(jsonb_build_array(base));raise exception 'member read allowed';exception when insufficient_privilege then null;end;
  begin perform public.qp_operator_catalog_import_batch(jsonb_build_array(base));raise exception 'member write allowed';exception when insufficient_privilege then null;end;
  perform set_config('request.jwt.claim.sub',op::text,true);
  result:=public.qp_operator_catalog_duplicate_checks(jsonb_build_array(base,second));
  if result is distinct from '[false,false]'::jsonb then raise exception 'unexpected duplicate result %',result;end if;
  result:=public.qp_operator_catalog_import_batch(jsonb_build_array(base,invalid,base,second));
  if result->0->>'status' is distinct from 'saved' or result->1->>'status' is distinct from 'failed'
   or result->2->>'status' is distinct from 'duplicate' or result->3->>'status' is distinct from 'saved' then raise exception 'batch outcome incorrect %',result;end if;
  if public.qp_operator_catalog_duplicate_checks(jsonb_build_array(base||jsonb_build_object('title',lower(base->>'title'),'academy',' qp test '),second)) is distinct from '[true,true]'::jsonb then raise exception 'hidden/trim/case identity failed';end if;
  if public.qp_operator_catalog_import_batch(jsonb_build_array(base,second)) is distinct from '[{"status":"duplicate"},{"status":"duplicate"}]'::jsonb then raise exception 'retry created duplicates';end if;
  begin perform public.qp_operator_catalog_import_batch((select jsonb_agg(base) from generate_series(1,26)));raise exception 'oversized import allowed';exception when invalid_parameter_value then null;end;
  begin perform public.qp_operator_catalog_duplicate_checks((select jsonb_agg(base) from generate_series(1,501)));raise exception 'oversized check allowed';exception when invalid_parameter_value then null;end;
  execute 'reset role';
  if (select count(*) from public.books where title in (base->>'title',second->>'title') and catalog_visible=false and cover_path is null)<>2 then raise exception 'hidden/cover rule failed';end if;
  if (select count(*) from qp_private.operator_catalog_events where actor_id=op and action='create')<>2 then raise exception 'expected two audited creates';end if;
  raise sqlstate 'P0099' using message='QP bulk test rollback';
 exception when sqlstate 'P0099' then null;
 end;
 execute 'reset role';
 select count(*) into after_count from public.books;
 select count(*) into after_events from qp_private.operator_catalog_events;
 if before_count<>after_count or before_events<>after_events then raise exception 'fixture leak';end if;
 raise notice 'PASS: operator batch, hidden/no cover enforcement, duplicates, invalid row, retry, limits, member/anon denial, audit, rollback';
end $$;
select 'PASS: catalog bulk integration (fixtures rolled back)' as result;
