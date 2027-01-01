-- TEST operation queue: only established verified operators may query this read-only endpoint.
-- Keep existing list RPC unchanged for compatibility with older clients.
create function qp_private.operator_trade_queue(p_status text,p_finance text,p_search text,p_page integer)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_actor uuid:=qp_private.require_operator(); result jsonb; v_search text:=lower(btrim(coalesce(p_search,'')));
begin
 if p_page is null or p_page<0 or p_page>10000 or char_length(v_search)>120
 or (p_status is not null and p_status not in ('pending_photo','awaiting_intake','received','inspecting','inspection_passed','shipped','delivered','on_hold'))
 or (p_finance is not null and p_finance not in ('awaiting_payment','paid','refund_requested','refunded','cancelled','settlement_due','settled')) then
  raise exception using errcode='22023',message='Invalid queue filter';
 end if;
 with snapshots as materialized (
  select t.id,t.book_id,t.grade,t.price,t.inspection_status,t.created_at,t.workflow_revision,t.workflow_updated_at,t.observed_grade,t.hold_from_status,
    t.buyer_inspection_fee,t.seller_inspection_fee,t.buyer_shipping_fee,t.fee_policy_revision,t.fee_beta_mode,
    coalesce(f.state,'awaiting_payment') payment_status,
    case when f.settled_at is not null then 'recorded'
      when f.state='paid' and t.inspection_status='delivered' then 'eligible'
      when f.state in ('refund_requested','refunded','cancelled') then 'blocked' else 'not_ready' end settlement_status
  from public.trades t left join qp_private.trade_finance f on f.trade_id=t.id where t.preview_match
 ), filtered as (
  select t.*,b.title from snapshots t join public.books b on b.id=t.book_id
  where (p_status is null or t.inspection_status=p_status)
    and (p_finance is null
      or (p_finance='settlement_due' and t.settlement_status='eligible')
      or (p_finance='settled' and t.settlement_status='recorded')
      or p_finance=t.payment_status)
    and (v_search='' or strpos(lower(b.title),v_search)>0 or strpos(t.id::text,v_search)>0)
 ), page as (
  select * from filtered order by created_at desc,id desc limit 25 offset p_page*25
 ), listed as (
  select t.*,coalesce(p.status,'not_submitted') photo_status,p.attempt photo_attempt,p.submitted_at photo_submitted_at
  from page t left join lateral (select x.status,x.attempt,x.submitted_at from qp_private.trade_photo_batches x where x.trade_id=t.id order by x.attempt desc limit 1) p on true
 ), finances as (
  select jsonb_build_object('total',count(*),'awaiting_payment',count(*) filter(where payment_status='awaiting_payment'),
    'paid',count(*) filter(where payment_status='paid'),'refund_requested',count(*) filter(where payment_status='refund_requested'),
    'refunded',count(*) filter(where payment_status='refunded'),'cancelled',count(*) filter(where payment_status='cancelled'),
    'settlement_due',count(*) filter(where settlement_status='eligible'),'settled',count(*) filter(where settlement_status='recorded')) as info from snapshots
 )
 select jsonb_build_object(
  'counts',coalesce((select jsonb_object_agg(inspection_status,n) from (select inspection_status,count(*) as n from snapshots group by inspection_status) c),'{}'::jsonb),
  'active_counts',coalesce((select jsonb_object_agg(inspection_status,n) from (select inspection_status,count(*) as n from snapshots where payment_status='paid' group by inspection_status) c),'{}'::jsonb),
  'finance_counts',(select info from finances),'total',(select count(*) from filtered),'page',p_page,
  'rows',coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id desc) from listed x),'[]'::jsonb)
 ) into result;
 return result;
end $$;
revoke all on function qp_private.operator_trade_queue(text,text,text,integer) from public,anon,authenticated;
grant execute on function qp_private.operator_trade_queue(text,text,text,integer) to authenticated;
create function public.qp_operator_trade_queue(p_status text,p_finance text,p_search text,p_page integer)
returns jsonb language sql stable set search_path='' as $$select qp_private.operator_trade_queue(p_status,p_finance,p_search,p_page)$$;
revoke all on function public.qp_operator_trade_queue(text,text,text,integer) from public,anon,authenticated;
grant execute on function public.qp_operator_trade_queue(text,text,text,integer) to authenticated;
