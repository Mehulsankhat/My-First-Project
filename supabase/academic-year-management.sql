begin;
create table if not exists public.academic_years (year text primary key check(year ~ '^[0-9]{4}-[0-9]{2}$'), active boolean not null default false);
create unique index if not exists academic_year_one_active on public.academic_years(active) where active;
insert into public.academic_years(year,active) values ('2026-27',true) on conflict do nothing;
insert into public.academic_years(year) select distinct academic_year from public.exam_marks where academic_year ~ '^[0-9]{4}-[0-9]{2}$' on conflict do nothing;
alter table public.academic_years enable row level security;
drop policy if exists academic_year_read on public.academic_years;
create policy academic_year_read on public.academic_years for select to authenticated using(public.current_school_role() in ('admin','principal','teacher'));
grant select on public.academic_years to authenticated;
create or replace function public.manage_academic_year(p_year text,p_activate boolean) returns void language plpgsql security definer set search_path=public as $$
begin
 if coalesce(public.current_school_role(),'') not in ('admin','principal') then raise exception 'Access denied'; end if;
 if p_year is null or p_year !~ '^[0-9]{4}-[0-9]{2}$' or right(p_year,2)::int <> (left(p_year,4)::int+1)%100 then raise exception 'Invalid academic year'; end if;
 lock table public.academic_years in exclusive mode;
 insert into public.academic_years(year) values(p_year) on conflict do nothing;
 if p_activate then update public.academic_years set active=false where active; update public.academic_years set active=true where year=p_year; end if;
end $$;
revoke all on function public.manage_academic_year(text,boolean) from public,anon;
grant execute on function public.manage_academic_year(text,boolean) to authenticated;
commit;
