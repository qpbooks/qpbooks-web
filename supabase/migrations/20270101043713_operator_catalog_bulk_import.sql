-- Bounded operator-only catalog import. All inserted records are hidden.
-- Reuse the single-record validator/audit writer; no change to table policies.
create or replace function qp_private.operator_catalog_duplicate_checks(p_books jsonb)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare actor uuid := qp_private.require_operator(); found_rows jsonb;
begin
 if p_books is null or jsonb_typeof(p_books) <> 'array' then
  raise exception using errcode='22023', message='Invalid catalog identity array';
 end if;
 if jsonb_array_length(p_books)>500 or octet_length(p_books::text)>524288 then
  raise exception using errcode='22023', message='Catalog identity limit exceeded';
 end if;
 if exists(select 1 from jsonb_array_elements(p_books) e where jsonb_typeof(e)<>'object'
    or jsonb_typeof(e->'title') is distinct from 'string'
    or jsonb_typeof(e->'year_tag') is distinct from 'string'
    or jsonb_typeof(e->'academy') is distinct from 'string'
    or length(btrim(e->>'title')) not between 1 and 160
    or length(btrim(e->>'year_tag')) not between 1 and 10
    or length(btrim(e->>'academy')) not between 1 and 100) then
  raise exception using errcode='22023', message='Invalid catalog identity';
 end if;
 select coalesce(jsonb_agg(exists(
  select 1 from public.books b
  where lower(btrim(b.title))=lower(btrim(e.book->>'title'))
    and lower(btrim(b.year_tag))=lower(btrim(e.book->>'year_tag'))
    and lower(btrim(b.academy))=lower(btrim(e.book->>'academy'))
 ) order by e.ordinal),'[]'::jsonb) into found_rows
 from jsonb_array_elements(p_books) with ordinality as e(book,ordinal);
 return found_rows;
end $$;

create or replace function qp_private.operator_catalog_import_batch(p_books jsonb)
returns jsonb language plpgsql set search_path = '' as $$
declare actor uuid := qp_private.require_operator(); rec jsonb; result jsonb='[]'::jsonb; saved jsonb;
begin
 if p_books is null or jsonb_typeof(p_books) <> 'array' then
  raise exception using errcode='22023', message='Invalid catalog batch';
 end if;
 if jsonb_array_length(p_books) not between 1 and 25 or octet_length(p_books::text)>131072 then
  raise exception using errcode='22023', message='Catalog batch limit exceeded';
 end if;
 for rec in select value from jsonb_array_elements(p_books) loop
  begin
   if jsonb_typeof(rec)<>'object' then raise exception using errcode='22023',message='Invalid book';end if;
   -- The caller can't publish a new book, supply a cover, or update an existing book through this endpoint.
   saved:=qp_private.operator_save_book(null,0,rec||jsonb_build_object('catalog_visible',false,'cover_path',null));
   result:=result||jsonb_build_array(jsonb_build_object('status','saved','id',saved->>'id'));
  exception when unique_violation then
   result:=result||jsonb_build_array(jsonb_build_object('status','duplicate'));
  when invalid_parameter_value or check_violation or not_null_violation then
   result:=result||jsonb_build_array(jsonb_build_object('status','failed'));
  end;
 end loop;
 return result;
end $$;

create or replace function public.qp_operator_catalog_duplicate_checks(p_books jsonb)
returns jsonb language sql stable security invoker set search_path = '' as $$
 select qp_private.operator_catalog_duplicate_checks(p_books)
$$;
create or replace function public.qp_operator_catalog_import_batch(p_books jsonb)
returns jsonb language sql security invoker set search_path = '' as $$
 select qp_private.operator_catalog_import_batch(p_books)
$$;
revoke all on function qp_private.operator_catalog_duplicate_checks(jsonb),qp_private.operator_catalog_import_batch(jsonb),public.qp_operator_catalog_duplicate_checks(jsonb),public.qp_operator_catalog_import_batch(jsonb) from public,anon,authenticated;
grant execute on function qp_private.operator_catalog_duplicate_checks(jsonb),qp_private.operator_catalog_import_batch(jsonb),public.qp_operator_catalog_duplicate_checks(jsonb),public.qp_operator_catalog_import_batch(jsonb) to authenticated;
