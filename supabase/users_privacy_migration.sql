-- ============ USERS: who can see whom, and what people can change on their own row ============
-- Closes two holes.
--
-- 1) Reading. Anyone signed in could read every person in their school: names, emails, parent
--    details and links. Now each person can read:
--      admin           -> everyone in the school
--      everyone        -> themselves, and the school's staff (teachers and admins)
--      teacher         -> the students in their classes
--      student         -> their classmates (their names appear in class chats)
--      parent          -> their child, and their child's classmates (class chat names)
--      anyone          -> people they've exchanged direct messages with
--      platform owner  -> everyone (unchanged)
--
-- 2) Writing. Anyone could change any column of their own row except role, school and email
--    (those are reset by trg_prevent_identity_change). Setting linked_student_id to another
--    student's id unlocked that student's grades, attendance, submissions and private messages,
--    because many policies trust that column; changing section_id or grade moved people into
--    other classes or grades. The app only ever edits a teacher's own office hours, so that's all
--    a signed-in user may now change. Admin tools run as elevated functions or Edge Functions and
--    are not affected.
--
-- Idempotent: safe to re-run.

-- Runs as the table owner so it can check rows the caller can't see. A rule on users that
-- queried users directly would trigger itself.
create or replace function public.can_see_user(p_target uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select exists (
    select 1
    from public.users me
    where me.id = auth.uid()
      and (
        -- a teacher sees the students in their classes
        (me.role = 'teacher' and exists (
          select 1 from public.classes c
          where c.teacher_id = me.id
            and public.is_enrolled_in_class(c.id, p_target)
        ))
        -- a parent sees their linked child
        or (me.role = 'parent' and me.linked_student_id = p_target)
        -- a student sees their classmates; a parent sees their child's classmates
        or (me.role in ('student', 'parent') and exists (
          select 1 from public.classes c
          where c.school_id = me.school_id
            and public.is_enrolled_in_class(c.id, case me.role when 'student' then me.id else me.linked_student_id end)
            and public.is_enrolled_in_class(c.id, p_target)
        ))
        -- anyone sees the people they've exchanged direct messages with
        or exists (
          select 1 from public.messages m
          where m.channel_id is null
            and ((m.sender_id = me.id and m.recipient_id = p_target)
              or (m.sender_id = p_target and m.recipient_id = me.id))
        )
      )
  );
$$;

drop policy if exists "users select own school" on public.users;
create policy "users select own school" on public.users for select to authenticated
using (
  public.is_owner()
  or (
    school_id = public.my_school_id()
    and (
      id = auth.uid()
      or role in ('teacher', 'admin')
      or public.is_admin()
      or public.can_see_user(id)
    )
  )
);

-- Signed-in users may only change their own office hours (the "users update own" policy still
-- limits them to their own row). Note: re-running a blanket "grant all ... to authenticated"
-- would undo this.
revoke update on public.users from authenticated, anon;
grant update (office_hours_start, office_hours_end) on public.users to authenticated;

-- ROLLBACK (restores the previous rules):
-- drop policy if exists "users select own school" on public.users;
-- create policy "users select own school" on public.users for select to authenticated
-- using ((school_id = public.my_school_id()) or public.is_owner());
-- grant update on public.users to authenticated, anon;
-- drop function if exists public.can_see_user(uuid);
