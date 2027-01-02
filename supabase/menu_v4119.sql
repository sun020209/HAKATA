begin;
insert into hakata_private.products(id,votes) values ('tea',0),('bread_plain',0),('bread_choc',0) on conflict(id) do nothing;
create or replace function public.hakata_event(kind text,target text,lang text) returns void language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); d date:=(now() at time zone 'Asia/Tokyo')::date;
begin
if uid is null or kind is null or target is null or lang is null or lang not in ('ja','zh','en','ko') or not ((kind in ('pv','language','map') and target='') or (kind='product' and target in ('plain','choc','sweet','mentaiko','seasonal','almond','custard','apple','bread','set','tea','bread_plain','bread_choc')) or (kind='offer' and target in ('set','promotion','new'))) then raise exception 'Invalid event'; end if;
insert into hakata_private.events values(uid,d,kind,target,lang,1)
on conflict on constraint events_pkey do update set n=least(100,hakata_private.events.n+1);
end; $$;

revoke all on function public.hakata_event(text,text,text) from public,anon;
grant execute on function public.hakata_event(text,text,text) to authenticated;
commit;
