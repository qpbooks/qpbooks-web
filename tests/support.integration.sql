-- All synthetic data rolls back even when the test succeeds.
do $$
declare a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); op uuid:=gen_random_uuid(); un uuid:=gen_random_uuid();
 tag text:=substr(replace(a::text,'-',''),1,10); r uuid:=gen_random_uuid(); t uuid; d jsonb; n integer;
begin
 select count(*) into n from qp_private.support_tickets;
 begin
  insert into auth.users(id,email,email_confirmed_at,aud,role,is_anonymous) values
   (a,'qp-support-a-'||tag||'@example.invalid',now(),'authenticated','authenticated',false),
   (b,'qp-support-b-'||tag||'@example.invalid',now(),'authenticated','authenticated',false),
   (op,'qp-support-op-'||tag||'@example.invalid',now(),'authenticated','authenticated',false),
   (un,'qp-support-un-'||tag||'@example.invalid',null,'authenticated','authenticated',false);
  insert into public.profiles(id,nickname) values(a,'A-'||tag),(b,'B-'||tag),(op,'O-'||tag),(un,'U-'||tag);
  insert into qp_private.operator_accounts(user_id) values(op);
  execute 'set local role anon';
  begin perform public.qp_list_support_tickets(false,null,null,0);raise exception 'anon can list';exception when insufficient_privilege then null;end;
  execute 'reset role';execute 'set local role authenticated';
  perform set_config('request.jwt.claim.sub',un::text,true);
  begin perform public.qp_create_support_ticket(r,'catalog','new book','new book request');raise exception 'unverified can submit';exception when insufficient_privilege then null;end;
  perform set_config('request.jwt.claim.sub',a::text,true);
  d:=public.qp_create_support_ticket(r,'catalog','new book','new book request');t:=(d->>'id')::uuid;
  if t is null or d->>'status'<>'pending' or d ? 'member_id' then raise exception 'create/projection failed'; end if;
  d:=public.qp_create_support_ticket(r,'catalog','new book','new book request');
  if d->>'id'<>t::text then raise exception 'retry duplicated';end if;
  begin perform public.qp_create_support_ticket(r,'catalog','changed','new book request');raise exception 'mismatched retry accepted';exception when invalid_parameter_value then null;end;
  d:=public.qp_list_support_tickets(false,'pending','catalog',0);
  if (d->>'total')::int<>1 or d->'rows'->0->>'id'<>t::text then raise exception 'member filter failed %',d;end if;
  begin perform public.qp_list_support_tickets(true,null,null,0);raise exception 'member can list all';exception when insufficient_privilege then null;end;
  begin perform public.qp_reply_support_ticket(t,'not allowed');raise exception 'member can answer';exception when insufficient_privilege then null;end;
  begin perform * from qp_private.support_tickets;raise exception 'member has raw table access';exception when insufficient_privilege then null;end;
  perform set_config('request.jwt.claim.sub',b::text,true);
  d:=public.qp_list_support_tickets(false,null,null,0);
  if (d->>'total')::int<>0 then raise exception 'cross-member disclosure';end if;
  perform set_config('request.jwt.claim.sub',op::text,true);
  d:=public.qp_list_support_tickets(true,'pending','catalog',0);
  if not exists(select 1 from jsonb_array_elements(d->'rows') j where j->>'id'=t::text) then raise exception 'operator queue failed';end if;
  d:=public.qp_reply_support_ticket(t,'We will verify this edition.');
  if d->>'status'<>'answered' or d->>'reply'<>'We will verify this edition.' or d ? 'replied_by' then raise exception 'reply failed';end if;
  d:=public.qp_reply_support_ticket(t,'We will verify this edition.');
  begin perform public.qp_reply_support_ticket(t,'Overwrite');raise exception 'duplicate overwrite accepted';exception when serialization_failure then null;end;
  perform set_config('request.jwt.claim.sub',a::text,true);
  d:=public.qp_list_support_tickets(false,'answered',null,0);
  if d->'rows'->0->>'reply'<>'We will verify this edition.' then raise exception 'member reply missing';end if;
  for i in 1..4 loop perform public.qp_create_support_ticket(gen_random_uuid(),'other','Question '||i,'test question content');end loop;
  begin perform public.qp_create_support_ticket(gen_random_uuid(),'other','Sixth question','test question content');raise exception 'limit failed';exception when raise_exception then if sqlerrm<>'Support daily limit' then raise;end if;end;
  execute 'reset role';
  raise exception using errcode='ZX001',message='Rollback test fixtures';
 exception when sqlstate 'ZX001' then null;
 end;
 if (select count(*) from qp_private.support_tickets)<>n then raise exception 'fixture leak';end if;
end $$;
select 'PASS: verified member, anonymous denial, own-only projection, operator queue and reply, retry, limit, rollback' as result;
