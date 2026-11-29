-- Pin the search path of the date and format helpers from the first
-- migration (Supabase security advisor: function_search_path_mutable).
-- Their bodies only call private.* by full name and Postgres built-ins, so an
-- empty search path changes nothing in what they return.
alter function private.now() set search_path = '';
alter function private.tz() set search_path = '';
alter function private.local_date(timestamptz) set search_path = '';
alter function private.today() set search_path = '';
alter function private.at_local(date, time) set search_path = '';
alter function private.day_end(date) set search_path = '';
alter function private.norm_name(text) set search_path = '';
alter function private.nth_due(public.frequency, date, integer) set search_path = '';
alter function private.rwf(bigint) set search_path = '';
alter function private.short_date(date) set search_path = '';
