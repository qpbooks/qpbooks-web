-- Read-only seller dispatch reminders for preview trades. Never create warnings or send messages.
create function qp_private.my_preview_dispatch_reminders()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid(); result jsonb; asof timestamptz:=statement_timestamp();
begin
 if uid is null or not qp_private.photo_verified_member() then
  raise exception using errcode='42501',message='Verified member required';
 end if;
 with candidates as materialized (
  select t.id from public.trades t
  join qp_private.trade_finance f on f.trade_id=t.id and f.state='paid'
  where t.preview_match and t.seller_id=uid
   and (t.inspection_status in ('pending_photo','awaiting_intake') or
    (t.inspection_status='on_hold' and t.hold_from_status in ('pending_photo','awaiting_intake')))
 ), snapshots as materialized (
  select id,qp_private.preview_exception_snapshot(id,asof,false) d from candidates
 ), projected as (
  select id,d->>'title' book_title,d->>'dispatch_status' status,
   case when d->>'dispatch_status' in ('counting','tracking_only','photo_wait') then (d->'clock'->>'remaining_seconds')::bigint else null end remaining_seconds,
   case when d->>'dispatch_status' in ('counting','tracking_only') then d->>'projected_deadline' else null end deadline,
   case when d->>'dispatch_status' in ('due_review','late_acceptance','tracking_changed') then 0
    when d->>'dispatch_status' in ('counting','tracking_only') and (d->'clock'->>'remaining_seconds')::bigint<=43200 then 1
    when d->>'dispatch_status' in ('counting','tracking_only') then 2 else 3 end priority
  from snapshots where d->>'dispatch_status' in ('counting','tracking_only','photo_wait','due_review','late_acceptance','tracking_changed','hold')
 ), page as (
  select * from projected order by priority,remaining_seconds nulls last,id limit 5
 )
 select jsonb_build_object('as_of',asof,'total',(select count(*) from projected),
   'rows',coalesce((select jsonb_agg(jsonb_build_object('trade_id',id,'book_title',coalesce(book_title,'교재 정보 확인 필요'),
    'status',status,'remaining_seconds',remaining_seconds,'deadline',deadline) order by priority,remaining_seconds nulls last,id) from page),'[]'::jsonb))
 into result;
 return result;
end $$;
revoke all on function qp_private.my_preview_dispatch_reminders() from public,anon,authenticated;
grant execute on function qp_private.my_preview_dispatch_reminders() to authenticated;
create function public.qp_my_preview_dispatch_reminders()
returns jsonb language sql stable security invoker set search_path='' as $$ select qp_private.my_preview_dispatch_reminders() $$;
revoke all on function public.qp_my_preview_dispatch_reminders() from public,anon,authenticated;
grant execute on function public.qp_my_preview_dispatch_reminders() to authenticated;
