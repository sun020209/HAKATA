begin;
create table if not exists hakata_private.events_v60(user_id uuid not null, day date not null, hour integer not null check(hour between 0 and 23), kind text not null, target text not null, n integer not null default 1, primary key(user_id,day,hour,kind,target));
create table if not exists hakata_private.audit_v60(id bigint generated always as identity primary key, actor uuid, at timestamptz not null default now(), action text not null, before_value jsonb, after_value jsonb);
alter table hakata_private.events_v60 enable row level security;
alter table hakata_private.audit_v60 enable row level security;
revoke all on hakata_private.events_v60,hakata_private.audit_v60 from public,anon,authenticated;
create or replace function public.hakata_event_v60(k text,t text) returns void language plpgsql security definer set search_path='' as $$
declare ts timestamp:=now() at time zone 'Asia/Tokyo'; u uuid:=auth.uid();
begin
if u is null or k is null or t is null or not ((k='pv' and t='') or (k in ('cart_add','cart_remove','cart_edit','staff_show','cart_clear') and t in ('r1','r2','unknown','all'))) then raise exception 'Invalid event'; end if;
insert into hakata_private.events_v60 values(u,ts::date,extract(hour from ts)::integer,k,t,1) on conflict on constraint events_v60_pkey do update set n=least(100,hakata_private.events_v60.n+1);
end; $$;
create or replace function hakata_private.audit_v60_trigger() returns trigger language plpgsql security definer set search_path='' as $$
begin
if TG_TABLE_NAME='analytics_settings' then insert into hakata_private.audit_v60(actor,action,before_value,after_value) values(auth.uid(),'retention_update',to_jsonb(old),to_jsonb(new));
elsif TG_TABLE_NAME='feedback' then insert into hakata_private.audit_v60(actor,action,before_value) values(auth.uid(),'feedback_delete',jsonb_build_object('review_id',old.review_id)); end if;
return null; end; $$;
drop trigger if exists audit_settings_v60 on hakata_private.analytics_settings;
create trigger audit_settings_v60 after update on hakata_private.analytics_settings for each row when (old.retention_days is distinct from new.retention_days) execute function hakata_private.audit_v60_trigger();
drop trigger if exists audit_feedback_v60 on hakata_private.feedback;
create trigger audit_feedback_v60 after delete on hakata_private.feedback for each row execute function hakata_private.audit_v60_trigger();
create or replace function public.hakata_admin_v60(days integer) returns jsonb language plpgsql security definer set search_path='' as $$
declare d date:=(now() at time zone 'Asia/Tokyo')::date; s date;
begin
perform hakata_private.require_admin();
if days is null or days not in (1,7,30) then raise exception 'Invalid period'; end if;
s:=d-days+1;
return jsonb_build_object('hourly',(select coalesce(jsonb_agg(to_jsonb(q)),'[]'::jsonb) from (select hour,sum(n) n from hakata_private.events_v60 where day between s and d and kind='pv' group by hour order by hour) q),'cart',(select coalesce(jsonb_agg(to_jsonb(q)),'[]'::jsonb) from (select kind,target,sum(n) n from hakata_private.events_v60 where day between s and d and kind<>'pv' group by kind,target) q),'audit',(select coalesce(jsonb_agg(to_jsonb(q)),'[]'::jsonb) from (select actor,at,action,before_value,after_value from hakata_private.audit_v60 where (at at time zone 'Asia/Tokyo')::date between s and d order by at desc limit 100) q));
end; $$;
revoke all on function public.hakata_event_v60(text,text),public.hakata_admin_v60(integer),hakata_private.audit_v60_trigger() from public,anon,authenticated;
grant execute on function public.hakata_event_v60(text,text),public.hakata_admin_v60(integer) to authenticated;
commit;