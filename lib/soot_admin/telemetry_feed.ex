defmodule SootAdmin.TelemetryFeed do
  @moduledoc """
  The data coming in: for every registered telemetry stream, how many
  rows ClickHouse holds, when the newest one was written, the latest
  rows themselves, newest first, and charts of the numeric columns over
  a time range.

      def handle_params(params, _uri, socket) do
        opts = SootAdmin.TelemetryFeed.options(params)
        {:noreply, assign(socket, :feed, SootAdmin.TelemetryFeed.load(socket.assigns.current_user, opts))}
      end

      # <SootAdmin.TelemetryFeed.feed feed={@feed} path="/admin/telemetry" device_path="/admin/devices" />

  `load/2` reads the streams (`SootTelemetry.stream_row/0`) as the
  actor and then asks `SootTelemetry.ClickHouse.Reader` for each one,
  again as the actor. The reader decides what the actor may read: with
  the default policies only a `role: :admin` user sees a stream, and
  only the rows of that user's own tenant. The columns are those of the
  stream's current schema.

  Each stream carries its own result, so one stream whose table is
  missing does not hide the others, and a ClickHouse that cannot be
  reached shows as an error on every stream (and in every chart)
  instead of taking the page down. The streams are read concurrently,
  each read limited to a few seconds. Call `load/2` again on a timer to
  keep the page current; the result only changes when the data does, so
  a LiveView that assigns it sends nothing when nothing arrived.

  ## One stream at a time, or all of them

  With `stream: "cpu"` the feed is about that stream: it gets rows and
  charts, the other streams only their row count and newest row, and
  `feed/1` shows the streams as tabs with the selected one's table
  filling the page. Without `:stream`, every stream gets rows and
  charts and `feed/1` stacks them (the device page does this, for one
  device).

  ## Charts

  A chart is drawn per numeric column of the stream's schema (integer
  and float fields; not the ids or a `monotonic` sequence number), the
  first #{6} unless `:columns` selects others. Its values come from
  `SootTelemetry.ClickHouse.Reader.series/2`: the average per time
  bucket, with the bucket width set by the range:

  | range | bucket |
  |-------|--------|
  | `1h`  | 1 min  |
  | `6h`  | 5 min  |
  | `24h` | 15 min |
  | `7d`  | 1 h    |

  With a `:device_id` there is one series, that device. Without one,
  there is a series per device for the eight devices with the most rows
  in the range (the chart says how many more there are): a fleet-wide
  average would hide the one device that misbehaves, and more than
  eight lines cannot be told apart. Pick a device to see any other.

  `feed/1` shows a device by serial where the actor can read the device
  (and links it when given `device_path`), and leaves out the
  `tenant_id` column: every row shown is of the actor's tenant.
  """

  use Phoenix.Component

  alias SootAdmin.{Actions, Chart, Devices, Format, TelemetryStreamPanel, UI}
  alias SootTelemetry.ClickHouse.Reader

  @default_limit 50
  @limits [50, 200, 1000]
  @read_timeout 3_000
  @max_concurrency 4
  @default_columns 6
  @max_columns 8
  @max_series 8

  # range => {seconds, bucket seconds}
  @ranges [
    {"1h", {3_600, 60}},
    {"6h", {21_600, 300}},
    {"24h", {86_400, 900}},
    {"7d", {604_800, 3_600}}
  ]
  @default_range "1h"

  @typedoc "The charts of one stream."
  @type chart :: %{
          columns: [String.t()],
          selected: [String.t()],
          result: {:ok, map()} | {:error, String.t()}
        }

  @typedoc "One stream of a feed. `rows` is `nil` for a stream that was only counted."
  @type stream :: %{
          id: String.t(),
          name: String.t(),
          status: atom(),
          table: String.t() | nil,
          result:
            {:ok,
             %{columns: [map()], rows: [map()] | nil, count: non_neg_integer(), newest: term()}}
            | {:error, String.t()},
          chart: chart() | nil
        }

  @type t :: %{
          streams: [stream()] | nil,
          stream: String.t() | nil,
          device_id: String.t() | nil,
          device_options: [{String.t(), String.t()}],
          device_serials: %{optional(String.t()) => String.t()},
          limit: pos_integer(),
          range: String.t(),
          columns: %{optional(String.t()) => [String.t()]},
          fixed: [:stream | :device | :limit]
        }

  @doc ~S(The time ranges a chart can cover: `["1h", "6h", "24h", "7d"]`.)
  @spec ranges() :: [String.t()]
  def ranges, do: Enum.map(@ranges, &elem(&1, 0))

  @doc """
  The options of `load/2` that a page keeps in its URL, from the query
  parameters `feed/1` writes into its links:

    * `stream` — the selected stream;
    * `device` — a device id;
    * `range` — one of `ranges/0`;
    * `rows` — rows per stream (#{Enum.join(@limits, ", ")});
    * `cols` — the charted columns as `stream.column` separated by
      commas; `stream.` alone means none of that stream.

  Anything unknown is left out, so `load/2` falls back to its default.
  """
  @spec options(map()) :: keyword()
  def options(params) when is_map(params) do
    [
      stream: text(params["stream"]),
      device_id: text(params["device"]),
      range: Enum.find(ranges(), &(&1 == params["range"])),
      limit: Enum.find(@limits, &(Integer.to_string(&1) == params["rows"])),
      columns: columns_param(params["cols"])
    ]
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp text(value) when is_binary(value) and value != "", do: value
  defp text(_value), do: nil

  defp columns_param(value) when is_binary(value) and value != "" do
    value
    |> String.split(",", trim: true)
    |> Enum.take(64)
    |> Enum.reduce(%{}, fn entry, acc ->
      case String.split(entry, ".", parts: 2) do
        [stream, ""] -> Map.put_new(acc, stream, [])
        [stream, column] -> Map.update(acc, stream, [column], &(&1 ++ [column]))
        _ -> acc
      end
    end)
  end

  defp columns_param(_value), do: nil

  @doc """
  Load the feed as `actor`. Opts:

    * `:device_id` — only that device's rows. Anything that is not a
      UUID is ignored.
    * `:stream` — the stream the feed is about (see the module
      documentation). `:first`, or a name that is not a stream, selects
      the first one; `nil` (the default) reads every stream in full.
    * `:limit` — rows per stream. Default #{@default_limit}.
    * `:charts` — `false` reads no chart data. Default `true`.
    * `:range` — the charts' time range, one of `ranges/0`. Default
      `#{inspect(@default_range)}`.
    * `:columns` — `%{stream name => [column]}`: the columns charted
      for a stream, at most #{@max_columns}. A stream that is not in
      the map gets its first #{@default_columns} numeric columns.
    * `:now` — the end of the charts' range. Default: the current time.
    * `:device_options` — `false` skips loading the choices of the
      device filter (for a page about one device).
    * `:fixed` — what the page decides itself and `path/3` therefore
      leaves out of its links: any of `:stream`, `:device`, `:limit`.
      A device page fixes all three.

  `streams` is `nil` when the actor may not read the streams at all.
  """
  @spec load(actor :: term(), keyword()) :: t()
  def load(actor, opts \\ []) do
    device_id = opts |> Keyword.get(:device_id) |> uuid_or_nil()
    range = Keyword.get(opts, :range) || @default_range
    {seconds, bucket} = range_spec(range)
    until = Keyword.get(opts, :now) || DateTime.utc_now()

    request = %{
      actor: actor,
      device_id: device_id,
      limit: Keyword.get(opts, :limit) || @default_limit,
      charts?: Keyword.get(opts, :charts, true),
      columns: Keyword.get(opts, :columns) || %{},
      from: DateTime.add(until, -seconds, :second),
      until: until,
      bucket: bucket
    }

    {streams, selected} = streams(request, Keyword.get(opts, :stream))

    %{
      streams: streams,
      stream: selected,
      device_id: device_id,
      device_options:
        if(Keyword.get(opts, :device_options, true), do: Devices.options(actor), else: []),
      device_serials: Devices.serials(device_ids(streams, device_id), actor),
      limit: request.limit,
      range: range,
      columns: request.columns,
      fixed: Keyword.get(opts, :fixed, [])
    }
  end

  defp range_spec(range) do
    case List.keyfind(@ranges, range, 0) do
      {_range, spec} -> spec
      nil -> raise ArgumentError, "unknown range #{inspect(range)}; one of #{inspect(ranges())}"
    end
  end

  defp uuid_or_nil(value), do: if(Devices.uuid?(value), do: value)

  defp streams(%{actor: nil}, _selected), do: {nil, nil}

  defp streams(request, selected) do
    case Ash.read(TelemetryStreamPanel.query(), actor: request.actor) do
      {:ok, rows} ->
        selected = selected && select(rows, selected)
        {snapshots(rows, request, selected), selected}

      {:error, _} ->
        {nil, nil}
    end
  end

  defp select([], _wanted), do: nil

  defp select(rows, wanted) do
    names = Enum.map(rows, &to_string(&1.name))
    if is_binary(wanted) and wanted in names, do: wanted, else: hd(names)
  end

  # The streams are read side by side, each within `@read_timeout` per
  # statement, so a ClickHouse that has stopped answering holds the
  # page up for a few seconds, not for that long per stream.
  defp snapshots(rows, request, selected) do
    rows
    |> Task.async_stream(&stream(&1, request, selected),
      max_concurrency: @max_concurrency,
      timeout: 5 * @read_timeout + 1_000,
      on_timeout: :kill_task,
      ordered: true
    )
    |> Enum.zip(rows)
    |> Enum.map(fn
      {{:ok, stream}, _row} ->
        stream

      {{:exit, _reason}, row} ->
        entry(row, {:error, explain({:clickhouse, "no answer in time"})}, nil)
    end)
  end

  defp stream(row, request, selected) do
    full? = selected in [nil, to_string(row.name)]
    read = [actor: request.actor, device_id: request.device_id, timeout: @read_timeout]

    result =
      if full? do
        Reader.snapshot(row.name, [limit: request.limit] ++ read)
      else
        with {:ok, summary} <- Reader.summary(row.name, read),
             do: {:ok, Map.merge(summary, %{columns: [], rows: nil})}
      end

    result = with {:error, reason} <- result, do: {:error, explain(reason)}
    entry(row, result, if(full? and request.charts?, do: chart(row, request, read)))
  end

  defp entry(row, result, chart) do
    %{
      id: row.id,
      name: to_string(row.name),
      status: Map.get(row, :status),
      table: Map.get(row, :clickhouse_table),
      result: result,
      chart: chart
    }
  end

  # The numeric columns come from the reader's own view of the schema,
  # so a chart never asks for a column the reader would refuse.
  defp chart(row, request, read) do
    with {:ok, scope} <- Reader.authorize(row.name, request.actor),
         [_ | _] = columns <- scope |> Reader.numeric_columns() |> Enum.map(& &1.name) do
      selected = selected_columns(columns, Map.get(request.columns, to_string(row.name)))

      result =
        if selected == [] do
          {:ok, nil}
        else
          Reader.series(
            row.name,
            [
              columns: selected,
              from: request.from,
              until: request.until,
              bucket: request.bucket,
              max_series: @max_series
            ] ++ read
          )
        end

      %{
        columns: columns,
        selected: selected,
        result: with({:error, reason} <- result, do: {:error, explain(reason)})
      }
    else
      _ -> nil
    end
  end

  defp selected_columns(columns, nil), do: Enum.take(columns, @default_columns)

  defp selected_columns(columns, wanted),
    do: columns |> Enum.filter(&(&1 in wanted)) |> Enum.take(@max_columns)

  defp explain({:clickhouse, message}), do: "ClickHouse: " <> message
  defp explain(:forbidden), do: "Your user may not read this stream's rows."
  defp explain(:no_device_column), do: "This stream has no device_id column to filter by."
  defp explain(:no_time_column), do: "This stream has no time column to chart over."
  defp explain(:unknown_stream), do: "The stream is no longer registered."
  defp explain(:invalid_descriptor), do: "The stream's schema descriptor could not be read."
  defp explain(other), do: inspect(other)

  defp device_ids(nil, device_id), do: [device_id]

  defp device_ids(streams, device_id) do
    in_rows =
      for %{result: {:ok, %{rows: [_ | _] = rows}}} <- streams,
          row <- rows,
          do: Map.get(row, "device_id")

    in_charts =
      for %{chart: %{result: {:ok, %{series: series}}}} <- streams,
          %{device_id: id} <- series,
          do: id

    [device_id | in_rows ++ in_charts]
  end

  # ─── component ─────────────────────────────────────────────────────────

  attr :feed, :map, required: true, doc: "The map returned by `load/2`."
  attr :id, :string, default: "soot-telemetry"

  attr :path, :string,
    default: nil,
    doc: """
    The page's own path. The stream tabs, the time range and the column
    choices are links to it with the query parameters `options/1`
    reads; without it they are not shown.
    """

  attr :device_path, :string,
    default: nil,
    doc: "Path prefix of the device page; a device is linked to `<device_path>/<id>`."

  attr :filter, :boolean,
    default: true,
    doc: "Show the device filter. Its form sends a `filter` change event with `device`."

  attr :actions, :boolean,
    default: true,
    doc: "Show Pause / Resume (`SootAdmin.Actions`) on each stream."

  attr :read_at, :any, default: nil, doc: "When the feed was read; shown when given."

  @doc "Render the feed returned by `load/2`."
  def feed(assigns) do
    ~H"""
    <div id={@id} class={["soot-feed", @feed.stream && "soot-fill"]}>
      <UI.toolbar id={"#{@id}-toolbar"}>
        <nav :if={@feed.stream && @path} id={"#{@id}-streams"} class="soot-seg" aria-label="Streams">
          <.link
            :for={stream <- @feed.streams}
            id={"#{@id}-tab-#{stream.name}"}
            patch={path(@path, @feed, stream: stream.name)}
            aria-current={to_string(stream.name == @feed.stream)}
          >
            {stream.name}
            <span class="soot-muted">{tab_count(stream.result)}</span>
          </.link>
        </nav>

        <form :if={@filter} id={"#{@id}-filter"} phx-change="filter" class="soot-field">
          <label class="soot-label" for={"#{@id}-filter-device"}>Device</label>
          <select name="device" id={"#{@id}-filter-device"} class="soot-select">
            <option value="">All devices</option>
            <option
              :for={{serial, id} <- @feed.device_options}
              value={id}
              selected={id == @feed.device_id}
            >
              {serial}
            </option>
          </select>
        </form>

        <div :if={@path && @feed.streams not in [nil, []]} class="soot-field">
          <span class="soot-label">Charts</span>
          <nav id={"#{@id}-ranges"} class="soot-seg" aria-label="Time range">
            <.link
              :for={range <- ranges()}
              id={"#{@id}-range-#{range}"}
              patch={path(@path, @feed, range: range)}
              aria-current={to_string(range == @feed.range)}
            >
              {range}
            </.link>
          </nav>
        </div>

        <div :if={@path && @feed.stream} class="soot-field">
          <span class="soot-label">Rows</span>
          <nav id={"#{@id}-limits"} class="soot-seg" aria-label="Rows shown">
            <.link
              :for={limit <- limits()}
              patch={path(@path, @feed, limit: limit)}
              aria-current={to_string(limit == @feed.limit)}
            >
              {limit}
            </.link>
          </nav>
        </div>

        <:actions>
          <span id={"#{@id}-loaded-at"} class="soot-muted soot-small">
            <span :if={@read_at}>read {Format.time(@read_at)} · </span>latest {@feed.limit} rows · times in UTC
          </span>
        </:actions>
      </UI.toolbar>

      <UI.empty :if={@feed.streams == nil} id={"#{@id}-unavailable"}>
        Telemetry streams are not available to this user.
      </UI.empty>
      <UI.empty :if={@feed.streams == []} id={"#{@id}-empty"}>
        No telemetry streams are registered.
      </UI.empty>

      <section
        :for={stream <- shown(@feed)}
        id={"#{@id}-stream-#{stream.name}"}
        class={if @feed.stream, do: "soot-fill", else: "soot-panel"}
      >
        <div class={if @feed.stream, do: "soot-toolbar", else: "soot-panel-head"}>
          <h3 class="soot-heading">{stream.name}</h3>
          <UI.status id={"#{@id}-stream-#{stream.name}-status"} value={stream.status} />
          <.figures id={"#{@id}-stream-#{stream.name}"} result={stream.result} />
          <span :if={stream.table} class="soot-muted soot-mono">{stream.table}</span>
          <Actions.button
            :if={@actions and stream.status == :active}
            kind="stream"
            action="pause"
            id={stream.id}
          />
          <Actions.button
            :if={@actions and stream.status == :paused}
            kind="stream"
            action="resume"
            id={stream.id}
          />
        </div>

        <div class={if @feed.stream, do: "soot-feed-body soot-fill", else: "soot-panel-body soot-feed-body"}>
          <.charts
            :if={stream.chart}
            id={"#{@id}-stream-#{stream.name}"}
            stream={stream}
            feed={@feed}
            path={@path}
          />
          <.rows
            id={"#{@id}-stream-#{stream.name}"}
            result={stream.result}
            serials={@feed.device_serials}
            device_path={@device_path}
          />
        </div>
      </section>
    </div>
    """
  end

  defp limits, do: @limits

  # Computed in the template, not assigned: an assign made here would
  # count as changed on every render and resend the whole feed.
  defp shown(feed), do: Enum.filter(feed.streams || [], &(feed.stream in [nil, &1.name]))

  defp tab_count({:ok, %{count: count}}), do: Format.count(count)
  defp tab_count({:error, _}), do: "!"

  @doc """
  The page's `path` with the feed's options as the query parameters
  `options/1` reads, after `change`: any of `:stream`, `:device`,
  `:range`, `:limit` and `:columns`. Choosing another stream starts
  from that stream's default columns.

      push_patch(socket, to: SootAdmin.TelemetryFeed.path("/admin/telemetry", feed, device: id))
  """
  @spec path(String.t(), t(), keyword()) :: String.t()
  def path(path, feed, change) do
    options =
      Keyword.merge(
        [
          stream: feed.stream,
          device: feed.device_id,
          range: feed.range,
          limit: feed.limit,
          columns: feed.columns
        ],
        change
      )

    # another stream starts from its default columns
    options =
      if Keyword.has_key?(change, :stream) and feed.stream,
        do: Keyword.put(options, :columns, %{}),
        else: options

    fixed = Map.get(feed, :fixed, [])

    query =
      [
        stream: unless_fixed(:stream, fixed, options[:stream]),
        device: unless_fixed(:device, fixed, options[:device]),
        range: unless_default(options[:range], @default_range),
        rows: unless_fixed(:limit, fixed, unless_default(options[:limit], @default_limit)),
        cols: cols_param(options[:columns])
      ]
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)

    if query == [], do: path, else: path <> "?" <> URI.encode_query(query)
  end

  defp unless_fixed(key, fixed, value), do: if(key not in fixed, do: value)
  defp unless_default(value, default), do: if(value != default, do: value)

  defp cols_param(columns) when map_size(columns) == 0, do: nil

  defp cols_param(columns) do
    columns
    |> Enum.sort()
    |> Enum.flat_map(fn
      {stream, []} -> ["#{stream}."]
      {stream, names} -> Enum.map(names, &"#{stream}.#{&1}")
    end)
    |> Enum.join(",")
  end

  attr :id, :string, required: true
  attr :result, :any, required: true

  defp figures(%{result: {:ok, _snapshot}} = assigns) do
    ~H"""
    <span id={"#{@id}-count"}>
      {Format.count(elem(@result, 1).count)} {if elem(@result, 1).count == 1, do: "row", else: "rows"}
    </span>
    <span id={"#{@id}-newest"} class="soot-muted">newest {Format.time(elem(@result, 1).newest)}</span>
    """
  end

  defp figures(assigns), do: ~H""

  # ─── charts ────────────────────────────────────────────────────────────

  attr :id, :string, required: true
  attr :stream, :map, required: true
  attr :feed, :map, required: true
  attr :path, :string, default: nil

  defp charts(assigns) do
    ~H"""
    <div id={"#{@id}-charts"} class={["soot-feed-charts", @feed.stream && "soot-feed-charts-row"]}>
      <nav :if={@path} id={"#{@id}-columns"} class="soot-seg" aria-label="Charted columns">
        <.link
          :for={column <- @stream.chart.columns}
          id={"#{@id}-column-#{column}"}
          patch={path(@path, @feed, columns: toggle(@feed.columns, @stream.name, @stream.chart, column))}
          aria-pressed={to_string(column in @stream.chart.selected)}
        >
          {column}
        </.link>
      </nav>
      <div :if={@stream.chart.selected != []} class="soot-charts">
        <Chart.line
          :for={column <- @stream.chart.selected}
          id={"#{@id}-chart-#{column}"}
          title={column}
          {chart_assigns(@stream.chart.result, column, @feed)}
        />
      </div>
    </div>
    """
  end

  defp toggle(columns, stream, chart, column) do
    selected =
      if column in chart.selected,
        do: chart.selected -- [column],
        else: Enum.filter(chart.columns, &(&1 in [column | chart.selected]))

    Map.put(columns, stream, selected)
  end

  defp chart_assigns({:error, message}, _column, feed) do
    {seconds, bucket} = range_spec(feed.range)
    until = DateTime.utc_now()

    %{
      error: message,
      from: DateTime.add(until, -seconds, :second),
      until: until,
      bucket: bucket,
      series: []
    }
  end

  defp chart_assigns({:ok, result}, column, feed) do
    series =
      result.series
      |> Enum.map(fn series ->
        %{
          name: series_name(series.device_id, feed),
          points:
            for %{at: at, values: %{^column => value}} <- series.points do
              Map.put(value, :at, at)
            end
        }
      end)
      |> Enum.sort_by(& &1.name)

    %{
      from: result.from,
      until: result.until,
      bucket: result.bucket,
      series: series,
      note:
        if(result.other_devices > 0,
          do:
            "the #{length(result.series)} devices with the most rows; " <>
              "#{result.other_devices} more not drawn"
        )
    }
  end

  defp series_name(nil, _feed), do: "all rows"
  defp series_name(id, feed), do: Map.get(feed.device_serials, id) || String.slice(id, 0, 8)

  # ─── rows ──────────────────────────────────────────────────────────────

  attr :id, :string, required: true
  attr :result, :any, required: true
  attr :serials, :map, required: true
  attr :device_path, :string, default: nil

  defp rows(%{result: {:error, message}} = assigns) do
    assigns = assign(assigns, :message, message)

    ~H"""
    <UI.note id={"#{@id}-error"} role="alert" kind={:bad}>{@message}</UI.note>
    """
  end

  defp rows(%{result: {:ok, %{rows: []}}} = assigns) do
    ~H"""
    <UI.empty id={"#{@id}-no-rows"}>No rows yet.</UI.empty>
    """
  end

  defp rows(%{result: {:ok, %{rows: nil}}} = assigns), do: ~H""

  defp rows(%{result: {:ok, _snapshot}} = assigns) do
    ~H"""
    <div class="soot-table-wrap">
      <table id={"#{@id}-rows"} class="soot-table">
        <thead>
          <tr>
            <th :for={column <- columns(@result)} class={align(column)}>{column.name}</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- elem(@result, 1).rows}>
            <td :for={column <- columns(@result)} class={align(column)}>
              <.cell
                column={column}
                value={Map.get(row, column.name)}
                serials={@serials}
                device_path={@device_path}
              />
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  defp columns({:ok, snapshot}), do: Enum.reject(snapshot.columns, &(&1.name == "tenant_id"))

  defp align(%{name: name}) when name in ~w(device_id tenant_id), do: nil

  defp align(%{type: type}) do
    if Atom.to_string(type) =~ ~r/^(u?int|float)/, do: "soot-num"
  end

  attr :column, :map, required: true
  attr :value, :any, required: true
  attr :serials, :map, required: true
  attr :device_path, :string, default: nil

  defp cell(%{column: %{name: "device_id"}, value: id} = assigns) when is_binary(id) do
    ~H"""
    <.link
      :if={@serials[@value] && @device_path}
      navigate={"#{@device_path}/#{@value}"}
      title={@value}
      class="soot-mono"
    >
      {@serials[@value]}
    </.link>
    <span :if={@serials[@value] && !@device_path} title={@value} class="soot-mono">
      {@serials[@value]}
    </span>
    <UI.id :if={!@serials[@value]} value={@value} />
    """
  end

  defp cell(%{value: %DateTime{}} = assigns), do: ~H"{Format.time_ms(@value)}"
  defp cell(%{value: %NaiveDateTime{}} = assigns), do: ~H"{Format.time_ms(@value)}"
  defp cell(%{value: nil} = assigns), do: ~H(<span class="soot-muted">—</span>)

  defp cell(%{column: %{type: type}} = assigns) when type in [:string, :binary] do
    ~H"""
    <span class="soot-clip" title={Format.value(@value)}>{Format.value(@value)}</span>
    """
  end

  defp cell(assigns), do: ~H"{Format.value(@value)}"
end
