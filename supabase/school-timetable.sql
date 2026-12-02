begin;
create table if not exists public.school_timetable (
 id uuid primary key default gen_random_uuid(),
 academic_year text not null references public.academic_years(year),
 standard text not null check (standard in ('9','10','11','12')),
 weekday integer not null check (weekday between 1 and 6),
 period integer not null check (period between 1 and 20),
 starts time not null, ends time not null check (ends > starts),
 subject text not null check (length(trim(subject)) between 1 and 100),
 teacher_id uuid references public.profiles(id), teacher_name text not null default '',
 unique(academic_year,standard,weekday,period)
);
alter table public.school_timetable enable row level security;
drop policy if exists timetable_read on public.school_timetable;
create policy timetable_read on public.school_timetable for select to authenticated using(public.current_school_role() in ('admin','principal','teacher'));
drop policy if exists timetable_write on public.school_timetable;
create policy timetable_write on public.school_timetable for all to authenticated using(public.current_school_role() in ('admin','principal')) with check(public.current_school_role() in ('admin','principal'));
revoke all on public.school_timetable from anon;
grant select,insert,update,delete on public.school_timetable to authenticated;
create or replace function public.check_timetable_overlap() returns trigger language plpgsql set search_path=public as $$
begin
 perform pg_advisory_xact_lock(729104);
 if exists(select 1 from public.school_timetable t where t.id<>new.id and t.academic_year=new.academic_year and t.weekday=new.weekday and t.starts<new.ends and t.ends>new.starts and (t.standard=new.standard or (new.teacher_id is not null and t.teacher_id=new.teacher_id))) then raise exception 'Class or teacher already has a period at this time'; end if;
 return new;
end $$;
drop trigger if exists timetable_overlap on public.school_timetable;
create trigger timetable_overlap before insert or update on public.school_timetable for each row execute function public.check_timetable_overlap();
commit;
