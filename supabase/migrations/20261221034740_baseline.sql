-- Baseline: the Schola database schema (public) as it stood on 2026-12-21.
--
-- Generated from the live database's system catalogs (no pg_dump available), and
-- checked by rebuilding it in a scratch schema and comparing every object against
-- the live one. It replaces the hand-applied SQL files kept in supabase/archive/.
--
-- Already applied to the linked project and recorded in its migration history, so
-- `supabase db push` skips it there. It's for rebuilding the schema on a fresh
-- Supabase project: it relies on the auth schema (auth.users, auth.uid()), the
-- anon / authenticated / service_role roles and the supabase_realtime publication.

-- Function bodies reference tables created further down.
set check_function_bodies = false;

-- Functions -------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.admin_set_student_section(p_student_id uuid, p_section_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  caller_school uuid;
  student_school uuid;
  student_role text;
  section_school uuid;
begin
  if not public.is_admin() then
    raise exception 'Only an admin can change a student''s section';
  end if;
  caller_school := public.my_school_id();

  select school_id, role into student_school, student_role from public.users where id = p_student_id;
  if student_school is null or student_school <> caller_school then
    raise exception 'Student not found in your school';
  end if;
  if student_role <> 'student' then
    raise exception 'Target user is not a student';
  end if;

  if p_section_id is not null then
    select school_id into section_school from public.class_sections where id = p_section_id;
    if section_school is null or section_school <> caller_school then
      raise exception 'Section not found in your school';
    end if;
  end if;

  update public.users set section_id = p_section_id where id = p_student_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_set_teacher_subject(p_teacher_id uuid, p_subject_name text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  caller_school uuid;
  teacher_school uuid;
  teacher_role text;
begin
  if not public.is_admin() then
    raise exception 'Only an admin can change a teacher''s subject';
  end if;
  caller_school := public.my_school_id();

  select school_id, role into teacher_school, teacher_role from public.users where id = p_teacher_id;
  if teacher_school is null or teacher_school <> caller_school then
    raise exception 'Teacher not found in your school';
  end if;
  if teacher_role <> 'teacher' then
    raise exception 'Target user is not a teacher';
  end if;

  update public.users set subject_name = p_subject_name where id = p_teacher_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.can_see_user(p_target uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION public.is_admin()
 RETURNS boolean
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1 from public.users where id = auth.uid() and role = 'admin'
  );
$function$;

CREATE OR REPLACE FUNCTION public.is_enrolled_in_class(p_class_id uuid, p_student_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
AS $function$
  select exists (
    select 1 from public.classes c
    where c.id = p_class_id
      and (
        (c.roster_mode = 'section' and exists (
          select 1 from public.users su where su.id = p_student_id and su.section_id = c.section_id
        ))
        or
        (c.roster_mode = 'manual' and exists (
          select 1 from public.class_enrollments ce where ce.class_id = c.id and ce.student_id = p_student_id
        ))
      )
  );
$function$;

CREATE OR REPLACE FUNCTION public.is_owner()
 RETURNS boolean
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.owners where id = auth.uid());
$function$;

CREATE OR REPLACE FUNCTION public.my_school_id()
 RETURNS uuid
 LANGUAGE sql
 STABLE SECURITY DEFINER
AS $function$
  select school_id from public.users where id = auth.uid()
$function$;

CREATE OR REPLACE FUNCTION public.prevent_identity_change()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
begin
  new.role := old.role;
  new.school_id := old.school_id;
  new.email := old.email;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.set_school_id()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
begin
  new.school_id := public.my_school_id();
  return new;
end;
$function$;

-- Tables ----------------------------------------------------------------------

create table public.announcements (
  id uuid default gen_random_uuid() not null,
  title text not null,
  body text not null,
  category text not null,
  important boolean default false not null,
  audience_type text not null,
  audience_label text not null,
  audience_grade integer,
  audience_subject text,
  audience_student_ids uuid[],
  author_id uuid,
  created_at timestamp with time zone default now() not null,
  school_id uuid not null,
  constraint announcements_pkey PRIMARY KEY (id),
  constraint announcements_audience_type_check CHECK ((audience_type = ANY (ARRAY['school'::text, 'grade'::text, 'class'::text, 'students'::text, 'parents'::text, 'teachers'::text]))),
  constraint announcements_category_check CHECK ((category = ANY (ARRAY['general'::text, 'transport'::text, 'event'::text, 'academic'::text, 'closure'::text])))
);

create table public.assignments (
  id uuid default gen_random_uuid() not null,
  teacher_id uuid,
  subject_label text not null,
  title text not null,
  chapter text,
  exercises text,
  due_date date not null,
  submission_enabled boolean default true not null,
  attachments jsonb default '[]'::jsonb not null,
  created_at timestamp with time zone default now() not null,
  school_id uuid not null,
  assigned_student_ids uuid[],
  class_id uuid,
  constraint assignments_pkey PRIMARY KEY (id)
);

create table public.attendance_records (
  id uuid default gen_random_uuid() not null,
  student_id uuid not null,
  teacher_id uuid,
  subject_label text,
  date date not null,
  status text not null,
  created_at timestamp with time zone default now() not null,
  school_id uuid not null,
  class_id uuid,
  constraint attendance_records_pkey PRIMARY KEY (id),
  constraint attendance_records_student_teacher_class_date_key UNIQUE (student_id, teacher_id, class_id, date),
  constraint attendance_records_status_check CHECK ((status = ANY (ARRAY['present'::text, 'absent'::text, 'late'::text])))
);

create table public.class_enrollments (
  id uuid default gen_random_uuid() not null,
  school_id uuid,
  class_id uuid not null,
  student_id uuid not null,
  created_at timestamp with time zone default now() not null,
  constraint class_enrollments_pkey PRIMARY KEY (id),
  constraint class_enrollments_class_id_student_id_key UNIQUE (class_id, student_id)
);

create table public.class_section_periods (
  id uuid default gen_random_uuid() not null,
  section_id uuid not null,
  school_id uuid not null,
  day integer not null,
  start_time time without time zone not null,
  end_time time without time zone not null,
  subject_label text not null,
  teacher_id uuid,
  room text,
  created_at timestamp with time zone default now() not null,
  class_id uuid,
  constraint class_section_periods_pkey PRIMARY KEY (id),
  constraint class_section_periods_day_check CHECK (((day >= 0) AND (day <= 6)))
);

create table public.class_sections (
  id uuid default gen_random_uuid() not null,
  school_id uuid not null,
  name text not null,
  grade integer,
  created_at timestamp with time zone default now() not null,
  constraint class_sections_pkey PRIMARY KEY (id)
);

create table public.classes (
  id uuid default gen_random_uuid() not null,
  school_id uuid not null,
  teacher_id uuid not null,
  subject_id uuid not null,
  roster_mode text not null,
  section_id uuid,
  name text,
  created_at timestamp with time zone default now() not null,
  constraint classes_pkey PRIMARY KEY (id),
  constraint classes_roster_mode_check CHECK ((roster_mode = ANY (ARRAY['section'::text, 'manual'::text])))
);

create table public.exam_grades (
  id uuid default gen_random_uuid() not null,
  exam_id uuid not null,
  student_id uuid not null,
  score numeric not null,
  out_of numeric default 100 not null,
  school_id uuid,
  graded_at timestamp with time zone default now() not null,
  constraint exam_grades_pkey PRIMARY KEY (id),
  constraint exam_grades_exam_id_student_id_key UNIQUE (exam_id, student_id)
);

create table public.exam_weight_overrides (
  id uuid default gen_random_uuid() not null,
  exam_id uuid not null,
  student_id uuid not null,
  weight_percent numeric not null,
  school_id uuid,
  created_at timestamp with time zone default now() not null,
  constraint exam_weight_overrides_pkey PRIMARY KEY (id),
  constraint exam_weight_overrides_exam_id_student_id_key UNIQUE (exam_id, student_id)
);

create table public.exams (
  id uuid default gen_random_uuid() not null,
  teacher_id uuid not null,
  title text not null,
  subject_label text not null,
  kind text default 'exam'::text not null,
  date date not null,
  detail text,
  assigned_student_ids uuid[],
  school_id uuid not null,
  created_at timestamp with time zone default now() not null,
  weight_percent numeric,
  class_id uuid,
  constraint exams_pkey PRIMARY KEY (id),
  constraint exams_kind_check CHECK ((kind = ANY (ARRAY['quiz'::text, 'midterm'::text, 'final'::text, 'exam'::text])))
);

create table public.fee_assignments (
  id uuid default gen_random_uuid() not null,
  plan_id uuid not null,
  student_id uuid not null,
  school_id uuid,
  assigned_at timestamp with time zone default now() not null,
  constraint fee_assignments_pkey PRIMARY KEY (id),
  constraint fee_assignments_plan_id_student_id_key UNIQUE (plan_id, student_id)
);

create table public.fee_item_payments (
  id uuid default gen_random_uuid() not null,
  item_id uuid not null,
  student_id uuid not null,
  status text default 'unpaid'::text not null,
  paid_amount numeric default 0 not null,
  paid_at timestamp with time zone,
  note text,
  school_id uuid,
  constraint fee_item_payments_pkey PRIMARY KEY (id),
  constraint fee_item_payments_item_id_student_id_key UNIQUE (item_id, student_id),
  constraint fee_item_payments_status_check CHECK ((status = ANY (ARRAY['unpaid'::text, 'partial'::text, 'paid'::text])))
);

create table public.fee_plan_items (
  id uuid default gen_random_uuid() not null,
  plan_id uuid not null,
  label text not null,
  amount numeric not null,
  due_date date,
  "position" integer default 0 not null,
  created_at timestamp with time zone default now() not null,
  constraint fee_plan_items_pkey PRIMARY KEY (id)
);

create table public.fee_plans (
  id uuid default gen_random_uuid() not null,
  school_id uuid not null,
  created_by uuid not null,
  title text not null,
  kind text not null,
  payment_instructions text,
  created_at timestamp with time zone default now() not null,
  constraint fee_plans_pkey PRIMARY KEY (id),
  constraint fee_plans_kind_check CHECK ((kind = ANY (ARRAY['itemized'::text, 'installments'::text])))
);

create table public.fee_settings (
  school_id uuid not null,
  subject_drop_grace_days integer default 7 not null,
  updated_at timestamp with time zone default now() not null,
  constraint fee_settings_pkey PRIMARY KEY (school_id)
);

create table public.grade_fee_payments (
  id uuid default gen_random_uuid() not null,
  school_id uuid,
  student_id uuid not null,
  status text default 'unpaid'::text not null,
  paid_amount numeric default 0 not null,
  paid_at timestamp with time zone,
  constraint grade_fee_payments_pkey PRIMARY KEY (id),
  constraint grade_fee_payments_student_id_key UNIQUE (student_id),
  constraint grade_fee_payments_status_check CHECK ((status = ANY (ARRAY['unpaid'::text, 'partial'::text, 'paid'::text])))
);

create table public.grade_fee_rates (
  id uuid default gen_random_uuid() not null,
  school_id uuid not null,
  grade integer not null,
  amount numeric not null,
  created_at timestamp with time zone default now() not null,
  constraint grade_fee_rates_pkey PRIMARY KEY (id),
  constraint grade_fee_rates_school_id_grade_key UNIQUE (school_id, grade),
  constraint grade_fee_rates_grade_check CHECK (((grade >= 1) AND (grade <= 12)))
);

create table public.messages (
  id uuid default gen_random_uuid() not null,
  channel_id text,
  sender_id uuid not null,
  recipient_id uuid,
  body text not null,
  created_at timestamp with time zone default now() not null,
  school_id uuid not null,
  constraint messages_pkey PRIMARY KEY (id)
);

create table public.owners (
  id uuid not null,
  name text not null,
  email text not null,
  created_at timestamp with time zone default now() not null,
  constraint owners_pkey PRIMARY KEY (id)
);

create table public.quiz_attempts (
  id uuid default gen_random_uuid() not null,
  quiz_id uuid not null,
  student_id uuid not null,
  answers jsonb default '[]'::jsonb not null,
  score integer not null,
  out_of integer not null,
  school_id uuid,
  submitted_at timestamp with time zone default now() not null,
  constraint quiz_attempts_pkey PRIMARY KEY (id),
  constraint quiz_attempts_quiz_id_student_id_key UNIQUE (quiz_id, student_id)
);

create table public.quiz_weight_overrides (
  id uuid default gen_random_uuid() not null,
  quiz_id uuid not null,
  student_id uuid not null,
  weight_percent numeric not null,
  school_id uuid,
  created_at timestamp with time zone default now() not null,
  constraint quiz_weight_overrides_pkey PRIMARY KEY (id),
  constraint quiz_weight_overrides_quiz_id_student_id_key UNIQUE (quiz_id, student_id)
);

create table public.quizzes (
  id uuid default gen_random_uuid() not null,
  teacher_id uuid not null,
  title text not null,
  section text,
  due_date date,
  questions jsonb default '[]'::jsonb not null,
  created_at timestamp with time zone default now() not null,
  school_id uuid not null,
  assigned_student_ids uuid[],
  weight_percent numeric,
  class_id uuid,
  constraint quizzes_pkey PRIMARY KEY (id)
);

create table public.school_features (
  school_id uuid not null,
  feature_key text not null,
  enabled boolean default false not null,
  updated_at timestamp with time zone default now() not null,
  constraint school_features_pkey PRIMARY KEY (school_id, feature_key)
);

create table public.schools (
  id uuid default gen_random_uuid() not null,
  name text not null,
  created_at timestamp with time zone default now() not null,
  constraint schools_pkey PRIMARY KEY (id)
);

create table public.subject_catalog (
  id uuid default gen_random_uuid() not null,
  school_id uuid not null,
  name text not null,
  created_at timestamp with time zone default now() not null,
  constraint subject_catalog_pkey PRIMARY KEY (id),
  constraint subject_catalog_school_id_name_key UNIQUE (school_id, name)
);

create table public.subject_fee_enrollments (
  id uuid default gen_random_uuid() not null,
  school_id uuid not null,
  student_id uuid not null,
  subject_label text not null,
  started_at timestamp with time zone default now() not null,
  dropped_at timestamp with time zone,
  fee_waived boolean default false not null,
  created_at timestamp with time zone default now() not null,
  constraint subject_fee_enrollments_pkey PRIMARY KEY (id),
  constraint subject_fee_enrollments_student_id_subject_label_key UNIQUE (student_id, subject_label)
);

create table public.subject_fee_payments (
  id uuid default gen_random_uuid() not null,
  school_id uuid,
  student_id uuid not null,
  subject_label text not null,
  status text default 'unpaid'::text not null,
  paid_amount numeric default 0 not null,
  paid_at timestamp with time zone,
  constraint subject_fee_payments_pkey PRIMARY KEY (id),
  constraint subject_fee_payments_student_id_subject_label_key UNIQUE (student_id, subject_label),
  constraint subject_fee_payments_status_check CHECK ((status = ANY (ARRAY['unpaid'::text, 'partial'::text, 'paid'::text])))
);

create table public.subject_fee_rates (
  id uuid default gen_random_uuid() not null,
  school_id uuid not null,
  subject_label text,
  is_general boolean default false not null,
  amount numeric not null,
  created_at timestamp with time zone default now() not null,
  constraint subject_fee_rates_pkey PRIMARY KEY (id)
);

create table public.submissions (
  id uuid default gen_random_uuid() not null,
  assignment_id uuid not null,
  student_id uuid not null,
  status text default 'not_started'::text not null,
  kind text,
  file_name text,
  file_type text,
  data_url text,
  text_content text,
  submitted_at timestamp with time zone,
  file_removed_at timestamp with time zone,
  review_status text,
  review_score numeric,
  review_out_of numeric,
  review_feedback text,
  reviewed_at timestamp with time zone,
  updated_at timestamp with time zone default now() not null,
  school_id uuid not null,
  constraint submissions_pkey PRIMARY KEY (id),
  constraint submissions_assignment_id_student_id_key UNIQUE (assignment_id, student_id),
  constraint submissions_file_type_check CHECK ((file_type = ANY (ARRAY['pdf'::text, 'image'::text]))),
  constraint submissions_kind_check CHECK ((kind = ANY (ARRAY['file'::text, 'text'::text]))),
  constraint submissions_review_status_check CHECK ((review_status = ANY (ARRAY['graded'::text, 'resubmit'::text]))),
  constraint submissions_status_check CHECK ((status = ANY (ARRAY['not_started'::text, 'in_progress'::text, 'completed'::text])))
);

create table public.teacher_grading_defaults (
  teacher_id uuid not null,
  quiz_weight numeric,
  exam_weight numeric,
  school_id uuid,
  updated_at timestamp with time zone default now() not null,
  constraint teacher_grading_defaults_pkey PRIMARY KEY (teacher_id)
);

create table public.users (
  id uuid default gen_random_uuid() not null,
  name text not null,
  email text not null,
  role text not null,
  subject_name text,
  grade integer,
  section text,
  guardian_name text,
  created_at timestamp with time zone default now() not null,
  linked_student_id uuid,
  school_id uuid not null,
  office_hours_start time without time zone,
  office_hours_end time without time zone,
  section_id uuid,
  constraint users_pkey PRIMARY KEY (id),
  constraint users_email_key UNIQUE (email),
  constraint users_role_check CHECK ((role = ANY (ARRAY['admin'::text, 'teacher'::text, 'parent'::text, 'student'::text])))
);

-- Foreign keys ----------------------------------------------------------------

alter table public.announcements add constraint announcements_author_id_fkey
  FOREIGN KEY (author_id) REFERENCES public.users(id) ON DELETE SET NULL;
alter table public.announcements add constraint announcements_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.assignments add constraint assignments_class_id_fkey
  FOREIGN KEY (class_id) REFERENCES public.classes(id);
alter table public.assignments add constraint assignments_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.assignments add constraint assignments_teacher_id_fkey
  FOREIGN KEY (teacher_id) REFERENCES public.users(id) ON DELETE SET NULL;
alter table public.attendance_records add constraint attendance_records_class_id_fkey
  FOREIGN KEY (class_id) REFERENCES public.classes(id);
alter table public.attendance_records add constraint attendance_records_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.attendance_records add constraint attendance_records_student_id_fkey
  FOREIGN KEY (student_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.attendance_records add constraint attendance_records_teacher_id_fkey
  FOREIGN KEY (teacher_id) REFERENCES public.users(id) ON DELETE SET NULL;
alter table public.class_enrollments add constraint class_enrollments_class_id_fkey
  FOREIGN KEY (class_id) REFERENCES public.classes(id) ON DELETE CASCADE;
alter table public.class_enrollments add constraint class_enrollments_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.class_enrollments add constraint class_enrollments_student_id_fkey
  FOREIGN KEY (student_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.class_section_periods add constraint class_section_periods_class_id_fkey
  FOREIGN KEY (class_id) REFERENCES public.classes(id) ON DELETE SET NULL;
alter table public.class_section_periods add constraint class_section_periods_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id) ON DELETE CASCADE;
alter table public.class_section_periods add constraint class_section_periods_section_id_fkey
  FOREIGN KEY (section_id) REFERENCES public.class_sections(id) ON DELETE CASCADE;
alter table public.class_section_periods add constraint class_section_periods_teacher_id_fkey
  FOREIGN KEY (teacher_id) REFERENCES public.users(id) ON DELETE SET NULL;
alter table public.class_sections add constraint class_sections_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id) ON DELETE CASCADE;
alter table public.classes add constraint classes_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.classes add constraint classes_section_id_fkey
  FOREIGN KEY (section_id) REFERENCES public.class_sections(id) ON DELETE SET NULL;
alter table public.classes add constraint classes_subject_id_fkey
  FOREIGN KEY (subject_id) REFERENCES public.subject_catalog(id) ON DELETE CASCADE;
alter table public.classes add constraint classes_teacher_id_fkey
  FOREIGN KEY (teacher_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.exam_grades add constraint exam_grades_exam_id_fkey
  FOREIGN KEY (exam_id) REFERENCES public.exams(id) ON DELETE CASCADE;
alter table public.exam_grades add constraint exam_grades_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.exam_grades add constraint exam_grades_student_id_fkey
  FOREIGN KEY (student_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.exam_weight_overrides add constraint exam_weight_overrides_exam_id_fkey
  FOREIGN KEY (exam_id) REFERENCES public.exams(id) ON DELETE CASCADE;
alter table public.exam_weight_overrides add constraint exam_weight_overrides_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.exam_weight_overrides add constraint exam_weight_overrides_student_id_fkey
  FOREIGN KEY (student_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.exams add constraint exams_class_id_fkey
  FOREIGN KEY (class_id) REFERENCES public.classes(id);
alter table public.exams add constraint exams_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.exams add constraint exams_teacher_id_fkey
  FOREIGN KEY (teacher_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.fee_assignments add constraint fee_assignments_plan_id_fkey
  FOREIGN KEY (plan_id) REFERENCES public.fee_plans(id) ON DELETE CASCADE;
alter table public.fee_assignments add constraint fee_assignments_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.fee_assignments add constraint fee_assignments_student_id_fkey
  FOREIGN KEY (student_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.fee_item_payments add constraint fee_item_payments_item_id_fkey
  FOREIGN KEY (item_id) REFERENCES public.fee_plan_items(id) ON DELETE CASCADE;
alter table public.fee_item_payments add constraint fee_item_payments_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.fee_item_payments add constraint fee_item_payments_student_id_fkey
  FOREIGN KEY (student_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.fee_plan_items add constraint fee_plan_items_plan_id_fkey
  FOREIGN KEY (plan_id) REFERENCES public.fee_plans(id) ON DELETE CASCADE;
alter table public.fee_plans add constraint fee_plans_created_by_fkey
  FOREIGN KEY (created_by) REFERENCES public.users(id);
alter table public.fee_plans add constraint fee_plans_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.fee_settings add constraint fee_settings_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.grade_fee_payments add constraint grade_fee_payments_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.grade_fee_payments add constraint grade_fee_payments_student_id_fkey
  FOREIGN KEY (student_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.grade_fee_rates add constraint grade_fee_rates_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.messages add constraint messages_recipient_id_fkey
  FOREIGN KEY (recipient_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.messages add constraint messages_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.messages add constraint messages_sender_id_fkey
  FOREIGN KEY (sender_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.owners add constraint owners_id_fkey
  FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE;
alter table public.quiz_attempts add constraint quiz_attempts_quiz_id_fkey
  FOREIGN KEY (quiz_id) REFERENCES public.quizzes(id) ON DELETE CASCADE;
alter table public.quiz_attempts add constraint quiz_attempts_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.quiz_attempts add constraint quiz_attempts_student_id_fkey
  FOREIGN KEY (student_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.quiz_weight_overrides add constraint quiz_weight_overrides_quiz_id_fkey
  FOREIGN KEY (quiz_id) REFERENCES public.quizzes(id) ON DELETE CASCADE;
alter table public.quiz_weight_overrides add constraint quiz_weight_overrides_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.quiz_weight_overrides add constraint quiz_weight_overrides_student_id_fkey
  FOREIGN KEY (student_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.quizzes add constraint quizzes_class_id_fkey
  FOREIGN KEY (class_id) REFERENCES public.classes(id);
alter table public.quizzes add constraint quizzes_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.quizzes add constraint quizzes_teacher_id_fkey
  FOREIGN KEY (teacher_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.school_features add constraint school_features_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id) ON DELETE CASCADE;
alter table public.subject_catalog add constraint subject_catalog_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.subject_fee_enrollments add constraint subject_fee_enrollments_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.subject_fee_enrollments add constraint subject_fee_enrollments_student_id_fkey
  FOREIGN KEY (student_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.subject_fee_payments add constraint subject_fee_payments_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.subject_fee_payments add constraint subject_fee_payments_student_id_fkey
  FOREIGN KEY (student_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.subject_fee_rates add constraint subject_fee_rates_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.submissions add constraint submissions_assignment_id_fkey
  FOREIGN KEY (assignment_id) REFERENCES public.assignments(id) ON DELETE CASCADE;
alter table public.submissions add constraint submissions_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.submissions add constraint submissions_student_id_fkey
  FOREIGN KEY (student_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.teacher_grading_defaults add constraint teacher_grading_defaults_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.teacher_grading_defaults add constraint teacher_grading_defaults_teacher_id_fkey
  FOREIGN KEY (teacher_id) REFERENCES public.users(id) ON DELETE CASCADE;
alter table public.users add constraint users_linked_student_id_fkey
  FOREIGN KEY (linked_student_id) REFERENCES public.users(id);
alter table public.users add constraint users_school_id_fkey
  FOREIGN KEY (school_id) REFERENCES public.schools(id);
alter table public.users add constraint users_section_id_fkey
  FOREIGN KEY (section_id) REFERENCES public.class_sections(id) ON DELETE SET NULL;

-- Indexes ---------------------------------------------------------------------
-- Primary key and unique constraint indexes come with the tables above.

CREATE UNIQUE INDEX subject_fee_rates_general_uidx ON public.subject_fee_rates USING btree (school_id) WHERE is_general;
CREATE UNIQUE INDEX subject_fee_rates_label_uidx ON public.subject_fee_rates USING btree (school_id, subject_label) WHERE (NOT is_general);

-- Triggers --------------------------------------------------------------------

CREATE TRIGGER trg_announcements_school_id BEFORE INSERT ON public.announcements FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_assignments_school_id BEFORE INSERT ON public.assignments FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_attendance_school_id BEFORE INSERT ON public.attendance_records FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_attendance_school_id_upd BEFORE UPDATE ON public.attendance_records FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_class_enrollments_school_id BEFORE INSERT ON public.class_enrollments FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_class_section_periods_school_id BEFORE INSERT ON public.class_section_periods FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_class_sections_school_id BEFORE INSERT ON public.class_sections FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_classes_school_id BEFORE INSERT ON public.classes FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_exam_grades_school_id BEFORE INSERT ON public.exam_grades FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_exam_weight_overrides_school_id BEFORE INSERT ON public.exam_weight_overrides FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_exams_school_id BEFORE INSERT ON public.exams FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_fee_assignments_school_id BEFORE INSERT ON public.fee_assignments FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_fee_item_payments_school_id BEFORE INSERT ON public.fee_item_payments FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_fee_plans_school_id BEFORE INSERT ON public.fee_plans FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_fee_settings_school_id BEFORE INSERT ON public.fee_settings FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_fee_settings_school_id_upd BEFORE UPDATE ON public.fee_settings FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_grade_fee_payments_school_id BEFORE INSERT ON public.grade_fee_payments FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_grade_fee_rates_school_id BEFORE INSERT ON public.grade_fee_rates FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_messages_school_id BEFORE INSERT ON public.messages FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_quiz_attempts_school_id BEFORE INSERT ON public.quiz_attempts FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_quiz_weight_overrides_school_id BEFORE INSERT ON public.quiz_weight_overrides FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_quizzes_school_id BEFORE INSERT ON public.quizzes FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_subject_catalog_school_id BEFORE INSERT ON public.subject_catalog FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_subject_fee_enrollments_school_id BEFORE INSERT ON public.subject_fee_enrollments FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_subject_fee_payments_school_id BEFORE INSERT ON public.subject_fee_payments FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_subject_fee_rates_school_id BEFORE INSERT ON public.subject_fee_rates FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_submissions_school_id BEFORE INSERT ON public.submissions FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_submissions_school_id_upd BEFORE UPDATE ON public.submissions FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_teacher_grading_defaults_school_id BEFORE INSERT ON public.teacher_grading_defaults FOR EACH ROW EXECUTE FUNCTION public.set_school_id();
CREATE TRIGGER trg_prevent_identity_change BEFORE UPDATE ON public.users FOR EACH ROW EXECUTE FUNCTION public.prevent_identity_change();

-- Row level security ----------------------------------------------------------

alter table public.announcements enable row level security;
alter table public.assignments enable row level security;
alter table public.attendance_records enable row level security;
alter table public.class_enrollments enable row level security;
alter table public.class_section_periods enable row level security;
alter table public.class_sections enable row level security;
alter table public.classes enable row level security;
alter table public.exam_grades enable row level security;
alter table public.exam_weight_overrides enable row level security;
alter table public.exams enable row level security;
alter table public.fee_assignments enable row level security;
alter table public.fee_item_payments enable row level security;
alter table public.fee_plan_items enable row level security;
alter table public.fee_plans enable row level security;
alter table public.fee_settings enable row level security;
alter table public.grade_fee_payments enable row level security;
alter table public.grade_fee_rates enable row level security;
alter table public.messages enable row level security;
alter table public.owners enable row level security;
alter table public.quiz_attempts enable row level security;
alter table public.quiz_weight_overrides enable row level security;
alter table public.quizzes enable row level security;
alter table public.school_features enable row level security;
alter table public.schools enable row level security;
alter table public.subject_catalog enable row level security;
alter table public.subject_fee_enrollments enable row level security;
alter table public.subject_fee_payments enable row level security;
alter table public.subject_fee_rates enable row level security;
alter table public.submissions enable row level security;
alter table public.teacher_grading_defaults enable row level security;
alter table public.users enable row level security;

-- Policies --------------------------------------------------------------------

-- announcements

create policy "announcements insert" on public.announcements
  for insert to public
  with check (school_id = public.my_school_id() AND (public.is_admin() OR (EXISTS ( SELECT 1
       FROM public.users u
      WHERE u.id = auth.uid() AND u.role = 'teacher'::text))));

create policy "announcements select" on public.announcements
  for select to authenticated
  using (school_id = public.my_school_id() AND (public.is_admin() OR author_id = auth.uid() OR audience_type = 'school'::text OR (EXISTS ( SELECT 1
       FROM public.users me
      WHERE me.id = auth.uid() AND (me.role = 'teacher'::text AND (announcements.audience_type = ANY (ARRAY['teachers'::text, 'class'::text])) OR me.role = 'parent'::text AND announcements.audience_type = 'parents'::text OR (EXISTS ( SELECT 1
               FROM public.users s
              WHERE s.id =
                    CASE me.role
                        WHEN 'student'::text THEN me.id
                        WHEN 'parent'::text THEN me.linked_student_id
                        ELSE NULL::uuid
                    END AND (announcements.audience_type = 'grade'::text AND announcements.audience_grade = s.grade OR announcements.audience_type = 'students'::text AND (s.id = ANY (announcements.audience_student_ids)) OR announcements.audience_type = 'class'::text AND (EXISTS ( SELECT 1
                       FROM public.classes c
                      WHERE c.teacher_id::text = announcements.audience_subject AND public.is_enrolled_in_class(c.id, s.id)))))))))));

-- assignments

create policy "assignments delete" on public.assignments
  for delete to public
  using ((teacher_id = auth.uid() OR public.is_admin()) AND school_id = public.my_school_id());

create policy "assignments insert" on public.assignments
  for insert to public
  with check (public.is_admin() OR teacher_id = auth.uid() AND (class_id IS NULL OR (EXISTS ( SELECT 1
       FROM public.classes c
      WHERE c.id = assignments.class_id AND c.teacher_id = auth.uid()))));

create policy "assignments select" on public.assignments
  for select to authenticated
  using (school_id = public.my_school_id() AND (public.is_admin() OR teacher_id = auth.uid() OR class_id IS NOT NULL AND public.is_enrolled_in_class(class_id, auth.uid()) AND (assigned_student_ids IS NULL OR (auth.uid() = ANY (assigned_student_ids))) OR (EXISTS ( SELECT 1
       FROM public.users p
      WHERE p.id = auth.uid() AND p.linked_student_id IS NOT NULL AND assignments.class_id IS NOT NULL AND public.is_enrolled_in_class(assignments.class_id, p.linked_student_id) AND (assignments.assigned_student_ids IS NULL OR (p.linked_student_id = ANY (assignments.assigned_student_ids)))))));

create policy "assignments update" on public.assignments
  for update to public
  using ((teacher_id = auth.uid() OR public.is_admin()) AND school_id = public.my_school_id());

-- attendance_records

create policy "attendance insert" on public.attendance_records
  for insert to public
  with check ((teacher_id = auth.uid() OR public.is_admin()) AND school_id = public.my_school_id());

create policy "attendance select" on public.attendance_records
  for select to public
  using (school_id = public.my_school_id() AND (student_id = auth.uid() OR teacher_id = auth.uid() OR public.is_admin() OR (EXISTS ( SELECT 1
       FROM public.users p
      WHERE p.id = auth.uid() AND p.linked_student_id = attendance_records.student_id))));

create policy "attendance update" on public.attendance_records
  for update to public
  using ((teacher_id = auth.uid() OR public.is_admin()) AND school_id = public.my_school_id());

-- class_enrollments

create policy "class enrollments select" on public.class_enrollments
  for select to public
  using (public.is_admin() OR student_id = auth.uid() OR (EXISTS ( SELECT 1
       FROM public.classes c
      WHERE c.id = class_enrollments.class_id AND c.teacher_id = auth.uid())) OR (EXISTS ( SELECT 1
       FROM public.users p
      WHERE p.id = auth.uid() AND p.linked_student_id = class_enrollments.student_id)));

create policy "class enrollments write" on public.class_enrollments
  for all to public
  using (public.is_admin())
  with check (public.is_admin());

-- class_section_periods

create policy "class_section_periods select" on public.class_section_periods
  for select to authenticated
  using (school_id = public.my_school_id());

create policy "class_section_periods write" on public.class_section_periods
  for all to authenticated
  using (public.is_admin() AND school_id = public.my_school_id())
  with check (public.is_admin());

-- class_sections

create policy "class_sections select" on public.class_sections
  for select to authenticated
  using (school_id = public.my_school_id());

create policy "class_sections write" on public.class_sections
  for all to authenticated
  using (public.is_admin() AND school_id = public.my_school_id())
  with check (public.is_admin());

-- classes

create policy "classes select" on public.classes
  for select to public
  using (school_id = public.my_school_id());

create policy "classes write" on public.classes
  for all to public
  using (public.is_admin())
  with check (public.is_admin());

-- exam_grades

create policy "exam grades insert" on public.exam_grades
  for insert to public
  with check (school_id = public.my_school_id() AND (EXISTS ( SELECT 1
       FROM public.exams e
      WHERE e.id = exam_grades.exam_id AND (e.teacher_id = auth.uid() OR public.is_admin()))));

create policy "exam grades select" on public.exam_grades
  for select to public
  using (school_id = public.my_school_id() AND (student_id = auth.uid() OR (EXISTS ( SELECT 1
       FROM public.exams e
      WHERE e.id = exam_grades.exam_id AND e.teacher_id = auth.uid())) OR public.is_admin() OR (EXISTS ( SELECT 1
       FROM public.users p
      WHERE p.id = auth.uid() AND p.linked_student_id = exam_grades.student_id))));

create policy "exam grades update" on public.exam_grades
  for update to public
  using ((EXISTS ( SELECT 1
       FROM public.exams e
      WHERE e.id = exam_grades.exam_id AND (e.teacher_id = auth.uid() OR public.is_admin()))))
  with check ((EXISTS ( SELECT 1
       FROM public.exams e
      WHERE e.id = exam_grades.exam_id AND (e.teacher_id = auth.uid() OR public.is_admin()))));

-- exam_weight_overrides

create policy "exam weight overrides select" on public.exam_weight_overrides
  for select to public
  using (student_id = auth.uid() OR (EXISTS ( SELECT 1
       FROM public.exams e
      WHERE e.id = exam_weight_overrides.exam_id AND e.teacher_id = auth.uid())) OR public.is_admin());

create policy "exam weight overrides write" on public.exam_weight_overrides
  for all to public
  using ((EXISTS ( SELECT 1
       FROM public.exams e
      WHERE e.id = exam_weight_overrides.exam_id AND (e.teacher_id = auth.uid() OR public.is_admin()))))
  with check ((EXISTS ( SELECT 1
       FROM public.exams e
      WHERE e.id = exam_weight_overrides.exam_id AND (e.teacher_id = auth.uid() OR public.is_admin()))));

-- exams

create policy "exams delete" on public.exams
  for delete to public
  using (teacher_id = auth.uid() OR public.is_admin());

create policy "exams insert" on public.exams
  for insert to public
  with check (school_id = public.my_school_id() AND (public.is_admin() OR teacher_id = auth.uid() AND (class_id IS NULL OR (EXISTS ( SELECT 1
       FROM public.classes c
      WHERE c.id = exams.class_id AND c.teacher_id = auth.uid())))));

create policy "exams select" on public.exams
  for select to public
  using (school_id = public.my_school_id() AND (public.is_admin() OR teacher_id = auth.uid() OR class_id IS NOT NULL AND public.is_enrolled_in_class(class_id, auth.uid()) AND (assigned_student_ids IS NULL OR (auth.uid() = ANY (assigned_student_ids))) OR (EXISTS ( SELECT 1
       FROM public.users p
      WHERE p.id = auth.uid() AND p.linked_student_id IS NOT NULL AND exams.class_id IS NOT NULL AND public.is_enrolled_in_class(exams.class_id, p.linked_student_id) AND (exams.assigned_student_ids IS NULL OR (p.linked_student_id = ANY (exams.assigned_student_ids)))))));

create policy "exams update" on public.exams
  for update to public
  using (teacher_id = auth.uid() OR public.is_admin())
  with check (teacher_id = auth.uid() OR public.is_admin());

-- fee_assignments

create policy "fee assignments select" on public.fee_assignments
  for select to public
  using (school_id = public.my_school_id() AND (public.is_admin() OR student_id = auth.uid() OR (EXISTS ( SELECT 1
       FROM public.users p
      WHERE p.id = auth.uid() AND p.linked_student_id = fee_assignments.student_id))));

create policy "fee assignments write" on public.fee_assignments
  for all to public
  using (public.is_admin())
  with check (public.is_admin());

-- fee_item_payments

create policy "fee item payments select" on public.fee_item_payments
  for select to public
  using (public.is_admin() OR student_id = auth.uid() OR (EXISTS ( SELECT 1
       FROM public.users p
      WHERE p.id = auth.uid() AND p.linked_student_id = fee_item_payments.student_id)));

create policy "fee item payments write" on public.fee_item_payments
  for all to public
  using (public.is_admin())
  with check (public.is_admin());

-- fee_plan_items

create policy "fee plan items select" on public.fee_plan_items
  for select to public
  using ((EXISTS ( SELECT 1
       FROM public.fee_plans fp
      WHERE fp.id = fee_plan_items.plan_id AND fp.school_id = public.my_school_id() AND (public.is_admin() OR (EXISTS ( SELECT 1
               FROM public.fee_assignments fa
              WHERE fa.plan_id = fp.id AND (fa.student_id = auth.uid() OR (EXISTS ( SELECT 1
                       FROM public.users p
                      WHERE p.id = auth.uid() AND p.linked_student_id = fa.student_id)))))))));

create policy "fee plan items write" on public.fee_plan_items
  for all to public
  using ((EXISTS ( SELECT 1
       FROM public.fee_plans fp
      WHERE fp.id = fee_plan_items.plan_id AND public.is_admin())))
  with check ((EXISTS ( SELECT 1
       FROM public.fee_plans fp
      WHERE fp.id = fee_plan_items.plan_id AND public.is_admin())));

-- fee_plans

create policy "fee plans select" on public.fee_plans
  for select to public
  using (school_id = public.my_school_id() AND (public.is_admin() OR (EXISTS ( SELECT 1
       FROM public.fee_assignments fa
      WHERE fa.plan_id = fa.id AND (fa.student_id = auth.uid() OR (EXISTS ( SELECT 1
               FROM public.users p
              WHERE p.id = auth.uid() AND p.linked_student_id = fa.student_id)))))));

create policy "fee plans write" on public.fee_plans
  for all to public
  using (public.is_admin())
  with check (public.is_admin());

-- fee_settings

create policy "fee settings select" on public.fee_settings
  for select to public
  using (school_id = public.my_school_id());

create policy "fee settings write" on public.fee_settings
  for all to public
  using (public.is_admin())
  with check (public.is_admin());

-- grade_fee_payments

create policy "grade fee payments select" on public.grade_fee_payments
  for select to public
  using (public.is_admin() OR student_id = auth.uid() OR (EXISTS ( SELECT 1
       FROM public.users p
      WHERE p.id = auth.uid() AND p.linked_student_id = grade_fee_payments.student_id)));

create policy "grade fee payments write" on public.grade_fee_payments
  for all to public
  using (public.is_admin())
  with check (public.is_admin());

-- grade_fee_rates

create policy "grade fee rates select" on public.grade_fee_rates
  for select to public
  using (school_id = public.my_school_id());

create policy "grade fee rates write" on public.grade_fee_rates
  for all to public
  using (public.is_admin())
  with check (public.is_admin());

-- messages

create policy "read own or channel messages" on public.messages
  for select to public
  using (school_id = public.my_school_id() AND (channel_id IS NOT NULL OR sender_id = auth.uid() OR recipient_id = auth.uid() OR public.is_admin() OR (EXISTS ( SELECT 1
       FROM public.users p
      WHERE p.id = auth.uid() AND (p.linked_student_id = ANY (ARRAY[messages.sender_id, messages.recipient_id]))))));

create policy "send as self" on public.messages
  for insert to public
  with check (sender_id = auth.uid() AND school_id = public.my_school_id());

-- owners

create policy "owners select self" on public.owners
  for select to authenticated
  using (id = auth.uid());

-- quiz_attempts

create policy "quiz attempts insert" on public.quiz_attempts
  for insert to public
  with check (school_id = public.my_school_id() AND student_id = auth.uid());

create policy "quiz attempts select" on public.quiz_attempts
  for select to public
  using (school_id = public.my_school_id() AND (student_id = auth.uid() OR (EXISTS ( SELECT 1
       FROM public.quizzes q
      WHERE q.id = quiz_attempts.quiz_id AND q.teacher_id = auth.uid())) OR public.is_admin() OR (EXISTS ( SELECT 1
       FROM public.users p
      WHERE p.id = auth.uid() AND p.linked_student_id = quiz_attempts.student_id))));

-- quiz_weight_overrides

create policy "quiz weight overrides select" on public.quiz_weight_overrides
  for select to public
  using (student_id = auth.uid() OR (EXISTS ( SELECT 1
       FROM public.quizzes q
      WHERE q.id = quiz_weight_overrides.quiz_id AND q.teacher_id = auth.uid())) OR public.is_admin());

create policy "quiz weight overrides write" on public.quiz_weight_overrides
  for all to public
  using ((EXISTS ( SELECT 1
       FROM public.quizzes q
      WHERE q.id = quiz_weight_overrides.quiz_id AND (q.teacher_id = auth.uid() OR public.is_admin()))))
  with check ((EXISTS ( SELECT 1
       FROM public.quizzes q
      WHERE q.id = quiz_weight_overrides.quiz_id AND (q.teacher_id = auth.uid() OR public.is_admin()))));

-- quizzes

create policy "quizzes delete" on public.quizzes
  for delete to public
  using ((teacher_id = auth.uid() OR public.is_admin()) AND school_id = public.my_school_id());

create policy "quizzes insert" on public.quizzes
  for insert to public
  with check (public.is_admin() OR teacher_id = auth.uid() AND (class_id IS NULL OR (EXISTS ( SELECT 1
       FROM public.classes c
      WHERE c.id = quizzes.class_id AND c.teacher_id = auth.uid()))));

create policy "quizzes select" on public.quizzes
  for select to authenticated
  using (school_id = public.my_school_id() AND (public.is_admin() OR teacher_id = auth.uid() OR class_id IS NOT NULL AND public.is_enrolled_in_class(class_id, auth.uid()) AND (assigned_student_ids IS NULL OR (auth.uid() = ANY (assigned_student_ids))) OR (EXISTS ( SELECT 1
       FROM public.users p
      WHERE p.id = auth.uid() AND p.linked_student_id IS NOT NULL AND quizzes.class_id IS NOT NULL AND public.is_enrolled_in_class(quizzes.class_id, p.linked_student_id) AND (quizzes.assigned_student_ids IS NULL OR (p.linked_student_id = ANY (quizzes.assigned_student_ids)))))));

create policy "quizzes update" on public.quizzes
  for update to public
  using (teacher_id = auth.uid() OR public.is_admin())
  with check (teacher_id = auth.uid() OR public.is_admin());

-- school_features

create policy "school_features select" on public.school_features
  for select to authenticated
  using (school_id = public.my_school_id() OR public.is_owner());

create policy "school_features write" on public.school_features
  for all to authenticated
  using (public.is_owner())
  with check (public.is_owner());

-- schools

create policy "schools select own" on public.schools
  for select to authenticated
  using (id = public.my_school_id() OR public.is_owner());

-- subject_catalog

create policy "subject catalog select" on public.subject_catalog
  for select to public
  using (school_id = public.my_school_id());

create policy "subject catalog write" on public.subject_catalog
  for all to public
  using (public.is_admin())
  with check (public.is_admin());

-- subject_fee_enrollments

create policy "subject fee enrollments select" on public.subject_fee_enrollments
  for select to public
  using (public.is_admin() OR student_id = auth.uid() OR (EXISTS ( SELECT 1
       FROM public.users p
      WHERE p.id = auth.uid() AND p.linked_student_id = subject_fee_enrollments.student_id)));

create policy "subject fee enrollments write" on public.subject_fee_enrollments
  for all to public
  using (public.is_admin())
  with check (public.is_admin());

-- subject_fee_payments

create policy "subject fee payments select" on public.subject_fee_payments
  for select to public
  using (public.is_admin() OR student_id = auth.uid() OR (EXISTS ( SELECT 1
       FROM public.users p
      WHERE p.id = auth.uid() AND p.linked_student_id = subject_fee_payments.student_id)));

create policy "subject fee payments write" on public.subject_fee_payments
  for all to public
  using (public.is_admin())
  with check (public.is_admin());

-- subject_fee_rates

create policy "subject fee rates select" on public.subject_fee_rates
  for select to public
  using (school_id = public.my_school_id());

create policy "subject fee rates write" on public.subject_fee_rates
  for all to public
  using (public.is_admin())
  with check (public.is_admin());

-- submissions

create policy "submissions insert" on public.submissions
  for insert to public
  with check (school_id = public.my_school_id() AND (student_id = auth.uid() OR (EXISTS ( SELECT 1
       FROM public.assignments a
      WHERE a.id = submissions.assignment_id AND a.teacher_id = auth.uid())) OR public.is_admin()));

create policy "submissions select" on public.submissions
  for select to public
  using (school_id = public.my_school_id() AND (student_id = auth.uid() OR (EXISTS ( SELECT 1
       FROM public.assignments a
      WHERE a.id = submissions.assignment_id AND a.teacher_id = auth.uid())) OR public.is_admin() OR (EXISTS ( SELECT 1
       FROM public.users p
      WHERE p.id = auth.uid() AND p.linked_student_id = submissions.student_id))));

create policy "submissions update" on public.submissions
  for update to public
  using (school_id = public.my_school_id() AND (student_id = auth.uid() OR (EXISTS ( SELECT 1
       FROM public.assignments a
      WHERE a.id = submissions.assignment_id AND a.teacher_id = auth.uid())) OR public.is_admin()));

-- teacher_grading_defaults

create policy "grading defaults insert" on public.teacher_grading_defaults
  for insert to public
  with check (teacher_id = auth.uid());

create policy "grading defaults select" on public.teacher_grading_defaults
  for select to public
  using (teacher_id = auth.uid() OR public.is_admin());

create policy "grading defaults update" on public.teacher_grading_defaults
  for update to public
  using (teacher_id = auth.uid())
  with check (teacher_id = auth.uid());

-- users

create policy "admins can delete users" on public.users
  for delete to public
  using (public.is_admin() AND school_id = public.my_school_id());

create policy "users select own school" on public.users
  for select to authenticated
  using (public.is_owner() OR school_id = public.my_school_id() AND (id = auth.uid() OR (role = ANY (ARRAY['teacher'::text, 'admin'::text])) OR public.is_admin() OR public.can_see_user(id)));

create policy "users update own" on public.users
  for update to public
  using (id = auth.uid())
  with check (id = auth.uid());

-- Privileges ------------------------------------------------------------------
-- Supabase grants anon, authenticated and service_role everything on new tables and
-- functions in public; these grants make that explicit. RLS decides which rows each
-- role can touch. The exception is public.users: clients can update only their own
-- office hours there, so nobody can rewrite their role links (e.g. linked_student_id).

grant all on all tables in schema public to anon, authenticated, service_role;
grant execute on all functions in schema public to anon, authenticated, service_role;
revoke update on table public.users from anon, authenticated;
grant update (office_hours_start, office_hours_end) on table public.users to authenticated;

-- Realtime --------------------------------------------------------------------

alter publication supabase_realtime add table
  public.announcements,
  public.assignments,
  public.attendance_records,
  public.class_enrollments,
  public.class_section_periods,
  public.class_sections,
  public.classes,
  public.exam_grades,
  public.exam_weight_overrides,
  public.exams,
  public.fee_assignments,
  public.fee_item_payments,
  public.fee_plan_items,
  public.fee_plans,
  public.fee_settings,
  public.grade_fee_payments,
  public.grade_fee_rates,
  public.messages,
  public.quiz_attempts,
  public.quiz_weight_overrides,
  public.quizzes,
  public.school_features,
  public.subject_catalog,
  public.subject_fee_enrollments,
  public.subject_fee_payments,
  public.subject_fee_rates,
  public.submissions,
  public.teacher_grading_defaults,
  public.users;
