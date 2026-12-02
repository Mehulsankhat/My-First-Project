begin;
create table if not exists public.school_activity_logs (
 id bigint generated always as identity primary key, created_at timestamptz not null default now(),
 actor_id uuid, actor_name text, actor_role text, module text not null, action text not null, record_id text
);
alter table public.school_activity_logs enable row level security;
revoke all on public.school_activity_logs from public, anon, authenticated;
grant select on public.school_activity_logs to authenticated;
drop policy if exists school_activity_read on public.school_activity_logs;
create policy school_activity_read on public.school_activity_logs for select to authenticated using (public.current_school_role() in ('admin','principal'));
create index if not exists school_activity_date_idx on public.school_activity_logs(created_at desc,id desc);
create or replace function public.capture_school_activity() returns trigger language plpgsql security definer set search_path = '' as $$
declare r jsonb; n text; role_name text; event_name text;
begin
 if TG_OP='DELETE' then r:=to_jsonb(old); else r:=to_jsonb(new); end if;
 if TG_OP='UPDATE' then if to_jsonb(old)=r then return new; end if; end if;
 select full_name,role into n,role_name from public.profiles where id=auth.uid();
 event_name:=case TG_OP when 'INSERT' then 'Added' when 'UPDATE' then 'Updated' else 'Deleted' end;
 if TG_TABLE_NAME in ('teacher_leaves','staff_registration_requests') and TG_OP='UPDATE' then
 if r->>'status' in ('approved','rejected') and (to_jsonb(old)->>'status') is distinct from (r->>'status') then event_name:=initcap(r->>'status'); end if; end if;
 insert into public.school_activity_logs(actor_id,actor_name,actor_role,module,action,record_id) values(auth.uid(),n,role_name,TG_TABLE_NAME,event_name,coalesce(r->>'id',r->>'year',r->>'student_id',r->>'auth_user_id'));
 if TG_OP='DELETE' then return old; end if; return new;
end $$;
revoke all on function public.capture_school_activity() from public,anon,authenticated;
do $$ declare t text; begin foreach t in array array['students','attendance','exam_marks','exam_results','profiles','staff_registration_requests','staff_account_removals','teacher_leaves','school_holidays','school_timetable','student_year_history','academic_years','notices','homework','gallery_items'] loop
 if to_regclass('public.'||t) is not null then execute format('drop trigger if exists school_activity_capture on public.%I',t); execute format('create trigger school_activity_capture after insert or update or delete on public.%I for each row execute function public.capture_school_activity()',t); end if;
end loop; end $$;
-- Portal events are client-reported, not authoritative authentication audit records.
create or replace function public.record_school_portal_event(p_action text) returns void language plpgsql security definer set search_path='' as $$
declare n text; r text; begin
 if auth.uid() is null or p_action not in ('Portal login','Portal logout') then raise exception 'Invalid event'; end if;
 select full_name,role into n,r from public.profiles where id=auth.uid();
 if r is null or r not in ('admin','principal','teacher') then raise exception 'Access denied'; end if;
 insert into public.school_activity_logs(actor_id,actor_name,actor_role,module,action) values(auth.uid(),n,r,'portal',p_action);
end $$;
revoke all on function public.record_school_portal_event(text) from public,anon;
grant execute on function public.record_school_portal_event(text) to authenticated;
commit;
