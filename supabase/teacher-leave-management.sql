begin;
create table if not exists public.teacher_leaves (
 id uuid primary key default gen_random_uuid(), teacher_id uuid not null default auth.uid(), teacher_name text not null default '',
 leave_type text not null check (leave_type in ('Casual','Sick','Half Day','Other')),
 from_date date not null, to_date date not null, reason text not null check(length(trim(reason)) between 1 and 2000),
 document_path text, status text not null default 'Pending' check(status in ('Pending','Approved','Rejected')),
 created_at timestamptz not null default now(), reviewed_by uuid, reviewed_at timestamptz,
 check(to_date >= from_date and to_date-from_date <= 366 and (leave_type <> 'Half Day' or from_date=to_date))
);
alter table public.teacher_leaves enable row level security;
revoke all on public.teacher_leaves from anon, authenticated;
grant select on public.teacher_leaves to authenticated;
grant insert (leave_type,from_date,to_date,reason,document_path) on public.teacher_leaves to authenticated;
create or replace function public.prepare_teacher_leave() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if coalesce(public.current_school_role(),'') <> 'teacher' then raise exception 'Teacher access required'; end if;
 new.teacher_id := auth.uid(); select full_name into new.teacher_name from public.profiles where id=auth.uid();
 if new.document_path is not null and split_part(new.document_path,'/',1) <> auth.uid()::text then raise exception 'Invalid document path'; end if;
 perform pg_advisory_xact_lock(hashtext(auth.uid()::text));
 if exists(select 1 from public.teacher_leaves where teacher_id=auth.uid() and status <> 'Rejected' and from_date<=new.to_date and to_date>=new.from_date) then raise exception 'Overlapping leave application'; end if;
 return new;
end $$;
drop trigger if exists prepare_teacher_leave on public.teacher_leaves;
create trigger prepare_teacher_leave before insert on public.teacher_leaves for each row execute function public.prepare_teacher_leave();
drop policy if exists leave_read on public.teacher_leaves;
create policy leave_read on public.teacher_leaves for select to authenticated using(public.current_school_role() in ('admin','principal') or (public.current_school_role()='teacher' and teacher_id=auth.uid()));
drop policy if exists leave_insert on public.teacher_leaves;
create policy leave_insert on public.teacher_leaves for insert to authenticated with check(public.current_school_role()='teacher' and teacher_id=auth.uid() and status='Pending');
create or replace function public.review_teacher_leave(p_id uuid,p_status text) returns void language plpgsql security definer set search_path=public as $$
begin
 if coalesce(public.current_school_role(),'') not in ('admin','principal') then raise exception 'Access denied'; end if;
 if p_status not in ('Approved','Rejected') or p_status is null then raise exception 'Invalid status'; end if;
 update public.teacher_leaves set status=p_status,reviewed_by=auth.uid(),reviewed_at=now() where id=p_id and status='Pending';
 if not found then raise exception 'Application already reviewed or missing'; end if;
end $$;
revoke all on function public.review_teacher_leave(uuid,text) from public,anon;
grant execute on function public.review_teacher_leave(uuid,text) to authenticated;
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types) values('teacher-leave-documents','teacher-leave-documents',false,5242880,array['application/pdf','image/jpeg','image/png']) on conflict(id) do nothing;
drop policy if exists leave_doc_insert on storage.objects;
create policy leave_doc_insert on storage.objects for insert to authenticated with check(bucket_id='teacher-leave-documents' and public.current_school_role()='teacher' and (storage.foldername(name))[1]=auth.uid()::text);
drop policy if exists leave_doc_read on storage.objects;
create policy leave_doc_read on storage.objects for select to authenticated using(bucket_id='teacher-leave-documents' and (public.current_school_role() in ('admin','principal') or (public.current_school_role()='teacher' and (storage.foldername(name))[1]=auth.uid()::text)));
commit;
