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