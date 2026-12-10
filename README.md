# `soot_admin`

The admin UI for a Soot backend: an installer that generates a `/admin`
LiveView surface in the operator's Phoenix app, and the components it
is built from. It shows the fleet (devices, enrollment queue,
certificates, streams, segments), the telemetry rows arriving in
ClickHouse with charts of their values, one page per device with its
shadow, and one page per segment, and it has the controls an operator
needs on day one: quarantine, unquarantine and retire a device, revoke
a certificate, pause and resume a stream, set a desired shadow
attribute, send a device a declared command.

The pages are built for scanning a lot of data: they use the whole
window, tables have compact rows and a header that stays in view and
scroll inside their own box, and colour is only used for status and
for chart series.

Every read and every action runs with the actor you pass in (the
signed-in user), so the policies on the upstream resources decide what
is shown and what may be changed; nothing in this library passes
`authorize?: false`.

Depends on [`ash_pki`](https://github.com/soot-iot/ash_pki),
[`soot_core`](https://github.com/soot-iot/soot_core),
[`soot_telemetry`](https://github.com/soot-iot/soot_telemetry) and
[`soot_segments`](https://github.com/soot-iot/soot_segments), plus
`cinder`, `phoenix_live_view` and `ash_authentication_phoenix`.
[`ash_mqtt`](https://github.com/soot-iot/ash_mqtt) is optional: the
shadow panel reads the declared shadow attributes and commands from it.

## Install

```sh
mix igniter.install soot_admin
```

or, in a project that already has the dependency,
`mix soot_admin.install`. `mix soot.install` composes it for you.

The installer expects `ash_authentication_phoenix.install` to have run
(it uses `<Web>.LiveUserAuth`, `/sign-in`, `/sign-out` and the
`:browser` pipeline's `load_from_session`). It:

- runs `cinder.install` (Tailwind sources of the table component);
- adds `@import "../../deps/soot_admin/priv/soot_admin.css";` to
  `assets/css/app.css` (see "Styling");
- adds a `/admin` scope to the router, inside
  `ash_authentication_live_session :soot_admin` with
  `{<Web>.LiveUserAuth, :live_user_required}`;
- generates `<Web>.AdminLayouts` (the shell), `<Web>.AdminNav` (the bar
  across the top: tabs, signed-in user, sign-out link) and one LiveView
  per page.

| Route                   | LiveView                 | Shows                                                   |
|-------------------------|--------------------------|---------------------------------------------------------|
| `/admin`                | `Admin.OverviewLive`     | `SootAdmin.Overview.dashboard`: counts, recent uploads   |
| `/admin/devices`        | `Admin.DevicesLive`      | `SootAdmin.DeviceTable.table`; a serial opens the device |
| `/admin/devices/:id`    | `Admin.DeviceLive`       | `SootAdmin.DeviceDetail.detail` and `SootAdmin.Shadow.panel`: state, shadow, certificates, ingest sessions, per stream charts and latest rows; quarantine, unquarantine, retire, revoke, set desired, send command |
| `/admin/enrollment`     | `Admin.EnrollmentLive`   | `SootAdmin.EnrollmentQueue.table`                        |
| `/admin/certificates`   | `Admin.CertificatesLive` | `SootAdmin.CertificateTable.table`, with Revoke          |
| `/admin/telemetry`      | `Admin.TelemetryLive`    | `SootAdmin.TelemetryFeed.feed`: one stream at a time, its charts over 1 h / 6 h / 24 h / 7 d and its latest 50 / 200 / 1000 rows from ClickHouse; device filter; pause, resume |
| `/admin/segments`       | `Admin.SegmentsLive`     | `SootAdmin.SegmentTable.table`; a name opens the segment |
| `/admin/segments/:name` | `Admin.SegmentLive`      | `SootAdmin.SegmentChart.charts`: a chart per metric of the segment's rollup |

Nothing has to be reloaded to see a change. The telemetry and device
pages read again every five seconds, the overview and the segment page
every ten; the table pages ask their table to load its rows again
every ten seconds (`Cinder.refresh_table/3` with `silent: true`, which
keeps filters, sorting and the page), and the certificate table also
right after an action. ClickHouse being unreachable (or a stream's
table missing) shows as an error on that stream and in its charts; the
rest of the page keeps working.

What a page shows beyond its path is in its query string, so a view
can be bookmarked and shared: `/admin/telemetry?stream=cpu&device=<id>&range=6h&cols=cpu.load_1m&rows=200`,
`/admin/devices/<id>?range=24h`, `/admin/segments/<name>?range=7d&metrics=samples`.

The generated LiveViews are thin: they hold the routing, the refresh
timer and the event plumbing, and call the components below. They
belong to the operator. To add a tab, add a LiveView, a `live` route in
the scope and an entry in `<Web>.AdminNav.pages/0`.

### The shell

A bar 36 px high across the top carries the six tabs, the signed-in
user and the sign-out link; everything below it is the page. A sidebar
would take 14 rem off every table at every window size, which is the
width a table of ids and timestamps needs most; six short tabs fit in
one row, and in a window too narrow for them the bar scrolls sideways.
Pages were looked at 900, 1280 and 2560 px wide, light and dark.

### Running the installer again

The installer never rewrites a module that exists. Run again (for
example after `mix deps.update soot_admin`) it:

- creates the page modules that do not exist yet;
- adds the `live` routes missing from the existing `/admin` scope, at
  the end of the `ash_authentication_live_session :soot_admin` block,
  and leaves every other line of the router alone;
- adds the stylesheet import to `assets/css/app.css` if no line there
  mentions `soot_admin.css`;
- prints a notice for each existing module that differs from what the
  current version would generate, because you edited it or because it
  was generated by an older version.

To take the current version of a module, delete its file and run
`mix soot_admin.install` again.

### Upgrading a generated project

A project generated by an older `soot_admin` keeps working after
`mix deps.update soot_admin`: its pages call components that still
exist. It does not get the new shell, the new pages or (without the
stylesheet) any styling of the components, until you take them. From
the project's directory:

```sh
# Name each one: a git dependency stays at its locked commit unless it
# is named, also when `soot` itself is updated.
mix deps.update soot soot_admin soot_telemetry soot_core ash_pki
# (without `soot` in your mix.exs, leave it out)

# the generated admin files; skip any you have edited and want to keep
rm lib/<app>_web/admin_layouts.ex lib/<app>_web/admin_nav.ex
rm lib/<app>_web/admin/*_live.ex

mix soot_admin.install --yes
mix compile
```

`mix soot_admin.install` then writes the current layout, bar and pages,
adds the routes `/admin/devices/:id` and `/admin/segments/:name` to the
existing `/admin` scope if they are missing, and adds the stylesheet
import to `assets/css/app.css`. It changes nothing else: not the
router's other lines, not your config, not your own LiveViews.

What to know:

- **Files you keep.** A kept page works, but it is laid out for the old
  shell and has none of the new behaviour (refresh, charts, shadow).
  The installer names each kept file that differs. A kept
  `admin_layouts.ex` / `admin_nav.ex` leaves the new pages inside the
  old sidebar; they render, with less room.
- **Tests you generated** with `mix soot.gen.phoenix_test` still pass:
  the bar is still a `<nav>` holding "Soot Admin" and the sign-out
  link.
- **A project generated before the telemetry feed existed** (pages
  that only render a table) is upgraded by the same steps; the
  installer adds both missing routes.
- **Database.** Nothing to migrate for the admin UI.
- **`priv/pki` in git.** Older projects did not ignore it. Run
  `mix ash_pki.init --out priv/pki` once more: it reuses the CAs, keeps
  the server key and writes `priv/pki/.gitignore`. If keys were
  committed already, removing them from history is yours to do.

These steps were run as written on two generated projects: one whose
admin pages were generated before the telemetry feed existed (six
pages that only render a table), and one generated from the version
before this one. In both the installer reported no differing module
afterwards, the router gained only the missing `live` routes,
`app.css` only the import line, `mix compile --warnings-as-errors`
passed and every page rendered. `mix format --check-formatted` still
names the `install_soot` migration of such a project (it was written
before the installer formatted it); `mix format` fixes that once.

### Who can see what

An anonymous request to any `/admin` route is redirected to `/sign-in`.
A signed-in user is the Ash actor for every read and every action, and
the default Soot resources only answer an actor with `role: :admin`:

- devices, device shadows and ingest sessions: only rows whose
  `tenant_id` equals the actor's `tenant_id`; the same goes for
  quarantine, unquarantine and retire, for setting a desired shadow
  attribute, and for sending a command (allowed to whoever may read the
  device and create its shadow row);
- telemetry rows and charts: only rows whose `tenant_id` equals the
  actor's (`SootTelemetry.ClickHouse.Reader` adds that condition to
  every statement, and refuses an actor without a `tenant_id`); a
  stream declared `tenant_scope :shared` without a `tenant_id` column
  is shown whole;
- segment charts: a segment with a `tenant_id` dimension is read for
  the actor's tenant only; one without it over a per-tenant stream
  holds every tenant's rows merged and is not charted for anyone
  (`SootAdmin.SegmentChart.tenant_scope/2`);
- certificates, telemetry streams, segment rows: all rows, and an admin
  of any tenant may revoke a certificate or pause a stream. These
  resources carry no tenant. If several tenants' admins share one
  backend, tighten the policies of your `Certificate` and
  `TelemetryStream` resources.

So the user resource needs `role` and `tenant_id` attributes
(`mix soot.install` adds them). A signed-in user without the role gets
an error row in each table, "—" for each overview figure, "not
available" on the telemetry page, "not found" on a device or segment
page, and a "Not allowed" or "not found" message for any action.

## Styling

Everything the admin pages look like is in one file,
[`priv/soot_admin.css`](priv/soot_admin.css), which the generated app
imports from `deps/soot_admin`. The components in this library, the
Cinder theme (`SootAdmin.Theme`) and the generated layout, bar and
pages emit only the `soot-*` class names that file defines; none of
them carries utility classes of its own, so there is no second place to
look.

It is plain CSS: it needs neither Tailwind nor daisyUI, and adds
nothing to the app's JavaScript. A `phx.new` 1.8 app has Tailwind 4 and
daisyUI with a light and a dark theme; the stylesheet takes its
background and text colour from that theme's `--color-base-100` and
`--color-base-content`, so the admin follows the app's theme and its
light/dark switch, and derives every border and shade from those two.
In an app without daisyUI it follows `prefers-color-scheme`. The only
other colours are three for status (ok, warning, bad) and eight for
chart series, each with a light and a dark value.

To change it:

- **A few things** (density, a colour, the font): set the custom
  properties of `.soot-admin` in your own CSS after the import.

  ```css
  @import "../../deps/soot_admin/priv/soot_admin.css";

  .soot-admin {
    --soot-font-size: 14px;
    --soot-row-height: 30px;
    --soot-chart-height: 200px;
    --soot-ok: #15803d;
  }
  ```

- **Everything**: copy `deps/soot_admin/priv/soot_admin.css` to
  `assets/css/soot_admin.css`, change the import to
  `@import "./soot_admin.css";` and edit your copy. The installer
  leaves an `app.css` that mentions `soot_admin.css` alone. A copy does
  not follow later versions of the library; new components then need
  their classes added to it.

- **The tables only**: every `table/1` takes `theme`, a Cinder theme
  module; `use Cinder.Theme` and `extends SootAdmin.Theme`.

- **Structure** (what is on a page, in which order): the generated
  files are yours; the components are function components you can
  replace one at a time with your own.

What lives where:

| Where | What | Changed by |
|---|---|---|
| `priv/soot_admin.css` (library) | every visual decision | overriding properties, or importing a copy |
| `SootAdmin.UI` (library) | the shared pieces: `toolbar`, `panel`, `data_table`, `kv`, `status`, `id`, `time`, `expiry`, `note`, `empty` | calling your own components from your pages |
| `SootAdmin.Theme` (library) | which class each part of a Cinder table gets | `theme={MyTheme}` |
| `SootAdmin.*` components (library) | what a table, feed, chart, shadow panel contains | their attributes; or your own |
| `<Web>.AdminLayouts`, `<Web>.AdminNav`, `<Web>.Admin.*Live` (generated, yours) | the shell, the tabs, routing, refresh timers, which components a page has | editing them |

## Components

| Module                           | Underlying resource          | What it shows                                         |
|----------------------------------|------------------------------|-------------------------------------------------------|
| `SootAdmin.Overview`             | all of the below             | counts and the most recent ingest sessions            |
| `SootAdmin.DeviceTable`          | `SootCore.device/0`          | the fleet, most recently seen first                   |
| `SootAdmin.EnrollmentQueue`      | `SootCore.device/0`          | only `:unprovisioned` and `:bootstrapped` devices     |
| `SootAdmin.CertificateTable`     | `AshPki.certificate/0`       | certs, sorted by `not_after` so expiring rises to top |
| `SootAdmin.TelemetryStreamPanel` | `SootTelemetry.stream_row/0` | registered streams + `ingest_sessions_query/1` helper |
| `SootAdmin.SegmentTable`         | `SootSegments.segment_row/0` | registered segments and their MV target               |
| `SootAdmin.SegmentChart`         | a segment's table in ClickHouse | a chart per metric of the rollup                   |
| `SootAdmin.TelemetryFeed`        | streams + ClickHouse         | per stream: row count, newest row, charts, latest rows |
| `SootAdmin.Chart`                | —                            | a server-rendered line chart                          |
| `SootAdmin.DeviceDetail`         | device, certificates, sessions, ClickHouse | one device and everything attached to it |
| `SootAdmin.Shadow`               | `SootCore.device_shadow/0`, MQTT declarations | desired next to reported; set, send command |
| `SootAdmin.Actions`              | device, certificate, stream  | buttons, confirm step and runner for the six actions  |
| `SootAdmin.UI`                   | —                            | the shared pieces listed under "Styling"              |

Resources are resolved on every call, never at compile time, so the
tables, the overview and `ingest_sessions_query/1` read the host's
resources: the modules the sibling installers generate and register
(`config :soot_core, device: MyApp.Device`, `config :ash_pki,
certificate: MyApp.Certificate`, `config :soot_telemetry, stream_row:
MyApp.TelemetryStream, ingest_session: MyApp.IngestSession`, `config
:soot_segments, segment_row: MyApp.SegmentRow`). The libraries'
ETS-backed defaults (`SootCore.Device`, `AshPki.Certificate`, ...) are
only what an application that configured nothing gets.

### Tables

Each table module exposes:

```elixir
DeviceTable.resource()       # underlying Ash resource module
DeviceTable.column_specs()   # [{field, label: ..., filter: ..., sort: ..., format: ...}]
DeviceTable.query(opts)      # Ash.Query.t() with the table's defaults applied
DeviceTable.table(assigns)   # Phoenix component wrapping Cinder.collection
```

`table/1` renders exactly the columns in `column_specs/0`, with those
labels, filters and sort flags. A column's `:format` says how its cell
is shown: `:id` / `:id_wide` (monospace, cut to about 8 / 13
characters; the whole value is the cell's text and its title, so it
shows on hover and one click selects it for copying), `:mono`,
`:status` (a badge: a coloured dot and the word), `:time` (UTC,
`2026-04-27 12:30:05`), `:age` (that and how long ago), `:expiry`
(that, with an `expiring` badge within 30 days), `:number`
(right-aligned).

It takes `actor` (required), and optionally `query`, `id`, `theme`
and `page_size` (default 50, as the default of a 25 / 50 / 100 / 200
choice below the table). `DeviceTable.table` and
`EnrollmentQueue.table` also take `detail_path` (the serial then links
to `<detail_path>/<device id>`), `SegmentTable.table` takes
`detail_path` too (`<detail_path>/<segment name>`), and
`CertificateTable.table` takes `actions` (a Revoke button on each
active certificate, in a column that stays in view when the table
scrolls sideways; see "Actions").

A table reads one page at a time when the resource's primary read
action supports pagination, which the device and certificate resources
do (`soot_core`, `ash_pki`); over a read action without it Cinder loads
every row and shows no page controls, which is what the stream and
segment tables do with their handful of rows.

A table takes the height it is given. Inside `<div class="soot-fill">`
in the generated layout that is the rest of the window: the filters
stay above, the page controls below, and the rows scroll in between
under the header.

Before rendering, `table/1` checks the columns against the resource it
was given (`SootAdmin.validate_columns/2`) and raises `ArgumentError`
naming any attribute the resource lacks, so a host override that
dropped an attribute fails with its name instead of an empty column.

```elixir
def render(assigns) do
  assigns = assign(assigns, :query, SootAdmin.DeviceTable.query(state: :operational))

  ~H"""
  <SootAdmin.DeviceTable.table actor={@current_user} query={@query} id="my-devices" />
  """
end

# load the rows again, e.g. from a timer or after an action:
Cinder.refresh_table(socket, "my-devices", silent: true)
```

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

### Telemetry rows and charts

```elixir
opts = SootAdmin.TelemetryFeed.options(params)          # from the page's query string
feed = SootAdmin.TelemetryFeed.load(actor, Keyword.put_new(opts, :stream, :first))

# <SootAdmin.TelemetryFeed.feed feed={@feed} path="/admin/telemetry" device_path="/admin/devices" />
```

`load/2` reads the registered streams as the actor and asks
`SootTelemetry.ClickHouse.Reader` (as the actor) for each one's row
count, the time of the newest row, the latest `:limit` rows, newest
first, and the chart data. The columns are the fields of the stream's
current schema; nothing about a stream is hard-coded. Each stream
carries its own `{:ok, snapshot}` or `{:error, message}`, and each of
its charts likewise, so a missing table or an unreachable ClickHouse is
something `feed/1` prints, not an exception. The streams are read
concurrently with a three-second limit per statement.

With `stream:` the feed is about one stream: it gets rows and charts,
the others are only counted, and `feed/1` shows them as tabs with the
selected stream's table taking the rest of the window. Without it
every stream is read in full and `feed/1` stacks them (the device page
does this, for one device).

`feed/1` shows a device by its serial where the actor can read the
device, leaves out the `tenant_id` column, right-aligns numbers, prints
timestamps in UTC with milliseconds, and renders a device filter (a
form that sends a `filter` change event with `device`) and Pause /
Resume buttons; `filter={false}` and `actions={false}` turn those off.
Given `path`, the stream tabs, the time range, the charted columns and
the row limit are links to it with query parameters that `options/1`
reads back; `SootAdmin.TelemetryFeed.path/3` builds the same links for
your own events.

Call `load/2` again from a timer to keep the page current: the
generated pages do so every five seconds. The result does not change
unless the data does (the chart range is aligned to whole buckets), so
a refresh that finds nothing new sends the browser only the few parts
that show a time; the tables and charts are sent again when their data
changed.

#### Charts

There is a chart for each numeric column of the stream's schema
(integer and float fields; not `tenant_id`, `device_id` or a
`monotonic` sequence number): the first six unless `cols` selects
others, eight at most. Its points come from
`SootTelemetry.ClickHouse.Reader.series/2`, which aggregates in
ClickHouse: one point per time bucket with the average, minimum,
maximum and number of the values in it.

| range | bucket | points per series, at most |
|-------|--------|----------------------------|
| `1h`  | 1 min  | 61                         |
| `6h`  | 5 min  | 73                         |
| `24h` | 15 min | 97                         |
| `7d`  | 1 h    | 169                        |

With a device selected (always, on a device page) the chart has one
series, that device, and a band from the bucket's minimum to its
maximum behind the line. Without one, on the telemetry page, it has a
line per device for the eight devices with the most rows in the range,
named by serial in the legend, and says how many more devices there
are. A fleet-wide average would hide the one device that misbehaves,
and more than eight lines cannot be told apart; to see any other
device, pick it in the filter.

What a chart (`SootAdmin.Chart.line/1`) does and does not do:

- It is rendered on the server: an SVG for the lines, HTML for the axis
  labels, the legend and the hover values. No JavaScript, no hook, no
  npm package, nothing in the app's asset pipeline but the stylesheet.
- A point is the bucket's average, drawn at the middle of the bucket.
  Nothing is smoothed or interpolated.
- A line joins neighbouring samples only. The spacing of a series is
  the smallest distance between two of its samples in the range;
  points further apart than that are not joined, so missing data is a
  gap, and a sample with a gap on both sides is a dot.
- The time axis is UTC and covers exactly the range, whether or not
  there is data at its ends.
- The y axis covers the data on round ticks and does not start at zero
  unless the data does; its range is written in the chart's heading
  (`y 0.8 – 1.4`). Large values are labelled with k, M, G, T (powers of
  1000).
- Hovering a bucket shows its time span and, for each series, the
  average, minimum, maximum and number of samples. The rows table below
  has the exact values.
- No data in the range says "No data in this range"; a failed read
  shows its message in the chart's place.

Units are not shown: a stream's schema carries a name and a type per
column, nothing else.

### One device

```elixir
detail = SootAdmin.DeviceDetail.load(actor, device_id, range: "6h")

# <SootAdmin.DeviceDetail.detail detail={@detail} back_path="/admin/devices" path={"/admin/devices/" <> id}>
#   <SootAdmin.Shadow.panel shadow={@shadow} />
# </SootAdmin.DeviceDetail.detail>
```

`load/3` returns the device, the bootstrap and operational certificates
its row names, its most recent ingest sessions and a `TelemetryFeed`
limited to that device (10 rows per stream, and its charts). A device
the actor cannot read loads as `device: nil` and renders as "not
found"; nothing else is read for it. `detail/1` shows the controls the
state allows, and renders its inner block among the panels.

### Shadow

```elixir
@shadow [mqtt: MyApp.Mqtt, otp_app: :my_app]

shadow = SootAdmin.Shadow.load(actor, detail.device, @shadow)

def handle_event("soot_shadow:" <> _ = event, params, socket) do
  {:noreply,
   SootAdmin.Shadow.handle_event(socket, event, params,
     [actor: socket.assigns.current_user, device_id: socket.assigns.device_id] ++ @shadow)}
end
```

`panel/1` shows, per attribute, the desired value next to the reported
one and whether they agree (`in sync`, `differs`, `not reported`), with
the shadow's version, when the device last reported and when the row
last changed. The attributes are not hard-coded: they are the
`desired_attributes` and `reported_attributes` of the resources with an
`mqtt_shadow` section listed under `config :my_app, MyApp.Mqtt,
resources: [...]`, plus any key the stored documents hold that nothing
declares (shown, marked `undeclared`, not settable).

Controls:

- **Set** a declared desired attribute (the value is read as JSON:
  `true`, `42`, `"text"`; anything else is taken as a string), or
  **Remove** it. This goes through `SootCore.Shadows.put_desired/3` as
  the actor; `soot_core` then tells its subscribers, which is how the
  generated `MyApp.Mqtt` publishes the change to the device.
- **Send** a declared `command` of those resources, with a payload if
  its format takes one, through `MyApp.Mqtt.send_command/5`. The page
  waits for the device's reply for as long as the command's timeout
  and shows the reply, or that none came.

These reach a device only when the backend has an MQTT connection
(`SOOT_MQTT_URL`). While it has none the panel says so, the command
buttons are disabled, and a command sent anyway is refused with that
reason. A desired value can still be set: it is stored, the answer
says it was not published, and the device receives it when it next
asks for its shadow while the backend is connected.

`ash_mqtt` is needed to read the declarations; without it, or without
an MQTT module, the panel shows the stored documents and no controls.

### Actions

`SootAdmin.Actions` runs six existing resource actions as the actor and
nothing else:

| kind          | action                               | confirm step |
|---------------|--------------------------------------|--------------|
| `device`      | `quarantine`, `unquarantine`         | no           |
| `device`      | `retire` (also revokes its certificates) | yes      |
| `certificate` | `revoke`, with a reason              | yes          |
| `stream`      | `pause`, `resume`                    | no           |

```elixir
def mount(_params, _session, socket), do: {:ok, SootAdmin.Actions.init(socket)}

def handle_event("soot_admin:" <> _ = event, params, socket) do
  socket =
    SootAdmin.Actions.handle_event(socket, event, params, actor: socket.assigns.current_user)

  {:noreply, reload(socket)}
end

# <SootAdmin.Actions.flash flash={@flash} />
# <SootAdmin.Actions.confirmation pending={@pending_action} />
# <SootAdmin.Actions.button kind="device" action="retire" id={@device.id} name={@device.serial} />
```

A button for `retire` or `revoke` first shows `confirmation/1` (what
will happen, Confirm and Cancel, and for `revoke` the reason, taken from
the certificate resource's `:revoke` action); the action runs when that
is confirmed. The outcome is put in the flash: "Device DEMO-0001
quarantined.", or the reason it did not happen ("Not allowed: ...", a
state the device cannot leave that way, an unknown record).
`SootAdmin.Actions.run/2` does the same without a socket and returns
`{:ok, message} | {:error, message}`.

### Segments

```elixir
chart = SootAdmin.SegmentChart.load(actor, "cpu_five_minute", SootAdmin.SegmentChart.options(params))

# <SootAdmin.SegmentChart.charts chart={@chart} path="/admin/segments/cpu_five_minute" back_path="/admin/segments" />
```

`load/3` reads the segment's row as the actor, finds its module among
`config :soot_segments, segments: [...]`, builds the SELECT with
`SootSegments.Query.sql/2` (through `chart_spec/2`), restricts it to
the actor's tenant (see "Who can see what") and runs it on the
ClickHouse writer's pool. `charts/1` draws one chart per metric, in
the segment's own buckets: a five-minute segment offers 1 h, 6 h and
24 h, an hourly one 6 h to 7 d, a daily one 7 d to a year (at most 500
buckets), and nothing is re-aggregated. The series is the rollup merged
over all devices of the tenant, or with `?device=<id>` that device's.
A paused segment is charted and labelled; a retired one, and one whose
module is not listed in the configuration, show why they are not.

`SootAdmin.SegmentChart.chart_spec/2` is still there for a renderer of
your own; it returns `%{sql, columns, status, chart_meta}`.

## What this library is not

- Not a general resource editor. The controls are the six in "Actions"
  and the two of the shadow panel. There is no create or edit form for
  devices, tenants, batches or streams, and no control on segments. Add
  those in your own LiveViews by calling the resource actions with
  `actor: @current_user`; the resource policies then decide, as they do
  here.
- Not a telemetry query tool. The charts are fixed: an average per
  bucket over one of four ranges. There is no free-form query, no
  custom aggregation, no zoom and no export.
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
tenant isolation, tables and charts following new data on the refresh
timer, range and column links, the segment page, the shadow panel with
and without a broker connection, every action with its confirm step and
the state it leaves behind), as a signed-in user without the role (no
rows, every action refused), as another tenant's admin, and anonymously
(redirected to `/sign-in`). ClickHouse is replaced by
`test/support/fake_clickhouse.ex`, which answers the reader's
statements from in-memory rows by applying the query parameters it is
sent; the reader itself is tested against a real ClickHouse in
`soot_telemetry`. The application's MQTT module is replaced by
`test/support/mqtt.ex`.

`test/soot_admin/chart_test.exs` checks the chart's geometry (where a
point lands, where a line breaks, the axes); `test/soot_admin/install_test.exs`
covers the installer, including a run against a project generated by an
earlier version, the stylesheet import, and that every `soot-` class
the code emits is defined in the stylesheet.
