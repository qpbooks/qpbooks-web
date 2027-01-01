-- Preview-only member notification inbox. No email, SMS, push or payment effects.
create table qp_private.trade_notifications (
 id bigint generated always as identity primary key,
 member_id uuid not null references public.profiles(id) on delete cascade,
 trade_id uuid not null references public.trades(id) on delete cascade,
 side text not null check (side in ('buy','sell')),
 event_code text not null,
 source text not null check (source in ('match','workflow','finance','exception')),
 source_revision integer not null check (source_revision>=0),
 created_at timestamptz not null default clock_timestamp(),
 read_at timestamptz,
 unique(member_id,trade_id,source,source_revision,event_code)
);
alter table qp_private.trade_notifications enable row level security;
revoke all on table qp_private.trade_notifications from public,anon,authenticated;
revoke all on sequence qp_private.trade_notifications_id_seq from public,anon,authenticated;
create index trade_notifications_member_recent_idx on qp_private.trade_notifications(member_id,id desc);
create index trade_notifications_member_unread_idx on qp_private.trade_notifications(member_id,id desc) where read_at is null;
create index trade_notifications_trade_idx on qp_private.trade_notifications(trade_id);

-- Only trusted database event inserts can create inbox records. No member data,
-- operator memo, payment amount, address, tracking number or arbitrary message is copied.
create function qp_private.emit_trade_notification() returns trigger
language plpgsql security definer set search_path='' as $$
declare t public.trades%rowtype; v_trade uuid; v_source text; v_revision integer; buyer_code text; seller_code text;
begin
 if tg_table_schema='public' and tg_table_name='trades' then
  if new.preview_match is not true then return new; end if;
  v_trade:=new.id; v_source:='match'; v_revision:=0;
  buyer_code:='matched'; seller_code:='matched';
 elsif tg_table_schema='qp_private' and tg_table_name='operator_trade_events' then
  v_trade:=new.trade_id; v_source:='workflow'; v_revision:=new.workflow_revision;
  case new.action
   when 'submit_photo' then buyer_code:='photo_submitted'; seller_code:='photo_submitted';
   when 'approve_photo' then buyer_code:='photo_approved'; seller_code:='photo_approved';
   when 'request_photo_changes' then buyer_code:='photo_wait'; seller_code:='photo_changes';
   when 'receive' then buyer_code:='received'; seller_code:='received';
   when 'start_inspection' then buyer_code:='inspecting'; seller_code:='inspecting';
   when 'pass_inspection' then buyer_code:='inspection_passed'; seller_code:='inspection_passed';
   when 'hold' then buyer_code:='hold'; seller_code:='hold';
   when 'resume' then buyer_code:='resume'; seller_code:='resume';
   when 'ship' then buyer_code:='shipped'; seller_code:='shipped';
   when 'complete_delivery' then buyer_code:='delivered'; seller_code:='delivered';
   else null;
  end case;
 elsif tg_table_schema='qp_private' and tg_table_name='trade_finance_events' then
  v_trade:=new.trade_id; v_source:='finance'; v_revision:=new.revision;
  case new.action
   when 'pay' then buyer_code:='paid'; seller_code:='paid';
   when 'cancel_unpaid' then buyer_code:='cancelled'; seller_code:='cancelled';
   when 'request_refund' then buyer_code:='refund_requested'; seller_code:='refund_requested';
   when 'approve_refund' then buyer_code:='refunded'; seller_code:='refunded';
   when 'operator_refund' then buyer_code:='refunded'; seller_code:='refunded';
   when 'reject_refund' then buyer_code:='refund_rejected'; seller_code:='refund_rejected';
   when 'record_settlement' then seller_code:='settled';
   else null;
  end case;
 elsif tg_table_schema='qp_private' and tg_table_name='preview_trade_exception_events' then
  v_trade:=new.trade_id; v_source:='exception'; v_revision:=new.revision;
  case new.action
   when 'confirm_dispatch' then buyer_code:='dispatch_confirmed'; seller_code:='dispatch_confirmed';
   when 'correct_dispatch' then buyer_code:='dispatch_correction'; seller_code:='dispatch_correction';
   when 'exempt_dispatch' then seller_code:='dispatch_exempt';
   when 'reopen_dispatch' then seller_code:='dispatch_reopened';
   when 'record_warning' then seller_code:='dispatch_warning';
   when 'reverse_warning' then seller_code:='warning_reversed';
   when 'reject_inspection' then buyer_code:='inspection_rejected'; seller_code:='inspection_rejected';
   when 'withdraw_rejection' then buyer_code:='rejection_withdrawn'; seller_code:='rejection_withdrawn';
   when 'record_return' then seller_code:='return_sent';
   when 'complete_return' then seller_code:='return_complete';
   -- test_refund already produces the authoritative finance event.
   else null;
  end case;
 else return new;
 end if;
 if buyer_code is null and seller_code is null then return new; end if;
 select * into t from public.trades where id=v_trade and preview_match;
 if not found then return new; end if;
 insert into qp_private.trade_notifications(member_id,trade_id,side,event_code,source,source_revision)
 select v.member_id,t.id,v.side,v.code,v_source,v_revision
 from (values(t.buyer_id,'buy',buyer_code),(t.seller_id,'sell',seller_code)) as v(member_id,side,code)
 where v.member_id is not null and v.code is not null
 and exists(select 1 from public.profiles p where p.id=v.member_id)
 on conflict(member_id,trade_id,source,source_revision,event_code) do nothing;
 return new;
end $$;
revoke all on function qp_private.emit_trade_notification() from public,anon,authenticated;
create trigger qp_notify_preview_match after insert on public.trades for each row execute function qp_private.emit_trade_notification();
create trigger qp_notify_preview_workflow after insert on qp_private.operator_trade_events for each row execute function qp_private.emit_trade_notification();
create trigger qp_notify_preview_finance after insert on qp_private.trade_finance_events for each row execute function qp_private.emit_trade_notification();
create trigger qp_notify_preview_exception after insert on qp_private.preview_trade_exception_events for each row execute function qp_private.emit_trade_notification();

-- Caller identity is derived from JWT, never accepted as an RPC argument.
-- ID is serialized as text so JS can preserve bigint precision.
create function qp_private.my_trade_notifications(p_before bigint default null,p_unread_only boolean default false)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid(); result jsonb;
begin
 if not qp_private.photo_verified_member() then raise exception using errcode='42501',message='Verified member required'; end if;
 if p_before is not null and p_before<=0 or p_unread_only is null then raise exception using errcode='22023',message='Invalid notification filter'; end if;
 with owned as (
  select n.id,n.trade_id,n.side,n.event_code,n.created_at,n.read_at,b.title
  from qp_private.trade_notifications n
  join public.trades t on t.id=n.trade_id and t.preview_match and
   ((n.side='buy' and t.buyer_id=uid) or (n.side='sell' and t.seller_id=uid))
  left join public.books b on b.id=t.book_id
  where n.member_id=uid
 ), page as (
  select * from owned where (p_before is null or id<p_before) and (not p_unread_only or read_at is null)
  order by id desc limit 21
 ), visible as (select * from page order by id desc limit 20)
 select jsonb_build_object(
  'rows',coalesce((select jsonb_agg(jsonb_build_object('id',id::text,'trade_id',trade_id,'side',side,'event_code',event_code,'created_at',created_at,'read_at',read_at,'book_title',coalesce(title,'교재 정보 확인 필요')) order by id desc) from visible),'[]'::jsonb),
  'unread_count',(select count(*) from owned where read_at is null),
  'latest_id',(select max(id)::text from owned),
  'next_cursor',case when (select count(*) from page)>20 then (select min(id)::text from visible) else null end
 ) into result;
 return result;
end $$;
create function qp_private.read_trade_notifications(p_id bigint default null,p_through bigint default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); changed bigint;
begin
 if not qp_private.photo_verified_member() then raise exception using errcode='42501',message='Verified member required'; end if;
 if (p_id is null)=(p_through is null) or coalesce(p_id,p_through)<=0 then raise exception using errcode='22023',message='Choose one notification or a read boundary'; end if;
 update qp_private.trade_notifications n set read_at=clock_timestamp()
 where n.member_id=uid and n.read_at is null
 and ((p_id is not null and n.id=p_id) or (p_through is not null and n.id<=p_through))
 and exists(select 1 from public.trades t where t.id=n.trade_id and t.preview_match and
 ((n.side='buy' and t.buyer_id=uid) or (n.side='sell' and t.seller_id=uid)));
 get diagnostics changed=row_count;
 return jsonb_build_object('updated',changed);
end $$;
revoke all on function qp_private.my_trade_notifications(bigint,boolean),qp_private.read_trade_notifications(bigint,bigint) from public,anon,authenticated;
grant execute on function qp_private.my_trade_notifications(bigint,boolean),qp_private.read_trade_notifications(bigint,bigint) to authenticated;
create function public.qp_my_trade_notifications(p_before bigint default null,p_unread_only boolean default false)
returns jsonb language sql stable set search_path='' as $$ select qp_private.my_trade_notifications(p_before,p_unread_only) $$;
create function public.qp_read_trade_notifications(p_id bigint default null,p_through bigint default null)
returns jsonb language sql set search_path='' as $$ select qp_private.read_trade_notifications(p_id,p_through) $$;
revoke all on function public.qp_my_trade_notifications(bigint,boolean),public.qp_read_trade_notifications(bigint,bigint) from public,anon,authenticated;
grant execute on function public.qp_my_trade_notifications(bigint,boolean),public.qp_read_trade_notifications(bigint,bigint) to authenticated;
