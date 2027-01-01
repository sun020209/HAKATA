-- HAKATA V4.0 fresh project only. Run once.

-- voting.sql
-- Run once in a dedicated Supabase project. Enable anonymous sign-ins and CAPTCHA/rate limits in Auth settings.
begin;
create schema if not exists hakata_private;
revoke all on schema hakata_private from public, anon, authenticated;
create table hakata_private.products(id text primary key, votes bigint not null default 0 check(votes>=0));
insert into hakata_private.products(id) values ('plain'),('choc'),('sweet'),('mentaiko'),('seasonal'),('almond'),('custard'),('apple'),('bread'),('set');
create table hakata_private.daily(user_id uuid not null, day date not null, used integer not null check(used between 0 and 10), primary key(user_id,day));
alter table hakata_private.products enable row level security;
alter table hakata_private.daily enable row level security;
create function public.hakata_stats() returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); d date:=(now() at time zone 'Asia/Tokyo')::date; n integer;
begin
if uid is null then raise exception 'Authentication required'; end if;
select used into n from hakata_private.daily where user_id=uid and day=d;
return jsonb_build_object('remaining',10-coalesce(n,0),'counts',(select jsonb_object_agg(id,votes) from hakata_private.products));
end; $$;
create function public.hakata_vote(product text) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); d date:=(now() at time zone 'Asia/Tokyo')::date; n integer;
begin
if uid is null then raise exception 'Authentication required'; end if;
if not exists(select 1 from hakata_private.products where id=product) then raise exception 'Invalid product'; end if;
insert into hakata_private.daily(user_id,day,used) values(uid,d,1)
on conflict(user_id,day) do update set used=hakata_private.daily.used+1 where hakata_private.daily.used<10 returning used into n;
if n is null then raise exception 'Daily limit reached'; end if;
update hakata_private.products set votes=votes+1 where id=product;
return public.hakata_stats();
end; $$;
revoke all on function public.hakata_stats() from public,anon;
revoke all on function public.hakata_vote(text) from public,anon;
grant execute on function public.hakata_stats() to authenticated;
grant execute on function public.hakata_vote(text) to authenticated;
commit;


-- analytics_v35.sql
begin;
create table if not exists hakata_private.admins(user_id uuid primary key references auth.users(id) on delete cascade);
create table if not exists hakata_private.events(user_id uuid not null, day date not null, kind text not null, target text not null, lang text not null, n integer not null default 1, primary key(user_id,day,kind,target,lang));
create table if not exists hakata_private.vote_days(day date not null, product text not null references hakata_private.products(id), n bigint not null default 0, primary key(day,product));
create table if not exists hakata_private.feedback(user_id uuid not null, day date not null, rating integer not null check(rating between 1 and 5), message text not null check(char_length(message)<=500), lang text not null, primary key(user_id,day));
alter table hakata_private.admins enable row level security;
alter table hakata_private.events enable row level security;
alter table hakata_private.vote_days enable row level security;
alter table hakata_private.feedback enable row level security;
revoke all on all tables in schema hakata_private from public,anon,authenticated;
create or replace function hakata_private.record_vote() returns trigger language plpgsql security definer set search_path='' as $$
begin
if new.votes>old.votes then
insert into hakata_private.vote_days(day,product,n) values((now() at time zone 'Asia/Tokyo')::date,new.id,new.votes-old.votes)
on conflict(day,product) do update set n=hakata_private.vote_days.n+excluded.n;
end if;
return new;
end; $$;
drop trigger if exists hakata_vote_history on hakata_private.products;
create trigger hakata_vote_history after update of votes on hakata_private.products for each row execute function hakata_private.record_vote();
create or replace function public.hakata_event(kind text,target text,lang text) returns void language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); d date:=(now() at time zone 'Asia/Tokyo')::date;
begin
if uid is null or kind is null or target is null or lang is null or lang not in ('ja','zh','en','ko') or not ((kind in ('pv','language','map') and target='') or (kind='product' and target in ('plain','choc','sweet','mentaiko','seasonal','almond','custard','apple','bread','set')) or (kind='offer' and target in ('set','promotion','new'))) then raise exception 'Invalid event'; end if;
insert into hakata_private.events values(uid,d,kind,target,lang,1)
on conflict on constraint events_pkey do update set n=least(100,hakata_private.events.n+1);
end; $$;
create or replace function public.hakata_feedback(rating integer,message text,lang text) returns void language plpgsql security definer set search_path='' as $$
begin
if auth.uid() is null or rating is null or rating not between 1 and 5 or message is null or char_length(message)>500 or lang is null or lang not in ('ja','zh','en','ko') then raise exception 'Invalid feedback'; end if;
insert into hakata_private.feedback values(auth.uid(),(now() at time zone 'Asia/Tokyo')::date,rating,message,lang);
end; $$;
create or replace function public.hakata_periods() returns jsonb language sql security definer set search_path='' as $$
select jsonb_object_agg(p.period,(select jsonb_object_agg(x.id,coalesce((select sum(v.n) from hakata_private.vote_days v where v.product=x.id and v.day>=p.start_day and v.day<=p.today),0)) from hakata_private.products x))
from (select 'day' period,d start_day,d today from (select (now() at time zone 'Asia/Tokyo')::date d) q union all select 'week',date_trunc('week',d::timestamp)::date,d from (select (now() at time zone 'Asia/Tokyo')::date d) q union all select 'month',date_trunc('month',d::timestamp)::date,d from (select (now() at time zone 'Asia/Tokyo')::date d) q) p
where auth.uid() is not null;
$$;
create or replace function public.hakata_admin_report(days integer) returns jsonb language plpgsql security definer set search_path='' as $$
declare d date:=(now() at time zone 'Asia/Tokyo')::date; s date;
begin
if auth.uid() is null or coalesce((auth.jwt()->>'is_anonymous')::boolean,true) or not exists(select 1 from hakata_private.admins a where a.user_id=auth.uid()) then raise exception 'Forbidden'; end if;
if days is null or days not in (1,7,30) then raise exception 'Invalid period'; end if;
s:=d-days+1;
return jsonb_build_object('pv',(select coalesce(sum(n),0) from hakata_private.events where day between s and d and kind='pv'),'uv',(select count(distinct user_id) from hakata_private.events where day between s and d and kind='pv'),'events',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from (select kind,target,lang,sum(n) n from hakata_private.events where day between s and d group by kind,target,lang) t),'trend',(select coalesce(jsonb_agg(to_jsonb(t) order by t.day),'[]'::jsonb) from (select day,sum(n) pv,count(distinct user_id) uv from hakata_private.events where day between s and d and kind='pv' group by day) t),'rating',(select avg(rating) from hakata_private.feedback where day between s and d),'reviews',(select count(*) from hakata_private.feedback where day between s and d),'feedback',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from (select day,rating,message,lang from hakata_private.feedback where day between s and d order by day desc limit 100) t),'votes',(select coalesce(jsonb_object_agg(product,n),'{}'::jsonb) from (select product,sum(n) n from hakata_private.vote_days where day between s and d group by product) t));
end; $$;
revoke all on function public.hakata_event(text,text,text),public.hakata_feedback(integer,text,text),public.hakata_periods(),public.hakata_admin_report(integer) from public,anon,authenticated;
grant execute on function public.hakata_event(text,text,text),public.hakata_feedback(integer,text,text),public.hakata_periods(),public.hakata_admin_report(integer) to authenticated;
commit;
-- Admin enrollment: create a non-anonymous user in Authentication > Users, then run separately:
-- insert into hakata_private.admins(user_id) values ('YOUR_USER_UUID'::uuid) on conflict do nothing;
-- Optional retention maintenance, run periodically:
-- delete from hakata_private.events where day < (now() at time zone 'Asia/Tokyo')::date-90;
-- delete from hakata_private.feedback where day < (now() at time zone 'Asia/Tokyo')::date-90;


-- analytics_v36.sql
begin;
create table if not exists hakata_private.analytics_settings(id boolean primary key default true check(id), retention_days integer not null default 90 check(retention_days in (30,90,180,365)));
insert into hakata_private.analytics_settings(id) values(true) on conflict do nothing;
alter table hakata_private.analytics_settings enable row level security;
revoke all on hakata_private.analytics_settings from public,anon,authenticated;
alter table hakata_private.feedback add column if not exists review_id uuid not null default gen_random_uuid();
create unique index if not exists hakata_feedback_review_id on hakata_private.feedback(review_id);
create or replace function hakata_private.require_admin() returns void language plpgsql security definer set search_path='' as $$
begin
if auth.uid() is null or coalesce((auth.jwt()->>'is_anonymous')::boolean,true) or not exists(select 1 from hakata_private.admins where user_id=auth.uid()) then raise exception 'Forbidden'; end if;
end; $$;
create or replace function public.hakata_admin_extra(days integer) returns jsonb language plpgsql security definer set search_path='' as $$
declare d date:=(now() at time zone 'Asia/Tokyo')::date; s date; p date;
begin
perform hakata_private.require_admin();
if days is null or days not in (1,7,30) then raise exception 'Invalid period'; end if;
s:=d-days+1; p:=s-days;
return jsonb_build_object(
'previous',(select case when count(*)=0 then null else jsonb_build_object('pv',sum(n),'uv',count(distinct user_id)) end from hakata_private.events where kind='pv' and day between p and s-1),
'ratings',(select coalesce(jsonb_object_agg(rating,n),'{}'::jsonb) from (select rating,count(*) n from hakata_private.feedback where day between s and d group by rating) q),
'feedback',(select coalesce(jsonb_agg(to_jsonb(q)),'[]'::jsonb) from (select review_id,day,rating,message,lang from hakata_private.feedback where day between s and d order by day desc,review_id limit 100) q),
'retention',(select retention_days from hakata_private.analytics_settings where id),
'old_events',(select count(*) from hakata_private.events where day < d-(select retention_days from hakata_private.analytics_settings where id)),
'old_feedback',(select count(*) from hakata_private.feedback where day < d-(select retention_days from hakata_private.analytics_settings where id)));
end; $$;
create or replace function public.hakata_admin_delete_test(review uuid, confirmation text) returns integer language plpgsql security definer set search_path='' as $$
declare n integer;
begin
perform hakata_private.require_admin();
if confirmation is distinct from 'DELETE TEST' then raise exception 'Confirmation required'; end if;
delete from hakata_private.feedback where review_id=review and message='TEST';
get diagnostics n=row_count; return n;
end; $$;
create or replace function public.hakata_admin_retention(days integer) returns void language plpgsql security definer set search_path='' as $$
begin
perform hakata_private.require_admin();
if days is null or days not in (30,90,180,365) then raise exception 'Invalid retention'; end if;
update hakata_private.analytics_settings set retention_days=days where id;
end; $$;
create or replace function public.hakata_admin_purge(confirmation text) returns jsonb language plpgsql security definer set search_path='' as $$
declare cutoff date; e integer; f integer;
begin
perform hakata_private.require_admin();
if confirmation is distinct from 'PURGE EXPIRED' then raise exception 'Confirmation required'; end if;
select (now() at time zone 'Asia/Tokyo')::date-retention_days into cutoff from hakata_private.analytics_settings where id for update;
delete from hakata_private.events where day<cutoff; get diagnostics e=row_count;
delete from hakata_private.feedback where day<cutoff; get diagnostics f=row_count;
return jsonb_build_object('events',e,'feedback',f);
end; $$;
revoke all on function hakata_private.require_admin(),public.hakata_admin_extra(integer),public.hakata_admin_delete_test(uuid,text),public.hakata_admin_retention(integer),public.hakata_admin_purge(text) from public,anon,authenticated;
grant execute on function public.hakata_admin_extra(integer),public.hakata_admin_delete_test(uuid,text),public.hakata_admin_retention(integer),public.hakata_admin_purge(text) to authenticated;
commit;

-- analytics_v37.sql
begin;
create table if not exists hakata_private.vote_throttle(user_id uuid primary key,last_vote timestamptz not null);
alter table hakata_private.vote_throttle enable row level security;
revoke all on hakata_private.vote_throttle from public,anon,authenticated;
create or replace function public.hakata_vote(product text) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); d date:=(now() at time zone 'Asia/Tokyo')::date; n integer; allowed uuid;
begin
if uid is null then raise exception 'Authentication required'; end if;
if not exists(select 1 from hakata_private.products where id=product) then raise exception 'Invalid product'; end if;
insert into hakata_private.vote_throttle values(uid,clock_timestamp()) on conflict(user_id) do update set last_vote=excluded.last_vote where hakata_private.vote_throttle.last_vote <= excluded.last_vote-interval '1 second' returning user_id into allowed;
if allowed is null then raise exception 'Please wait'; end if;
insert into hakata_private.daily(user_id,day,used) values(uid,d,1) on conflict(user_id,day) do update set used=hakata_private.daily.used+1 where hakata_private.daily.used<10 returning used into n;
if n is null then raise exception 'Daily limit reached'; end if;
update hakata_private.products set votes=votes+1 where id=product;
return public.hakata_stats();
end; $$;
revoke all on function public.hakata_vote(text) from public,anon;
grant execute on function public.hakata_vote(text) to authenticated;
commit;
