-- Published calendar data (facts: dates and holiday names), not an operator action.
-- Source: Korea Astronomy and Space Science Institute 2027 calendar:
-- https://astro.kasi.re.kr/kor/life/post/calendarData?year=2027
-- The manually-reviewed override table stays separate; future temporary holidays
-- need administrator confirmation. No false operator attribution is created.
create table qp_private.preview_dispatch_published_holidays(
 day date primary key,
 label text not null check(char_length(label) between 1 and 80),
 source_url text not null,
 published_on date not null
);
alter table qp_private.preview_dispatch_published_holidays enable row level security;
revoke all on qp_private.preview_dispatch_published_holidays from public,anon,authenticated;
insert into qp_private.preview_dispatch_published_holidays(day,label,source_url,published_on)
select d::date,n,'https://astro.kasi.re.kr/kor/life/post/calendarData?year=2027',date '2026-06-29' from (values
 ('2027-01-01','신정'),('2027-02-06','설 연휴'),('2027-02-07','설날'),('2027-02-08','설 연휴'),('2027-02-09','설날 대체공휴일'),
 ('2027-03-01','삼일절'),('2027-05-01','노동절'),('2027-05-03','노동절 대체공휴일'),('2027-05-05','어린이날'),('2027-05-13','부처님오신날'),
 ('2027-06-06','현충일'),('2027-07-17','제헌절'),('2027-07-19','제헌절 대체공휴일'),('2027-08-15','광복절'),('2027-08-16','광복절 대체공휴일'),
 ('2027-09-14','추석 연휴'),('2027-09-15','추석'),('2027-09-16','추석 연휴'),('2027-10-03','개천절'),('2027-10-04','개천절 대체공휴일'),
 ('2027-10-09','한글날'),('2027-10-11','한글날 대체공휴일'),('2027-12-25','기독탄신일'),('2027-12-27','기독탄신일 대체공휴일')
) as src(d,n);
create function qp_private.preview_holiday_active(p_day date) returns boolean language sql stable set search_path='' as $$
 select coalesce((select h.active from qp_private.preview_dispatch_holidays h where h.day=p_day),exists(select 1 from qp_private.preview_dispatch_published_holidays h where h.day=p_day))
$$;
revoke all on function qp_private.preview_holiday_active(date) from public,anon,authenticated;
create or replace function qp_private.preview_work_seconds(p_start timestamptz,p_end timestamptz)
returns numeric language sql stable set search_path='' as $$
  select case when p_start is null or p_end is null or p_end<=p_start then 0::numeric
  else coalesce(sum(extract(epoch from (least(p_end,(x.d+1)::timestamp at time zone 'Asia/Seoul')-greatest(p_start,x.d::timestamp at time zone 'Asia/Seoul')))) filter(where extract(isodow from x.d)<6 and not qp_private.preview_holiday_active(x.d)),0) end
  from (select (p_start at time zone 'Asia/Seoul')::date+g.i d
  from generate_series(0,greatest(-1,(p_end at time zone 'Asia/Seoul')::date-(p_start at time zone 'Asia/Seoul')::date)) g(i)) x
$$;
create or replace function qp_private.preview_add_work_seconds(p_start timestamptz,p_seconds numeric)
returns timestamptz language plpgsql stable set search_path='' as $$
declare d date; cursor_at timestamptz:=p_start; stop_at timestamptz; available numeric; rem numeric:=greatest(0,p_seconds);
begin
 if p_start is null or p_seconds is null then return null;end if;
 if rem=0 then return p_start;end if;
 d:=(p_start at time zone 'Asia/Seoul')::date;
 for i in 1..3700 loop
   stop_at:=(d+1)::timestamp at time zone 'Asia/Seoul';
   if extract(isodow from d)<6 and not qp_private.preview_holiday_active(d) then
     available:=extract(epoch from stop_at-cursor_at);
     if rem<=available then return cursor_at+make_interval(secs=>rem::double precision);end if;
     rem:=rem-available;
   end if;
   cursor_at:=stop_at;d:=d+1;
 end loop;
 return null;
end $$;
-- Photo review intervals are merged before exclusion, to avoid double-counting.

create or replace function qp_private.operator_preview_holidays(p_year integer)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 perform qp_private.require_operator();
 if p_year is null or p_year not between 2020 and 2100 then raise exception using errcode='22023',message='Invalid year';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('day',d.holiday_day,'label',d.label,'active',d.active,'revision',d.revision,'published',d.published) order by d.holiday_day)
 from (select coalesce(h.day,p.day) as holiday_day,coalesce(h.label,p.label) as label,coalesce(h.active,true) as active,coalesce(h.revision,0) as revision,(p.day is not null) as published
 from qp_private.preview_dispatch_holidays h full outer join qp_private.preview_dispatch_published_holidays p on p.day=h.day
 where coalesce(h.day,p.day)>=make_date(p_year,1,1) and coalesce(h.day,p.day)<make_date(p_year+1,1,1)) d),'[]'::jsonb);
end $$;
create or replace function qp_private.operator_preview_set_holiday(p_day date,p_label text,p_active boolean,p_expected_revision integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=qp_private.require_operator(); h qp_private.preview_dispatch_holidays%rowtype; label_text text:=btrim(coalesce(p_label,''));
begin
 if p_day is null or p_day not between date '2020-01-01' and date '2100-12-31' or char_length(label_text) not between 1 and 80 or p_active is null or p_expected_revision is null or p_expected_revision<0 or label_text ~ '[[:cntrl:]]' then raise exception using errcode='22023',message='Invalid holiday';end if;
 perform pg_advisory_xact_lock(hashtextextended('qp-preview-calendar',0));
 select * into h from qp_private.preview_dispatch_holidays where day=p_day for update;
 if coalesce(h.revision,0)<>p_expected_revision then raise exception using errcode='40001',message='Holiday changed; refresh';end if;
 if h.day is null then
   if not p_active and not exists(select 1 from qp_private.preview_dispatch_published_holidays where day=p_day) then raise exception using errcode='22023',message='No holiday to deactivate';end if;
   insert into qp_private.preview_dispatch_holidays(day,label,active,actor_id) values(p_day,label_text,p_active,actor) returning * into h;
 else
   update qp_private.preview_dispatch_holidays set label=label_text,active=p_active,revision=revision+1,actor_id=actor,updated_at=clock_timestamp() where day=p_day returning * into h;
 end if;
 insert into qp_private.preview_dispatch_holiday_events(day,revision,label,active,actor_id) values(h.day,h.revision,h.label,h.active,actor);
 return jsonb_build_object('day',h.day,'label',h.label,'active',h.active,'revision',h.revision);
end $$;

