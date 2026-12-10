# Changelog

All notable changes to `soot_admin` are documented here. The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and
the project adheres to semantic versioning.

## [Unreleased]

### Changed — unquarantine
- `soot_core`'s `unquarantine` now returns a device that never enrolled
  to `:bootstrapped` instead of `:operational`. The Unquarantine
  control reports "Device <serial> released from quarantine." (it said
  "back in operation", which is not true of a bootstrapped device).

### Changed — a dense layout, one stylesheet
- The generated shell is a 36 px bar across the top (tabs, user, sign
  out) with the page below it using the whole window; the 14 rem
  sidebar is gone. Table pages give their table the rest of the height:
  filters above, page controls below, rows scrolling in between under a
  header that stays in view. A wide table scrolls sideways inside its
  own box, with its column of row buttons kept in view.
- All styling is in `priv/soot_admin.css`, which the installer imports
  into the app's `assets/css/app.css`. The components, the Cinder theme
  and the generated files emit only `soot-*` class names; the Tailwind
  utility classes they used to carry are gone (those in the library
  were never built into a generated app's CSS, which only scans its own
  sources and the dependencies it names). The stylesheet is plain CSS,
  takes background and text colour from the app's daisyUI theme where
  there is one (so it follows the light/dark switch of a `phx.new` 1.8
  app) and `prefers-color-scheme` otherwise. Colour is used for status
  and chart series only.
- `SootAdmin.UI`: `toolbar/1`, `panel/1`, `data_table/1`, `kv/1`,
  `status/1`, `id/1`, `time/1`, `expiry/1`, `note/1`, `empty/1`, the
  shared pieces every page is built from.
- `SootAdmin.Theme`, a Cinder theme (`use Cinder.Theme`) mapping the
  table parts to the stylesheet's classes, with sort arrows drawn in
  CSS. Every `table/1` takes `theme`.
- Column specs carry `:format` (`:id`, `:id_wide`, `:mono`, `:status`,
  `:time`, `:age`, `:expiry`, `:number`): ids, serials and fingerprints
  are monospace and cut short with the whole value as text and title
  (one click selects it), states are badges, timestamps are compact UTC
  with their age, an active certificate within 30 days of expiry is
  flagged. `page_size` defaults to 50 with a 25 / 50 / 100 / 200 choice;
  sorting replaces the previous sort instead of adding to it.
- With `soot_core` and `ash_pki` from the same day (their primary reads
  now support pagination) the device, enrollment and certificate tables
  read one page at a time and show page controls; they used to load
  every row.
- Timestamps are written `2026-04-27 12:30:05` in UTC everywhere
  (telemetry rows with milliseconds), counts with thousands separators,
  byte counts as kB / MB / GB.

### Added — charts
- `SootAdmin.Chart.line/1`: a time-series line chart rendered on the
  server as SVG plus HTML labels, with no JavaScript. One point per
  time bucket at the bucket's average; lines only between neighbouring
  samples, so missing data is a gap; a min–max band for a single
  series; UTC time axis over exactly the range; the y range stated;
  values of every series on hover; an empty and an error state.
- `SootAdmin.TelemetryFeed` charts the numeric columns of a stream over
  `1h` / `6h` / `24h` / `7d` from
  `SootTelemetry.ClickHouse.Reader.series/2` (bucketed in ClickHouse:
  1 min / 5 min / 15 min / 1 h): one series for a selected device,
  otherwise a series per device for the eight devices with the most
  rows. `options/1` reads the range, columns, stream, device and row
  limit from a page's query string and `path/3` writes them back;
  `feed/1` renders them as links. With `stream:` the feed is about one
  stream and the others are only counted. `loaded_at` is no longer part
  of the feed (pass `read_at` to `feed/1`), so that an unchanged feed
  is an unchanged assign.
- `SootAdmin.SegmentChart.load/3`, `options/1` and `charts/1`: run the
  SELECT `chart_spec/2` builds, as an actor and restricted to the
  actor's tenant (`tenant_scope/2`), and draw a chart per metric in the
  segment's own buckets. `SegmentTable.table` takes `detail_path`.

### Added — device shadow
- `SootAdmin.Shadow`: `load/3`, `panel/1`, `handle_event/4`,
  `set_desired/5`, `clear_desired/4`, `send_command/6`. Desired next to
  reported with the time of the last report and whether they differ,
  from the `desired_attributes` / `reported_attributes` and the
  `command`s the application's MQTT resources declare (read through
  `ash_mqtt`, now an optional dependency). Setting a desired attribute
  goes through `SootCore.Shadows.put_desired/3` as the actor; a command
  through the application's `Mqtt.send_command/5`, for an actor who may
  read the device and create its shadow row. Without a broker
  connection the panel says so, commands are disabled and refused, and
  a desired value is stored with the answer that it was not published.

### Changed — installer
- Generates `Admin.SegmentLive` at `/admin/segments/:name`; the device
  page has the shadow panel and charts; the telemetry page shows one
  stream at a time with charts, and keeps stream, device, range,
  columns and row limit in its URL. The overview, the table pages and
  the segment page refresh on a timer; table pages do it with
  `Cinder.refresh_table(socket, id, silent: true)`, so a device that
  enrolls or is quarantined shows without a reload.
- Adds `@import "../../deps/soot_admin/priv/soot_admin.css";` to
  `assets/css/app.css` after its other imports, once, and says which
  line to add when there is no `app.css`.
- Upgrading: delete `admin_layouts.ex`, `admin_nav.ex` and
  `admin/*_live.ex` and run `mix soot_admin.install`; the README has
  the steps ("Upgrading a generated project").

### Added — see the data, act on it
- `SootAdmin.TelemetryFeed`: `load/2` and `feed/1`. Per registered
  stream: the row count, the time of the newest row and the latest rows
  (default 50) read from ClickHouse through
  `SootTelemetry.ClickHouse.Reader`, as the actor and therefore only of
  the actor's tenant. Columns come from the stream's schema; devices are
  shown by serial; optional device filter. A ClickHouse failure is
  rendered per stream.
- `SootAdmin.DeviceDetail`: `load/3` and `detail/1`. One device with
  its attributes, state, bootstrap and operational certificates, recent
  ingest sessions and latest telemetry rows.
- `SootAdmin.Actions`: runs `quarantine`, `unquarantine`, `retire` on a
  device, `revoke` (with a reason) on a certificate and `pause`,
  `resume` on a stream, as the actor; `button/1`, `confirmation/1`
  (confirm step for retire and revoke), `flash/1`, `handle_event/4`,
  `run/2`.
- `DeviceTable.table` / `EnrollmentQueue.table` take `detail_path`
  (serial links to the device page); `CertificateTable.table` takes
  `actions` (Revoke per active certificate); `Overview.dashboard` takes
  `device_path`.
- `SootAdmin.Devices`: `serials/2` and `options/2`.

### Changed — installer
- Generates `Admin.DeviceLive` at `/admin/devices/:id`. `TelemetryLive`
  renders the telemetry feed (it used to list the stream rows only) with
  a device filter in the URL (`?device=<id>`); it and `DeviceLive`
  refresh every five seconds. `CertificatesLive`, `TelemetryLive` and
  `DeviceLive` handle the `soot_admin:` action events. Device serials
  link to the device page from the device table, the enrollment queue,
  the overview and the telemetry rows.
- Run on a project that already has the `/admin` scope, it adds the
  `live` routes that are missing from the scope (it used to skip the
  router entirely), creates the page modules that do not exist, and
  prints a notice for every existing module that differs from the
  current template (it used to skip those silently).

### Upgrading a generated project
`mix deps.update soot_admin soot_telemetry`, then
`mix soot_admin.install`: this adds `Admin.DeviceLive` and its route.
The existing pages are yours and stay as they are; the installer lists
the ones that differ. To get the new telemetry page, the device links
and the controls, delete
`lib/<app>_web/admin/{overview,devices,enrollment,certificates,telemetry}_live.ex`
and run `mix soot_admin.install` once more.

### Documentation
- The moduledocs of every table, the telemetry panel and the overview
  named the libraries' ETS-backed defaults (`SootTelemetry.StreamRow`,
  `SootTelemetry.IngestSession`, `AshPki.Certificate`, `SootCore.Device`,
  `SootSegments.SegmentRow`) as what they read. They read the resources
  the host configured (`SootTelemetry.stream_row/0` and so on, looked up
  on every call); the docs and README now say so, and
  `test/soot_admin/configured_resources_test.exs` proves it with
  non-default resources registered for all five.

### Added
- `SegmentChart.chart_spec/2` returns the segment's `status`; a retired
  segment raises (soot_segments now acts on `SegmentRow.status`).
- The Overview's recent ingest sessions show the device's serial
  (`summary.device_serials`, read as the actor) instead of a raw id;
  ingest sessions now reference `soot_core` device UUIDs.
- Every `table/1` runs `SootAdmin.validate_columns/2` against the
  resource it renders and raises `ArgumentError` for a missing
  attribute. The function used to be called by tests only.
- `SootAdmin.Overview`: `load/2` (counts and recent ingest sessions,
  read as the given actor) and the `dashboard/1` component. The
  generated Overview tab renders it instead of placeholder text.
- Generated sidebar shows the signed-in user and a sign-out link, and
  navigates between tabs with live navigation.
- LiveView tests that compile the installer's output and mount every
  generated page as an admin, as a signed-in non-admin and anonymously.
- `AshPki.Credo.NoAuthorizeFalse` (from ash_pki) in `.credo.exs`.
- `:page_size` attribute on every `table/1` component (was DeviceTable-only).
- `:base_query` opt is now documented on every `query/1` helper.
- Render smoke tests for every public Phoenix component asserting
  every column declared in `column_specs/0` surfaces as a header.
- Test coverage for `validate_columns/2`'s `{:error, _}` branch.
- Test coverage for `CertificateTable.query(:expiring_within_days)`'s
  cutoff math (now + N*86_400s).
- Test coverage for `SegmentChart.chart_spec/2`'s `:from`, `:until`,
  `:dims`, `:target` opts.
- Test coverage for `:base_query` opt on every `query/1` helper.

### Changed
- Elixir 1.20.5 / OTP 29.1.3; `elixir: "~> 1.18"`. ash 3.39,
  cinder 0.18, phoenix_live_view 1.2, ash_authentication_phoenix 2.17,
  igniter 0.9.
- `table/1` components generate their columns from `column_specs/0`
  through one shared component, so labels, filter types and sort flags
  in the specs are what is rendered (labels used to be ignored).
- `DeviceTable` sorts by `last_seen_at` descending with never-seen
  devices last (they used to come first).
- `tenant_id` / `batch_id` column filters match a whole id instead of
  doing a substring match on a UUID column.
- `mix soot_admin.install` skips modules that already exist, so a
  re-run no longer fails on the generated files.
- `mix soot_admin.install` warns when `<Web>.LiveUserAuth` is missing
  and no longer adds `:soot_admin` to the host's formatter
  `import_deps` (the package exports no formatter config).
- `mix sobelow` runs with `--config` so findings fail the build.
- Migrate every `<Cinder.Table.table>` call to `<Cinder.collection>`
  ahead of cinder 1.0 dropping the `Cinder.Table.table` shim.
- `column_specs/0` is now the documented source of truth for what
  columns each `table/1` renders. Every previously-declared but
  never-rendered column was added to the HEEx (DeviceTable's
  `:batch_id` / `:operational_certificate_id`, CertificateTable's
  `:issuer_id` / `:revoked_at` / `:revocation_reason`,
  EnrollmentQueue's `:bootstrap_certificate_id`, SegmentTable's
  `:current_version_id`, TelemetryStreamPanel's
  `:current_schema_id` / `:partitioning`).
- `<:col>` slots now receive the explicit filter type from
  `column_specs/0` (`filter={:select}` / `filter={:text}`) instead
  of bare `filter`, so the spec's declared filter type is honored
  end-to-end.
- `apply_state` / `apply_status` / `apply_issuer` / `apply_tenant` /
  `apply_expiring` accept string inputs (the form-submit shape) via
  `String.to_existing_atom/1` and raise `ArgumentError` with a
  descriptive message on bad input instead of crashing with a
  bare `FunctionClauseError`.
- `SegmentChart.chart_spec/2` returns `:chart_meta` instead of
  `:config` to avoid the (incorrect) suggestion that the value is a
  Vega/Chart.js spec.
- `validate_columns/2` uses `String.to_existing_atom/1` so it can't
  grow the atom table from operator-controlled input.
- `validate_columns/2` @doc no longer claims to check calculations
  (the implementation only consults `Ash.Resource.Info.attributes/1`).

### Removed
- `--example` flag on `mix soot_admin.install` (it did nothing).
- Unused `jason` dependency.
- `QUALITY-REVIEW.md` (resolved).
- `:tenant` attr on `DeviceTable.table` and `EnrollmentQueue.table`
  (the underlying resources are not multitenant; passing the attr
  was a no-op at best).
- `<.live_component module={SootAdmin.DeviceTable} ...>` example
  from the DeviceTable moduledoc — the module is `Phoenix.Component`,
  not `Phoenix.LiveComponent`, and the example raised at runtime.
- The unused second arg on
  `TelemetryStreamPanel.ingest_sessions_query/2`; tightened to /1.

## [0.1.0] - 2026-04-26

### Added
- Initial Phase 6 release: Cinder table configs and Phoenix
  function-component shells over `SootCore.Device`,
  `AshPki.Certificate`, `SootTelemetry.StreamRow`, and
  `SootSegments.SegmentRow`, plus `SootAdmin.SegmentChart` for
  building chart SQL + per-series metadata for an
  operator-supplied JS chart lib.
