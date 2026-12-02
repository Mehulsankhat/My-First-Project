begin;
create table if not exists public.student_year_history (
 student_id bigint not null references public.students(id) on delete restrict,
 academic_year text not null references public.academic_years(year),
 standard text not null, stream text, division text, roll_no integer, status text not null,
 primary key(student_id,academic_year)
);
alter table public.student_year_history enable row level security;
drop policy if exists history_admin_read on public.student_year_history;
create policy history_admin_read on public.student_year_history for select to authenticated using(public.current_school_role() in ('admin','principal'));
grant select on public.student_year_history to authenticated;
create or replace function public.promote_school_students(p_from text,p_to text,p_students jsonb) returns integer language plpgsql security definer set search_path='' as $$
declare r record; s public.students%rowtype; n integer:=0; expected text;
begin
 if coalesce(public.current_school_role(),'') not in ('admin','principal') then raise exception 'Access denied'; end if;
 lock table public.academic_years in exclusive mode;
 if not exists(select 1 from public.academic_years where year=p_from and active) or not exists(select 1 from public.academic_years where year=p_to and not active) then raise exception 'Source must be active and destination must exist and be inactive'; end if;
 if left(p_to,4)::int<>left(p_from,4)::int+1 then raise exception 'Choose the next academic year'; end if;
 if jsonb_typeof(p_students)<>'array' or jsonb_array_length(p_students)=0 then raise exception 'Select students'; end if;
 for r in select * from jsonb_to_recordset(p_students) as x(id bigint, action text, stream text) order by id loop
  select * into strict s from public.students where id=r.id for update;
  if s.status<>'active' or s.standard not in ('9','10','11','12') then raise exception 'Student is not eligible'; end if;
  if exists(select 1 from public.student_year_history where student_id=s.id and academic_year=p_to) then raise exception 'Student already processed for destination year'; end if;
  if r.action not in ('promote','repeat','complete') or r.action is null or (r.action='complete' and s.standard<>'12') or (r.action='promote' and s.standard='12') then raise exception 'Invalid promotion action'; end if;
  if r.action='promote' and s.standard='10' and nullif(trim(r.stream),'') is null then raise exception 'Confirm stream for Std 11'; end if;
  insert into public.student_year_history values(s.id,p_from,s.standard,s.stream,s.division,s.roll_no,s.status) on conflict do nothing;
  expected:=case when r.action='promote' then (s.standard::int+1)::text else s.standard end;
  update public.students set standard=expected, stream=case when r.action='promote' and s.standard='10' then trim(r.stream) else s.stream end,status=case when r.action='complete' then 'inactive' else s.status end where id=s.id;
  insert into public.student_year_history select id,p_to,standard,stream,division,roll_no,status from public.students where id=s.id;
  n:=n+1;
 end loop;
 return n;
end $$;
revoke all on function public.promote_school_students(text,text,jsonb) from public,anon;
grant execute on function public.promote_school_students(text,text,jsonb) to authenticated;
commit;
