-- Transaction-local fixtures: no real payments, alerts, warnings or account changes.
do $$
declare b uuid:=gen_random_uuid(); s uuid:=gen_random_uuid(); x uuid:=gen_random_uuid(); bk uuid:=gen_random_uuid();
 tag text:=substr(replace(b::text,'-',''),1,12); ids uuid[]:='{}'; tid uuid; d jsonb; q jsonb; old_paid timestamptz:=statement_timestamp()-interval '14 days'; before_count bigint; after_count bigint;
begin
 select count(*) into before_count from public.trades;
 begin
  insert into auth.users(id,email,email_confirmed_at,aud,role,is_anonymous) values
  (b,'qp-reminder-b-'||tag||'@example.invalid',now(),'authenticated','authenticated',false),
  (s,'qp-reminder-s-'||tag||'@example.invalid',now(),'authenticated','authenticated',false),
  (x,'qp-reminder-x-'||tag||'@example.invalid',now(),'authenticated','authenticated',false);
  insert into public.profiles(id,nickname) values(b,'B-'||tag),(s,'S-'||tag),(x,'X-'||tag);
  insert into public.books(id,title,category,sub_category,year_tag,book_type,academy,catalog_visible) values(bk,'QP-REMINDER-'||tag,'수능','수학','2027','기출','QP TEST',true);
  execute 'set local role authenticated';
  for i in 1..7 loop
   perform set_config('request.jwt.claim.sub',s::text,true);
   d:=public.qp_place_preview_order(bk,'A','sell',15000,gen_random_uuid());
   perform set_config('request.jwt.claim.sub',b::text,true);
   d:=public.qp_place_preview_order(bk,'A','buy',15000,gen_random_uuid());
   tid:=(d->>'trade_id')::uuid;
   if tid is null then raise exception 'match failed';end if;
   ids:=array_append(ids,tid);
   if i<>7 then
    d:=public.qp_act_trade_finance(tid,0,0,'pay',null);
    if d->>'payment_status' is distinct from 'paid' then raise exception 'test pay failed';end if;
   end if;
  end loop;
  execute 'reset role';
  update qp_private.trade_finance set paid_at=old_paid where trade_id in(ids[1],ids[2],ids[4]);
  insert into qp_private.trade_photo_batches(trade_id,attempt,status,submitted_at) values(ids[4],1,'submitted',old_paid+interval '1 hour');
  update public.trades set inspection_status='awaiting_intake' where id=ids[3];
  insert into qp_private.trade_shipping(trade_id,inbound_carrier,inbound_tracking,inbound_updated_at) values(ids[3],'기타','TEST-IN-REMINDER',now());
  execute 'set local role anon';
  begin perform public.qp_my_preview_dispatch_reminders();raise exception 'anonymous allowed';exception when insufficient_privilege then null;end;
  execute 'reset role';execute 'set local role authenticated';
  perform set_config('request.jwt.claim.sub',b::text,true);
  q:=public.qp_my_preview_dispatch_reminders();
  if q->>'total'<>'0' then raise exception 'buyer saw seller reminders';end if;
  perform set_config('request.jwt.claim.sub',x::text,true);
  q:=public.qp_my_preview_dispatch_reminders();
  if q->>'total'<>'0' then raise exception 'outsider saw seller reminders';end if;
  perform set_config('request.jwt.claim.sub',s::text,true);
  q:=public.qp_my_preview_dispatch_reminders();
  if q->>'total'<>'6' or jsonb_array_length(q->'rows')<>5 then raise exception 'limit/count wrong %',q;end if;
  if q->'rows'->0->>'status'<>'due_review' or q->'rows'->1->>'status'<>'due_review' then raise exception 'urgent sorting wrong %',q;end if;
  if not exists(select 1 from jsonb_array_elements(q->'rows') r where r->>'trade_id'=ids[3]::text and r->>'status'='tracking_only' and r->>'deadline' is not null) then raise exception 'tracking-only absent %',q;end if;
  if exists(select 1 from jsonb_array_elements(q->'rows') r where (select count(*) from jsonb_object_keys(r))<>5 or r ? 'buyer_id' or r ? 'dispatch' or r ? 'inbound') then raise exception 'unexpected private fields';end if;
  execute 'reset role';
  -- Remove active items from the dispatch queue to verify photo-review pause.
  update public.trades set inspection_status='received' where id in(ids[1],ids[2],ids[3]);
  execute 'set local role authenticated';perform set_config('request.jwt.claim.sub',s::text,true);
  q:=public.qp_my_preview_dispatch_reminders();
  if q->>'total'<>'3' or not exists(select 1 from jsonb_array_elements(q->'rows') r where r->>'trade_id'=ids[4]::text and r->>'status'='photo_wait' and r->'deadline'='null' and (r->>'remaining_seconds')::bigint>=169200) then raise exception 'photo review pause wrong %',q;end if;
  execute 'reset role';
  if exists(select 1 from qp_private.preview_trade_exceptions where trade_id=any(ids)) or exists(select 1 from public.profiles where id=s and coalesce(penalty_count,0)<>0) then raise exception 'read-only reminders changed state';end if;
  raise exception using errcode='P0001',message='QP_REMINDERS_ROLLBACK';
 exception when raise_exception then if sqlerrm<>'QP_REMINDERS_ROLLBACK' then raise;end if;end;
 execute 'reset role';
 select count(*) into after_count from public.trades;
 if before_count<>after_count then raise exception 'rollback count mismatch';end if;
end $$;
select 'PASS: seller-only reminder ownership, ordering, limit, photo pause, read-only behavior and rollback' as result;
