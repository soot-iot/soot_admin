defmodule SootAdmin.SegmentChart do
  @moduledoc """
  Charts of a segment's rollup: `load/3` reads a segment's
  materialized view over a time range as an actor, and `charts/1`
  draws one chart per metric.

      result = SootAdmin.SegmentChart.load(actor, "cpu_five_minute", range: "24h")

      # <SootAdmin.SegmentChart.charts chart={result} path="/admin/segments/cpu_five_minute" />

  `chart_spec/2` is the step before that: the SQL
  (`SootSegments.Query.sql/2`), its columns and chart metadata, for a
  renderer of your own.

  ## Who may read what

  `load/3` reads the segment's row through Ash as the actor, so the
  policies of `SootSegments.segment_row/0` decide whether the actor may
  see the segment at all. The rows of its table are then restricted by
  tenant in the one place below (`tenant_scope/2`), mirroring
  `SootTelemetry.ClickHouse.Reader`:

    * a segment with a `tenant_id` dimension is only read with
      `tenant_id = <the actor's tenant_id>` (as a query parameter); an
      actor without a `tenant_id` is refused;
    * a segment without that dimension over a stream that has a
      `tenant_id` column holds every tenant's rows merged together, and
      is not charted for anyone;
    * a segment without that dimension over a stream without a
      `tenant_id` column (`tenant_scope :shared`) is read whole.

  ## What is drawn

  One series per metric, merged over every dimension except the
  tenant: the fleet's rollup. With `device_id:` (and a `device_id`
  dimension) it is that device's. A bucket of the chart is a bucket of
  the segment (`granularity`), never re-aggregated, so the ranges on
  offer are those the granularity covers in at most #{500} buckets.

  `status` is the segment's `SootSegments.SegmentRow` status. A
  `:paused` segment still charts (its table has no rows for the time it
  was paused, and the chart says it is paused); a `:retired` one is no
  longer queried: `load/3` returns an error for it and `chart_spec/2`
  raises `ArgumentError`, as `SootSegments.Query.sql/2` does, unless
  `:target` names the table to read. `status` is `nil` for an
  unregistered segment read through `:target`.
  """

  use Phoenix.Component

  alias SootAdmin.{Chart, Devices, Format, UI}
  alias SootSegments.Query
  alias SootSegments.Segment.Info

  @doc """
  Build a chart spec for the segment module over the given window.

  Options forwarded to `SootSegments.Query.sql/2`:
    * `:from`, `:until`, `:dims`, `:metrics`, `:target`.

  Plus chart-specific options:
    * `:title` — override the chart title.
    * `:x_axis` — column to use as the x axis. Default `:bucket`.
  """
  @spec chart_spec(module(), keyword()) :: %{
          sql: String.t(),
          columns: [map()],
          status: :active | :paused | :retired | nil,
          chart_meta: %{
            title: String.t(),
            x_axis: atom(),
            y_axes: [atom()],
            series_for: [%{name: atom(), kind: atom()}]
          }
        }
  def chart_spec(segment_module, opts \\ []) do
    %{sql: sql, columns: columns, status: status} = Query.cinder(segment_module, opts)

    metrics =
      segment_module
      |> Info.metrics()
      |> Enum.filter(&metric_in_opts?(&1, opts))

    %{
      sql: sql,
      columns: columns,
      status: status,
      chart_meta: %{
        title: Keyword.get(opts, :title, default_title(segment_module)),
        x_axis: Keyword.get(opts, :x_axis, :bucket),
        y_axes: Enum.map(metrics, & &1.name),
        series_for: Enum.map(metrics, &%{name: &1.name, kind: &1.aggregation})
      }
    }
  end

  defp metric_in_opts?(metric, opts) do
    case Keyword.get(opts, :metrics) do
      nil -> true
      list -> metric.name in list
    end
  end

  defp default_title(module) do
    "Segment #{Info.name(module)}"
  end

  # ─── reading ───────────────────────────────────────────────────────────

  @max_buckets 500
  @timeout 5_000
  @granularity_seconds %{minute: 60, five_minute: 300, hour: 3_600, day: 86_400}
  @ranges [
    {"1h", 3_600},
    {"6h", 21_600},
    {"24h", 86_400},
    {"7d", 604_800},
    {"30d", 2_592_000},
    {"90d", 7_776_000},
    {"1y", 31_536_000}
  ]

  @type loaded :: %{
          name: String.t(),
          module: module() | nil,
          status: atom() | nil,
          source: String.t() | nil,
          granularity: atom() | nil,
          bucket: pos_integer() | nil,
          dimensions: [atom()],
          metrics: [%{name: atom(), kind: atom()}],
          selected: [atom()],
          ranges: [String.t()],
          range: String.t() | nil,
          device_id: String.t() | nil,
          device_serial: String.t() | nil,
          from: DateTime.t() | nil,
          until: DateTime.t() | nil,
          result: {:ok, [map()]} | {:error, String.t()}
        }

  @doc """
  The options of `load/3` that a segment page keeps in its URL:
  `range`, `device` and `metrics` (comma separated).
  """
  @spec options(map()) :: keyword()
  def options(params) when is_map(params) do
    [
      range: is_binary(params["range"]) && params["range"] != "" && params["range"],
      device_id: is_binary(params["device"]) && params["device"] != "" && params["device"],
      metrics:
        case params["metrics"] do
          value when is_binary(value) -> String.split(value, ",", trim: true)
          _ -> nil
        end
    ]
    |> Enum.filter(fn {_key, value} -> value end)
  end

  @doc """
  Read the segment called `name` as `actor` for charting. Opts:

    * `:range` — one of the ranges the segment's granularity allows
      (`ranges` in the result); default the longest of at most 300
      buckets (a day of five-minute buckets, a week of hourly ones).
    * `:metrics` — names of the metrics to chart; default all.
    * `:device_id` — only that device (needs a `device_id` dimension).
    * `:now` — the end of the range; default the current time.

  Always returns the map `charts/1` renders. `result` is `{:ok, rows}`
  (one map per bucket: `:at` and the metric values by name) or
  `{:error, message}`: the segment does not exist or is not visible to
  the actor, it is not among the application's segment modules
  (`config :soot_segments, segments:`), it may not be read by tenant,
  or ClickHouse did not answer.
  """
  @spec load(term(), String.t(), keyword()) :: loaded()
  def load(actor, name, opts \\ []) do
    base = %{
      name: name,
      module: nil,
      status: nil,
      source: nil,
      granularity: nil,
      bucket: nil,
      dimensions: [],
      metrics: [],
      selected: [],
      ranges: [],
      range: nil,
      device_id: nil,
      device_serial: nil,
      from: nil,
      until: nil,
      result: {:error, "No segment #{name} is visible to this user."}
    }

    with {:ok, row} <- row(actor, name),
         base = %{base | status: row.status, source: to_string(Map.get(row, :source_stream))},
         {:module, module} when not is_nil(module) <- {:module, module(name)} do
      described = describe(base, module, opts)

      {result, from, until} =
        with :ok <- chartable(described),
             {:ok, tenant} <- tenant_scope(module, actor) do
          read(described, tenant, opts)
        else
          {:error, message} -> {{:error, message}, nil, nil}
        end

      %{
        described
        | result: result,
          from: from,
          until: until,
          device_serial: serial(described.device_id, actor)
      }
    else
      {:module, nil} ->
        %{
          base
          | result:
              {:error,
               "Segment #{name} is registered, but no module for it is listed under " <>
                 "`config :soot_segments, segments:`, so its metrics are not known here."}
        }

      :error ->
        base
    end
  end

  defp row(nil, _name), do: :error

  defp row(actor, name) do
    case SootSegments.segment_row().get_by_name(name, actor: actor, not_found_error?: false) do
      {:ok, %_{} = row} -> {:ok, row}
      _ -> :error
    end
  end

  defp module(name) do
    Enum.find(SootSegments.segments(), fn module ->
      Code.ensure_loaded?(module) and to_string(Info.name(module)) == name
    end)
  end

  defp describe(base, module, opts) do
    granularity = Info.granularity(module)
    bucket = Map.fetch!(@granularity_seconds, granularity)
    metrics = Enum.map(Info.metrics(module), &%{name: &1.name, kind: &1.aggregation})
    dimensions = Enum.map(Info.dimensions(module), & &1.name)
    ranges = for {range, seconds} <- @ranges, div(seconds, bucket) in 2..@max_buckets, do: range

    wanted = Keyword.get(opts, :metrics)

    selected =
      for %{name: name} <- metrics, wanted == nil or Atom.to_string(name) in wanted, do: name

    range =
      if Keyword.get(opts, :range) in ranges,
        do: Keyword.get(opts, :range),
        else: default_range(ranges, bucket)

    device_id = Keyword.get(opts, :device_id)

    %{
      base
      | module: module,
        granularity: granularity,
        bucket: bucket,
        dimensions: dimensions,
        metrics: metrics,
        selected: selected,
        ranges: ranges,
        range: range,
        device_id: if(:device_id in dimensions and Devices.uuid?(device_id), do: device_id)
    }
  end

  # The longest range that is at most 300 buckets, else the shortest.
  defp default_range(ranges, bucket) do
    ranges
    |> Enum.filter(fn range ->
      {_range, seconds} = List.keyfind(@ranges, range, 0)
      div(seconds, bucket) <= 300
    end)
    |> List.last() || List.first(ranges)
  end

  defp chartable(%{status: :retired}),
    do: {:error, "This segment is retired: its view is dropped and it is no longer read."}

  defp chartable(%{selected: []}), do: {:error, "No metric is selected."}
  defp chartable(_described), do: :ok

  @doc """
  The tenant a read of the segment `module` is restricted to for
  `actor`: `{:ok, tenant_id}`, `{:ok, nil}` for a segment that has no
  tenant to scope by, or `{:error, message}`. See "Who may read what".
  """
  @spec tenant_scope(module(), term()) :: {:ok, String.t() | nil} | {:error, String.t()}
  def tenant_scope(module, actor) do
    tenant_dimension? = Enum.any?(Info.dimensions(module), &(&1.name == :tenant_id))

    cond do
      tenant_dimension? and match?(%{tenant_id: id} when is_binary(id) and id != "", actor) ->
        {:ok, actor.tenant_id}

      tenant_dimension? ->
        {:error, "Your user has no tenant, and this segment is read by tenant."}

      source_has_tenant?(module) ->
        {:error,
         "This segment has no tenant_id dimension, so its rows merge every tenant's data. " <>
           "It is not charted here; add `dimension :tenant_id` to chart it per tenant."}

      true ->
        {:ok, nil}
    end
  end

  # Unknown counts as "has a tenant": nothing is shown on a guess.
  defp source_has_tenant?(module) do
    case Info.source_stream_module(module) do
      nil ->
        true

      stream ->
        Code.ensure_loaded?(stream) and
          Enum.any?(SootTelemetry.Stream.Info.fields(stream), &(&1.name == :tenant_id))
    end
  rescue
    _ -> true
  end

  defp read(described, tenant, opts) do
    {_range, seconds} = List.keyfind(@ranges, described.range, 0)
    now = Keyword.get(opts, :now) || DateTime.utc_now()
    bucket = described.bucket
    until = DateTime.from_unix!(div(DateTime.to_unix(now) + bucket - 1, bucket) * bucket)
    from = DateTime.add(until, -seconds, :second)

    conditions =
      [{:tenant_id, tenant}, {:device_id, described.device_id}]
      |> Enum.filter(fn {_dimension, value} -> value end)

    spec =
      chart_spec(described.module,
        from: from,
        until: until,
        dims: Enum.map(conditions, &elem(&1, 0)),
        metrics: described.selected
      )

    # The values are parameters; the dimension names are this module's own.
    where =
      case conditions do
        [] ->
          ""

        conditions ->
          " WHERE " <>
            Enum.map_join(conditions, " AND ", fn {dimension, _} ->
              "#{dimension} = {#{dimension}:String}"
            end)
      end

    statement =
      "SELECT * FROM (" <>
        String.trim_trailing(spec.sql, ";") <> ")" <> where <> " ORDER BY bucket ASC"

    params = Map.new(conditions, fn {dimension, value} -> {Atom.to_string(dimension), value} end)

    result =
      case query(statement, params) do
        {:ok, rows} ->
          names = Enum.map(spec.columns, & &1.name)
          {:ok, Enum.map(rows, &point(Enum.zip(names, &1), described.selected))}

        {:error, message} ->
          {:error, "ClickHouse: " <> message}
      end

    {result, from, until}
  end

  defp point(row, metrics) do
    row = Map.new(row)
    Map.merge(%{at: utc(row.bucket)}, Map.take(row, metrics))
  end

  defp utc(%DateTime{} = at), do: at
  defp utc(%NaiveDateTime{} = at), do: DateTime.from_naive!(at, "Etc/UTC")

  defp serial(nil, _actor), do: nil
  defp serial(device_id, actor), do: Map.get(Devices.serials([device_id], actor), device_id)

  # The ClickHouse writer's pool, as `SootTelemetry.ClickHouse.Reader`
  # uses it: the database and credentials the application runs with.
  defp query(statement, params) do
    module = Application.get_env(:soot_telemetry, :ch_module, Ch)
    pool = SootTelemetry.Writer.ClickHouse.pool_name()

    case module.query(pool, statement, params, timeout: @timeout) do
      {:ok, %{rows: rows}} when is_list(rows) ->
        {:ok, rows}

      {:ok, other} ->
        {:error, "unexpected result: " <> inspect(other)}

      {:error, %DBConnection.ConnectionError{message: message}} ->
        {:error, "no connection to ClickHouse: " <> first_sentence(message)}

      {:error, %{__exception__: true} = error} ->
        {:error, Exception.message(error)}

      {:error, other} ->
        {:error, inspect(other)}
    end
  rescue
    error -> {:error, Exception.message(error)}
  catch
    :exit, {:noproc, _} -> {:error, "the ClickHouse connection pool is not running"}
    :exit, reason -> {:error, "query exited: " <> inspect(reason)}
  end

  # Without the pool supervisor's name DBConnection puts in front, and
  # without its paragraph of pool-tuning advice.
  defp first_sentence(message) do
    message
    |> String.replace(~r/^\[[^\]]*\]\s*/, "")
    |> String.split(~r/\.\s/, parts: 2)
    |> hd()
  end

  # ─── component ─────────────────────────────────────────────────────────

  attr :chart, :map, required: true, doc: "What `load/3` returned."
  attr :id, :string, default: "soot-segment"

  attr :path, :string,
    default: nil,
    doc: "The page's own path; the range and metric choices are links to it."

  attr :back_path, :string, default: nil, doc: "Path of the segment list."
  attr :read_at, :any, default: nil

  @doc "Render a segment's charts: one per selected metric."
  def charts(assigns) do
    ~H"""
    <div id={@id} class="soot-feed soot-segment">
      <UI.toolbar>
        <.link :if={@back_path} navigate={@back_path}>All segments</.link>
        <h2 class="soot-title soot-mono">{@chart.name}</h2>
        <UI.status id={"#{@id}-status"} value={@chart.status} />
        <span :if={@chart.module} class="soot-muted">
          {@chart.granularity} buckets of {@chart.source}<span :if={@chart.dimensions != []}>
            by {Enum.join(@chart.dimensions, ", ")}</span>
          · {if @chart.device_id, do: "device #{@chart.device_serial || @chart.device_id}", else: "all devices merged"}
        </span>
        <div :if={@path && @chart.ranges != []} class="soot-field">
          <span class="soot-label">Range</span>
          <nav id={"#{@id}-ranges"} class="soot-seg" aria-label="Time range">
            <.link
              :for={range <- @chart.ranges}
              id={"#{@id}-range-#{range}"}
              patch={link(@path, @chart, range: range)}
              aria-current={to_string(range == @chart.range)}
            >
              {range}
            </.link>
          </nav>
        </div>
        <div :if={@path && @chart.metrics != []} class="soot-field">
          <span class="soot-label">Metrics</span>
          <nav id={"#{@id}-metrics"} class="soot-seg" aria-label="Metrics">
            <.link
              :for={metric <- @chart.metrics}
              id={"#{@id}-metric-#{metric.name}"}
              patch={link(@path, @chart, selected: toggle(@chart, metric.name))}
              aria-pressed={to_string(metric.name in @chart.selected)}
            >
              {metric.name}
            </.link>
          </nav>
        </div>
        <:actions>
          <span class="soot-muted soot-small">
            <span :if={@read_at}>read {Format.time(@read_at)} · </span>times in UTC
          </span>
        </:actions>
      </UI.toolbar>

      <UI.note :if={@chart.status == :paused} id={"#{@id}-paused"} kind={:warn}>
        This segment is paused: nothing is rolled up while it is, so the charts have a gap for that time.
      </UI.note>

      <UI.note
        :if={match?({:error, _}, @chart.result) and @chart.selected == []}
        id={"#{@id}-error"}
        role="alert"
        kind={:bad}
      >
        {elem(@chart.result, 1)}
      </UI.note>

      <div :if={@chart.selected != []} class="soot-charts">
        <Chart.line
          :for={metric <- Enum.filter(@chart.metrics, &(&1.name in @chart.selected))}
          id={"#{@id}-chart-#{metric.name}"}
          title={Atom.to_string(metric.name)}
          measure={Atom.to_string(metric.kind)}
          {chart_assigns(@chart, metric.name)}
        />
      </div>
    </div>
    """
  end

  defp toggle(chart, metric) do
    if metric in chart.selected,
      do: chart.selected -- [metric],
      else: for(%{name: name} <- chart.metrics, name in [metric | chart.selected], do: name)
  end

  defp link(path, chart, change) do
    selected = Keyword.get(change, :selected, chart.selected)

    query =
      [
        range: Keyword.get(change, :range, chart.range),
        device: chart.device_id,
        metrics: if(selected != Enum.map(chart.metrics, & &1.name), do: Enum.join(selected, ","))
      ]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    path <> "?" <> URI.encode_query(query)
  end

  defp chart_assigns(%{result: {:error, message}} = chart, _metric) do
    until = chart.until || DateTime.utc_now()

    %{
      error: message,
      from: chart.from || DateTime.add(until, -3_600, :second),
      until: until,
      bucket: chart.bucket,
      series: []
    }
  end

  defp chart_assigns(%{result: {:ok, rows}} = chart, metric) do
    points = for %{^metric => value, at: at} <- rows, is_number(value), do: %{at: at, avg: value}

    %{
      from: chart.from,
      until: chart.until,
      bucket: chart.bucket,
      series: [%{name: chart.device_serial || "all devices", points: points}]
    }
  end
end
