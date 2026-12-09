defmodule SootAdmin.ChartTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias SootAdmin.Chart

  @from ~U[2026-04-27 12:00:00Z]
  @until ~U[2026-04-27 13:00:00Z]

  defp at(minute), do: DateTime.add(@from, minute * 60, :second)

  defp point(minute, avg, extra \\ %{}),
    do: Map.merge(%{at: at(minute), avg: avg, min: avg - 1, max: avg + 1, count: 2}, extra)

  defp plot(series, opts \\ []) do
    Chart.plot(%{
      from: Keyword.get(opts, :from, @from),
      until: Keyword.get(opts, :until, @until),
      bucket: Keyword.get(opts, :bucket, 60),
      series: series
    })
  end

  defp moves(path), do: length(Regex.scan(~r/M/, path))

  describe "plot/1" do
    test "a point sits at the middle of its bucket, at its average, on the stated scale" do
      plot = plot([%{name: "a", points: [point(0, 10), point(1, 20), point(2, 30)]}])
      [series] = plot.series

      # y covers the band (9..31) on nice ticks: 0, 10, 20, 30, 40
      assert plot.y_range == "0 – 40"
      assert Enum.map(plot.y_ticks, & &1.label) == ~w(0 10 20 30 40)
      assert Enum.map(plot.y_ticks, & &1.pos) == ~w(100.000 75.000 50.000 25.000 0.000)

      # minute 0 is the bucket 12:00..12:01: its middle is 30 s of 3600 s = 8.3 of 1000;
      # value 10 on a 0..40 axis is three quarters of the way down
      assert series.line == "M8.3,750.0L25.0,500.0L41.7,250.0"
      assert series.dots == nil
    end

    test "nothing is drawn across missing samples: a gap splits the line" do
      points = Enum.map([0, 1, 2, 10, 11, 12], &point(&1, 5))
      [series] = plot([%{name: "a", points: points}]).series

      assert moves(series.line) == 2
      assert series.dots == nil
    end

    test "the spacing of a series is its own: samples every five minutes are joined" do
      points = Enum.map([0, 5, 10, 15], &point(&1, 5))
      [series] = plot([%{name: "a", points: points}]).series
      assert moves(series.line) == 1

      # one sample missing (20), then two more
      points = Enum.map([0, 5, 10, 15, 25, 30], &point(&1, 5))
      [series] = plot([%{name: "a", points: points}]).series
      assert moves(series.line) == 2
    end

    test "a sample with a gap on both sides is a dot" do
      points = Enum.map([0, 1, 10, 20, 21], &point(&1, 5))
      [series] = plot([%{name: "a", points: points}]).series

      assert moves(series.line) == 2
      assert series.dots =~ ~r/^M\d+\.\d,\d+\.\dh0\.01$/
    end

    test "one series gets a min-max band; several get a legend and no band" do
      one = plot([%{name: "a", points: [point(0, 5), point(1, 6)]}])
      assert one.band?
      refute one.legend?
      assert hd(one.series).band =~ ~r/^M.*Z$/

      two =
        plot([
          %{name: "a", points: [point(0, 5), point(1, 6)]},
          %{name: "b", points: [point(0, 7), point(1, 8)]}
        ])

      refute two.band?
      assert two.legend?

      assert Enum.map(two.series, &{&1.name, &1.index, &1.band}) == [
               {"a", 1, false},
               {"b", 2, false}
             ]

      # without the band the axis covers the averages only
      assert two.y_range == "5 – 8"
    end

    test "points without min and max (a rollup) draw no band" do
      plot = plot([%{name: "a", points: [%{at: at(0), avg: 1.0}, %{at: at(1), avg: 2.0}]}])
      refute plot.band?
    end

    test "the time axis is the range asked for, with ticks on round UTC times" do
      plot = plot([%{name: "a", points: [point(30, 5)]}])
      assert Enum.map(plot.x_ticks, & &1.label) == ~w(12:00 12:10 12:20 12:30 12:40 12:50 13:00)
      assert hd(plot.x_ticks).pos == "0.000"
      assert List.last(plot.x_ticks).pos == "100.000"

      week =
        plot([%{name: "a", points: [%{at: ~U[2026-04-25 00:00:00Z], avg: 1}]}],
          from: ~U[2026-04-20 12:00:00Z],
          until: ~U[2026-04-27 12:00:00Z],
          bucket: 3_600
        )

      assert Enum.map(week.x_ticks, & &1.label) == ~w(04-21 04-23 04-25 04-27)

      day =
        plot([%{name: "a", points: [%{at: ~U[2026-04-27 00:00:00Z], avg: 1}]}],
          from: ~U[2026-04-26 12:00:00Z],
          until: ~U[2026-04-27 12:00:00Z],
          bucket: 900
        )

      # midnight is labelled with the date
      assert Enum.map(day.x_ticks, & &1.label) == ~w(12:00 18:00 04-27 06:00 12:00)
    end

    test "points outside the range and values that are not numbers are not drawn" do
      plot =
        plot([
          %{
            name: "a",
            points: [
              %{at: ~U[2026-04-27 11:59:00Z], avg: 100},
              point(1, 5),
              %{at: at(2), avg: nil},
              %{at: @until, avg: 100}
            ]
          }
        ])

      assert length(plot.columns) == 1
      assert plot.y_range == "4.0 – 6.0"
    end

    test "a hover column per bucket with data, naming every series' values" do
      plot =
        plot([
          %{name: "a", points: [point(0, 5), point(1, 6)]},
          %{name: "b", points: [point(1, 7.5)]}
        ])

      assert [first, second] = plot.columns
      assert first.label == "2026-04-27 12:00:00 – 12:01:00 UTC"
      assert first.index == 1
      assert second.index == 2
      assert [%{index: 1, name: "a", avg: "5", detail: "min 4 · max 6 · n 2"}] = first.rows
      assert [%{name: "a", avg: "6"}, %{name: "b", avg: "7.5"}] = second.rows
      assert plot.buckets == 60
    end

    test "a constant series still has an axis around it" do
      plot = plot([%{name: "a", points: [%{at: at(0), avg: 5.0}, %{at: at(1), avg: 5.0}]}])
      assert plot.y_range == "4.50 – 5.50"
    end

    test "large values get k, M and G on the axis" do
      scale = Chart.y_scale(2.0e9, 8.2e9)
      assert Enum.map(scale.ticks, & &1.label) == ~w(2G 4G 6G 8G 10G)

      assert Enum.map(Chart.y_scale(122.10e9, 122.30e9).ticks, & &1.label) ==
               ~w(122.10G 122.15G 122.20G 122.25G 122.30G)

      assert Enum.map(Chart.y_scale(0.0, 15_000.0).ticks, & &1.label) == ~w(0k 5k 10k 15k)
      assert Enum.map(Chart.y_scale(0.0, 1_500.0).ticks, & &1.label) == ~w(0 500 1000 1500)
      assert Enum.map(Chart.y_scale(0.1, 0.35).ticks, & &1.label) == ~w(0.1 0.2 0.3 0.4)
    end

    test "no points at all" do
      assert %{empty?: true, series: [], columns: []} = plot([])
      assert %{empty?: true} = plot([%{name: "a", points: []}])
    end

    test "at most eight series are drawn; the rest are counted" do
      series = for n <- 1..10, do: %{name: "s#{n}", points: [point(0, n), point(1, n)]}
      plot = plot(series)
      assert length(plot.series) == 8
      assert plot.dropped == 2
    end
  end

  describe "line/1" do
    defp render_chart(assigns) do
      render_component(
        &Chart.line/1,
        Map.merge(%{id: "c", title: "load_1m", from: @from, until: @until, bucket: 60}, assigns)
      )
    end

    test "lines, axes, the stated y range, hover values and a legend" do
      html =
        render_chart(%{
          series: [
            %{name: "DEMO-1", points: [point(0, 5), point(1, 6)]},
            %{name: "DEMO-2", points: [point(0, 7), point(1, 8)]}
          ]
        })

      assert html =~ ~s|<span class="soot-chart-title">load_1m</span>|
      assert html =~ "y 5 – 8 · avg per 1 min · UTC"
      assert html =~ ~s|<path class="soot-chart-line" d="M8.3,|
      assert html =~ ~s|class="soot-series-2"|
      assert html =~ "2026-04-27 12:00:00 – 12:01:00 UTC"
      assert html =~ "<strong>5</strong>"
      assert html =~ "min 4 · max 6 · n 2"
      assert html =~ ~s|id="c-legend"|
      assert html =~ "DEMO-2"
      assert html =~ ~s|preserveAspectRatio="none"|
      refute html =~ "soot-chart-message"
    end

    test "one series: a band, and no legend" do
      html = render_chart(%{series: [%{name: "DEMO-1", points: [point(0, 5), point(1, 6)]}]})
      assert html =~ "band min–max"
      assert html =~ ~s|<path class="soot-chart-band"|
      refute html =~ ~s|id="c-legend"|
    end

    test "no data is said, not drawn as a flat line" do
      html = render_chart(%{series: [%{name: "DEMO-1", points: []}]})
      assert html =~ ~s|id="c-empty"|
      assert html =~ "No data in this range."
      refute html =~ "<svg"
    end

    test "an error takes the plot's place" do
      html =
        render_chart(%{
          error: "ClickHouse: no connection",
          series: [%{name: "a", points: [point(0, 1)]}]
        })

      assert html =~ ~s|id="c-error" role="alert"|
      assert html =~ "ClickHouse: no connection"
      refute html =~ "<svg"
    end

    test "the measure and a note are part of the heading" do
      html =
        render_chart(%{
          measure: "quantile",
          note: "3 more not drawn",
          bucket: 300,
          series: [%{name: "a", points: [%{at: at(0), avg: 1.0}, %{at: at(5), avg: 2.0}]}]
        })

      assert html =~ "quantile per 5 min · UTC · 3 more not drawn"
    end
  end

  test "bucket_label/1" do
    assert Chart.bucket_label(15) == "15 s"
    assert Chart.bucket_label(300) == "5 min"
    assert Chart.bucket_label(3_600) == "1 h"
    assert Chart.bucket_label(86_400) == "1 d"
  end
end
