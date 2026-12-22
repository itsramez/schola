-- Lets parents reach their child's teachers.
--
-- A parent can message the teachers of their child's classes, and those teachers can see
-- and message the parents of their students. Parents can also read the per-student grade
-- weights behind their child's overall grade, so they see the same grade the child does.

-- users: a teacher also sees the parents of the students in their classes.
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
        -- a teacher sees the parents of the students in their classes
        or (me.role = 'teacher' and exists (
          select 1
          from public.users par
          join public.classes c on c.teacher_id = me.id
          where par.id = p_target
            and par.role = 'parent'
            and par.linked_student_id is not null
            and public.is_enrolled_in_class(c.id, par.linked_student_id)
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

-- messages: parents <-> the teachers of their child's classes.
create or replace function public.can_message_user(p_target uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select exists (
    select 1
    from public.users me
    join public.users t on t.id = p_target and t.school_id = me.school_id and t.id <> me.id
    where me.id = auth.uid()
      and (
        me.role = 'admin'
        or (me.role = 'student' and t.role = 'teacher')
        or (me.role = 'teacher' and t.role = 'admin')
        or (me.role = 'teacher' and t.role = 'student' and exists (
          select 1 from public.classes c
          where c.teacher_id = me.id and public.is_enrolled_in_class(c.id, t.id)
        ))
        or (me.role = 'parent' and t.role = 'teacher' and me.linked_student_id is not null and exists (
          select 1 from public.classes c
          where c.teacher_id = t.id and public.is_enrolled_in_class(c.id, me.linked_student_id)
        ))
        or (me.role = 'teacher' and t.role = 'parent' and t.linked_student_id is not null and exists (
          select 1 from public.classes c
          where c.teacher_id = me.id and public.is_enrolled_in_class(c.id, t.linked_student_id)
        ))
        -- anyone can reply to someone who has written to them
        or exists (
          select 1 from public.messages m
          where m.channel_id is null and m.sender_id = t.id and m.recipient_id = me.id
        )
      )
  );
$$;

-- Grade weights: a parent can read the overrides set for their child.
drop policy "quiz weight overrides select" on public.quiz_weight_overrides;
create policy "quiz weight overrides select" on public.quiz_weight_overrides
  for select to authenticated
  using (
    student_id = auth.uid()
    or exists (select 1 from public.quizzes q where q.id = quiz_weight_overrides.quiz_id and q.teacher_id = auth.uid())
    or public.is_admin()
    or exists (select 1 from public.users p where p.id = auth.uid() and p.linked_student_id = quiz_weight_overrides.student_id)
  );

drop policy "exam weight overrides select" on public.exam_weight_overrides;
create policy "exam weight overrides select" on public.exam_weight_overrides
  for select to authenticated
  using (
    student_id = auth.uid()
    or exists (select 1 from public.exams e where e.id = exam_weight_overrides.exam_id and e.teacher_id = auth.uid())
    or public.is_admin()
    or exists (select 1 from public.users p where p.id = auth.uid() and p.linked_student_id = exam_weight_overrides.student_id)
  );
