defmodule SootAdmin.Chart do
  @moduledoc """
  A time-series line chart rendered on the server: an SVG for the lines
  and plain HTML for the axis labels, the legend and the values shown
  on hover. It needs no JavaScript, no hook and no asset of the host
  app beyond `priv/soot_admin.css`.

      <SootAdmin.Chart.line
        id="cpu-load"
        title="load_1m"
        from={~U[2026-04-27 12:00:00Z]}
        until={~U[2026-04-27 13:00:00Z]}
        bucket={60}
        series={[%{name: "DEMO-0001", points: [%{at: ~U[2026-04-27 12:00:00Z], avg: 0.4, min: 0.1, max: 0.9, count: 5}]}]}
      />

  What it draws, and what it does not:

    * one point per time bucket, at the middle of the bucket, at the
      bucket's average. Nothing is smoothed or interpolated.
    * a line only between neighbouring samples. A series' samples are
      taken to arrive at its smallest spacing in the range; two points
      further apart than that are not joined, so missing data is a gap.
      A point with a gap on both sides is drawn as a dot.
    * with a single series, a band from the bucket's minimum to its
      maximum behind the line.
    * the time axis in UTC over exactly `from`..`until`, whether or not
      there is data at the ends.
    * a y axis that covers the data (it does not start at zero unless
      the data does); its range is written in the chart's heading.
    * hovering a bucket marks it and shows, in the corner of the plot
      away from the pointer, its time span and for every series the
      average, minimum, maximum and number of samples.
    * `error` shows the message in place of the plot; no points at all
      shows "No data in this range".

  At most eight series are drawn (the stylesheet has eight series
  colours, assigned in the order given); the rest are dropped and
  counted in the heading.
  """

  use Phoenix.Component

  alias SootAdmin.Format

  @max_series 8
  @x_steps [
    60,
    120,
    300,
    600,
    900,
    1_800,
    3_600,
    7_200,
    10_800,
    21_600,
    43_200,
    86_400,
    172_800,
    604_800
  ]

  @type point :: %{
          required(:at) => DateTime.t(),
          required(:avg) => number(),
          optional(:min) => number(),
          optional(:max) => number(),
          optional(:count) => non_neg_integer()
        }

  @type series :: %{name: String.t(), points: [point()]}

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :from, DateTime, required: true
  attr :until, DateTime, required: true
  attr :bucket, :integer, required: true, doc: "Bucket width in seconds."
  attr :series, :list, default: [], doc: "`[%{name: ..., points: [...]}]`; see `t:series/0`."
  attr :error, :string, default: nil
  attr :note, :string, default: nil, doc: "Appended to the heading, e.g. what was left out."

  attr :measure, :string,
    default: "avg",
    doc:
      "What a point is, for the heading: `avg` of the bucket, or a rollup's `quantile`, `count`, ..."

  @doc "A line chart of `series` over `from`..`until`."
  def line(assigns) do
    assigns = assign(assigns, :plot, plot(assigns))

    ~H"""
    <figure id={@id} class="soot-chart">
      <figcaption class="soot-chart-head">
        <span class="soot-chart-title">{@title}</span>
        <span id={"#{@id}-sub"} class="soot-chart-sub">{subtitle(@plot, @bucket, @measure, @note)}</span>
      </figcaption>

      <p :if={@error} id={"#{@id}-error"} role="alert" class="soot-chart-message">{@error}</p>
      <p :if={!@error && @plot.empty?} id={"#{@id}-empty"} class="soot-chart-message">
        No data in this range.
      </p>

      <div :if={!@error && !@plot.empty?} class="soot-chart-body">
        <div class="soot-chart-y">
          <span :for={tick <- @plot.y_ticks}>{tick.label}</span>
          <i :for={tick <- @plot.y_ticks} style={"top:#{tick.pos}%"}>{tick.label}</i>
        </div>
        <div class="soot-chart-plot">
          <svg
            class="soot-chart-svg"
            viewBox="0 0 1000 1000"
            preserveAspectRatio="none"
            role="img"
            aria-label={"#{@title}: #{subtitle(@plot, @bucket, @measure, nil)}"}
          >
            <line
              :for={tick <- @plot.y_ticks}
              class="soot-chart-gridline"
              x1="0"
              x2="1000"
              y1={tick.svg}
              y2={tick.svg}
            />
            <line
              :for={tick <- @plot.x_ticks}
              class="soot-chart-gridline"
              y1="0"
              y2="1000"
              x1={tick.svg}
              x2={tick.svg}
            />
            <g :for={series <- @plot.series} class={"soot-series-#{series.index}"}>
              <path :if={series.band} class="soot-chart-band" d={series.band} />
              <path :if={series.line} class="soot-chart-line" d={series.line} />
              <path :if={series.dots} class="soot-chart-dots" d={series.dots} />
            </g>
          </svg>
          <div class="soot-chart-cols" style={"grid-template-columns:repeat(#{@plot.buckets},1fr)"}>
            <div
              :for={col <- @plot.columns}
              class={["soot-chart-col", col.pos > 50 && "soot-chart-col-right"]}
              style={"grid-column:#{col.index}"}
            >
              <div class="soot-chart-tip">
                <div>{col.label}</div>
                <table>
                  <tr :for={row <- col.rows}>
                    <td :if={@plot.legend?}>
                      <span class={"soot-chart-key soot-series-#{row.index}"}></span>
                    </td>
                    <td><strong>{row.avg}</strong></td>
                    <td :if={@plot.legend?}>{row.name}</td>
                    <td class="soot-muted">{row.detail}</td>
                  </tr>
                </table>
              </div>
            </div>
          </div>
        </div>
        <div class="soot-chart-x">
          <i :for={tick <- @plot.x_ticks} class={tick.class} style={"left:#{tick.pos}%"}>
            {tick.label}
          </i>
        </div>
      </div>

      <ul :if={!@error && @plot.legend?} id={"#{@id}-legend"} class="soot-chart-legend">
        <li :for={series <- @plot.series}>
          <span class={"soot-chart-key soot-series-#{series.index}"}></span>{series.name}
        </li>
      </ul>
    </figure>
    """
  end

  defp subtitle(plot, bucket, measure, note) do
    [
      !plot.empty? && "y #{plot.y_range}",
      "#{measure} per #{bucket_label(bucket)}",
      plot.band? && "band min–max",
      "UTC",
      plot.dropped > 0 && "#{plot.dropped} more series not drawn",
      note
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  @doc "A bucket width in words: `15 s`, `5 min`, `1 h`, `1 d`."
  @spec bucket_label(pos_integer()) :: String.t()
  def bucket_label(seconds) when rem(seconds, 86_400) == 0, do: "#{div(seconds, 86_400)} d"
  def bucket_label(seconds) when rem(seconds, 3_600) == 0, do: "#{div(seconds, 3_600)} h"
  def bucket_label(seconds) when rem(seconds, 60) == 0, do: "#{div(seconds, 60)} min"
  def bucket_label(seconds), do: "#{seconds} s"

  # ─── geometry ──────────────────────────────────────────────────────────

  @doc """
  The geometry `line/1` renders, from its `from`, `until`, `bucket` and
  `series` assigns: SVG path data in a 1000 × 1000 box, tick positions
  in percent, and the hover columns. Public so that it can be tested
  and reused; not a stable format.
  """
  @spec plot(map()) :: map()
  def plot(%{from: from, until: until, bucket: bucket} = assigns) do
    from = DateTime.to_unix(from)
    until = max(DateTime.to_unix(until), from + 1)
    {kept, rest} = assigns |> Map.get(:series, []) |> Enum.split(@max_series)

    series =
      for %{points: points} = series <- kept do
        points =
          for %{at: at, avg: avg} = point <- points,
              is_number(avg),
              unix = DateTime.to_unix(at),
              unix >= from and unix < until do
            Map.put(point, :unix, unix)
          end

        %{name: to_string(series.name), points: Enum.sort_by(points, & &1.unix)}
      end

    band? =
      match?([_], series) and
        Enum.any?(hd(series).points, &(is_number(&1[:min]) and is_number(&1[:max])))

    values = Enum.flat_map(series, &values(&1.points, band?))

    if values == [] do
      %{
        empty?: true,
        band?: false,
        legend?: false,
        dropped: length(rest),
        series: [],
        columns: [],
        buckets: 0,
        x_ticks: [],
        y_ticks: [],
        y_range: nil
      }
    else
      scale = y_scale(Enum.min(values), Enum.max(values))
      x = fn unix -> (unix + bucket / 2 - from) / (until - from) * 1000 end
      y = fn value -> (scale.hi - value) / (scale.hi - scale.lo) * 1000 end

      drawn =
        series
        |> Enum.with_index(1)
        |> Enum.map(fn {series, index} ->
          runs = runs(series.points)

          %{
            name: series.name,
            index: index,
            line: line_path(runs, x, y),
            dots: dots_path(runs, x, y),
            band: band? && band_path(runs, x, y, bucket, from, until)
          }
        end)

      %{
        empty?: false,
        band?: band?,
        legend?: length(series) > 1,
        dropped: length(rest),
        series: drawn,
        columns: columns(series, from, until, bucket),
        buckets: max(div(until - from + bucket - 1, bucket), 1),
        x_ticks: x_ticks(from, until),
        y_ticks: scale.ticks,
        y_range: "#{scale.lo_label} – #{scale.hi_label}"
      }
    end
  end

  defp values(points, band?) do
    Enum.flat_map(points, fn point ->
      if band?,
        do: Enum.filter([point.avg, point[:min], point[:max]], &is_number/1),
        else: [point.avg]
    end)
  end

  # Runs of neighbouring samples. The spacing of the samples is the
  # smallest distance between two of them; anything further apart is a
  # gap.
  defp runs([]), do: []

  defp runs(points) do
    spacing =
      points
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [a, b] -> b.unix - a.unix end)
      |> Enum.min(fn -> nil end)

    points
    |> Enum.chunk_while(
      [],
      fn
        point, [] -> {:cont, [point]}
        point, [last | _] = run when point.unix - last.unix <= spacing -> {:cont, [point | run]}
        point, run -> {:cont, Enum.reverse(run), [point]}
      end,
      fn run -> {:cont, Enum.reverse(run), []} end
    )
  end

  defp line_path(runs, x, y) do
    runs
    |> Enum.filter(&match?([_, _ | _], &1))
    |> Enum.map_join(" ", fn [first | rest] ->
      "M#{xy(first.unix, first.avg, x, y)}" <>
        Enum.map_join(rest, "", &"L#{xy(&1.unix, &1.avg, x, y)}")
    end)
    |> nil_if_empty()
  end

  defp dots_path(runs, x, y) do
    runs
    |> Enum.filter(&match?([_], &1))
    |> Enum.map_join(" ", fn [point] -> "M#{xy(point.unix, point.avg, x, y)}h0.01" end)
    |> nil_if_empty()
  end

  # The band of a run: along the maxima, back along the minima. A run
  # of one point is a bar one bucket wide.
  defp band_path(runs, x, y, bucket, _from, _until) do
    runs
    |> Enum.filter(fn run -> Enum.all?(run, &(is_number(&1[:min]) and is_number(&1[:max]))) end)
    |> Enum.map_join(" ", fn
      [point] ->
        left = num(x.(point.unix - bucket / 2))
        right = num(x.(point.unix + bucket / 2))
        top = num(y.(point.max))
        bottom = num(y.(point.min))
        "M#{left},#{top}L#{right},#{top}L#{right},#{bottom}L#{left},#{bottom}Z"

      [first | rest] = run ->
        "M#{xy(first.unix, first.max, x, y)}" <>
          Enum.map_join(rest, "", &"L#{xy(&1.unix, &1.max, x, y)}") <>
          Enum.map_join(Enum.reverse(run), "", &"L#{xy(&1.unix, &1.min, x, y)}") <> "Z"
    end)
    |> nil_if_empty()
  end

  defp xy(unix, value, x, y), do: "#{num(x.(unix))},#{num(y.(value))}"
  defp num(value), do: :erlang.float_to_binary(value * 1.0, decimals: 1)
  defp pct(value), do: :erlang.float_to_binary(value * 1.0, decimals: 3)

  defp nil_if_empty(""), do: nil
  defp nil_if_empty(path), do: path

  # One hover column per bucket that has a point in any series.
  defp columns(series, from, until, bucket) do
    legend? = length(series) > 1

    series
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {series, index} ->
      Enum.map(series.points, &{&1.unix, index, series.name, &1})
    end)
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {unix, entries} ->
      left = (unix - from) / (until - from) * 100

      %{
        index: div(unix - from, bucket) + 1,
        pos: left,
        label: span_label(unix, bucket),
        rows:
          for {_unix, index, name, point} <- Enum.sort_by(entries, &elem(&1, 1)) do
            %{
              index: index,
              name: legend? && name,
              avg: Format.value(point.avg),
              detail: detail(point)
            }
          end
      }
    end)
  end

  # One sample in the bucket is its own minimum and maximum.
  defp detail(%{min: min, max: max, count: 1}) when is_number(min) and is_number(max), do: "n 1"

  defp detail(%{min: min, max: max, count: count}) when is_number(min) and is_number(max),
    do: "min #{Format.value(min)} · max #{Format.value(max)} · n #{count}"

  defp detail(_point), do: nil

  defp span_label(unix, bucket) do
    from = DateTime.from_unix!(unix)
    until = DateTime.from_unix!(unix + bucket)
    "#{Format.time(from)} – #{until |> Format.time() |> String.slice(11, 8)} UTC"
  end

  # ─── axes ──────────────────────────────────────────────────────────────

  @doc false
  def y_scale(lo, hi) when lo == hi do
    pad = if lo == 0, do: 1.0, else: abs(lo) * 0.1
    y_scale(lo - pad, hi + pad)
  end

  def y_scale(lo, hi) do
    step = nice_step((hi - lo) / 4)
    lo = Float.floor(lo / step) * step
    hi = Float.ceil(hi / step) * step
    count = round((hi - lo) / step)
    unit = unit(max(abs(lo), abs(hi)))

    ticks =
      for i <- 0..count do
        value = lo + i * step

        %{
          value: value,
          pos: pct((hi - value) / (hi - lo) * 100),
          svg: num((hi - value) / (hi - lo) * 1000),
          label: tick_label(value, step, unit)
        }
      end

    %{
      lo: lo,
      hi: hi,
      ticks: ticks,
      lo_label: tick_label(lo, step, unit),
      hi_label: tick_label(hi, step, unit)
    }
  end

  defp nice_step(raw) do
    magnitude = :math.pow(10, Float.floor(:math.log10(raw)))

    multiple =
      Enum.find([1, 2, 2.5, 5, 10], fn candidate -> candidate * magnitude >= raw * 0.999 end)

    multiple * magnitude
  end

  # Axis labels of large values are written with k, M, G or T
  # (powers of 1000); the hover shows the value in full.
  defp unit(largest) when largest >= 1.0e12, do: {1.0e12, "T"}
  defp unit(largest) when largest >= 1.0e9, do: {1.0e9, "G"}
  defp unit(largest) when largest >= 1.0e6, do: {1.0e6, "M"}
  defp unit(largest) when largest >= 1.0e4, do: {1.0e3, "k"}
  defp unit(_largest), do: {1.0, ""}

  defp tick_label(value, step, {divisor, suffix}) do
    step = step / divisor
    decimals = if step >= 1, do: 0, else: min(6, ceil(-:math.log10(step) - 1.0e-9))

    # a step of 2.5, 0.25, ... needs one digit more than its magnitude
    scaled = Float.round(step * :math.pow(10, decimals), 6)
    decimals = if frac?(scaled), do: decimals + 1, else: decimals

    text = :erlang.float_to_binary(value / divisor, decimals: decimals)
    if(text in ["-0", "-0.0", "-0.00"], do: String.trim_leading(text, "-"), else: text) <> suffix
  end

  defp frac?(value), do: value != Float.round(value)

  defp x_ticks(from, until) do
    span = until - from
    step = Enum.find(@x_steps, List.last(@x_steps), &(span / &1 <= 6))
    first = div(from + step - 1, step) * step

    for unix <- Stream.iterate(first, &(&1 + step)) |> Enum.take_while(&(&1 <= until)) do
      pos = (unix - from) / span * 100

      %{
        pos: pct(pos),
        svg: num(pos * 10),
        label: x_label(DateTime.from_unix!(unix), step),
        class:
          cond do
            pos < 6 -> "soot-chart-x-start"
            pos > 94 -> "soot-chart-x-end"
            true -> nil
          end
      }
    end
  end

  defp x_label(at, step) do
    if step >= 86_400 or (at.hour == 0 and at.minute == 0) do
      Calendar.strftime(at, "%m-%d")
    else
      Calendar.strftime(at, "%H:%M")
    end
  end
end
