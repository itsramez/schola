# Schola

A school management app that runs many schools from one deployment. Each school has its own admins, teachers, students and parents. A platform owner oversees every school and turns features on or off for each one.

Built with React 19, TypeScript, Vite and Tailwind CSS, on Supabase (auth, Postgres with row level security, realtime and edge functions).

## Who uses it

| Role | What they get |
|---|---|
| Owner | Every school, and feature switches for each school (gradebook, sections, fees) |
| Admin | People, subjects and classes, calendar, attendance, fees, announcements, insights, messages |
| Teacher | Assignments, quizzes and exams with grading, insights, announcements, messages with office hours |
| Student | Agenda, classes, assignments, quizzes, school news, calendar, messages |
| Parent | Their child's progress, attendance and fees, and messages |

## Running it

You need Node.js 20.19+ or 22.12+, and npm.

```bash
npm install
npm run dev
```

Then open http://localhost:5173.

### Demo mode and real mode

- **Demo mode** is what you get with no Supabase settings. The app runs on sample data from `src/data/mockData.ts`. There's no sign-in: a role switcher in the header lets you view the app as any role. Changes are kept in your browser's localStorage.
- **Real mode** turns on when `.env.local` has your Supabase project's URL and anon key. People sign in, and the data lives in Supabase. Row level security limits each person to their own school and classes.

To use real mode:

1. Copy `.env.local.example` to `.env.local`.
2. Fill in both values from your Supabase project (Project Settings → API).
3. Set up the database and edge functions as described below.
4. Restart `npm run dev`.

## Database

The schema is kept as migrations in `supabase/migrations/`. The first one, `20261221034740_baseline.sql`, is the full schema as of December 2026, generated from the live database. It covers tables, policies, functions, triggers, privileges and realtime. `supabase/archive/` holds the older hand-applied SQL files, kept only for their history. Don't run them.

Use the [Supabase CLI](https://supabase.com/docs/guides/cli), logged in (`supabase login`) and linked to the project (`supabase link --project-ref <ref>`):

```bash
supabase migration new describe_the_change   # creates supabase/migrations/<timestamp>_describe_the_change.sql
supabase db push                             # applies migrations the project doesn't have yet
supabase migration list                      # compares local and remote history
```

On a new, empty project, `supabase db push` builds the whole schema from the baseline. Make every schema change in a new migration, not in the dashboard, so the repo stays the record of the database.

## Edge functions

Creating or deleting someone else's login needs the service-role key, so it runs in edge functions in `supabase/functions/`:

| Function | Used by | What it does |
|---|---|---|
| `create-school-user` | Admins, from People | Creates a login and profile in the admin's school |
| `delete-school-user` | Admins, from People | Deletes a login and profile in the admin's school |
| `create-school` | Platform operator | Creates a school and its first admin |
| `create-owner` | Platform operator | Creates the platform owner's login |

Deploy each one with `supabase functions deploy <name>`.

The app doesn't call the two operator functions. They check a shared secret:

- Set it with `supabase secrets set PLATFORM_PROVISION_SECRET=<value>`.
- Send it in an `x-provision-secret` header.
- The comment at the top of each function's file shows an example request.

To start from scratch:

1. Create the owner with `create-owner`.
2. Create a school with `create-school`.
3. Sign in as that school's admin and add people from People.

## Scripts

| Command | What it does |
|---|---|
| `npm run dev` | Starts the dev server |
| `npm run build` | Type-checks, then builds to `dist/` |
| `npm run lint` | Lints with oxlint |
| `npm run preview` | Serves the production build |

## Project layout

| Path | Contents |
|---|---|
| `src/pages/` | One file per screen |
| `src/components/` | Shared UI |
| `src/store/` | App state: sign-in (`AuthContext`), school data for the signed-in person (`AppDataContext`), messaging (`MessagingContext`) |
| `src/services/` | Supabase queries |
| `src/data/mockData.ts` | Demo-mode sample data |
| `supabase/` | Migrations, edge functions and CLI config |

## Good to know

- The quick-login buttons on the login page sign in to shared demo accounts. They're defined in `QUICK_LOGINS` in `src/pages/Login.tsx`.
- On Supabase's free plan, a project pauses after about a week without activity. Restore it from the Supabase dashboard; the app can't connect until you do.
