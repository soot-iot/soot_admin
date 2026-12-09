# Changelog

All notable changes to `soot_admin` are documented here. The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and
the project adheres to semantic versioning.

## [Unreleased]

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
