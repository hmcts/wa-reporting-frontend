-- One-time cleanup for a stale snapshot.
--
-- Run this script manually against the TM database with client autocommit enabled.
-- Do not run it inside an explicit transaction because
-- analytics.cleanup_snapshot_partitions() commits internally.
-- Set the snapshot ID once here before running the script.
--
-- If execution fails after acquiring the advisory lock, disconnect the
-- session or run the pg_advisory_unlock() statement at the end manually.

SET cleanup_stale_snapshot.snapshot_id = '10882';
SET lock_timeout = '30min';

SELECT pg_advisory_lock(hashtext('analytics_run_snapshot_refresh_batch_lock'));

DO $$
DECLARE
  stale_snapshot_id CONSTANT BIGINT := current_setting('cleanup_stale_snapshot.snapshot_id')::BIGINT;
BEGIN
  IF EXISTS (
    SELECT 1
    FROM analytics.snapshot_state
    WHERE singleton_id = TRUE
      AND (
        published_snapshot_id = stale_snapshot_id
        OR in_progress_snapshot_id = stale_snapshot_id
      )
  ) THEN
    RAISE EXCEPTION 'Snapshot % is published or in progress and cannot be cleaned up', stale_snapshot_id;
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM analytics.snapshot_batches
    WHERE snapshot_id = stale_snapshot_id
      AND status = 'running'
      AND completed_at IS NULL
  ) THEN
    RAISE EXCEPTION 'Snapshot % is not an incomplete running snapshot', stale_snapshot_id;
  END IF;
END;
$$;

CALL analytics.cleanup_snapshot_partitions(
  current_setting('cleanup_stale_snapshot.snapshot_id')::BIGINT
);

DO $$
DECLARE
  stale_snapshot_id CONSTANT BIGINT := current_setting('cleanup_stale_snapshot.snapshot_id')::BIGINT;
BEGIN
  IF EXISTS (
    SELECT 1
    FROM analytics.snapshot_partition_catalog(stale_snapshot_id)
    WHERE to_regclass(format('analytics.%I', partition_name)) IS NOT NULL
  ) OR EXISTS (
    SELECT 1
    FROM analytics.snapshot_batches
    WHERE snapshot_id = stale_snapshot_id
  ) THEN
    RAISE EXCEPTION 'Snapshot % cleanup did not complete', stale_snapshot_id;
  END IF;
END;
$$;

SELECT pg_advisory_unlock(hashtext('analytics_run_snapshot_refresh_batch_lock'));

RESET lock_timeout;
RESET cleanup_stale_snapshot.snapshot_id;
