-- Fixes three access-rule bugs. The rules they replace are in the baseline migration.
--
-- 1. Chats: anyone in a school could read every class chat, post in any of them, and send a
--    private message to anyone. A class chat is now open to its teacher and the students in
--    that teacher's classes; those students' parents and the school's admins can read it.
--    Private messages follow the pairs the app offers (students -> teachers, teachers ->
--    admins and their own students, admins -> anyone), plus replies to whoever wrote to you.
-- 2. Quizzes: the answer key sat in quizzes.questions, which students can read, and the
--    student's browser worked out the score it saved. The key now lives in quiz_answer_keys,
--    which students can't read, and the database scores every attempt.
-- 3. Fee plans: the rule meant to show a family their own plans compared a fee assignment
--    with itself, so nobody but admins could see a plan.

-- 1. Chats --------------------------------------------------------------------

-- The teacher whose class chat a channel id names ("class-<teacher id>"), or null.
create or replace function public.channel_teacher_id(p_channel_id text)
returns uuid
language sql
immutable
set search_path to 'public'
as $$
  select case
    when p_channel_id ~* '^class-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      then substr(p_channel_id, 7)::uuid
  end;
$$;

-- Who can read a class chat: its teacher, the school's admins, the students in the teacher's
-- classes and those students' parents.
create or replace function public.can_read_channel(p_channel_id text)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select exists (
    select 1
    from public.users me
    join public.users t
      on t.id = public.channel_teacher_id(p_channel_id)
     and t.role = 'teacher'
     and t.school_id = me.school_id
    where me.id = auth.uid()
      and (
        me.id = t.id
        or me.role = 'admin'
        or (me.role in ('student', 'parent') and exists (
          select 1 from public.classes c
          where c.teacher_id = t.id
            and public.is_enrolled_in_class(c.id, case me.role when 'student' then me.id else me.linked_student_id end)
        ))
      )
  );
$$;

-- Who can post in a class chat: its teacher and the students in the teacher's classes.
create or replace function public.can_post_channel(p_channel_id text)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select exists (
    select 1
    from public.users me
    join public.users t
      on t.id = public.channel_teacher_id(p_channel_id)
     and t.role = 'teacher'
     and t.school_id = me.school_id
    where me.id = auth.uid()
      and (
        me.id = t.id
        or (me.role = 'student' and exists (
          select 1 from public.classes c
          where c.teacher_id = t.id and public.is_enrolled_in_class(c.id, me.id)
        ))
      )
  );
$$;

-- Who the signed-in user can send a private message to.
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
        -- anyone can reply to someone who has written to them
        or exists (
          select 1 from public.messages m
          where m.channel_id is null and m.sender_id = t.id and m.recipient_id = me.id
        )
      )
  );
$$;

drop policy "read own or channel messages" on public.messages;
create policy "messages select" on public.messages
  for select to authenticated
  using (
    school_id = public.my_school_id()
    and case
      when channel_id is not null then public.can_read_channel(channel_id)
      else sender_id = auth.uid()
        or recipient_id = auth.uid()
        or public.is_admin()
        -- a parent can read their child's private messages
        or exists (
          select 1 from public.users p
          where p.id = auth.uid() and p.linked_student_id in (messages.sender_id, messages.recipient_id)
        )
    end
  );

drop policy "send as self" on public.messages;
create policy "messages insert" on public.messages
  for insert to authenticated
  with check (
    sender_id = auth.uid()
    and school_id = public.my_school_id()
    and case
      when channel_id is not null then recipient_id is null and public.can_post_channel(channel_id)
      else recipient_id is not null and public.can_message_user(recipient_id)
    end
  );

-- 2. Quizzes --------------------------------------------------------------------

create table public.quiz_answer_keys (
  quiz_id uuid primary key
    references public.quizzes(id) on delete cascade
    -- written by the quizzes trigger below just before the quiz row exists
    deferrable initially deferred,
  correct_indexes integer[] not null
);

alter table public.quiz_answer_keys enable row level security;

-- The quiz's teacher and their school's admins can read a key. Nobody writes one directly:
-- the trigger below does.
create policy "quiz answer keys select" on public.quiz_answer_keys
  for select to authenticated
  using (exists (
    select 1 from public.quizzes q
    where q.id = quiz_answer_keys.quiz_id
      and q.school_id = public.my_school_id()
      and (q.teacher_id = auth.uid() or public.is_admin())
  ));

-- Moves each question's correctIndex out of quizzes.questions into quiz_answer_keys. The
-- teacher's quiz editor keeps sending questions with their answers, and students, who can
-- read quizzes, never receive them.
create or replace function public.split_quiz_answer_key()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if jsonb_typeof(new.questions) is distinct from 'array'
     or not exists (select 1 from jsonb_array_elements(new.questions) q where q ? 'correctIndex') then
    return new;
  end if;

  insert into public.quiz_answer_keys (quiz_id, correct_indexes)
  select new.id, coalesce(array_agg(
           case when jsonb_typeof(q -> 'correctIndex') = 'number' then (q ->> 'correctIndex')::numeric::integer end
           order by i), '{}')
  from jsonb_array_elements(new.questions) with ordinality as t(q, i)
  on conflict (quiz_id) do update set correct_indexes = excluded.correct_indexes;

  new.questions := (
    select coalesce(jsonb_agg(q - 'correctIndex' order by i), '[]'::jsonb)
    from jsonb_array_elements(new.questions) with ordinality as t(q, i)
  );
  return new;
end;
$$;

create trigger trg_quizzes_split_answer_key
  before insert or update of questions on public.quizzes
  for each row execute function public.split_quiz_answer_key();

alter table public.quiz_attempts
  add column correct_indexes integer[],
  alter column score set default 0,
  alter column out_of set default 0;

-- Scores an attempt from the stored answer key, ignoring any score the client sends, and
-- keeps a copy of the key on the attempt so the student can review their answers afterwards.
create or replace function public.score_quiz_attempt()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  key integer[];
  question_count integer;
begin
  select k.correct_indexes into key from public.quiz_answer_keys k where k.quiz_id = new.quiz_id;
  select case when jsonb_typeof(q.questions) = 'array' then jsonb_array_length(q.questions) end
    into question_count
    from public.quizzes q where q.id = new.quiz_id;

  new.out_of := coalesce(question_count, 0);
  new.score := (
    select count(*)
    from generate_subscripts(coalesce(key, '{}'::integer[]), 1) as i
    where i <= new.out_of
      and key[i] is not null
      and jsonb_typeof(new.answers -> (i - 1)) = 'number'
      and (new.answers ->> (i - 1))::numeric = key[i]
  );
  new.correct_indexes := key;
  return new;
end;
$$;

create trigger trg_quiz_attempts_score
  before insert on public.quiz_attempts
  for each row execute function public.score_quiz_attempt();

drop policy "quiz attempts insert" on public.quiz_attempts;
create policy "quiz attempts insert" on public.quiz_attempts
  for insert to authenticated
  with check (
    school_id = public.my_school_id()
    and student_id = auth.uid()
    -- only a student, and only for a quiz they can see (their class, and assigned to them)
    and exists (select 1 from public.users me where me.id = auth.uid() and me.role = 'student')
    and exists (select 1 from public.quizzes q where q.id = quiz_attempts.quiz_id)
  );

-- Move the answers out of the quizzes that already exist, and give existing attempts a copy.
update public.quizzes set questions = questions;
update public.quiz_attempts a
   set correct_indexes = k.correct_indexes
  from public.quiz_answer_keys k
 where k.quiz_id = a.quiz_id;

-- 3. Fee plans ------------------------------------------------------------------

drop policy "fee plans select" on public.fee_plans;
create policy "fee plans select" on public.fee_plans
  for select to authenticated
  using (
    school_id = public.my_school_id()
    and (
      public.is_admin()
      or exists (
        select 1 from public.fee_assignments fa
        where fa.plan_id = fee_plans.id
          and (
            fa.student_id = auth.uid()
            or exists (select 1 from public.users p where p.id = auth.uid() and p.linked_student_id = fa.student_id)
          )
      )
    )
  );
