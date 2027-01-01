create or replace function qp_private.operator_catalog_import_batch(p_books jsonb)
returns jsonb language plpgsql set search_path = '' as $$
declare rec jsonb; result jsonb='[]'::jsonb; saved jsonb;
begin
 if auth.uid() is null or not public.qp_is_operator() then
  raise exception using errcode='42501',message='Operator access required';
 end if;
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

