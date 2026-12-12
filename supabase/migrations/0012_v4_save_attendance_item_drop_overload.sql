-- Remove 9-arg overload left beside 10-arg save_attendance_item (ambiguous RPC).

drop function if exists public.save_attendance_item(
  uuid,
  date,
  uuid,
  numeric,
  text,
  text,
  text,
  bigint,
  timestamptz
);