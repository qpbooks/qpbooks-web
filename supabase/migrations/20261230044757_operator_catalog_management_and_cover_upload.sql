
-- Catalog updates preserve book IDs and previously registered offers/trades.
alter table public.books
  add column catalog_visible boolean not null default true,
  add column cover_path text,
  add column catalog_revision integer not null default 1 check (catalog_revision > 0),
  add column catalog_updated_at timestamptz not null default now(),
  add constraint books_cover_path_format check (cover_path is null or cover_path ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.]jpg$');
create unique index books_catalog_identity_uidx on public.books(lower(btrim(title)),lower(btrim(year_tag)),lower(btrim(academy)));
create index books_catalog_updated_idx on public.books(catalog_updated_at desc,id);
create index books_catalog_visible_title_idx on public.books(title,id) where catalog_visible;
alter policy books_insert_auth on public.books to authenticated with check (false);
alter policy books_read on public.books to anon,authenticated using (catalog_visible);
revoke insert,update,delete,truncate,references,trigger on public.books from public,anon,authenticated;
grant select on public.books to anon,authenticated;
-- Public covers are intentionally published assets, never seller inspection photographs.
-- Creating a bucket by SQL is supported by Supabase; actual objects use the Storage API.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('qp-book-covers','qp-book-covers',true,5242880,array['image/jpeg']);
create policy qp_book_cover_operator_insert on storage.objects
for insert to authenticated
with check (bucket_id='qp-book-covers' and (select public.qp_is_operator())
  and name ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.]jpg$');
-- Only administrators can list metadata; public URLs serve images directly.
create policy qp_book_cover_operator_select on storage.objects
for select to authenticated using(bucket_id='qp-book-covers' and (select public.qp_is_operator()));
create table qp_private.operator_catalog_events(
  id bigint generated always as identity primary key,
  book_id uuid not null references public.books(id),
  actor_id uuid not null,
  action text not null check(action in ('create','update')),
  previous_record jsonb,
  current_record jsonb not null,
  created_at timestamptz not null default now()
);
alter table qp_private.operator_catalog_events enable row level security;
revoke all on qp_private.operator_catalog_events from public,anon,authenticated;
create index operator_catalog_events_book_idx on qp_private.operator_catalog_events(book_id,created_at desc);
-- Guard both legacy and preview order registration against hidden catalog entries.
-- A row lock serializes visibility changes with new orders; exact idempotent replays remain safe.
create or replace function qp_private.guard_catalog_order()
returns trigger language plpgsql set search_path to '' as $$
declare v_visible boolean;
begin
  select b.catalog_visible into v_visible from public.books b where b.id=new.book_id for share;
  if v_visible is true then return new; end if;
  if exists(select 1 from public.orders o where o.id=new.id and o.user_id=new.user_id and o.book_id=new.book_id and o.grade=new.grade and o.side=new.side and o.price=new.price and o.preview_match=new.preview_match) then
    return new;
  end if;
  raise exception using errcode='22023',message='Book is not currently listed';
end $$;
revoke all on function qp_private.guard_catalog_order() from public,anon,authenticated;
create trigger qp_guard_catalog_order before insert on public.orders for each row execute function qp_private.guard_catalog_order();
create or replace function qp_private.operator_list_books(p_search text,p_category text,p_visibility text,p_page integer)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare actor uuid:=qp_private.require_operator(); q text:=lower(btrim(coalesce(p_search,''))); result jsonb;
begin
  if length(q)>120 or p_page is null or p_page<0 or p_page>100000 or (p_category is not null and p_category not in ('수능','공무원','국가고시','자격증')) or (p_visibility is not null and p_visibility not in ('visible','hidden')) then
    raise exception using errcode='22023',message='Invalid catalog filters';
  end if;
  with filtered as (
    select b.* from public.books b where (p_category is null or b.category=p_category)
      and (p_visibility is null or b.catalog_visible=(p_visibility='visible'))
      and (q='' or strpos(lower(concat_ws(' ',b.title,b.academy,b.instructor,b.category,b.sub_category,b.year_tag,b.book_type,array_to_string(b.aliases,' '))),q)>0)
  ), page as (
    select f.*,(select count(*) from public.orders o where o.book_id=f.id and o.status='open') as open_offers from filtered f order by catalog_updated_at desc,id offset (p_page*25) limit 25
  )
  select jsonb_build_object('total',(select count(*) from filtered),'counts',jsonb_build_object('all',(select count(*) from public.books),'visible',(select count(*) from public.books where catalog_visible),'hidden',(select count(*) from public.books where not catalog_visible),'with_cover',(select count(*) from public.books where cover_path is not null)),'rows',coalesce((select jsonb_agg(to_jsonb(page) order by page.catalog_updated_at desc,page.id) from page),'[]'::jsonb),'page',p_page) into result;
  return result;
end $$;
create or replace function qp_private.operator_save_book(p_book_id uuid,p_expected_revision integer,p_book jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
 actor uuid:=qp_private.require_operator();
 old_book public.books%rowtype; new_book public.books%rowtype;
 title_v text; category_v text; sub_v text; year_v text; type_v text; academy_v text; instructor_v text; aliases_v text[]; cover_v text; visible_v boolean;
begin
 if p_book is null or jsonb_typeof(p_book)<>'object' or p_expected_revision is null or p_expected_revision<0 or (p_book_id is null and p_expected_revision<>0) or (p_book_id is not null and p_expected_revision<1) then
   raise exception using errcode='22023',message='Invalid catalog input'; end if;
 if exists(select 1 from jsonb_object_keys(p_book) k where k not in ('title','category','sub_category','year_tag','book_type','academy','instructor','aliases','cover_path','catalog_visible')) then
   raise exception using errcode='22023',message='Unknown catalog field'; end if;
 title_v:=btrim(p_book->>'title'); category_v:=btrim(p_book->>'category'); sub_v:=btrim(p_book->>'sub_category'); year_v:=btrim(p_book->>'year_tag'); type_v:=btrim(p_book->>'book_type'); academy_v:=btrim(p_book->>'academy'); instructor_v:=btrim(p_book->>'instructor');
 cover_v:=nullif(btrim(p_book->>'cover_path'),'');
 if title_v is null or length(title_v) not between 1 and 160 or category_v is null or category_v not in ('수능','공무원','국가고시','자격증')
 or sub_v is null or length(sub_v) not between 1 and 80 or year_v is null or (year_v !~ '^[0-9]{4}$' and year_v !~ '^[0-9]{4} 이하$') or length(year_v)>10
 or type_v is null or length(type_v) not between 1 and 40 or academy_v is null or length(academy_v) not between 1 and 100 or instructor_v is null or length(instructor_v) not between 1 and 100
 or jsonb_typeof(p_book->'catalog_visible') is distinct from 'boolean' or jsonb_typeof(p_book->'aliases') is distinct from 'array' then
   raise exception using errcode='22023',message='Invalid required catalog fields'; end if;
 if jsonb_array_length(p_book->'aliases')>12 or exists(select 1 from jsonb_array_elements(p_book->'aliases') a where jsonb_typeof(a)<>'string' or length(btrim(a#>>'{}')) not between 1 and 60) then
   raise exception using errcode='22023',message='Invalid search aliases'; end if;
 select coalesce(array_agg(distinct btrim(v) order by btrim(v)),array[]::text[]) into aliases_v from jsonb_array_elements_text(p_book->'aliases') v;
 visible_v:=(p_book->>'catalog_visible')::boolean;
 if cover_v is not null and (cover_v !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.]jpg$' or not exists(select 1 from storage.objects o where o.bucket_id='qp-book-covers' and o.name=cover_v)) then
   raise exception using errcode='22023',message='Cover not found'; end if;
 if p_book_id is null then
   insert into public.books(title,category,sub_category,year_tag,book_type,academy,instructor,aliases,cover_path,catalog_visible)
   values(title_v,category_v,sub_v,year_v,type_v,academy_v,instructor_v,aliases_v,cover_v,visible_v) returning * into new_book;
   insert into qp_private.operator_catalog_events(book_id,actor_id,action,current_record) values(new_book.id,actor,'create',to_jsonb(new_book));
 else
   select * into old_book from public.books where id=p_book_id for update;
   if not found then raise exception using errcode='22023',message='Book not found'; end if;
   if old_book.catalog_revision<>p_expected_revision then raise exception using errcode='40001',message='Catalog revision changed'; end if;
   update public.books set title=title_v,category=category_v,sub_category=sub_v,year_tag=year_v,book_type=type_v,academy=academy_v,instructor=instructor_v,aliases=aliases_v,cover_path=cover_v,catalog_visible=visible_v,catalog_revision=catalog_revision+1,catalog_updated_at=clock_timestamp()
     where id=p_book_id returning * into new_book;
   insert into qp_private.operator_catalog_events(book_id,actor_id,action,previous_record,current_record) values(new_book.id,actor,'update',to_jsonb(old_book),to_jsonb(new_book));
 end if;
 return to_jsonb(new_book);
end $$;
-- Historical titles for one's own orders/trades only (including hidden books).
create or replace function qp_private.my_catalog_titles(p_book_ids uuid[])
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare actor uuid:=auth.uid(); result jsonb;
begin
 if actor is null then raise exception using errcode='42501',message='Authentication required'; end if;
 if p_book_ids is null or cardinality(p_book_ids)>200 then raise exception using errcode='22023',message='Invalid book IDs'; end if;
 select coalesce(jsonb_object_agg(b.id::text,b.title),'{}'::jsonb) into result from public.books b
 where b.id=any(p_book_ids) and (
   exists(select 1 from public.orders o where o.book_id=b.id and o.user_id=actor)
   or exists(select 1 from public.trades t where t.book_id=b.id and (t.buyer_id=actor or t.seller_id=actor))
 );
 return result;
end $$;
create or replace function public.qp_operator_list_books(p_search text,p_category text,p_visibility text,p_page integer)
returns jsonb language sql stable set search_path to '' as $$ select qp_private.operator_list_books(p_search,p_category,p_visibility,p_page) $$;
create or replace function public.qp_operator_save_book(p_book_id uuid,p_expected_revision integer,p_book jsonb)
returns jsonb language sql set search_path to '' as $$ select qp_private.operator_save_book(p_book_id,p_expected_revision,p_book) $$;
create or replace function public.qp_my_catalog_titles(p_book_ids uuid[])
returns jsonb language sql stable set search_path to '' as $$ select qp_private.my_catalog_titles(p_book_ids) $$;
revoke all on function qp_private.operator_list_books(text,text,text,integer),qp_private.operator_save_book(uuid,integer,jsonb),qp_private.my_catalog_titles(uuid[]),public.qp_operator_list_books(text,text,text,integer),public.qp_operator_save_book(uuid,integer,jsonb),public.qp_my_catalog_titles(uuid[]) from public,anon,authenticated;
grant execute on function qp_private.operator_list_books(text,text,text,integer),qp_private.operator_save_book(uuid,integer,jsonb),qp_private.my_catalog_titles(uuid[]),public.qp_operator_list_books(text,text,text,integer),public.qp_operator_save_book(uuid,integer,jsonb),public.qp_my_catalog_titles(uuid[]) to authenticated;
