-- Preview-only read-only reconciliation, without an external payment processor.
-- Compare immutable trade amounts, finance snapshot, and the append-only event chain.
create function qp_private.operator_preview_finance_audit(p_page integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
 perform qp_private.require_operator();
 if p_page is null or p_page<0 or p_page>100000 then raise exception using errcode='22023',message='Invalid audit page';end if;
 with base as materialized (
  select t.id,t.book_id,t.created_at,t.inspection_status,t.price,
   t.buyer_inspection_fee,t.buyer_shipping_fee,t.seller_inspection_fee,t.fee_policy_revision,t.fee_beta_mode,
   t.price::bigint+t.buyer_inspection_fee+t.buyer_shipping_fee as expected_buyer,
   t.price::bigint-t.seller_inspection_fee as expected_seller,
   coalesce(f.state,'awaiting_payment') as finance_state,f.revision,f.buyer_total,f.seller_total,
   f.paid_at,f.refunded_at,f.settled_at
  from public.trades t left join qp_private.trade_finance f on f.trade_id=t.id
  where t.preview_match
 ), sequence as (
  select e.trade_id,e.revision,e.action,e.previous_state,e.next_state,e.amount,b.expected_buyer,b.expected_seller,
   lag(e.next_state,1,'awaiting_payment') over(partition by e.trade_id order by e.revision) as prior
  from qp_private.trade_finance_events e join base b on e.trade_id=b.id
 ), events as (
  select trade_id,count(*) as event_count,min(revision) as first_rev,max(revision) as last_rev,
   (array_agg(next_state order by revision desc))[1] as last_state,
   count(*) filter(where action='pay') as pay_count,
   count(*) filter(where action='cancel_unpaid') as cancel_count,
   count(*) filter(where action in('approve_refund','operator_refund')) as refund_count,
   count(*) filter(where action='record_settlement') as settle_count,
   coalesce(sum(amount) filter(where action='pay'),0) as paid_sum,
   coalesce(sum(amount) filter(where action in('approve_refund','operator_refund')),0) as refund_sum,
   coalesce(sum(amount) filter(where action='record_settlement'),0) as settle_sum,
   bool_or(previous_state is distinct from prior or
    not coalesce(case action
      when 'pay' then previous_state='awaiting_payment' and next_state='paid' and amount=expected_buyer
      when 'cancel_unpaid' then previous_state='awaiting_payment' and next_state='cancelled' and amount=0
      when 'request_refund' then previous_state='paid' and next_state='refund_requested' and amount=expected_buyer
      when 'approve_refund' then previous_state='refund_requested' and next_state='refunded' and amount=expected_buyer
      when 'reject_refund' then previous_state='refund_requested' and next_state='paid' and amount=0
      when 'operator_refund' then previous_state='paid' and next_state='refunded' and amount=expected_buyer
      when 'record_settlement' then previous_state='paid' and next_state='paid' and amount=expected_seller
      else false end,false)) as invalid_event
  from sequence group by trade_id
 ), checks as materialized (
  select b.*,coalesce(e.paid_sum,0) as paid_sum,coalesce(e.refund_sum,0) as refund_sum,coalesce(e.settle_sum,0) as settle_sum,
   array_remove(array[
    case when b.price<=0 or b.fee_policy_revision is null or b.fee_beta_mode is null or b.buyer_inspection_fee is null or b.buyer_shipping_fee is null or b.seller_inspection_fee is null or b.buyer_inspection_fee<0 or b.buyer_shipping_fee<0 or b.seller_inspection_fee<0 or b.expected_seller<0 or (b.fee_beta_mode and b.seller_inspection_fee<>0) then 'fee_snapshot' end,
    case when b.revision is not null and (b.buyer_total is distinct from b.expected_buyer or b.seller_total is distinct from b.expected_seller) then 'amount_mismatch' end,
    case when (b.revision is null and coalesce(e.event_count,0)>0) or (b.revision is not null and (coalesce(e.event_count,0)<>b.revision or e.first_rev is distinct from 1 or e.last_rev is distinct from b.revision or e.last_state is distinct from b.finance_state)) then 'event_revision' end,
    case when coalesce(e.invalid_event,false) or coalesce(e.pay_count,0)<>case when b.finance_state in('paid','refund_requested','refunded') then 1 else 0 end or coalesce(e.cancel_count,0)<>case when b.finance_state='cancelled' then 1 else 0 end or coalesce(e.refund_count,0)<>case when b.finance_state='refunded' then 1 else 0 end or coalesce(e.settle_count,0)<>case when b.settled_at is not null then 1 else 0 end then 'event_chain' end,
    case when ((b.finance_state in ('awaiting_payment','cancelled') and b.inspection_status<>'pending_photo') or (b.inspection_status in('shipped','delivered') and b.finance_state<>'paid') or (b.settled_at is not null and (b.inspection_status<>'delivered' or b.finance_state<>'paid'))) then 'workflow_finance' end,
    case when (b.refunded_at is not null and b.refunded_at<b.paid_at) or (b.settled_at is not null and b.settled_at<b.paid_at) then 'timestamp_order' end
   ]::text[],null) as issues
  from base b left join events e on e.trade_id=b.id
 ), flagged as (
  select * from checks where cardinality(issues)>0
 ), page as (
  select f.*,coalesce(b.title,'교재 정보 확인 필요') as title from flagged f left join public.books b on b.id=f.book_id
  order by f.created_at desc,f.id desc offset p_page*25 limit 25
 )
 select jsonb_build_object(
   'test_only',true,'as_of',statement_timestamp(),'page',p_page,
   'totals', (select jsonb_build_object(
    'trades',count(*),
    'awaiting_payment',count(*) filter(where finance_state='awaiting_payment'),
    'paid',count(*) filter(where finance_state='paid'),
    'refund_requested',count(*) filter(where finance_state='refund_requested'),
    'refunded',count(*) filter(where finance_state='refunded'),
    'cancelled',count(*) filter(where finance_state='cancelled'),
    'settled',count(*) filter(where settled_at is not null),
    'settlement_due',count(*) filter(where finance_state='paid' and inspection_status='delivered' and settled_at is null),
    'flagged',count(*) filter(where cardinality(issues)>0),
    'paid_event_amount',coalesce(sum(paid_sum),0),
    'refund_event_amount',coalesce(sum(refund_sum),0),
    'settle_event_amount',coalesce(sum(settle_sum),0),
    'settlement_due_amount',coalesce(sum(expected_seller) filter(where finance_state='paid' and inspection_status='delivered' and settled_at is null and cardinality(issues)=0),0),
    'unsettled_amount',coalesce(sum(expected_seller) filter(where finance_state='paid' and settled_at is null and cardinality(issues)=0),0))
    from checks),
   'rows',coalesce((select jsonb_agg(jsonb_build_object('trade_id',id,'title',title,'created_at',created_at,'workflow_status',inspection_status,'payment_status',finance_state,'expected_buyer',expected_buyer,'expected_seller',expected_seller,'recorded_buyer',buyer_total,'recorded_seller',seller_total,'issues',to_jsonb(issues)) order by created_at desc,id desc) from page),'[]'::jsonb)
 ) into result;
 return result;
end $$;
revoke all on function qp_private.operator_preview_finance_audit(integer) from public,anon,authenticated;
grant execute on function qp_private.operator_preview_finance_audit(integer) to authenticated;
create function public.qp_operator_preview_finance_audit(p_page integer default 0) returns jsonb language sql stable set search_path='' as $$select qp_private.operator_preview_finance_audit(p_page)$$;
revoke all on function public.qp_operator_preview_finance_audit(integer) from public,anon,authenticated;
grant execute on function public.qp_operator_preview_finance_audit(integer) to authenticated;
