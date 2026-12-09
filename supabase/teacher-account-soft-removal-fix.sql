-- Soft removal migration based on exported live functions. Back up first.
BEGIN;
CREATE OR REPLACE FUNCTION public.is_current_staff_removed()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$ SELECT EXISTS (SELECT 1 FROM public.staff_account_removals WHERE auth_user_id=auth.uid()); $$;
REVOKE ALL ON FUNCTION public.is_current_staff_removed() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_current_staff_removed() TO authenticated;


CREATE OR REPLACE FUNCTION public.current_school_role()
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ select case when role='principal' then 'admin' else role end from public.profiles where id=auth.uid() and not public.is_current_staff_removed() limit 1 $function$;

CREATE OR REPLACE FUNCTION public.current_staff_role()
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select role
  from public.profiles
  where id = (select auth.uid()) and not public.is_current_staff_removed()
  limit 1;
$function$;

CREATE OR REPLACE FUNCTION public.can_access_school_standard(target_standard text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
 SELECT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND NOT public.is_current_staff_removed() AND
   (p.role IN ('admin','principal') OR (p.role='teacher' AND p.assigned_standard IS NOT NULL AND p.assigned_standard=target_standard)));
$function$;

CREATE OR REPLACE FUNCTION public.approve_staff_registration(request_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare req public.staff_registration_requests%rowtype; actor_role text;
begin
  select role into actor_role from public.profiles where id=auth.uid();
  if not public.can_manage_staff_requests() then raise exception 'Only an approved Admin or Principal can approve registrations'; end if;
  select * into req from public.staff_registration_requests where id=request_id for update;
  if not found then raise exception 'Registration request not found'; end if;
  if req.status <> 'pending' then raise exception 'This request has already been reviewed'; end if;
  insert into public.profiles(id,full_name,role) values(req.auth_user_id,req.full_name,req.requested_role)
  on conflict(id) do update set full_name=excluded.full_name, role=excluded.role;
  update public.staff_registration_requests set status='approved',reviewed_by=auth.uid(),reviewed_at=now() where id=request_id;
end; $function$;

CREATE OR REPLACE FUNCTION public.reject_staff_registration(request_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare actor_role text;
begin
  select role into actor_role from public.profiles where id=auth.uid();
  if not public.can_manage_staff_requests() then raise exception 'Only an approved Admin or Principal can reject registrations'; end if;
  update public.staff_registration_requests set status='rejected',reviewed_by=auth.uid(),reviewed_at=now()
  where id=request_id and status='pending';
  if not found then raise exception 'Pending registration request not found'; end if;
end; $function$;

CREATE OR REPLACE FUNCTION public.assign_teacher_standard(teacher_id uuid, new_standard text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
 IF NOT public.can_manage_staff_requests() THEN
   RAISE EXCEPTION 'Only Admin or Principal may assign teacher standards';
 END IF;
 IF new_standard IS NOT NULL AND new_standard NOT IN ('9','10','11','12') THEN RAISE EXCEPTION 'Invalid standard'; END IF;
 UPDATE public.profiles SET assigned_standard=new_standard WHERE id=teacher_id AND role='teacher';
 IF NOT FOUND THEN RAISE EXCEPTION 'Teacher profile not found'; END IF;
END $function$;

CREATE OR REPLACE FUNCTION public.record_school_portal_event(p_action text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare n text; r text; begin
 if auth.uid() is null or public.is_current_staff_removed() or p_action not in ('Portal login','Portal logout') then raise exception 'Invalid event'; end if;
 select full_name,role into n,r from public.profiles where id=auth.uid();
 if r is null or r not in ('admin','principal','teacher') then raise exception 'Access denied'; end if;
 insert into public.school_activity_logs(actor_id,actor_name,actor_role,module,action) values(auth.uid(),n,r,'portal',p_action);
end $function$;

CREATE OR REPLACE FUNCTION public.remove_teacher_account_access(target_teacher_id uuid DEFAULT NULL::uuid, target_request_id uuid DEFAULT NULL::uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE teacher_id uuid; actor_role text;
BEGIN
 SELECT role INTO actor_role FROM public.profiles WHERE id=auth.uid();
 IF auth.uid() IS NULL OR coalesce(actor_role,'') NOT IN ('admin','principal') OR EXISTS
   (SELECT 1 FROM public.staff_account_removals WHERE auth_user_id=auth.uid()) THEN
  RAISE EXCEPTION 'Only active Admin or Principal can remove teacher accounts'; END IF;
 IF (target_teacher_id IS NULL) = (target_request_id IS NULL) THEN
  RAISE EXCEPTION 'Provide exactly one teacher ID or request ID'; END IF;
 IF target_request_id IS NOT NULL THEN
  SELECT auth_user_id INTO teacher_id FROM public.staff_registration_requests
   WHERE id=target_request_id AND requested_role='teacher' FOR UPDATE;
 ELSE
  SELECT target_teacher_id INTO teacher_id WHERE EXISTS
   (SELECT 1 FROM public.profiles WHERE id=target_teacher_id AND role='teacher')
   OR EXISTS (SELECT 1 FROM public.staff_registration_requests WHERE auth_user_id=target_teacher_id AND requested_role='teacher');
 END IF;
 IF teacher_id IS NULL THEN RAISE EXCEPTION 'Teacher account not found'; END IF;
 IF teacher_id=auth.uid() THEN RAISE EXCEPTION 'Cannot remove your own account'; END IF;
 IF EXISTS (SELECT 1 FROM public.profiles WHERE id=teacher_id AND role IN ('admin','principal')) THEN
  RAISE EXCEPTION 'Admin and Principal accounts cannot be removed here'; END IF;
 INSERT INTO public.staff_account_removals(auth_user_id,removed_by)
 VALUES(teacher_id,auth.uid()) ON CONFLICT(auth_user_id)
 DO UPDATE SET removed_by=excluded.removed_by,removed_at=now();
 -- Keep the profile and its historical foreign key references.
 UPDATE public.staff_registration_requests SET status='rejected',reviewed_by=auth.uid(),reviewed_at=now()
 WHERE auth_user_id=teacher_id AND requested_role='teacher';
END $function$;

CREATE OR REPLACE FUNCTION public.school_notification_recipients()
 RETURNS TABLE(id uuid, full_name text, role text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$ begin
 if coalesce(public.current_school_role(),'') not in ('admin','principal') then raise exception 'Access denied'; end if;
 return query select p.id,p.full_name,p.role from public.profiles p where not exists (select 1 from public.staff_account_removals d where d.auth_user_id=p.id) and p.role in ('admin','principal','teacher') order by p.full_name;
end $function$;

CREATE OR REPLACE FUNCTION public.send_school_notification(p_title text, p_message text, p_role text, p_recipient uuid DEFAULT NULL::uuid)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare n bigint; begin
 if coalesce(public.current_school_role(),'') not in ('admin','principal') then raise exception 'Access denied'; end if;
 if p_role is null or p_role not in ('all','admin','principal','teacher') or coalesce(length(trim(p_title)),0) not between 1 and 120 or coalesce(length(trim(p_message)),0) not between 1 and 1000 then raise exception 'Invalid notification'; end if;
 insert into public.school_notifications(recipient_id,title,message) select id,trim(p_title),trim(p_message) from public.profiles p where not exists (select 1 from public.staff_account_removals d where d.auth_user_id=p.id) and role in ('admin','principal','teacher') and (p_role='all' or role=p_role) and (p_recipient is null or id=p_recipient);
 get diagnostics n=row_count; return n;
end $function$;

CREATE OR REPLACE FUNCTION public.capture_school_notification()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  select p.id,heading,body from public.profiles p where not exists (select 1 from public.staff_account_removals d where d.auth_user_id=p.id) and p.role in ('admin','principal','teacher') and (audience='all' or (audience='individual' and p.id=target) or (audience in ('management','class') and p.role in ('admin','principal')) or (audience='class' and p.role='teacher' and (p.assigned_standard=std or p.id=target))) and (audience='individual' or p.id is distinct from auth.uid())
  and not (TG_TABLE_NAME in ('attendance','exam_marks','exam_results') and exists(select 1 from public.school_notifications n where n.recipient_id=p.id and n.title=heading and n.created_at=transaction_timestamp()));
 end if;
 if TG_OP='DELETE' then return old; end if; return new;
end $function$;

-- Restrictive guard for existing RLS-enabled public tables and Storage objects.
-- Anonymous public access remains unchanged; authenticated removed users are denied.
DO $$
DECLARE t record;
BEGIN
 FOR t IN SELECT n.nspname AS sch,c.relname AS tbl FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
 WHERE c.relkind IN ('r','p') AND c.relrowsecurity AND (n.nspname='public' OR (n.nspname='storage' AND c.relname='objects'))
 LOOP
  EXECUTE format('DROP POLICY IF EXISTS removed_staff_access_guard ON %I.%I',t.sch,t.tbl);
  EXECUTE format('CREATE POLICY removed_staff_access_guard ON %I.%I AS RESTRICTIVE FOR ALL TO authenticated USING (NOT public.is_current_staff_removed()) WITH CHECK (NOT public.is_current_staff_removed())',t.sch,t.tbl);
 END LOOP;
END $$;
COMMIT;
