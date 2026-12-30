
-- Rollback-only regression. Does not create any real Storage object or modify existing rows.
begin;
select set_config('qp.test.admin',(select user_id::text from qp_private.operator_accounts where enabled limit 1),true);
select set_config('qp.test.seller',(select u.id::text from auth.users u join public.profiles p on p.id=u.id where u.email_confirmed_at is not null and not u.is_anonymous and not exists(select 1 from qp_private.operator_accounts a where a.user_id=u.id and a.enabled) order by u.id limit 1),true);
select set_config('qp.test.buyer',(select u.id::text from auth.users u join public.profiles p on p.id=u.id where u.email_confirmed_at is not null and not u.is_anonymous and not exists(select 1 from qp_private.operator_accounts a where a.user_id=u.id and a.enabled) order by u.id offset 1 limit 1),true);
with book as (insert into public.books(title,category,sub_category,year_tag,book_type,academy,instructor,catalog_visible) values('QP 사진 롤백 '||gen_random_uuid()::text,'수능','수학','2027','N제','QP test','test',true) returning id) select set_config('qp.test.book',(select id::text from book),true);
set local role authenticated;
do $$
declare seller text:=current_setting('qp.test.seller'); buyer text:=current_setting('qp.test.buyer'); admin text:=current_setting('qp.test.admin');
 book uuid:=current_setting('qp.test.book')::uuid; tid uuid; bid uuid; r jsonb; path text;
begin
 if seller='' or buyer='' or admin='' then raise exception 'Verified seller, buyer and operator required'; end if;
 perform set_config('request.jwt.claim.sub',seller,true);perform set_config('request.jwt.claims',jsonb_build_object('sub',seller,'role','authenticated','is_anonymous',false)::text,true);
 perform public.qp_place_preview_order(book,'A','sell',12000,gen_random_uuid());
 perform set_config('request.jwt.claim.sub',buyer,true);perform set_config('request.jwt.claims',jsonb_build_object('sub',buyer,'role','authenticated','is_anonymous',false)::text,true);
 r:=public.qp_place_preview_order(book,'A','buy',12000,gen_random_uuid());tid:=(r->>'trade_id')::uuid;
 if tid is null then raise exception 'Test match not created'; end if;
 perform set_config('qp.test.trade',tid::text,true);
 begin perform public.qp_seller_get_trade_photos(tid);raise exception 'Buyer can read seller details'; exception when insufficient_privilege then null; end;
 begin perform public.qp_seller_begin_trade_photos(tid,0);raise exception 'Buyer can create photo batch'; exception when insufficient_privilege then null; end;
 begin perform public.qp_operator_get_trade_photos(tid);raise exception 'Buyer can use operator review'; exception when insufficient_privilege then null; end;
 perform set_config('request.jwt.claim.sub',admin,true);perform set_config('request.jwt.claims',jsonb_build_object('sub',admin,'role','authenticated','is_anonymous',false)::text,true);
 begin perform public.qp_operator_transition(tid,0,'approve_photo',null,null);raise exception 'Approval without submission allowed'; exception when invalid_parameter_value then null; end;
 perform set_config('request.jwt.claim.sub',seller,true);perform set_config('request.jwt.claims',jsonb_build_object('sub',seller,'role','authenticated','is_anonymous',false)::text,true);
 r:=public.qp_seller_get_trade_photos(tid);if r->>'photo_status'<>'not_submitted' then raise exception 'Initial state incorrect';end if;
 r:=public.qp_seller_begin_trade_photos(tid,0);bid:=(r->>'batch_id')::uuid;
 if r->>'photo_status'<>'draft' or (r->>'attempt')::int<>1 or bid is null then raise exception 'Draft create failed: %',r;end if;
 if (public.qp_seller_begin_trade_photos(tid,0)->>'batch_id')::uuid<>bid then raise exception 'Duplicate begin created another batch';end if;
 perform set_config('qp.test.batch',bid::text,true);
 path:=tid::text||'/'||bid::text||'/front.jpg';perform set_config('qp.test.path',path,true);
 if not qp_private.photo_can_read(path) or not qp_private.photo_can_write(path) then raise exception 'Seller draft path denied';end if;
 if qp_private.photo_can_write(tid::text||'/'||bid::text||'/fake.jpg') or qp_private.photo_can_write('invalid') then raise exception 'Invalid path allowed';end if;
 if qp_private.photo_can_write(tid::text||'/'||gen_random_uuid()::text||'/front.jpg') then raise exception 'Unissued batch allowed';end if;
 begin perform public.qp_seller_submit_trade_photos(tid,bid,0);raise exception 'Missing required files allowed';exception when invalid_parameter_value then null;end;
 begin perform public.qp_seller_begin_trade_photos(tid,99);raise exception 'Stale request allowed';exception when serialization_failure then null;end;
 perform set_config('request.jwt.claim.sub',buyer,true);perform set_config('request.jwt.claims',jsonb_build_object('sub',buyer,'role','authenticated','is_anonymous',false)::text,true);
 if qp_private.photo_can_read(path) or qp_private.photo_can_write(path) then raise exception 'Buyer photo access allowed';end if;
 if (select x->>'photo_status' from jsonb_array_elements(public.qp_my_preview_trades()) x where x->>'id'=tid::text)<>'not_submitted' then raise exception 'Draft exposed to buyer';end if;
 perform set_config('request.jwt.claim.sub',admin,true);perform set_config('request.jwt.claims',jsonb_build_object('sub',admin,'role','authenticated','is_anonymous',false)::text,true);
 if qp_private.photo_can_read(path) or qp_private.photo_can_write(path) then raise exception 'Operator can access unsubmitted draft';end if;
 r:=public.qp_operator_get_trade_photos(tid);if r->>'photo_status'<>'draft' or r->'files'<>'[]'::jsonb then raise exception 'Draft files exposed';end if;
end $$;
reset role;
-- Exercise reviewer behavior with a synthetic *submission record* only, never imaginary Storage metadata.
-- Approval must still fail because no actual objects exist; correction must remain possible.
update qp_private.trade_photo_batches set status='submitted',submitted_at=clock_timestamp() where id=current_setting('qp.test.batch')::uuid;
update public.trades set workflow_revision=1,workflow_updated_at=clock_timestamp() where id=current_setting('qp.test.trade')::uuid;
set local role authenticated;
do $$
declare seller text:=current_setting('qp.test.seller');buyer text:=current_setting('qp.test.buyer');admin text:=current_setting('qp.test.admin');tid uuid:=current_setting('qp.test.trade')::uuid;bid uuid:=current_setting('qp.test.batch')::uuid;
 path text:=current_setting('qp.test.path'); newpath text; r jsonb;
begin
 perform set_config('request.jwt.claim.sub',admin,true);perform set_config('request.jwt.claims',jsonb_build_object('sub',admin,'role','authenticated','is_anonymous',false)::text,true);
 if not qp_private.photo_can_read(path) or qp_private.photo_can_write(path) then raise exception 'Reviewer submitted access wrong';end if;
 begin perform public.qp_operator_transition(tid,1,'approve_photo',null,null);raise exception 'Missing actual files accepted';exception when invalid_parameter_value then null;end;
 begin perform public.qp_operator_transition(tid,1,'request_photo_changes',null,null);raise exception 'Correction without reason accepted';exception when invalid_parameter_value then null;end;
 r:=public.qp_operator_transition(tid,1,'request_photo_changes',null,'필기 상태를 다시 보여 주세요.');
 if r->>'inspection_status'<>'pending_photo' or r->>'photo_status'<>'changes_requested' or (r->>'workflow_revision')::int<>2 then raise exception 'Correction transition wrong: %',r;end if;
 perform set_config('request.jwt.claim.sub',buyer,true);perform set_config('request.jwt.claims',jsonb_build_object('sub',buyer,'role','authenticated','is_anonymous',false)::text,true);
 if qp_private.photo_can_read(path) or qp_private.photo_can_write(path) then raise exception 'Buyer access to submitted batch allowed';end if;
 r:=(select x from jsonb_array_elements(public.qp_my_preview_trades()) x where x->>'id'=tid::text);
 if r->>'photo_review_note' is not null or r->>'photo_status'<>'changes_requested' then raise exception 'Buyer sees reviewer note or incorrect state';end if;
 perform set_config('request.jwt.claim.sub',seller,true);perform set_config('request.jwt.claims',jsonb_build_object('sub',seller,'role','authenticated','is_anonymous',false)::text,true);
 r:=public.qp_seller_get_trade_photos(tid);
 if r->>'review_note'<>'필기 상태를 다시 보여 주세요.' or not qp_private.photo_can_read(path) or qp_private.photo_can_write(path) then raise exception 'Seller correction info or immutability failed';end if;
 r:=public.qp_seller_begin_trade_photos(tid,2);
 if r->>'photo_status'<>'draft' or (r->>'attempt')::int<>2 or (r->>'batch_id')::uuid=bid then raise exception 'Resubmission draft wrong';end if;
 newpath:=tid::text||'/'||(r->>'batch_id')||'/inside.jpg';if not qp_private.photo_can_write(newpath) then raise exception 'Replacement path blocked';end if;
 perform set_config('request.jwt.claim.sub',admin,true);perform set_config('request.jwt.claims',jsonb_build_object('sub',admin,'role','authenticated','is_anonymous',false)::text,true);
 perform public.qp_operator_transition(tid,2,'hold',null,'검수 보류');
 perform set_config('request.jwt.claim.sub',seller,true);perform set_config('request.jwt.claims',jsonb_build_object('sub',seller,'role','authenticated','is_anonymous',false)::text,true);
 if qp_private.photo_can_write(newpath) then raise exception 'Held trade allows write';end if;
 begin perform public.qp_seller_begin_trade_photos(tid,3);raise exception 'Held trade begin allowed';exception when invalid_parameter_value then null;end;
 perform set_config('request.jwt.claim.sub',admin,true);perform set_config('request.jwt.claims',jsonb_build_object('sub',admin,'role','authenticated','is_anonymous',false)::text,true);
 perform public.qp_operator_transition(tid,3,'resume',null,'재개');
 perform set_config('request.jwt.claim.sub',seller,true);perform set_config('request.jwt.claims',jsonb_build_object('sub',seller,'role','authenticated','is_anonymous',false)::text,true);
 if not qp_private.photo_can_write(newpath) then raise exception 'Resumed path blocked';end if;
end $$;
reset role;
do $$ begin
 if not exists(select 1 from storage.buckets where id='qp-trade-photos' and not public and file_size_limit=5242880 and allowed_mime_types=array['image/jpeg']) then raise exception 'Private bucket configuration wrong';end if;
 if has_table_privilege('authenticated','qp_private.trade_photo_batches','SELECT') or has_table_privilege('authenticated','qp_private.trade_photo_batches','INSERT') then raise exception 'Private photo table granted to authenticated';end if;
 if has_function_privilege('anon','public.qp_seller_get_trade_photos(uuid)','EXECUTE') then raise exception 'Anonymous seller RPC allowed';end if;
end $$;
rollback;
select 'PASS' as private_photo_regression,(select count(*) from public.books) as books,(select count(*) from public.orders) as orders,(select count(*) from public.trades) as trades,(select count(*) from qp_private.trade_photo_batches) as photo_batches,(select count(*) from storage.objects where bucket_id='qp-trade-photos') as actual_photos;
