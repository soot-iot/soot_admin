# `soot_admin`

The admin UI for a Soot backend: Cinder tables and a dashboard summary
over the Soot resources, plus an installer that generates a `/admin`
LiveView surface in the operator's Phoenix app.

The components are read-only. Every read runs with the actor you pass
in (the signed-in user), so the policies on the upstream resources
decide what is shown; nothing in this library passes
`authorize?: false`.

Depends on [`ash_pki`](https://github.com/soot-iot/ash_pki),
[`soot_core`](https://github.com/soot-iot/soot_core),
[`soot_telemetry`](https://github.com/soot-iot/soot_telemetry) and
[`soot_segments`](https://github.com/soot-iot/soot_segments), plus
`cinder`, `phoenix_live_view` and `ash_authentication_phoenix`.

## Install

```sh
mix igniter.install soot_admin
```

or, in a project that already has the dependency,
`mix soot_admin.install`. `mix soot.install` composes it for you.

The installer expects `ash_authentication_phoenix.install` to have run
(it uses `<Web>.LiveUserAuth`, `/sign-in`, `/sign-out` and the
`:browser` pipeline's `load_from_session`). It:

- runs `cinder.install` (Tailwind sources and Cinder theme);
- adds a `/admin` scope to the router, inside
  `ash_authentication_live_session :soot_admin` with
  `{<Web>.LiveUserAuth, :live_user_required}`;
- generates `<Web>.AdminLayouts` (sidebar layout), `<Web>.AdminNav`
  (tab list, signed-in user, sign-out link) and one LiveView per tab.

| Route                 | LiveView                   | Renders                              |
|-----------------------|----------------------------|--------------------------------------|
| `/admin`              | `Admin.OverviewLive`       | `SootAdmin.Overview.dashboard`       |
| `/admin/devices`      | `Admin.DevicesLive`        | `SootAdmin.DeviceTable.table`        |
| `/admin/enrollment`   | `Admin.EnrollmentLive`     | `SootAdmin.EnrollmentQueue.table`    |
| `/admin/certificates` | `Admin.CertificatesLive`   | `SootAdmin.CertificateTable.table`   |
| `/admin/telemetry`    | `Admin.TelemetryLive`      | `SootAdmin.TelemetryStreamPanel.table` |
| `/admin/segments`     | `Admin.SegmentsLive`       | `SootAdmin.SegmentTable.table`       |

The generated files belong to the operator. Re-running the installer
leaves existing modules and an existing `/admin` scope alone. To add a
tab, add a LiveView, a `live` route in the scope and an entry in
`<Web>.AdminNav.pages/0`.

### Who can see what

An anonymous request to any `/admin` route is redirected to `/sign-in`.
A signed-in user is the Ash actor for every read, and the default Soot
resources only answer an actor with `role: :admin`:

- devices and ingest sessions: only rows whose `tenant_id` equals the
  actor's `tenant_id`;
- certificates, telemetry streams, segments: all rows.

So the user resource needs `role` and `tenant_id` attributes
(`mix soot.install` adds them). A signed-in user without the role gets
an error row in each table and "—" for each overview figure.

## Components

| Module                           | Underlying resource          | What it shows                                         |
|----------------------------------|------------------------------|-------------------------------------------------------|
| `SootAdmin.Overview`             | all of the below             | counts and the most recent ingest sessions            |
| `SootAdmin.DeviceTable`          | `SootCore.device/0`          | the fleet, most recently seen first                   |
| `SootAdmin.EnrollmentQueue`      | `SootCore.device/0`          | only `:unprovisioned` and `:bootstrapped` devices     |
| `SootAdmin.CertificateTable`     | `AshPki.certificate/0`       | certs, sorted by `not_after` so expiring rises to top |
| `SootAdmin.TelemetryStreamPanel` | `SootTelemetry.stream_row/0` | registered streams + `ingest_sessions_query/1` helper |
| `SootAdmin.SegmentTable`         | `SootSegments.segment_row/0` | registered segments and their MV target               |
| `SootAdmin.SegmentChart`         | `SootSegments.Query`         | builds SQL + columns + chart metadata (no renderer)   |

Resources are resolved on every call, never at compile time, so the
tables, the overview and `ingest_sessions_query/1` read the host's
resources: the modules the sibling installers generate and register
(`config :soot_core, device: MyApp.Device`, `config :ash_pki,
certificate: MyApp.Certificate`, `config :soot_telemetry, stream_row:
MyApp.TelemetryStream, ingest_session: MyApp.IngestSession`, `config
:soot_segments, segment_row: MyApp.SegmentRow`). The libraries'
ETS-backed defaults (`SootCore.Device`, `AshPki.Certificate`, ...) are
only what an application that configured nothing gets.

Each table module exposes:

```elixir
DeviceTable.resource()       # underlying Ash resource module
DeviceTable.column_specs()   # [{field, label: ..., filter: ..., sort: ...}]
DeviceTable.query(opts)      # Ash.Query.t() with the table's defaults applied
DeviceTable.table(assigns)   # Phoenix component wrapping Cinder.collection
```

`table/1` renders exactly the columns in `column_specs/0`, with those
labels, filters and sort flags. It takes `actor` (required), and
optionally `query`, `id` and `page_size` (default 25).

Before rendering, `table/1` checks the columns against the resource it
was given (`SootAdmin.validate_columns/2`) and raises `ArgumentError`
naming any attribute the resource lacks, so a host override that
dropped an attribute fails with its name instead of an empty column.

```elixir
defmodule MyAppWeb.Admin.DevicesLive do
  use MyAppWeb, :live_view

  def render(assigns) do
    ~H"""
    <SootAdmin.DeviceTable.table actor={@current_user} />
    """
  end
end
```

Or with a base filter:

```elixir
def render(assigns) do
  assigns = assign(assigns, :query, SootAdmin.DeviceTable.query(state: :operational))

  ~H"""
  <SootAdmin.DeviceTable.table actor={@current_user} query={@query} />
  """
end
```

### Query options

Every `query/1` accepts `:base_query` (start from an existing
`Ash.Query`). In addition:

- `DeviceTable.query/1`: `:tenant_id`, `:state`.
- `EnrollmentQueue.query/1`: `:tenant_id`.
- `CertificateTable.query/1`: `:status` (`:active | :revoked | :expired`),
  `:issuer_id`, `:expiring_within_days` (active certs whose `not_after`
  falls in the next N days).

### Overview

```elixir
def mount(_params, _session, socket) do
  {:ok, assign(socket, :summary, SootAdmin.Overview.load(socket.assigns.current_user))}
end

# <SootAdmin.Overview.dashboard summary={@summary} />
```

`load/2` returns counts of devices, devices pending enrollment, active
certificates, certificates expiring within `:expiring_within_days`
(default 30), streams and segments, plus the `:recent_sessions`
(default 10) most recent ingest sessions.

An ingest session names its device by `soot_core` device id. `load/2`
also reads those devices as the same actor (`:device_serials`, serial by
id) and the dashboard shows each session's device serial; a device the
actor cannot read is shown by its id.

### Charting

`SootAdmin.SegmentChart.chart_spec/2` returns `%{sql, columns, status, chart_meta}`
for an operator-supplied chart renderer:

```elixir
spec = SootAdmin.SegmentChart.chart_spec(MyApp.Segments.VibrationP95,
  from: ~U[2026-04-25 00:00:00Z],
  metrics: [:axis_x_p95, :samples])

# Run spec.sql via your ClickHouse client; pipe rows into your JS chart lib.
```

The library does not ship a renderer or run the SQL. `chart_meta` has
`title`, `x_axis`, `y_axes` and `series_for`.

`status` is the segment's status in `soot_segments`: a `:paused` segment
still charts (nothing was rolled up while it was paused), a `:retired`
one raises `ArgumentError` unless `:target` names the table to read.

## What this library is not

- Not a place to act on resources: there are no controls to revoke a
  certificate, quarantine or retire a device, or pause a stream or a
  segment. The tables show the resulting state (`status`, `state`
  columns). Add controls in your own LiveViews by calling the resource
  actions with `actor: @current_user`; the resource policies then
  decide, as they do for the reads.
- Not a chart renderer.
- Not a real-time fleet map / device console / SSH-like terminal.
- Not a customizable-dashboard framework.

## Tests

```sh
mix test
```

`test/soot_admin/generated_admin_live_test.exs` runs the installer
against an in-memory host project, compiles what it generated, and
mounts every page through the generated router with a real
`ash_authentication` session: as an admin (rows, filters, sorting,
tenant isolation), as a signed-in user without the role (refused), and
anonymously (redirected to `/sign-in`).
