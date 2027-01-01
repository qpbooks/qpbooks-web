create or replace function qp_private.operator_preview_exception_queue(p_filter text,p_search text,p_page integer)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb; term text:=lower(btrim(coalesce(p_search,'')));
begin
 perform qp_private.require_operator();
 if p_filter is null or p_filter not in('all','dispatch','due','inspection','return','warning','done') or p_page is null or p_page<0 or p_page>10000 or char_length(term)>120 then raise exception using errcode='22023',message='Invalid exception queue filter';end if;
 with candidates as materialized (
 select t.id,t.created_at from public.trades t join public.books b on b.id=t.book_id
 left join qp_private.trade_finance f on f.trade_id=t.id left join qp_private.preview_trade_exceptions e on e.trade_id=t.id
 where t.preview_match and (e.trade_id is not null or (f.state='paid' and (t.inspection_status in('pending_photo','awaiting_intake','received','inspecting') or (t.inspection_status='on_hold' and t.hold_from_status in('pending_photo','awaiting_intake','inspecting')))))
 and (term='' or strpos(lower(b.title),term)>0 or strpos(t.id::text,term)>0)
 ), projected as materialized (select id,created_at,qp_private.preview_exception_snapshot(id,statement_timestamp(),false) data from candidates),
 counts as (
 select jsonb_build_object('all',count(*),'dispatch',count(*) filter(where data->>'dispatch_status' in('counting','tracking_only','photo_wait','due_review','late_acceptance','tracking_changed','hold')),
 'review_due',count(*) filter(where data->>'dispatch_status' in('due_review','late_acceptance','tracking_changed')),
 'inspection',count(*) filter(where (data->'actions') ? 'reject_inspection'),
 'return',count(*) filter(where data->>'inspection_state' in('return_pending','return_sent')),
 'warning',count(*) filter(where data->>'dispatch_status'='warning'),
 'done',count(*) filter(where data->>'inspection_state' in('return_complete','withdrawn') or data->>'dispatch_status' in('accepted','exempt'))) v from projected
 ), filtered as (select * from projected where
 p_filter='all' or (p_filter='dispatch' and data->>'dispatch_status' in('counting','tracking_only','photo_wait','due_review','late_acceptance','tracking_changed','hold'))
 or (p_filter='due' and data->>'dispatch_status' in('due_review','late_acceptance','tracking_changed'))
 or (p_filter='inspection' and (data->'actions') ? 'reject_inspection')
 or (p_filter='return' and data->>'inspection_state' in('return_pending','return_sent'))
 or (p_filter='warning' and data->>'dispatch_status'='warning')
 or (p_filter='done' and (data->>'inspection_state' in('return_complete','withdrawn') or data->>'dispatch_status' in('accepted','exempt')))),
 page as (select * from filtered order by (data->>'dispatch_status' in('due_review','late_acceptance','tracking_changed')) desc,(data->>'inspection_state' in('return_pending','return_sent')) desc,created_at desc,id desc limit 25 offset p_page*25)
 select jsonb_build_object('counts',(select v from counts),'total',(select count(*) from filtered),'rows',coalesce((select jsonb_agg(data order by (data->>'dispatch_status' in('due_review','late_acceptance','tracking_changed')) desc,(data->>'inspection_state' in('return_pending','return_sent')) desc,created_at desc,id desc) from page),'[]'::jsonb)) into result;
 return result;
end $$;
