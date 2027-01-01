-- Non-payment, private one-to-one support and missing catalog requests.
create table qp_private.support_tickets (
 id uuid primary key default gen_random_uuid(),
 member_id uuid not null references public.profiles(id),
 request_id uuid not null,
 category text not null check (category in ('catalog','trade','inspection','shipping','account','other')),
 subject text not null check (char_length(btrim(subject)) between 2 and 100),
 body text not null check (char_length(btrim(body)) between 5 and 1500),
 created_at timestamptz not null default now(),
 reply text check (char_length(btrim(reply)) between 2 and 1500),
 replied_at timestamptz,
 replied_by uuid references public.profiles(id),
 unique(member_id,request_id),
 check ((reply is null and replied_at is null and replied_by is null) or
        (reply is not null and replied_at is not null and replied_by is not null))
);
alter table qp_private.support_tickets enable row level security;
revoke all on table qp_private.support_tickets from public,anon,authenticated;
create index support_tickets_member_time_idx on qp_private.support_tickets(member_id,created_at desc,id desc);
create index support_tickets_queue_idx on qp_private.support_tickets(created_at desc,id desc) where reply is null;
create index support_tickets_replied_by_idx on qp_private.support_tickets(replied_by) where replied_by is not null;

-- Only projected fields, never member IDs, operator IDs or authentication data.
create function qp_private.support_ticket_json(t qp_private.support_tickets)
returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('id',t.id,'category',t.category,'subject',t.subject,'body',t.body,
 'created_at',t.created_at,'status',case when t.reply is null then 'pending' else 'answered' end,
 'reply',t.reply,'replied_at',t.replied_at)
$$;
revoke all on function qp_private.support_ticket_json(qp_private.support_tickets) from public,anon,authenticated;

create function qp_private.create_support_ticket(p_request_id uuid,p_category text,p_subject text,p_body text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); t qp_private.support_tickets%rowtype;
begin
 if uid is null or not qp_private.photo_verified_member() then
  raise exception using errcode='42501',message='Verified member required';
 end if;
 p_subject:=btrim(p_subject); p_body:=btrim(p_body);
 if p_request_id is null or p_category is null or p_category not in ('catalog','trade','inspection','shipping','account','other')
 or p_subject is null or char_length(p_subject) not between 2 and 100
 or p_body is null or char_length(p_body) not between 5 and 1500 then
  raise exception using errcode='22023',message='Invalid support ticket';
 end if;
 -- Serialize per member, including request retry and rate-limit checks.
 perform pg_advisory_xact_lock(hashtextextended('qp_support:'||uid::text,0));
 select * into t from qp_private.support_tickets where member_id=uid and request_id=p_request_id;
 if found then
  if (t.category,t.subject,t.body) is distinct from (p_category,p_subject,p_body) then
   raise exception using errcode='22023',message='Request ID already used for different content';
  end if;
  return qp_private.support_ticket_json(t);
 end if;
 if (select count(*) from qp_private.support_tickets where member_id=uid and created_at>=statement_timestamp()-interval '24 hours')>=5 then
  raise exception using errcode='P0001',message='Support daily limit';
 end if;
 insert into qp_private.support_tickets(member_id,request_id,category,subject,body)
 values(uid,p_request_id,p_category,p_subject,p_body) returning * into t;
 return qp_private.support_ticket_json(t);
end $$;

create function qp_private.list_support_tickets(p_operator boolean,p_status text,p_category text,p_page integer)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid(); result jsonb;
begin
 if uid is null or not qp_private.photo_verified_member() then
  raise exception using errcode='42501',message='Verified member required';
 end if;
 if p_operator is true then perform qp_private.require_operator(); end if;
 if p_operator is null or p_page is null or p_page<0 or p_page>10000
 or (p_status is not null and p_status not in ('pending','answered'))
 or (p_category is not null and p_category not in ('catalog','trade','inspection','shipping','account','other')) then
  raise exception using errcode='22023',message='Invalid list filter';
 end if;
 with scope as materialized (
  select t.* from qp_private.support_tickets t
  where (p_operator or t.member_id=uid) and (p_category is null or t.category=p_category)
 ), filtered as materialized (
  select s.* from scope s where p_status is null or (p_status='pending' and s.reply is null) or (p_status='answered' and s.reply is not null)
 ), page as (
  select f.* from filtered f order by f.created_at desc,f.id desc offset p_page*20 limit 20
 )
 select jsonb_build_object('rows',coalesce((select jsonb_agg(qp_private.support_ticket_json(p::qp_private.support_tickets) order by p.created_at desc,p.id desc) from page p),'[]'::jsonb),
 'total',(select count(*) from filtered),'pending',(select count(*) from scope where reply is null),'page',p_page)
 into result;
 return result;
end $$;

create function qp_private.reply_support_ticket(p_id uuid,p_reply text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid; t qp_private.support_tickets%rowtype;
begin
 uid:=qp_private.require_operator();
 p_reply:=btrim(p_reply);
 if p_id is null or p_reply is null or char_length(p_reply) not between 2 and 1500 then
  raise exception using errcode='22023',message='Invalid support reply';
 end if;
 select * into t from qp_private.support_tickets where id=p_id for update;
 if not found then raise exception using errcode='22023',message='Ticket not found'; end if;
 if t.reply is not null then
  if t.reply=p_reply and t.replied_by=uid then return qp_private.support_ticket_json(t); end if;
  raise exception using errcode='40001',message='Ticket already answered';
 end if;
 update qp_private.support_tickets set reply=p_reply,replied_at=statement_timestamp(),replied_by=uid where id=p_id returning * into t;
 return qp_private.support_ticket_json(t);
end $$;

-- Exposed wrappers are SECURITY INVOKER and private implementations independently authorize calls.
create function public.qp_create_support_ticket(p_request_id uuid,p_category text,p_subject text,p_body text)
returns jsonb language sql set search_path='' as $$select qp_private.create_support_ticket(p_request_id,p_category,p_subject,p_body)$$;
create function public.qp_list_support_tickets(p_operator boolean,p_status text,p_category text,p_page integer)
returns jsonb language sql stable set search_path='' as $$select qp_private.list_support_tickets(p_operator,p_status,p_category,p_page)$$;
create function public.qp_reply_support_ticket(p_id uuid,p_reply text)
returns jsonb language sql set search_path='' as $$select qp_private.reply_support_ticket(p_id,p_reply)$$;
revoke all on function qp_private.create_support_ticket(uuid,text,text,text),qp_private.list_support_tickets(boolean,text,text,integer),qp_private.reply_support_ticket(uuid,text),
 public.qp_create_support_ticket(uuid,text,text,text),public.qp_list_support_tickets(boolean,text,text,integer),public.qp_reply_support_ticket(uuid,text)
 from public,anon,authenticated;
grant execute on function qp_private.create_support_ticket(uuid,text,text,text),qp_private.list_support_tickets(boolean,text,text,integer),qp_private.reply_support_ticket(uuid,text),
 public.qp_create_support_ticket(uuid,text,text,text),public.qp_list_support_tickets(boolean,text,text,integer),public.qp_reply_support_ticket(uuid,text)
 to authenticated;
