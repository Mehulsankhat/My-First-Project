-- Apply teacher-account-soft-removal-fix.sql first.
BEGIN;
CREATE OR REPLACE FUNCTION public.record_staff_password_reset() RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE n text; r text;
BEGIN
 IF auth.uid() IS NULL OR public.is_current_staff_removed() THEN RAISE EXCEPTION 'Access denied'; END IF;
 SELECT full_name,role INTO n,r FROM public.profiles WHERE id=auth.uid();
 IF r IS NULL OR r NOT IN ('admin','principal','teacher') THEN RAISE EXCEPTION 'Access denied'; END IF;
 INSERT INTO public.school_activity_logs(actor_id,actor_name,actor_role,module,action) VALUES(auth.uid(),n,r,'portal','Password reset (client reported)');
END $$;
REVOKE ALL ON FUNCTION public.record_staff_password_reset() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.record_staff_password_reset() TO authenticated;
COMMIT;
