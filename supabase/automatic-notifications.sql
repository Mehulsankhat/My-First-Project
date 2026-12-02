begin;
create table if not exists public.school_notifications (
 id bigint generated always as identity primary key,
 recipient_id uuid not null references auth.users(id) on delete cascade,
 title text not null, message text not null, created_at timestamptz not null default now(), read_at timestamptz
);
create index if not exists school_notifications_recipient_idx on public.school_notifications(recipient_id,id desc);
alter table public.school_notifications enable row level security;
revoke all on public.school_notifications from public,anon,authenticated;
grant select on public.school_notifications to authenticated;
drop policy if exists notification_own on public.school_notifications;
create policy notification_own on public.school_notifications for select to authenticated using(recipient_id=auth.uid() and public.current_school_role() in ('admin','principal','teacher'));
create or replace function public.read_school_notifications(p_id bigint default null) returns void language plpgsql security definer set search_path='' as $$
begin
 if coalesce(public.current_school_role(),'') not in ('admin','principal','teacher') then raise exception 'Access denied'; end if;
 update public.school_notifications set read_at=now() where recipient_id=auth.uid() and read_at is null and (p_id is null or id=p_id);
end $$;
revoke all on function public.read_school_notifications(bigint) from public,anon;
grant execute on function public.read_school_notifications(bigint) to authenticated;
create or replace function public.send_school_notification(p_title text,p_message text,p_role text,p_recipient uuid default null) returns bigint language plpgsql security definer set search_path='' as $$
declare n bigint; begin
 if coalesce(public.current_school_role(),'') not in ('admin','principal') then raise exception 'Access denied'; end if;
 if p_role is null or p_role not in ('all','admin','principal','teacher') or coalesce(length(trim(p_title)),0) not between 1 and 120 or coalesce(length(trim(p_message)),0) not between 1 and 1000 then raise exception 'Invalid notification'; end if;
 insert into public.school_notifications(recipient_id,title,message) select id,trim(p_title),trim(p_message) from public.profiles where role in ('admin','principal','teacher') and (p_role='all' or role=p_role) and (p_recipient is null or id=p_recipient);
 get diagnostics n=row_count; return n;
end $$;
revoke all on function public.send_school_notification(text,text,text,uuid) from public,anon;
grant execute on function public.send_school_notification(text,text,text,uuid) to authenticated;
create or replace function public.school_notification_recipients() returns table(id uuid,full_name text,role text) language plpgsql security definer set search_path='' as $$ begin
 if coalesce(public.current_school_role(),'') not in ('admin','principal') then raise exception 'Access denied'; end if;
 return query select p.id,p.full_name,p.role from public.profiles p where p.role in ('admin','principal','teacher') order by p.full_name;
end $$;
revoke all on function public.school_notification_recipients() from public,anon;
grant execute on function public.school_notification_recipients() to authenticated;
create or replace function public.capture_school_notification() returns trigger language plpgsql security definer set search_path='' as $$
declare r jsonb; prior jsonb; heading text; body text; audience text:='management'; target uuid; std text; verb text;
begin
 if TG_OP='DELETE' then r:=to_jsonb(old); else r:=to_jsonb(new); end if;
 if TG_OP='UPDATE' then prior:=to_jsonb(old); if prior=r then return new; end if; end if;
 verb:=case TG_OP when 'INSERT' then 'added' when 'UPDATE' then 'updated' else 'removed' end;
 case TG_TABLE_NAME
 when 'staff_registration_requests' then
  if TG_OP='INSERT' then heading:='New staff registration'; body:='A staff registration is waiting for review.';
  elsif TG_OP='UPDATE' and lower(r->>'status') in ('approved','rejected') and prior->>'status' is distinct from r->>'status' then heading:='Staff account '||lower(r->>'status'); body:='Your staff registration has been reviewed.'; audience:='individual'; target:=(r->>'auth_user_id')::uuid;
  end if;
 when 'teacher_leaves' then
  if TG_OP='INSERT' then heading:='New leave application'; body:='A teacher submitted a leave application.';
  elsif TG_OP='UPDATE' and lower(r->>'status') in ('approved','rejected') and prior->>'status' is distinct from r->>'status' then heading:='Leave '||lower(r->>'status'); body:='Your leave application has been reviewed.'; audience:='individual'; target:=(r->>'teacher_id')::uuid; end if;
 when 'school_holidays' then heading:='School holiday '||verb; body:='Check the school holiday calendar.'; audience:='all';
 when 'school_timetable' then heading:='Timetable '||verb; body:='Check the school timetable.'; audience:='class'; std:=r->>'standard'; target:=(r->>'teacher_id')::uuid;
 when 'notices' then heading:='School notice '||verb; body:='Check school notices.'; audience:='all';
 when 'homework' then heading:='Homework '||verb; body:='Check class homework.'; audience:='class'; std:=substring(trim(r->>'class_name') from '^(?:Standard |Std )?(9|10|11|12)$'); target:=(r->>'created_by')::uuid;
 when 'attendance' then heading:='Attendance '||verb; body:='Attendance records changed. Check your authorized class.'; audience:='class'; select s.standard into std from public.students s where s.id::text=r->>'student_id';
 when 'exam_marks' then heading:='Result marks '||verb; body:='Marks records changed. Check your authorized class.'; audience:='class'; select s.standard into std from public.students s where s.id::text=r->>'student_id';
 when 'exam_results' then heading:='Result '||verb; body:='Result records changed. Check your authorized class.'; audience:='class'; select s.standard into std from public.students s where s.id::text=r->>'student_id';
 else null; end case;
 if heading is not null then
  insert into public.school_notifications(recipient_id,title,message)
  select p.id,heading,body from public.profiles p where p.role in ('admin','principal','teacher') and (audience='all' or (audience='individual' and p.id=target) or (audience in ('management','class') and p.role in ('admin','principal')) or (audience='class' and p.role='teacher' and (p.assigned_standard=std or p.id=target))) and (audience='individual' or p.id is distinct from auth.uid())
  and not (TG_TABLE_NAME in ('attendance','exam_marks','exam_results') and exists(select 1 from public.school_notifications n where n.recipient_id=p.id and n.title=heading and n.created_at=transaction_timestamp()));
 end if;
 if TG_OP='DELETE' then return old; end if; return new;
end $$;
revoke all on function public.capture_school_notification() from public,anon,authenticated;
do $$ declare t text; begin foreach t in array array['staff_registration_requests','teacher_leaves','school_holidays','school_timetable','notices','homework','attendance','exam_marks','exam_results'] loop
 if to_regclass('public.'||t) is not null then execute format('drop trigger if exists school_notification_capture on public.%I',t); execute format('create trigger school_notification_capture after insert or update or delete on public.%I for each row execute function public.capture_school_notification()',t); end if;
end loop; end $$;
commit;
