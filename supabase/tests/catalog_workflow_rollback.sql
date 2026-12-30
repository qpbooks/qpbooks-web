
begin;
select set_config('qp.test.admin',(select user_id::text from qp_private.operator_accounts where enabled limit 1),true);
select set_config('qp.test.regular',(select u.id::text from auth.users u join public.profiles p on p.id=u.id where u.email_confirmed_at is not null and not u.is_anonymous and not exists(select 1 from qp_private.operator_accounts a where a.user_id=u.id and a.enabled) limit 1),true);
select set_config('qp.test.orderid',gen_random_uuid()::text,true);
set local role authenticated;
do $$
declare
 actor text:=current_setting('qp.test.admin');
 regular text:=current_setting('qp.test.regular');
 b jsonb; payload jsonb; bid uuid; orderid uuid:=current_setting('qp.test.orderid')::uuid; result jsonb;
begin
 if actor='' or regular='' then raise exception 'Verified administrator and ordinary account required'; end if;
 payload:=jsonb_build_object('title','QP 롤백 검증 '||gen_random_uuid()::text,'category','수능','sub_category','수학','year_tag','2027','book_type','N제','academy','테스트 출판사','instructor','테스트 저자','aliases',jsonb_build_array('검색 검증 키워드'),'cover_path',null,'catalog_visible',false);
 perform set_config('request.jwt.claim.sub',regular,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',regular,'role','authenticated','is_anonymous',false)::text,true);
 if public.qp_is_operator() then raise exception 'Ordinary member became operator'; end if;
 begin perform public.qp_operator_list_books('',null,null,0); raise exception 'Unauthorized list allowed'; exception when insufficient_privilege then null; end;
 begin perform public.qp_operator_save_book(null,0,payload); raise exception 'Unauthorized save allowed'; exception when insufficient_privilege then null; end;
 begin insert into public.books(title,category,sub_category,year_tag,book_type,academy) values('unauthorized','수능','수학','2027','N제','test'); raise exception 'Direct insert allowed'; exception when insufficient_privilege then null; end;
 perform set_config('request.jwt.claim.sub',actor,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',actor,'role','authenticated','is_anonymous',false)::text,true);
 if not public.qp_is_operator() then raise exception 'Operator refused'; end if;
 b:=public.qp_operator_save_book(null,0,payload); bid:=(b->>'id')::uuid;
 if (b->>'catalog_revision')::int<>1 or (b->>'catalog_visible')::boolean then raise exception 'Draft create failed'; end if;
 perform set_config('qp.test.book',bid::text,true);
 if exists(select 1 from public.books where id=bid) then raise exception 'Hidden draft exposed to catalog'; end if;
 result:=public.qp_operator_list_books('검색 검증 키워드','수능','hidden',0);
 if (result->>'total')::int<>1 then raise exception 'Admin hidden search failed'; end if;
 begin perform public.qp_operator_save_book(null,0,payload); raise exception 'Duplicate allowed'; exception when unique_violation then null; end;
 begin perform public.qp_operator_save_book(bid,1,payload||jsonb_build_object('cover_path','aaaaaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaaa.jpg')); raise exception 'Missing cover allowed'; exception when invalid_parameter_value then null; end;
 begin perform public.qp_operator_save_book(bid,1,payload||jsonb_build_object('aliases',jsonb_build_array(repeat('x',61)))); raise exception 'Invalid alias allowed'; exception when invalid_parameter_value then null; end;
 payload:=payload||jsonb_build_object('title',payload->>'title'||' 수정','catalog_visible',true);
 b:=public.qp_operator_save_book(bid,1,payload);
 if (b->>'catalog_revision')::int<>2 or not exists(select 1 from public.books where id=bid) then raise exception 'Publish failed'; end if;
 begin perform public.qp_operator_save_book(bid,1,payload); raise exception 'Stale update allowed'; exception when serialization_failure then null; end;
 perform set_config('request.jwt.claim.sub',regular,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',regular,'role','authenticated','is_anonymous',false)::text,true);
 if not exists(select 1 from public.books where id=bid) then raise exception 'Ordinary user cannot see published book'; end if;
 result:=public.qp_place_preview_order(bid,'A','sell',27000,orderid);
 if result->>'status'<>'open' then raise exception 'New offer failed'; end if;
 perform set_config('request.jwt.claim.sub',actor,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',actor,'role','authenticated','is_anonymous',false)::text,true);
 b:=public.qp_operator_save_book(bid,2,payload||jsonb_build_object('catalog_visible',false));
 if (b->>'catalog_revision')::int<>3 then raise exception 'Hide failed'; end if;
 if public.qp_my_catalog_titles(array[bid]) <> '{}'::jsonb then raise exception 'Other user history exposed'; end if;
 perform set_config('request.jwt.claim.sub',regular,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',regular,'role','authenticated','is_anonymous',false)::text,true);
 if exists(select 1 from public.books where id=bid) then raise exception 'Hidden book leaked'; end if;
 begin perform public.qp_place_preview_order(bid,'A','buy',27000,gen_random_uuid()); raise exception 'New hidden preview offer allowed'; exception when invalid_parameter_value then null; end;
 begin perform public.qp_place_order(bid,'A','buy',27000,gen_random_uuid()); raise exception 'New hidden legacy offer allowed'; exception when invalid_parameter_value then null; end;
 result:=public.qp_place_preview_order(bid,'A','sell',27000,orderid);
 if result->>'id'<>orderid::text then raise exception 'Idempotent offer replay failed'; end if;
 if public.qp_my_catalog_titles(array[bid])->>bid::text is distinct from (payload->>'title') then raise exception 'Owner history title not retained'; end if;
 result:=public.qp_cancel_order(orderid);
 if result->>'status'<>'cancelled' then raise exception 'Hidden offer cancellation failed'; end if;
end $$;
reset role;
do $$
begin
 if (select count(*) from qp_private.operator_catalog_events where book_id=current_setting('qp.test.book')::uuid)<>3 then raise exception 'Audit log failed'; end if;
 if not exists(select 1 from storage.buckets where id='qp-book-covers' and public and file_size_limit=5242880 and allowed_mime_types=array['image/jpeg']) then raise exception 'Cover bucket limits failed'; end if;
end $$;
set local role anon;
do $$ begin
 if exists(select 1 from public.books where id=current_setting('qp.test.book')::uuid) then raise exception 'Anonymous hidden book leaked'; end if;
 begin perform public.qp_operator_list_books('',null,null,0); raise exception 'Anonymous catalog list allowed'; exception when insufficient_privilege then null; end;
end $$;
reset role;
rollback;
select 'PASS' as catalog_regression, (select count(*) from public.books) as books, (select count(*) from public.orders) as orders, (select count(*) from public.trades) as trades, (select count(*) from qp_private.operator_catalog_events) as catalog_events;
