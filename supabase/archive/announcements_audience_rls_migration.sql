-- ============ ANNOUNCEMENTS: enforce each announcement's audience in the database ============
-- Until now anyone signed in could read every announcement in their school, and only the app
-- hid the ones not meant for them. This makes the database apply the same audience rules:
--
--   admin     -> every announcement in the school
--   author    -> their own announcements (also needed for insert ... returning)
--   everyone  -> audience 'school'
--   teacher   -> audience 'teachers', and every 'class' announcement (matches what the app shows)
--   parent    -> audience 'parents', plus whatever their linked child can see
--   student   -> 'grade' if it's their grade, 'students' if they're listed, 'class' if they're
--                enrolled in one of the sending teacher's classes
--
-- A 'class' announcement stores the sending teacher's user id in audience_subject (text).
-- Idempotent: safe to re-run.

drop policy if exists "announcements select" on public.announcements;
create policy "announcements select" on public.announcements for select to authenticated
using (
  school_id = public.my_school_id()
  and (
    public.is_admin()
    or author_id = auth.uid()
    or audience_type = 'school'
    or exists (
      select 1 from public.users me
      where me.id = auth.uid()
        and (
          (me.role = 'teacher' and audience_type in ('teachers', 'class'))
          or (me.role = 'parent' and audience_type = 'parents')
          or exists (
            -- The student whose view this caller shares: themselves, or a parent's linked child.
            select 1 from public.users s
            where s.id = case me.role when 'student' then me.id when 'parent' then me.linked_student_id end
              and (
                (audience_type = 'grade' and audience_grade = s.grade)
                or (audience_type = 'students' and s.id = any(audience_student_ids))
                or (audience_type = 'class' and exists (
                  select 1 from public.classes c
                  where c.teacher_id::text = audience_subject
                    and public.is_enrolled_in_class(c.id, s.id)
                ))
              )
          )
        )
    )
  )
);

-- ROLLBACK (restores the previous school-wide read rule):
-- drop policy if exists "announcements select" on public.announcements;
-- create policy "announcements select" on public.announcements for select to authenticated
-- using (school_id = public.my_school_id());
