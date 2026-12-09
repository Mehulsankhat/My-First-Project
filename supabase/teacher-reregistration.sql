-- Run after soft-removal and password-recovery migrations.
BEGIN;
CREATE OR REPLACE FUNCTION public.request_teacher_reregistration(p_name text,p_phone text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE uid uuid:=auth.uid(); mail text;
BEGIN
 IF uid IS NULL THEN RAISE EXCEPTION 'Sign in with your existing account first'; END IF;
 PERFORM 1 FROM public.staff_registration_requests WHERE auth_user_id=uid FOR UPDATE;
 PERFORM 1 FROM public.staff_account_removals WHERE auth_user_id=uid FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'This account is not removed; use normal login or contact management'; END IF;
 IF EXISTS(SELECT 1 FROM public.profiles WHERE id=uid AND role IN ('admin','principal')) THEN RAISE EXCEPTION 'Not a teacher account'; END IF;
 SELECT email INTO mail FROM auth.users WHERE id=uid AND email_confirmed_at IS NOT NULL;
 IF mail IS NULL THEN RAISE EXCEPTION 'Verify your email first'; END IF;
 IF coalesce(length(trim(p_name)),0) NOT BETWEEN 1 AND 150 OR length(coalesce(p_phone,''))>20 THEN RAISE EXCEPTION 'Invalid details'; END IF;
 INSERT INTO public.staff_registration_requests(auth_user_id,full_name,email,phone,requested_role,status)
 VALUES(uid,trim(p_name),mail,nullif(trim(p_phone),''),'teacher','pending')
 ON CONFLICT(auth_user_id) DO UPDATE SET full_name=excluded.full_name,email=excluded.email,phone=excluded.phone,requested_role='teacher',status='pending',reviewed_by=NULL,reviewed_at=NULL,created_at=now()
 WHERE public.staff_registration_requests.status<>'pending';
 IF NOT FOUND THEN RAISE EXCEPTION 'Your request is already pending'; END IF;
 INSERT INTO public.school_notifications(recipient_id,title,message)
 SELECT p.id,'Teacher re-registration','A removed teacher has requested fresh approval.' FROM public.profiles p WHERE p.role IN ('admin','principal') AND NOT EXISTS(SELECT 1 FROM public.staff_account_removals d WHERE d.auth_user_id=p.id);
END $$;
REVOKE ALL ON FUNCTION public.request_teacher_reregistration(text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.request_teacher_reregistration(text,text) TO authenticated;
CREATE OR REPLACE FUNCTION public.approve_staff_registration(request_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE req public.staff_registration_requests%rowtype;
BEGIN
 IF NOT public.can_manage_staff_requests() THEN RAISE EXCEPTION 'Only active Admin or Principal can approve'; END IF;
 SELECT * INTO req FROM public.staff_registration_requests WHERE id=request_id FOR UPDATE;
 IF NOT FOUND OR req.status<>'pending' OR req.requested_role<>'teacher' THEN RAISE EXCEPTION 'Pending teacher request not found'; END IF;
 IF NOT EXISTS(SELECT 1 FROM auth.users WHERE id=req.auth_user_id AND email_confirmed_at IS NOT NULL) THEN RAISE EXCEPTION 'Teacher must verify email first'; END IF;
 IF EXISTS(SELECT 1 FROM public.profiles WHERE id=req.auth_user_id AND role IN ('admin','principal')) THEN RAISE EXCEPTION 'Invalid teacher account'; END IF;
 INSERT INTO public.profiles(id,full_name,role,assigned_standard) VALUES(req.auth_user_id,req.full_name,'teacher',NULL)
 ON CONFLICT(id) DO UPDATE SET full_name=excluded.full_name,role='teacher',assigned_standard=NULL;
 DELETE FROM public.staff_account_removals WHERE auth_user_id=req.auth_user_id;
 UPDATE public.staff_registration_requests SET status='approved',reviewed_by=auth.uid(),reviewed_at=now() WHERE id=request_id;
END $$;
REVOKE ALL ON FUNCTION public.approve_staff_registration(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.approve_staff_registration(uuid) TO authenticated;
COMMIT;
