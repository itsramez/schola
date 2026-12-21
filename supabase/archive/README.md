# Archived SQL files

These are the database changes that were applied by hand (in the Supabase SQL editor or with `supabase db query`) before the project used `supabase/migrations/`. The order they ran in wasn't recorded.

**Don't run them.** Everything they did is in [`../migrations/20261221034740_baseline.sql`](../migrations/20261221034740_baseline.sql), which was generated from the live database and checked against it object by object. The live database also had objects that never appeared in these files (the `users` table, `is_admin()`), so the baseline, not this folder, is the record of the schema.

They're kept for their history: comments explaining why each change was made, and rollback notes in the two most recent ones, `announcements_audience_rls_migration.sql` and `users_privacy_migration.sql`.
