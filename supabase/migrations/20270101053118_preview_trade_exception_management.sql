-- QP BOOKS preview-only shipping deadline and inspection exception workflow.
-- All decisions are TEST records; never change profiles.penalty_count, access rights,
-- payment providers, actual parcels, notifications or members.
create table qp_private.preview_dispatch_holidays(
  day date primary key check(day between date '2020-01-01' and date '2100-12-31'),
  label text not null check(char_length(label) between 1 and 80),
  active boolean not null default true,
  revision integer not null default 1 check(revision>0),
  updated_at timestamptz not null default clock_timestamp(),
  actor_id uuid not null references auth.users(id)
);
create table qp_private.preview_dispatch_holiday_events(
  day date not null references qp_private.preview_dispatch_holidays(day),
  revision integer not null check(revision>0),
  active boolean not null,
  label text not null,
  actor_id uuid not null references auth.users(id),
  created_at timestamptz not null default clock_timestamp(),
  primary key(day,revision)
);
create table qp_private.preview_trade_exceptions(
  trade_id uuid primary key references public.trades(id) on delete restrict,
  revision integer not null default 0 check(revision>=0),
  dispatch_accepted_at timestamptz,
  dispatch_carrier text,
  dispatch_tracking text,
  dispatch_decision text not null default 'none' check(dispatch_decision in('none','exempt','warning')),
  warning_ordinal integer check(warning_ordinal>0),
  warning_at timestamptz,
  dispatch_note text,
  inspection_state text not null default 'none' check(inspection_state in('none','return_pending','return_sent','return_complete','withdrawn')),
  inspection_reason text check(inspection_reason in('non_genuine','grade_mismatch','missing','damage','other')),
  inspection_grade text check(inspection_grade in('S','A','B')),
  return_payer text check(return_payer in('seller','qp')),
  inspection_note text,
  return_carrier text,
  return_tracking text check(return_tracking ~ '^TEST-[A-Za-z0-9-]{3,35}$'),
  return_sent_at timestamptz,
  return_completed_at timestamptz,
  updated_at timestamptz not null default clock_timestamp(),
  check ((dispatch_accepted_at is null and dispatch_carrier is null and dispatch_tracking is null) or (dispatch_accepted_at is not null and dispatch_carrier is not null and dispatch_tracking is not null)),
  check((dispatch_decision='warning' and warning_at is not null and warning_ordinal is not null) or (dispatch_decision<>'warning' and warning_at is null and warning_ordinal is null)),
  check((inspection_state='none' and inspection_reason is null and return_payer is null) or (inspection_state<>'none' and inspection_reason is not null and return_payer is not null)),
  check((inspection_state in('return_sent','return_complete') and return_carrier is not null and return_tracking is not null and return_sent_at is not null) or (inspection_state not in('return_sent','return_complete') and return_carrier is null and return_tracking is null and return_sent_at is null)),
  check((inspection_state='return_complete')=(return_completed_at is not null))
);
create table qp_private.preview_trade_exception_events(
  trade_id uuid not null references qp_private.preview_trade_exceptions(trade_id) on delete restrict,
  revision integer not null check(revision>0),
  action text not null check(action in('confirm_dispatch','correct_dispatch','exempt_dispatch','reopen_dispatch','record_warning','reverse_warning','reject_inspection','withdraw_rejection','test_refund','record_return','complete_return')),
  actor_id uuid not null references auth.users(id),
  note text not null check(char_length(note) between 1 and 300),
  snapshot jsonb not null,
  created_at timestamptz not null default clock_timestamp(),
  primary key(trade_id,revision)
);
create index preview_trade_exception_warning_idx on qp_private.preview_trade_exceptions(trade_id) where dispatch_decision='warning';
create index preview_trade_exception_return_idx on qp_private.preview_trade_exceptions(inspection_state,updated_at desc) where inspection_state in('return_pending','return_sent');
create index preview_trade_seller_exception_idx on public.trades(seller_id,id) where preview_match;
alter table qp_private.preview_dispatch_holidays enable row level security;
alter table qp_private.preview_dispatch_holiday_events enable row level security;
alter table qp_private.preview_trade_exceptions enable row level security;
alter table qp_private.preview_trade_exception_events enable row level security;
revoke all on qp_private.preview_dispatch_holidays,qp_private.preview_dispatch_holiday_events,qp_private.preview_trade_exceptions,qp_private.preview_trade_exception_events from public,anon,authenticated;

-- Actual elapsed time in KST, excluding Saturdays, Sundays and registered holidays.
create function qp_private.preview_work_seconds(p_start timestamptz,p_end timestamptz)
returns numeric language sql stable set search_path='' as $$
  select case when p_start is null or p_end is null or p_end<=p_start then 0::numeric
  else coalesce(sum(extract(epoch from (least(p_end,(x.d+1)::timestamp at time zone 'Asia/Seoul')-greatest(p_start,x.d::timestamp at time zone 'Asia/Seoul')))) filter(where extract(isodow from x.d)<6 and not exists(select 1 from qp_private.preview_dispatch_holidays h where h.day=x.d and h.active)),0) end
  from (select (p_start at time zone 'Asia/Seoul')::date+g.i d
  from generate_series(0,greatest(-1,(p_end at time zone 'Asia/Seoul')::date-(p_start at time zone 'Asia/Seoul')::date)) g(i)) x
$$;
create function qp_private.preview_add_work_seconds(p_start timestamptz,p_seconds numeric)
returns timestamptz language plpgsql stable set search_path='' as $$
declare d date; cursor_at timestamptz:=p_start; stop_at timestamptz; available numeric; rem numeric:=greatest(0,p_seconds);
begin
 if p_start is null or p_seconds is null then return null;end if;
 if rem=0 then return p_start;end if;
 d:=(p_start at time zone 'Asia/Seoul')::date;
 for i in 1..3700 loop
   stop_at:=(d+1)::timestamp at time zone 'Asia/Seoul';
   if extract(isodow from d)<6 and not exists(select 1 from qp_private.preview_dispatch_holidays h where h.day=d and h.active) then
     available:=extract(epoch from stop_at-cursor_at);
     if rem<=available then return cursor_at+make_interval(secs=>rem::double precision);end if;
     rem:=rem-available;
   end if;
   cursor_at:=stop_at;d:=d+1;
 end loop;
 return null;
end $$;
-- Photo review intervals are merged before exclusion, to avoid double-counting.
create function qp_private.preview_dispatch_clock(p_trade_id uuid,p_paid_at timestamptz,p_end timestamptz)
returns jsonb language plpgsql stable set search_path='' as $$
declare work numeric; excluded numeric; elapsed numeric; paused boolean; periods tstzmultirange;
begin
 if p_paid_at is null or p_end is null or p_end<p_paid_at then return jsonb_build_object('elapsed_seconds',0,'remaining_seconds',172800,'photo_wait',false,'review_excluded_seconds',0);end if;
 work:=qp_private.preview_work_seconds(p_paid_at,p_end);
 select range_agg(tstzrange(greatest(p_paid_at,b.submitted_at),least(p_end,coalesce(b.reviewed_at,p_end)),'[)'))
 into periods from qp_private.trade_photo_batches b
 where b.trade_id=p_trade_id and b.submitted_at is not null and greatest(p_paid_at,b.submitted_at)<least(p_end,coalesce(b.reviewed_at,p_end));
 select coalesce(sum(qp_private.preview_work_seconds(lower(r),upper(r))),0) into excluded from unnest(periods) r;
 select exists(select 1 from qp_private.trade_photo_batches b where b.trade_id=p_trade_id and b.submitted_at<=p_end and b.status='submitted' and b.reviewed_at is null) into paused;
 elapsed:=greatest(0,work-excluded);
 return jsonb_build_object('elapsed_seconds',floor(elapsed)::bigint,'remaining_seconds',greatest(0,ceil(172800-elapsed))::bigint,'photo_wait',paused,'review_excluded_seconds',floor(excluded)::bigint);
end $$;
create function qp_private.preview_warning_recommendation(p_count integer)
returns text language sql immutable set search_path='' as $$
 select case when p_count=1 then 'warning' when p_count=2 then 'restrict_7_days' when p_count=3 then 'restrict_30_days' when p_count>=4 then 'permanent_review' else 'none' end
$$;

-- This is an internal projection. No buyer/seller IDs, addresses, phone numbers or customer
-- notes are returned; the seller's warning count is computed server-side.
create function qp_private.preview_exception_snapshot(p_trade_id uuid,p_now timestamptz,p_detail boolean)
returns jsonb language plpgsql stable set search_path='' as $$
declare t public.trades%rowtype; f qp_private.trade_finance%rowtype; c qp_private.preview_trade_exceptions%rowtype; title text; inbound_present boolean; inbound_matches boolean; clk jsonb; shipment_revision integer; inbound_carrier text; inbound_tracking text; status text; state text; decision text; ins text; effective_acceptance timestamptz;
 active_pre boolean; reviewable boolean; eligible_warning boolean; n integer:=0; events jsonb:='[]'; projected timestamptz; actions text[]:='{}'; actual_record jsonb; end_at timestamptz;
begin
 select * into t from public.trades where id=p_trade_id and preview_match;
 if not found then raise exception using errcode='22023',message='Preview trade not found';end if;
 select * into f from qp_private.trade_finance where trade_id=t.id;
 select * into c from qp_private.preview_trade_exceptions where trade_id=t.id;
 select b.title into title from public.books b where b.id=t.book_id;
 select s.inbound_tracking is not null, (s.inbound_carrier=c.dispatch_carrier and s.inbound_tracking=c.dispatch_tracking) ,s.revision,s.inbound_carrier,s.inbound_tracking into inbound_present,inbound_matches,shipment_revision,inbound_carrier,inbound_tracking from qp_private.trade_shipping s where s.trade_id=t.id;
 state:=coalesce(f.state,'awaiting_payment');decision:=coalesce(c.dispatch_decision,'none');ins:=coalesce(c.inspection_state,'none');
 active_pre:=t.inspection_status in('pending_photo','awaiting_intake') or (t.inspection_status='on_hold' and t.hold_from_status in('pending_photo','awaiting_intake'));
 reviewable:=t.inspection_status='inspecting' or (t.inspection_status='on_hold' and t.hold_from_status='inspecting');
 effective_acceptance:=case when inbound_matches is true then c.dispatch_accepted_at else null end;
 end_at:=coalesce(effective_acceptance,f.refunded_at,p_now);
 clk:=qp_private.preview_dispatch_clock(t.id,f.paid_at,end_at);
 if decision='warning' then status:='warning';
 elsif decision='exempt' then status:='exempt';
 elsif f.paid_at is null then status:='unpaid';
 elsif state<>'paid' then status:='payment_paused';
 elsif c.dispatch_accepted_at is not null and effective_acceptance is null then status:='tracking_changed';
 elsif effective_acceptance is not null then status:=case when (clk->>'elapsed_seconds')::bigint>172800 then 'late_acceptance' else 'accepted' end;
 elsif not active_pre then status:='intake_or_later';
 elsif t.inspection_status='on_hold' then status:='hold';
 elsif (clk->>'photo_wait')::boolean then status:='photo_wait';
 elsif (clk->>'elapsed_seconds')::bigint>172800 then status:='due_review';
 else status:=null;
 end if;
 if status is null then status:=case when inbound_present is true then 'tracking_only' else 'counting' end;end if;
 if state='paid' and active_pre and decision='none' and effective_acceptance is null and status in('counting','tracking_only') then projected:=qp_private.preview_add_work_seconds(p_now,(clk->>'remaining_seconds')::numeric);end if;
 eligible_warning:=state='paid' and active_pre and decision='none' and ins not in('return_pending','return_sent','return_complete') and status in('due_review','late_acceptance') and t.inspection_status<>'on_hold';
 if state='paid' and decision='none' and c.dispatch_accepted_at is null and inbound_present is true and (active_pre or reviewable or t.inspection_status='received') then actions:=array_append(actions,'confirm_dispatch');end if;
 if state='paid' and decision<>'warning' and c.dispatch_accepted_at is not null then actions:=array_append(actions,'correct_dispatch');end if;
 if state='paid' and active_pre and decision='none' and ins not in('return_pending','return_sent','return_complete') then actions:=array_append(actions,'exempt_dispatch');end if;
 if state='paid' and active_pre and decision='exempt' then actions:=array_append(actions,'reopen_dispatch');end if;
 if eligible_warning then actions:=array_append(actions,'record_warning');end if;
 if decision='warning' then actions:=array_append(actions,'reverse_warning');end if;
 if state='paid' and reviewable and ins in('none','withdrawn') and decision<>'warning' then actions:=array_append(actions,'reject_inspection');end if;
 if state='paid' and ins='return_pending' then actions:=array_append(actions,'withdraw_rejection');end if;
 if state in('paid','refund_requested') and f.settled_at is null and (decision='warning' or ins='return_pending') and t.inspection_status='on_hold' then actions:=array_append(actions,'test_refund');end if;
 if state='refunded' and ins='return_pending' then actions:=array_append(actions,'record_return');end if;
 if state='refunded' and ins='return_sent' then actions:=array_append(actions,'complete_return');end if;
 if p_detail then
   select count(*) into n from qp_private.preview_trade_exceptions e join public.trades tr on tr.id=e.trade_id where tr.preview_match and tr.seller_id=t.seller_id and e.dispatch_decision='warning';
   select coalesce(jsonb_agg(to_jsonb(q) order by q.revision desc),'[]'::jsonb) into events from (select revision,action,note,snapshot,created_at from qp_private.preview_trade_exception_events where trade_id=t.id order by revision desc limit 30) q;
 end if;
 actual_record:=jsonb_build_object('accepted_at',c.dispatch_accepted_at,'acceptance_tracking_matches',coalesce(inbound_matches,false),'decision',decision,'note',case when p_detail then c.dispatch_note else null end,'warning_ordinal',c.warning_ordinal,'warning_at',c.warning_at,'recommendation',qp_private.preview_warning_recommendation(coalesce(c.warning_ordinal,0)));
 return jsonb_build_object('id',t.id,'test_only',true,'title',title,'grade',t.grade,'trade_status',t.inspection_status,'hold_from_status',t.hold_from_status,'revision',coalesce(c.revision,0),'workflow_revision',t.workflow_revision,'finance_revision',coalesce(f.revision,0),'payment_status',state,'created_at',t.created_at,'paid_at',f.paid_at,
  'dispatch_status',status,'dispatch',actual_record,'clock',clk,'projected_deadline',projected,'tracking_registered',coalesce(inbound_present,false),'inbound',case when p_detail then jsonb_build_object('revision',coalesce(shipment_revision,0),'carrier',inbound_carrier,'tracking',inbound_tracking) else null end,'inspection_state',ins,'inspection',jsonb_build_object('reason',c.inspection_reason,'grade',c.inspection_grade,'payer',c.return_payer,'note',case when p_detail then c.inspection_note else null end,'return_carrier',case when p_detail then c.return_carrier else null end,'return_tracking',case when p_detail then c.return_tracking else null end,'return_sent_at',c.return_sent_at,'return_completed_at',c.return_completed_at),
  'test_warning_count',n,'current_recommendation',qp_private.preview_warning_recommendation(n),'actions',to_jsonb(actions),'events',events,'as_of',p_now);
end $$;
-- Internal routines are not callable by clients.
revoke all on function qp_private.preview_work_seconds(timestamptz,timestamptz),qp_private.preview_add_work_seconds(timestamptz,numeric),qp_private.preview_dispatch_clock(uuid,timestamptz,timestamptz),qp_private.preview_warning_recommendation(integer),qp_private.preview_exception_snapshot(uuid,timestamptz,boolean) from public,anon,authenticated;

-- Keep a confirmed exception from being resumed by the old administrator screen or
-- direct legacy workflow RPC. Only test transactions are affected; refund records
-- do not alter inspection_status.
create function qp_private.guard_preview_exception_transition() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if old.preview_match and old.inspection_status='on_hold' and new.inspection_status is distinct from old.inspection_status
 and exists(select 1 from qp_private.preview_trade_exceptions e where e.trade_id=old.id and (e.dispatch_decision='warning' or e.inspection_state in('return_pending','return_sent','return_complete'))) then
  raise exception using errcode='22023',message='Open test exception must be resolved before workflow may resume';
 end if;
 return new;
end $$;
revoke all on function qp_private.guard_preview_exception_transition() from public,anon,authenticated;
create trigger qp_guard_preview_exception_transition before update of inspection_status on public.trades for each row execute function qp_private.guard_preview_exception_transition();

create function qp_private.operator_preview_exception_detail(p_trade_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin perform qp_private.require_operator();return qp_private.preview_exception_snapshot(p_trade_id,statement_timestamp(),true);end $$;
create function qp_private.operator_preview_exception_queue(p_filter text,p_search text,p_page integer)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb; term text:=lower(btrim(coalesce(p_search,'')));
begin
 perform qp_private.require_operator();
 if p_filter is null or p_filter not in('all','dispatch','inspection','return','warning','done') or p_page is null or p_page<0 or p_page>10000 or char_length(term)>120 then raise exception using errcode='22023',message='Invalid exception queue filter';end if;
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
 or (p_filter='inspection' and (data->'actions') ? 'reject_inspection')
 or (p_filter='return' and data->>'inspection_state' in('return_pending','return_sent'))
 or (p_filter='warning' and data->>'dispatch_status'='warning')
 or (p_filter='done' and (data->>'inspection_state' in('return_complete','withdrawn') or data->>'dispatch_status' in('accepted','exempt')))),
 page as (select * from filtered order by (data->>'dispatch_status' in('due_review','late_acceptance','tracking_changed')) desc,(data->>'inspection_state' in('return_pending','return_sent')) desc,created_at desc,id desc limit 25 offset p_page*25)
 select jsonb_build_object('counts',(select v from counts),'total',(select count(*) from filtered),'rows',coalesce((select jsonb_agg(data order by (data->>'dispatch_status' in('due_review','late_acceptance','tracking_changed')) desc,(data->>'inspection_state' in('return_pending','return_sent')) desc,created_at desc,id desc) from page),'[]'::jsonb)) into result;
 return result;
end $$;

create function qp_private.operator_preview_holidays(p_year integer)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 perform qp_private.require_operator();
 if p_year is null or p_year not between 2020 and 2100 then raise exception using errcode='22023',message='Invalid year';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('day',day,'label',label,'active',active,'revision',revision) order by day) from qp_private.preview_dispatch_holidays where day>=make_date(p_year,1,1) and day<make_date(p_year+1,1,1)),'[]'::jsonb);
end $$;
create function qp_private.operator_preview_set_holiday(p_day date,p_label text,p_active boolean,p_expected_revision integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=qp_private.require_operator(); h qp_private.preview_dispatch_holidays%rowtype; label_text text:=btrim(coalesce(p_label,''));
begin
 if p_day is null or p_day not between date '2020-01-01' and date '2100-12-31' or char_length(label_text) not between 1 and 80 or p_active is null or p_expected_revision is null or p_expected_revision<0 or label_text ~ '[[:cntrl:]]' then raise exception using errcode='22023',message='Invalid holiday';end if;
 perform pg_advisory_xact_lock(hashtextextended('qp-preview-calendar',0));
 select * into h from qp_private.preview_dispatch_holidays where day=p_day for update;
 if coalesce(h.revision,0)<>p_expected_revision then raise exception using errcode='40001',message='Holiday changed; refresh';end if;
 if h.day is null then
   if not p_active then raise exception using errcode='22023',message='No holiday to deactivate';end if;
   insert into qp_private.preview_dispatch_holidays(day,label,actor_id) values(p_day,label_text,actor) returning * into h;
 else
   update qp_private.preview_dispatch_holidays set label=label_text,active=p_active,revision=revision+1,actor_id=actor,updated_at=clock_timestamp() where day=p_day returning * into h;
 end if;
 insert into qp_private.preview_dispatch_holiday_events(day,revision,label,active,actor_id) values(h.day,h.revision,h.label,h.active,actor);
 return jsonb_build_object('day',h.day,'label',h.label,'active',h.active,'revision',h.revision);
end $$;

-- Actions serialized by locking the trade before its finance/case. Warning ordinals
-- serialized per seller (advisory lock); active test warnings, never profile penalties.
create function qp_private.operator_preview_exception_action(p_trade_id uuid,p_expected_revision integer,p_expected_workflow integer,p_expected_finance integer,p_action text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=qp_private.require_operator(); t public.trades%rowtype; f qp_private.trade_finance%rowtype; c qp_private.preview_trade_exceptions%rowtype; d jsonb; s qp_private.trade_shipping%rowtype; note text; reason text; grader text; payer text; carrier text; tracking text; accepted timestamptz; vnow timestamptz:=clock_timestamp(); v_count integer; result jsonb;
begin
 if p_trade_id is null or p_expected_revision is null or p_expected_revision<0 or p_expected_workflow is null or p_expected_workflow<0 or p_expected_finance is null or p_expected_finance<0 or p_action is null or p_action not in('confirm_dispatch','correct_dispatch','exempt_dispatch','reopen_dispatch','record_warning','reverse_warning','reject_inspection','withdraw_rejection','test_refund','record_return','complete_return') or p_payload is null or jsonb_typeof(p_payload)<>'object' or octet_length(p_payload::text)>4000 then raise exception using errcode='22023',message='Invalid exception action';end if;
 note:=btrim(coalesce(p_payload->>'note',''));
 if char_length(note) not between 1 and 300 or note ~ '[[:cntrl:]]' or p_payload->'confirmed' is distinct from 'true'::jsonb then raise exception using errcode='22023',message='Test confirmation and reason required';end if;
 select * into t from public.trades where id=p_trade_id and preview_match for update;
 if not found then raise exception using errcode='22023',message='Preview trade not found';end if;
 select * into f from qp_private.trade_finance where trade_id=t.id;
 select * into c from qp_private.preview_trade_exceptions where trade_id=t.id for update;
 if t.workflow_revision<>p_expected_workflow or coalesce(f.revision,0)<>p_expected_finance or coalesce(c.revision,0)<>p_expected_revision then raise exception using errcode='40001',message='Trade exception changed; refresh';end if;
 if p_action in('record_warning','confirm_dispatch') then perform pg_advisory_xact_lock_shared(hashtextextended('qp-preview-calendar',0));end if;
 vnow:=clock_timestamp();d:=qp_private.preview_exception_snapshot(t.id,vnow,true);
 if not ((d->'actions') ? p_action) then raise exception using errcode='22023',message='Exception action unavailable';end if;
 if c.trade_id is null then insert into qp_private.preview_trade_exceptions(trade_id) values(t.id) returning * into c;end if;
 if p_action='confirm_dispatch' then
  select * into s from qp_private.trade_shipping where trade_id=t.id;
  if coalesce(p_payload->>'accepted_at','') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([.][0-9]{1,6})?Z$' then raise exception using errcode='22023',message='Explicit UTC timestamp required';end if;
  begin accepted:=(p_payload->>'accepted_at')::timestamptz;exception when others then raise exception using errcode='22023',message='Invalid acceptance timestamp';end;
  if accepted is null or accepted<f.paid_at or accepted>vnow or s.inbound_tracking is null or p_payload->>'tracking' is distinct from s.inbound_tracking or p_payload->>'carrier' is distinct from s.inbound_carrier or p_payload->'shipping_revision' is distinct from to_jsonb(s.revision) then raise exception using errcode='22023',message='Verified test acceptance time and inbound tracking required';end if;
  update qp_private.preview_trade_exceptions set dispatch_accepted_at=accepted,dispatch_carrier=s.inbound_carrier,dispatch_tracking=s.inbound_tracking,dispatch_note=note where trade_id=t.id;
 elsif p_action='correct_dispatch' then
  update qp_private.preview_trade_exceptions set dispatch_accepted_at=null,dispatch_carrier=null,dispatch_tracking=null,dispatch_note=note where trade_id=t.id;
 elsif p_action='exempt_dispatch' then
  update qp_private.preview_trade_exceptions set dispatch_decision='exempt',dispatch_note=note where trade_id=t.id;
 elsif p_action='reopen_dispatch' then
  update qp_private.preview_trade_exceptions set dispatch_decision='none',dispatch_note=note where trade_id=t.id;
 elsif p_action='record_warning' then
  -- Do not issue a warning while QP is reviewing photos, a hold is in effect, or
  -- actual pickup was on time. The operator explicitly checks unregistered holidays
  -- and seller-independent delays before making this TEST determination.
  if p_payload->'exceptions_checked' is distinct from 'true'::jsonb then raise exception using errcode='22023',message='Holiday and exception review required';end if;
  perform pg_advisory_xact_lock(hashtextextended('qp-preview-warning:'||t.seller_id::text,0));
  select count(*)::integer+1 into v_count from qp_private.preview_trade_exceptions e join public.trades tr on tr.id=e.trade_id where tr.preview_match and tr.seller_id=t.seller_id and e.dispatch_decision='warning';
  perform qp_private.operator_transition(t.id,t.workflow_revision,'hold',null,'[테스트 발송 지연] '||note);
  update qp_private.preview_trade_exceptions set dispatch_decision='warning',warning_ordinal=v_count,warning_at=vnow,dispatch_note=note where trade_id=t.id;
 elsif p_action='reverse_warning' then
  perform pg_advisory_xact_lock(hashtextextended('qp-preview-warning:'||t.seller_id::text,0));
  update qp_private.preview_trade_exceptions set dispatch_decision='exempt',warning_ordinal=null,warning_at=null,dispatch_note=note where trade_id=t.id;
 elsif p_action='reject_inspection' then
  reason:=p_payload->>'reason';grader:=nullif(p_payload->>'grade','');payer:=p_payload->>'payer';
  if reason is null or reason not in('non_genuine','grade_mismatch','missing','damage','other') or (grader is not null and grader not in('S','A','B')) or (reason='grade_mismatch' and (grader is null or grader=t.grade)) or payer is null or payer not in('seller','qp') then raise exception using errcode='22023',message='Inspection reason, grade and payer required';end if;
  if t.inspection_status='inspecting' then perform qp_private.operator_transition(t.id,t.workflow_revision,'hold',grader,'[테스트 검수 불합격] '||note);end if;
  update qp_private.preview_trade_exceptions set inspection_state='return_pending',inspection_reason=reason,inspection_grade=grader,return_payer=payer,inspection_note=note where trade_id=t.id;
 elsif p_action='withdraw_rejection' then
  update qp_private.preview_trade_exceptions set inspection_state='withdrawn',inspection_note=note where trade_id=t.id;
 elsif p_action='test_refund' then
  if p_payload->'refund_checked' is distinct from 'true'::jsonb then raise exception using errcode='22023',message='Test refund and parcel status review required';end if;
  perform qp_private.act_trade_finance(t.id,f.revision,t.workflow_revision,case when f.state='refund_requested' then 'approve_refund' else 'operator_refund' end,left('[테스트 예외 처리 환불] '||note,300));
 elsif p_action='record_return' then
  carrier:=btrim(coalesce(p_payload->>'carrier',''));tracking:=btrim(coalesce(p_payload->>'tracking',''));
  if carrier not in('CJ대한통운','한진택배','롯데택배','우체국택배','로젠택배','CU편의점택배','GS편의점택배','기타') or tracking !~ '^TEST-[A-Za-z0-9-]{3,35}$' then raise exception using errcode='22023',message='Test carrier and TEST- tracking required';end if;
  update qp_private.preview_trade_exceptions set inspection_state='return_sent',return_carrier=carrier,return_tracking=tracking,return_sent_at=vnow where trade_id=t.id;
 elsif p_action='complete_return' then
  update qp_private.preview_trade_exceptions set inspection_state='return_complete',return_completed_at=vnow where trade_id=t.id;
 end if;
 update qp_private.preview_trade_exceptions set revision=revision+1,updated_at=vnow where trade_id=t.id returning * into c;
 result:=qp_private.preview_exception_snapshot(t.id,clock_timestamp(),true);
 insert into qp_private.preview_trade_exception_events(trade_id,revision,action,actor_id,note,snapshot)
 values(t.id,c.revision,p_action,actor,note,result-'events'-'actions'-'title'-'as_of');
 return qp_private.preview_exception_snapshot(t.id,clock_timestamp(),true);
end $$;
-- Public API is a narrow SECURITY INVOKER wrapper. Every private definer entry
-- verifies the established operator account and only manipulates preview_match=true trades.
create function public.qp_operator_preview_exception_detail(p_trade_id uuid)
returns jsonb language sql stable set search_path='' as $$ select qp_private.operator_preview_exception_detail(p_trade_id) $$;
create function public.qp_operator_preview_exception_queue(p_filter text,p_search text,p_page integer)
returns jsonb language sql stable set search_path='' as $$ select qp_private.operator_preview_exception_queue(p_filter,p_search,p_page) $$;
create function public.qp_operator_preview_holidays(p_year integer)
returns jsonb language sql stable set search_path='' as $$ select qp_private.operator_preview_holidays(p_year) $$;
create function public.qp_operator_preview_set_holiday(p_day date,p_label text,p_active boolean,p_expected_revision integer)
returns jsonb language sql set search_path='' as $$ select qp_private.operator_preview_set_holiday(p_day,p_label,p_active,p_expected_revision) $$;
create function public.qp_operator_preview_exception_action(p_trade_id uuid,p_expected_revision integer,p_expected_workflow integer,p_expected_finance integer,p_action text,p_payload jsonb)
returns jsonb language sql set search_path='' as $$ select qp_private.operator_preview_exception_action(p_trade_id,p_expected_revision,p_expected_workflow,p_expected_finance,p_action,p_payload) $$;
revoke all on function qp_private.operator_preview_exception_detail(uuid),qp_private.operator_preview_exception_queue(text,text,integer),qp_private.operator_preview_holidays(integer),qp_private.operator_preview_set_holiday(date,text,boolean,integer),qp_private.operator_preview_exception_action(uuid,integer,integer,integer,text,jsonb),public.qp_operator_preview_exception_detail(uuid),public.qp_operator_preview_exception_queue(text,text,integer),public.qp_operator_preview_holidays(integer),public.qp_operator_preview_set_holiday(date,text,boolean,integer),public.qp_operator_preview_exception_action(uuid,integer,integer,integer,text,jsonb) from public,anon,authenticated;
grant execute on function qp_private.operator_preview_exception_detail(uuid),qp_private.operator_preview_exception_queue(text,text,integer),qp_private.operator_preview_holidays(integer),qp_private.operator_preview_set_holiday(date,text,boolean,integer),qp_private.operator_preview_exception_action(uuid,integer,integer,integer,text,jsonb),public.qp_operator_preview_exception_detail(uuid),public.qp_operator_preview_exception_queue(text,text,integer),public.qp_operator_preview_holidays(integer),public.qp_operator_preview_set_holiday(date,text,boolean,integer),public.qp_operator_preview_exception_action(uuid,integer,integer,integer,text,jsonb) to authenticated;
