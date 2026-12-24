---
name: health_ingest
x-exist-project: automation
machine:
  description: Keep each health payload a phone posts (Health Connect and screen time, through Life Dashboard) as received in workspace/.health/raw/, normalize it into the health database (services/health) for Grafana, and write daily summaries to workspace/.health/.
  data:
    workspace: {type: string, default: /workspace}
    # true: no new payload; every raw file read into the database again, in order (after a
    # better normalizer, or into an empty database).
    reingest: {type: bool, default: false}
  initial: ingest
  states:
    ingest:
      invoke: ingest
      transitions: {done: done}
    done: {final: true}
    failed: {final: true}
state:
  README.md: |
    health_ingest's summaries, for the automation API's read endpoints (/health/recent,
    /health/day/{date}): copies of workspace/.health/recent.md and daily/<date>.md.
x-exist-endpoints:
  # The phone's webhook. Its own secret, AUTOMATION_HEALTH_SECRET in
  # services/automation/.env, so the phone holds a key that can post health data and
  # nothing else. An app that takes only a URL posts to /health/ingest/<that secret>,
  # which Caddy turns into this (hosting/caddy).
  - path: /health/ingest
    body: required
    secret_env: AUTOMATION_HEALTH_SECRET
    message:
      machine: health_ingest
  # The last 7 days and the last 24 hours, as Markdown: for agents and Open WebUI.
  - path: /health/recent
    mcp: true
    action: read
    read: {machine: health_ingest, path: "recent.md"}
  # One day's summary, YYYY-MM-DD in the phone's time zone.
  - path: /health/day/{date}
    mcp: true
    action: read
    patterns: {date: "\\d{4}-\\d{2}-\\d{2}"}
    read: {machine: health_ingest, path: "daily/{{date}}.md"}
scripts:
  ingest.sh: |
    #!/usr/bin/env bash
    # health_ingest's ingest: the message body, as the phone sent it, is written once to
    # .health/raw/<date>/<time>-<run>.json (.txt when it is not JSON) and never rewritten.
    # A JSON payload is then read into the health database by lib/health/load.sql, which
    # keeps every record: heart rate, steps, sleep and its stages, exercise, the app's
    # daily totals, screen time by app and by 15 minutes, and any array it does not know
    # in other_records. A record sent again (the app re-sends history) replaces itself.
    # Last, .health/daily/<date>.md and .health/recent.md are written from the database.
    #
    #   curl -X POST https://automation.<domain>/health/ingest \
    #     -H "Authorization: Bearer $AUTOMATION_HEALTH_SECRET" --data-binary @payload.json
    #   echo | decree emit --machine health_ingest --param reingest=true   # every raw file again
    set -euo pipefail
    ws="$DECREE_DATA_WORKSPACE"
    health="${ws}/.health"
    lib=".decree/lib/health"
    run="$(basename "$DECREE_RUN_DIR")"
    : "${HEALTH_POSTGRES_PASSWORD:?the health database is not set up (services/health: EXIST_IS_SERVICES_HEALTH=true)}"
    export PGHOST="${HEALTH_POSTGRES_HOST:-health-postgres}" PGUSER=health PGDATABASE=health PGPASSWORD="$HEALTH_POSTGRES_PASSWORD"
    sql() { psql -X -q -v ON_ERROR_STOP=1 "$@"; }
    sql -f "${lib}/schema.sql"

    # load <raw file>: one payload into the database, under the run that took it.
    load() {
        local raw="$1" id
        id="$(basename "$raw")"; id="${id#*-}"; id="${id%.*}"
        [ "${raw##*.}" = json ] || { echo "health_ingest: ${raw#"${ws}"/} is not JSON; kept raw only"; return 0; }
        # COPY's text format reads a backslash as an escape: each is doubled.
        jq -c . "$raw" | sed 's/\\/\\\\/g' |
            sql -v pid="$id" -v raw_path="${raw#"${ws}"/}" -v bytes="$(wc -c <"$raw")" -f "${lib}/load.sql"
    }

    if [ "${DECREE_DATA_REINGEST:-false}" = true ]; then
        n=0
        while IFS= read -r raw; do load "$raw"; n=$((n + 1)); done < <(find "${health}/raw" -type f | sort)
        echo "health_ingest: read ${n} raw payloads again"
    else
        day="$(date -u +%F)"
        mkdir -p "${health}/raw/${day}"
        # Everything after the message's frontmatter, byte for byte.
        body="${DECREE_RUN_DIR}/body"
        awk 'NR == 1 && /^---$/ {f = 1; next} f && /^---$/ {f = 0; started = 1; next} started || !f' "$DECREE_MESSAGE" >"$body"
        ext=txt
        jq -e . "$body" >/dev/null 2>&1 && ext=json
        # A retry finds its raw file already written.
        raw="$(find "${health}/raw" -name "*-${run}.*" -print -quit)"
        if [ -z "$raw" ]; then
            raw="${health}/raw/${day}/$(date -u +%H%M%S)-${run}.${ext}"
            cp "$body" "$raw"
        fi
        echo "health_ingest: $(wc -c <"$raw") bytes kept as ${raw#"${ws}"/}"
        load "$raw"
    fi
    sql -At -c "SELECT format('health_ingest: %s heart rate readings, %s step records, %s sleep sessions, %s exercises, %s days of screen time', (SELECT count(*) FROM heart_rate), (SELECT count(*) FROM steps), (SELECT count(*) FROM sleep), (SELECT count(*) FROM exercise), (SELECT count(*) FROM screen_time))"

    # ── the summaries ─────────────────────────────────────────────────────────────
    state=".decree/machines/health_ingest/state"
    mkdir -p "${health}/daily" "${state}/daily"
    row() { awk -F '\t' -v OFS=' | ' '{ $1 = $1; print "| " $0 " |" }'; }
    head_row='| Day | Heart rate min / avg / max | Readings | Steps | Sleep | Deep / light / REM / awake | Exercise | Screen time |'
    rule='|---|---|---|---|---|---|---|---|'
    days="$(sql -At -F $'\t' -f "${lib}/daily.sql")"
    while IFS=$'\t' read -r d rest; do
        [ -n "$d" ] || continue
        f="${health}/daily/${d}.md"
        new="$(printf '# Health, %s\n\n%s\n%s\n%s\n' "$d" "$head_row" "$rule" "$(printf '%s\t%s\n' "$d" "$rest" | row)")"
        [ -f "$f" ] && [ "$(cat "$f")" = "$new" ] || printf '%s\n' "$new" >"$f"
        cp "$f" "${state}/daily/${d}.md"
    done <<<"$days"
    {
        echo "# Health, recent"
        echo
        sql -At -c "SELECT 'Updated ' || to_char(now() AT TIME ZONE health_tz(), 'YYYY-MM-DD HH24:MI') || ' (' || health_tz() || '). Newest heart rate: ' || coalesce((SELECT round(bpm) || ' bpm at ' || to_char(time AT TIME ZONE health_tz(), 'YYYY-MM-DD HH24:MI') FROM heart_rate ORDER BY time DESC LIMIT 1), 'none') || '.'"
        echo
        echo "## Last 24 hours"
        echo
        sql -At -F $'\t' -c "SELECT 'Heart rate', coalesce(min(round(bpm)) || ' / ' || round(avg(bpm)) || ' / ' || max(round(bpm)) || ' bpm (min / avg / max), ' || count(*) || ' readings', 'no readings') FROM heart_rate WHERE time > now() - interval '24 hours'
            UNION ALL SELECT 'Steps', coalesce(sum(count), 0)::text FROM steps WHERE start_time > now() - interval '24 hours'" |
            awk -F '\t' '{ print "- " $1 ": " $2 }'
        echo
        echo "## Last 7 days"
        echo
        echo "$head_row"
        echo "$rule"
        head -n 7 <<<"$days" | row
    } >"${health}/recent.md"
    cp "${health}/recent.md" "${state}/recent.md"
    echo "health_ingest: wrote .health/recent.md and $(wc -l <<<"$days") daily summaries"
x-exist-lib:
  health/schema.sql: |
    -- The health database: every record a payload holds, one table per kind. Idempotent:
    -- health_ingest runs it before each load. health_reader (Grafana) may only SELECT.
    CREATE TABLE IF NOT EXISTS payloads (
      id text PRIMARY KEY,                     -- the decree run that took it
      received_at timestamptz NOT NULL DEFAULT now(),
      raw_path text NOT NULL,                  -- workspace-relative: .health/raw/...
      bytes integer NOT NULL,
      source text,                             -- health_connect, screen_time, ...
      sequence integer,
      sent_at timestamptz,
      timezone text,
      device text,
      app_version text,
      test boolean NOT NULL DEFAULT false,
      diagnostics jsonb,                       -- the app's _diagnostics: what it read, per kind
      outside_window jsonb,                    -- records_outside_window: what it held back
      body jsonb NOT NULL
    );
    CREATE TABLE IF NOT EXISTS heart_rate (
      uuid text PRIMARY KEY, time timestamptz NOT NULL, bpm numeric NOT NULL,
      source text, payload text NOT NULL REFERENCES payloads (id));
    CREATE INDEX IF NOT EXISTS heart_rate_time ON heart_rate (time);
    CREATE TABLE IF NOT EXISTS steps (
      uuid text PRIMARY KEY, start_time timestamptz NOT NULL, end_time timestamptz,
      count integer NOT NULL, source text, payload text NOT NULL REFERENCES payloads (id));
    CREATE INDEX IF NOT EXISTS steps_start ON steps (start_time);
    -- A session gives its end and length; start is end minus length.
    CREATE TABLE IF NOT EXISTS sleep (
      uuid text PRIMARY KEY, start_time timestamptz, end_time timestamptz NOT NULL,
      duration_seconds integer, source text, payload text NOT NULL REFERENCES payloads (id));
    CREATE TABLE IF NOT EXISTS sleep_stages (
      sleep_uuid text NOT NULL REFERENCES sleep (uuid) ON DELETE CASCADE, stage text NOT NULL,
      start_time timestamptz NOT NULL, end_time timestamptz, duration_seconds integer,
      PRIMARY KEY (sleep_uuid, start_time));
    CREATE TABLE IF NOT EXISTS exercise (
      uuid text PRIMARY KEY, type text, name text, title text, start_time timestamptz NOT NULL,
      end_time timestamptz, duration_seconds integer, source text,
      payload text NOT NULL REFERENCES payloads (id));
    -- The app's own totals for a day.
    CREATE TABLE IF NOT EXISTS daily_totals (
      date date NOT NULL, source text NOT NULL, steps integer, total_calories numeric,
      payload text NOT NULL REFERENCES payloads (id), PRIMARY KEY (date, source));
    CREATE TABLE IF NOT EXISTS screen_time (
      date date PRIMARY KEY, total_minutes numeric, slot_minutes integer,
      payload text NOT NULL REFERENCES payloads (id));
    CREATE TABLE IF NOT EXISTS screen_time_apps (
      date date NOT NULL, package text NOT NULL, name text, minutes numeric,
      last_used timestamptz, PRIMARY KEY (date, package));
    -- package '' is the slot's own total.
    CREATE TABLE IF NOT EXISTS screen_time_slots (
      start_time timestamptz NOT NULL, package text NOT NULL, minutes numeric,
      PRIMARY KEY (start_time, package));
    -- Any array of records this does not know yet, kept whole until it is given a table.
    CREATE TABLE IF NOT EXISTS other_records (
      payload text NOT NULL REFERENCES payloads (id), key text NOT NULL, n integer NOT NULL,
      record jsonb NOT NULL, PRIMARY KEY (payload, key, n));

    -- The phone's time zone, from its newest payload: what a "day" is.
    CREATE OR REPLACE FUNCTION health_tz() RETURNS text LANGUAGE sql STABLE AS $$
      SELECT coalesce((SELECT timezone FROM payloads WHERE timezone IS NOT NULL
                       ORDER BY received_at DESC LIMIT 1), 'UTC') $$;

    CREATE OR REPLACE FUNCTION health_normalize(pid text) RETURNS void LANGUAGE plpgsql AS $$
    DECLARE b jsonb;
    BEGIN
      SELECT body INTO b FROM payloads WHERE id = pid;
      IF jsonb_typeof(b) <> 'object' THEN RETURN; END IF;

      INSERT INTO heart_rate (uuid, time, bpm, source, payload)
      SELECT coalesce(e->>'uuid', md5(e::text)), (e->>'time')::timestamptz, (e->>'bpm')::numeric, e->>'source', pid
      FROM jsonb_array_elements(coalesce(b->'heart_rate', '[]')) e
      WHERE e ? 'time' AND e ? 'bpm'
      ON CONFLICT (uuid) DO UPDATE SET time = excluded.time, bpm = excluded.bpm, source = excluded.source, payload = excluded.payload;

      INSERT INTO steps (uuid, start_time, end_time, count, source, payload)
      SELECT coalesce(e->>'uuid', md5(e::text)), (e->>'start_time')::timestamptz, (e->>'end_time')::timestamptz, (e->>'count')::integer, e->>'source', pid
      FROM jsonb_array_elements(coalesce(b->'steps', '[]')) e
      WHERE e ? 'start_time' AND e ? 'count'
      ON CONFLICT (uuid) DO UPDATE SET start_time = excluded.start_time, end_time = excluded.end_time, count = excluded.count, source = excluded.source, payload = excluded.payload;

      INSERT INTO sleep (uuid, start_time, end_time, duration_seconds, source, payload)
      SELECT coalesce(e->>'uuid', md5(e::text)),
             coalesce((e->>'session_start_time')::timestamptz, (e->>'start_time')::timestamptz,
                      (e->>'session_end_time')::timestamptz - make_interval(secs => (e->>'duration_seconds')::numeric)),
             coalesce((e->>'session_end_time')::timestamptz, (e->>'end_time')::timestamptz),
             (e->>'duration_seconds')::integer, e->>'source', pid
      FROM jsonb_array_elements(coalesce(b->'sleep', '[]')) e
      WHERE e ? 'session_end_time' OR e ? 'end_time'
      ON CONFLICT (uuid) DO UPDATE SET start_time = excluded.start_time, end_time = excluded.end_time, duration_seconds = excluded.duration_seconds, source = excluded.source, payload = excluded.payload;
      -- A session sent again brings its stages whole.
      DELETE FROM sleep_stages WHERE sleep_uuid IN (SELECT e->>'uuid' FROM jsonb_array_elements(coalesce(b->'sleep', '[]')) e);
      INSERT INTO sleep_stages (sleep_uuid, stage, start_time, end_time, duration_seconds)
      SELECT coalesce(e->>'uuid', md5(e::text)), s->>'stage', (s->>'start_time')::timestamptz, (s->>'end_time')::timestamptz, (s->>'duration_seconds')::integer
      FROM jsonb_array_elements(coalesce(b->'sleep', '[]')) e, jsonb_array_elements(coalesce(e->'stages', '[]')) s
      WHERE s ? 'start_time'
      ON CONFLICT DO NOTHING;

      INSERT INTO exercise (uuid, type, name, title, start_time, end_time, duration_seconds, source, payload)
      SELECT coalesce(e->>'uuid', md5(e::text)), e->>'type', e->>'name', e->>'title', (e->>'start_time')::timestamptz, (e->>'end_time')::timestamptz, (e->>'duration_seconds')::integer, e->>'source', pid
      FROM jsonb_array_elements(coalesce(b->'exercise', '[]')) e
      WHERE e ? 'start_time'
      ON CONFLICT (uuid) DO UPDATE SET type = excluded.type, name = excluded.name, title = excluded.title, start_time = excluded.start_time, end_time = excluded.end_time, duration_seconds = excluded.duration_seconds, source = excluded.source, payload = excluded.payload;

      INSERT INTO daily_totals (date, source, steps, total_calories, payload)
      SELECT (e->>'date')::date, coalesce(b->>'source', ''), (e->>'steps')::integer, (e->>'total_calories')::numeric, pid
      FROM jsonb_array_elements(coalesce(b->'daily_totals', '[]')) e
      WHERE e ? 'date'
      ON CONFLICT (date, source) DO UPDATE SET steps = excluded.steps, total_calories = excluded.total_calories, payload = excluded.payload;

      -- A day of screen time sent again replaces that day's apps and slots whole.
      DELETE FROM screen_time_apps WHERE date IN (SELECT (e->>'date')::date FROM jsonb_array_elements(coalesce(b->'screen_time', '[]')) e);
      DELETE FROM screen_time_slots WHERE (start_time AT TIME ZONE coalesce(b->>'timezone', 'UTC'))::date
        IN (SELECT (e->>'date')::date FROM jsonb_array_elements(coalesce(b->'screen_time', '[]')) e);
      INSERT INTO screen_time (date, total_minutes, slot_minutes, payload)
      SELECT (e->>'date')::date, (e->>'total_screen_time_minutes')::numeric, (e->>'slot_minutes')::integer, pid
      FROM jsonb_array_elements(coalesce(b->'screen_time', '[]')) e
      WHERE e ? 'date'
      ON CONFLICT (date) DO UPDATE SET total_minutes = excluded.total_minutes, slot_minutes = excluded.slot_minutes, payload = excluded.payload;
      INSERT INTO screen_time_apps (date, package, name, minutes, last_used)
      SELECT (e->>'date')::date, a->>'package', a->>'name', (a->>'minutes')::numeric, (a->>'last_used')::timestamptz
      FROM jsonb_array_elements(coalesce(b->'screen_time', '[]')) e, jsonb_array_elements(coalesce(e->'apps', '[]')) a
      WHERE a ? 'package'
      ON CONFLICT (date, package) DO UPDATE SET name = excluded.name, minutes = excluded.minutes, last_used = excluded.last_used;
      INSERT INTO screen_time_slots (start_time, package, minutes)
      SELECT (s->>'start')::timestamptz, '', (s->>'minutes')::numeric
      FROM jsonb_array_elements(coalesce(b->'screen_time', '[]')) e, jsonb_array_elements(coalesce(e->'slots', '[]')) s
      WHERE s ? 'start'
      UNION ALL
      SELECT (s->>'start')::timestamptz, a->>'package', (a->>'minutes')::numeric
      FROM jsonb_array_elements(coalesce(b->'screen_time', '[]')) e, jsonb_array_elements(coalesce(e->'slots', '[]')) s,
           jsonb_array_elements(coalesce(s->'apps', '[]')) a
      WHERE s ? 'start' AND a ? 'package'
      ON CONFLICT (start_time, package) DO UPDATE SET minutes = excluded.minutes;

      DELETE FROM other_records WHERE payload = pid;
      INSERT INTO other_records (payload, key, n, record)
      SELECT pid, k.key, r.n, r.record
      FROM jsonb_each(b) k, jsonb_array_elements(k.value) WITH ORDINALITY r (record, n)
      WHERE jsonb_typeof(k.value) = 'array'
        AND k.key NOT IN ('heart_rate', 'steps', 'sleep', 'exercise', 'daily_totals', 'screen_time');
    END $$;

    -- One row a day, in the phone's time zone: what the summaries and a first Grafana panel read.
    CREATE OR REPLACE VIEW daily AS
    WITH hr AS (
      SELECT (time AT TIME ZONE health_tz())::date AS day, min(bpm) AS hr_min, avg(bpm) AS hr_avg, max(bpm) AS hr_max, count(*) AS hr_readings
      FROM heart_rate GROUP BY 1),
    st AS (SELECT (start_time AT TIME ZONE health_tz())::date AS day, sum(count) AS steps FROM steps GROUP BY 1),
    tot AS (SELECT date AS day, max(steps) AS steps, max(total_calories) AS calories FROM daily_totals GROUP BY 1),
    -- A night counts for the day it ends on.
    sl AS (
      SELECT (s.end_time AT TIME ZONE health_tz())::date AS day,
             sum(g.duration_seconds) FILTER (WHERE g.stage <> 'awake') / 60.0 AS sleep_min,
             sum(g.duration_seconds) FILTER (WHERE g.stage = 'deep') / 60.0 AS deep_min,
             sum(g.duration_seconds) FILTER (WHERE g.stage = 'light') / 60.0 AS light_min,
             sum(g.duration_seconds) FILTER (WHERE g.stage = 'rem') / 60.0 AS rem_min,
             sum(g.duration_seconds) FILTER (WHERE g.stage = 'awake') / 60.0 AS awake_min
      FROM sleep s JOIN sleep_stages g ON g.sleep_uuid = s.uuid GROUP BY 1),
    sl0 AS (SELECT (end_time AT TIME ZONE health_tz())::date AS day, sum(duration_seconds) / 60.0 AS sleep_min FROM sleep GROUP BY 1),
    ex AS (SELECT (start_time AT TIME ZONE health_tz())::date AS day, sum(duration_seconds) / 60.0 AS exercise_min, string_agg(DISTINCT coalesce(title, name), ', ') AS exercises FROM exercise GROUP BY 1),
    sc AS (SELECT date AS day, total_minutes AS screen_min FROM screen_time),
    days AS (SELECT day FROM hr UNION SELECT day FROM st UNION SELECT day FROM tot UNION SELECT day FROM sl0 UNION SELECT day FROM ex UNION SELECT day FROM sc)
    SELECT d.day, hr.hr_min, round(hr.hr_avg, 1) AS hr_avg, hr.hr_max, coalesce(hr.hr_readings, 0) AS hr_readings,
           coalesce(tot.steps, st.steps) AS steps, tot.calories,
           round(coalesce(sl.sleep_min, sl0.sleep_min)) AS sleep_min,
           round(sl.deep_min) AS deep_min, round(sl.light_min) AS light_min, round(sl.rem_min) AS rem_min, round(sl.awake_min) AS awake_min,
           round(ex.exercise_min) AS exercise_min, ex.exercises, sc.screen_min
    FROM days d
    LEFT JOIN hr USING (day) LEFT JOIN st USING (day) LEFT JOIN tot USING (day) LEFT JOIN sl USING (day)
    LEFT JOIN sl0 USING (day) LEFT JOIN ex USING (day) LEFT JOIN sc USING (day);

    -- Grafana's login: read-only, its password from HEALTH_READER_PASSWORD.
    \getenv reader_password HEALTH_READER_PASSWORD
    SELECT 'CREATE ROLE health_reader LOGIN' WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'health_reader') \gexec
    SELECT format('ALTER ROLE health_reader LOGIN PASSWORD %L', :'reader_password') WHERE length(:'reader_password') > 0 \gexec
    GRANT CONNECT ON DATABASE health TO health_reader;
    GRANT USAGE ON SCHEMA public TO health_reader;
    GRANT SELECT ON ALL TABLES IN SCHEMA public TO health_reader;
    ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO health_reader;
  health/load.sql: |
    -- One payload, on stdin as one line of JSON, into payloads, then into its tables.
    -- psql -v pid=<run> -v raw_path=<.health/raw/...> -v bytes=<n> -f load.sql
    CREATE TEMP TABLE staging (body jsonb);
    \copy staging (body) FROM pstdin
    INSERT INTO payloads (id, raw_path, bytes, source, sequence, sent_at, timezone, device, app_version, test, diagnostics, outside_window, body)
    SELECT :'pid', :'raw_path', :bytes, body->>'source', (body->>'sequence')::integer, (body->>'timestamp')::timestamptz,
           body->>'timezone', body->>'device', body->>'app_version', coalesce((body->>'test')::boolean, false),
           body->'_diagnostics', body->'records_outside_window', body
    FROM staging
    ON CONFLICT (id) DO UPDATE SET raw_path = excluded.raw_path, bytes = excluded.bytes, source = excluded.source,
      sequence = excluded.sequence, sent_at = excluded.sent_at, timezone = excluded.timezone, device = excluded.device,
      app_version = excluded.app_version, test = excluded.test, diagnostics = excluded.diagnostics,
      outside_window = excluded.outside_window, body = excluded.body;
    \o /dev/null
    SELECT health_normalize(:'pid');
  health/daily.sql: |
    -- The days, newest first, as the summary table's cells (tab-separated).
    SELECT day,
           coalesce(round(hr_min) || ' / ' || round(hr_avg) || ' / ' || round(hr_max) || ' bpm', '-'),
           hr_readings,
           coalesce(steps::text, '-'),
           coalesce(floor(sleep_min / 60) || 'h ' || lpad((sleep_min::int % 60)::text, 2, '0') || 'm', '-'),
           coalesce(deep_min || ' / ' || light_min || ' / ' || coalesce(rem_min, 0) || ' / ' || coalesce(awake_min, 0) || ' min', '-'),
           coalesce(exercise_min || ' min (' || exercises || ')', '-'),
           coalesce(round(screen_min) || ' min', '-')
    FROM daily ORDER BY day DESC;
---
# health_ingest

Keep each health payload a phone posts as received in `workspace/.health/raw/`, normalize it
into the health database (`services/health`) for Grafana, and write a summary for each day,
`workspace/.health/daily/<date>.md`, and the last week, `workspace/.health/recent.md`. `.health`
is hidden, so search never indexes it. The automation API serves the summaries at
`/health/recent` and `/health/day/{date}`.
