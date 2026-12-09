defmodule SootAdmin.SegmentChartTest do
  use ExUnit.Case, async: false

  alias SootAdmin.SegmentChart
  alias SootAdmin.Test.Fixtures.VibrationP95Segment

  setup do
    for resource <- [SootSegments.SegmentRow, SootSegments.SegmentVersion] do
      if :ets.whereis(resource) != :undefined do
        :ets.delete_all_objects(resource)
      end
    end

    {:ok, _} = SootSegments.Registry.register(VibrationP95Segment)
    :ok
  end

  test "chart_spec/2 produces sql + columns + chart_meta" do
    spec = SegmentChart.chart_spec(VibrationP95Segment)

    assert is_binary(spec.sql)
    assert is_list(spec.columns)
    assert is_map(spec.chart_meta)
  end

  test "config defaults: title from segment name, x_axis :bucket, every metric in y_axes" do
    spec = SegmentChart.chart_spec(VibrationP95Segment)

    assert spec.chart_meta.title == "Segment vibration_p95"
    assert spec.chart_meta.x_axis == :bucket
    assert :axis_x_p95 in spec.chart_meta.y_axes
    assert :samples in spec.chart_meta.y_axes
  end

  test ":metrics opt narrows y_axes" do
    spec = SegmentChart.chart_spec(VibrationP95Segment, metrics: [:samples])

    assert spec.chart_meta.y_axes == [:samples]
    refute :axis_x_p95 in spec.chart_meta.y_axes
  end

  test ":title opt overrides the default" do
    spec = SegmentChart.chart_spec(VibrationP95Segment, title: "Vibration p95 by device")
    assert spec.chart_meta.title == "Vibration p95 by device"
  end

  test "series_for carries each metric's name + aggregation kind" do
    spec = SegmentChart.chart_spec(VibrationP95Segment)
    assert %{name: :axis_x_p95, kind: :quantile} in spec.chart_meta.series_for
    assert %{name: :samples, kind: :count} in spec.chart_meta.series_for
  end

  test ":from / :until forward to the SQL window predicate" do
    from = ~U[2026-04-25 00:00:00Z]
    until = ~U[2026-04-26 00:00:00Z]

    spec = SegmentChart.chart_spec(VibrationP95Segment, from: from, until: until)

    # The literal format belongs to soot_segments; check the window
    # reached it rather than pinning its SQL.
    assert spec.sql == SootSegments.Query.sql(VibrationP95Segment, from: from, until: until)
    assert spec.sql =~ ~r/bucket >= .*2026-04-25/
    assert spec.sql =~ ~r/bucket <\s+.*2026-04-26/
  end

  test ":dims narrows the columns list" do
    spec = SegmentChart.chart_spec(VibrationP95Segment, dims: [:device_id])

    column_names = Enum.map(spec.columns, & &1.name)
    assert :device_id in column_names
    refute :tenant_id in column_names
  end

  test ":target overrides the MV table name in the SQL" do
    spec = SegmentChart.chart_spec(VibrationP95Segment, target: "vibration_p95_v42_archive")

    assert spec.sql =~ "FROM vibration_p95_v42_archive"
  end

  describe "segment status" do
    defp row!, do: SootSegments.SegmentRow.get_by_name!(:vibration_p95, authorize?: false)

    test "an active segment reports :active" do
      assert SegmentChart.chart_spec(VibrationP95Segment).status == :active
    end

    test "a paused segment still charts and says so" do
      SootSegments.SegmentRow.pause!(row!(), authorize?: false)

      spec = SegmentChart.chart_spec(VibrationP95Segment)
      assert spec.status == :paused
      assert spec.sql =~ "FROM segment_vibration_p95_v1"
    end

    test "a retired segment is refused unless a table is named" do
      SootSegments.SegmentRow.retire!(row!(), authorize?: false)

      assert_raise ArgumentError, ~r/is retired/, fn ->
        SegmentChart.chart_spec(VibrationP95Segment)
      end

      spec = SegmentChart.chart_spec(VibrationP95Segment, target: "segment_vibration_p95_v1")
      assert spec.status == :retired
    end
  end

  describe "load/3" do
    alias SootAdmin.Test.FakeClickHouse
    alias SootAdmin.Test.Fixtures.{AmbientDailySegment, VibrationMergedSegment}

    @tenant "0b1e2f3a-0000-4000-8000-00000000000a"
    @other_tenant "0b1e2f3a-0000-4000-8000-00000000000b"
    @device "0b1e2f3a-0000-4000-8000-0000000000d1"
    @now ~U[2026-04-27 12:30:00Z]

    setup do
      previous_ch = FakeClickHouse.install!()
      previous_segments = Application.get_env(:soot_segments, :segments)

      Application.put_env(:soot_segments, :segments, [
        VibrationP95Segment,
        VibrationMergedSegment,
        AmbientDailySegment
      ])

      on_exit(fn ->
        FakeClickHouse.uninstall!(previous_ch)
        Application.put_env(:soot_segments, :segments, previous_segments)
      end)

      {:ok, _} = SootSegments.Registry.register(VibrationMergedSegment)
      {:ok, _} = SootSegments.Registry.register(AmbientDailySegment)

      # The segment tables as the fake holds them: one merged row per bucket and dimensions.
      FakeClickHouse.insert!("segment_vibration_p95_v1", [
        merged(~U[2026-04-27 10:00:00Z], @tenant, 0.5, 10),
        merged(~U[2026-04-27 11:00:00Z], @tenant, 0.75, 12),
        merged(~U[2026-04-27 11:00:00Z], @other_tenant, 99.0, 7)
      ])

      FakeClickHouse.insert!("segment_ambient_daily_v1", [
        %{"bucket" => ~U[2026-04-26 00:00:00Z], "temperature_avg" => 21.5}
      ])

      %{admin: %{role: :admin, tenant_id: @tenant}}
    end

    defp merged(bucket, tenant, p95, samples) do
      %{"bucket" => bucket, "tenant_id" => tenant, "axis_x_p95" => p95, "samples" => samples}
    end

    defp last_statement, do: List.last(FakeClickHouse.queries())

    test "the actor's tenant's rollup, one row per bucket, with what the segment is",
         %{admin: admin} do
      chart = SegmentChart.load(admin, "vibration_p95", now: @now)

      assert %{
               name: "vibration_p95",
               module: VibrationP95Segment,
               status: :active,
               granularity: :hour,
               bucket: 3_600,
               dimensions: [:tenant_id, :device_id],
               selected: [:axis_x_p95, :samples],
               device_id: nil
             } = chart

      assert chart.metrics == [
               %{name: :axis_x_p95, kind: :quantile},
               %{name: :samples, kind: :count}
             ]

      # hourly buckets: a day up to a year would fit, a week is the longest under 300 buckets
      assert chart.ranges == ~w(6h 24h 7d)
      assert chart.range == "7d"
      assert chart.until == ~U[2026-04-27 13:00:00Z]
      assert chart.from == ~U[2026-04-20 13:00:00Z]

      assert chart.result ==
               {:ok,
                [
                  %{at: ~U[2026-04-27 10:00:00Z], axis_x_p95: 0.5, samples: 10},
                  %{at: ~U[2026-04-27 11:00:00Z], axis_x_p95: 0.75, samples: 12}
                ]}

      {statement, params} = last_statement()
      assert statement =~ ~r/^SELECT \* FROM \(SELECT\n    bucket,\n    tenant_id,/
      assert statement =~ ") WHERE tenant_id = {tenant_id:String} ORDER BY bucket ASC"
      assert params == %{"tenant_id" => @tenant}
      # merged over the device dimension
      refute statement =~ "device_id"
    end

    test "the other tenant's admin gets the other tenant's rows; hostile ids are values" do
      assert {:ok, [%{axis_x_p95: 99.0}]} =
               SegmentChart.load(%{role: :admin, tenant_id: @other_tenant}, "vibration_p95",
                 now: @now
               ).result

      assert {:ok, []} =
               SegmentChart.load(%{role: :admin, tenant_id: "' OR 1=1 --"}, "vibration_p95",
                 now: @now
               ).result

      {statement, params} = last_statement()
      refute statement =~ "OR 1=1"
      assert params["tenant_id"] == "' OR 1=1 --"
    end

    test "range, metrics and device from the options", %{admin: admin} do
      chart =
        SegmentChart.load(
          admin,
          "vibration_p95",
          SegmentChart.options(%{"range" => "24h", "metrics" => "samples", "device" => @device}) ++
            [now: @now]
        )

      assert chart.range == "24h"
      assert chart.selected == [:samples]
      assert chart.device_id == @device
      assert chart.from == ~U[2026-04-26 13:00:00Z]

      {statement, params} = last_statement()

      assert statement =~
               "WHERE tenant_id = {tenant_id:String} AND device_id = {device_id:String}"

      assert params == %{"tenant_id" => @tenant, "device_id" => @device}
      refute statement =~ "axis_x_p95"

      # a range the granularity does not allow, and a device that is no UUID, are ignored
      chart = SegmentChart.load(admin, "vibration_p95", range: "1h", device_id: "x", now: @now)
      assert chart.range == "7d"
      assert chart.device_id == nil
    end

    test "who may not read: no actor, no role, an admin without a tenant" do
      for actor <- [nil, %{role: :viewer, tenant_id: @tenant}] do
        chart = SegmentChart.load(actor, "vibration_p95", now: @now)
        assert chart.result == {:error, "No segment vibration_p95 is visible to this user."}
        assert chart.module == nil
      end

      assert {:error, "Your user has no tenant" <> _} =
               SegmentChart.load(%{role: :admin}, "vibration_p95", now: @now).result

      assert FakeClickHouse.queries() == []
    end

    test "a segment that merges every tenant's rows is not charted", %{admin: admin} do
      chart = SegmentChart.load(admin, "vibration_merged", now: @now)
      assert {:error, "This segment has no tenant_id dimension" <> _} = chart.result
      assert chart.metrics == [%{name: :samples, kind: :count}]
      assert FakeClickHouse.queries() == []
    end

    test "a segment of a shared stream is read whole", %{admin: admin} do
      chart = SegmentChart.load(admin, "ambient_daily", now: @now)
      assert chart.ranges == ~w(7d 30d 90d 1y)
      assert chart.range == "90d"
      assert chart.result == {:ok, [%{at: ~U[2026-04-26 00:00:00Z], temperature_avg: 21.5}]}

      {statement, params} = last_statement()
      refute statement =~ "WHERE tenant_id"
      assert params == %{}
    end

    test "unknown, unlisted and retired segments, and ClickHouse failing", %{admin: admin} do
      assert {:error, "No segment nope is visible" <> _} = SegmentChart.load(admin, "nope").result

      Application.put_env(:soot_segments, :segments, [])

      assert {:error, "Segment vibration_p95 is registered, but no module" <> _} =
               SegmentChart.load(admin, "vibration_p95").result

      Application.put_env(:soot_segments, :segments, [VibrationP95Segment])
      FakeClickHouse.down!()

      assert {:error, "ClickHouse: " <> _} =
               SegmentChart.load(admin, "vibration_p95", now: @now).result

      SootSegments.SegmentRow.retire!(row!(), authorize?: false)

      assert {:error, "This segment is retired" <> _} =
               SegmentChart.load(admin, "vibration_p95", now: @now).result
    end

    test "charts/1 draws a chart per selected metric, with range and metric links",
         %{admin: admin} do
      import Phoenix.LiveViewTest

      html =
        render_component(&SegmentChart.charts/1,
          chart: SegmentChart.load(admin, "vibration_p95", now: @now),
          path: "/admin/segments/vibration_p95",
          back_path: "/admin/segments"
        )

      assert html =~ ~s|id="soot-segment-chart-axis_x_p95"|
      assert html =~ ~s|id="soot-segment-chart-samples"|
      assert html =~ "quantile per 1 h"
      assert html =~ "count per 1 h"
      assert html =~ "hour buckets of vibration"
      assert html =~ "all devices merged"
      assert html =~ ~s|href="/admin/segments/vibration_p95?range=24h"|
      assert html =~ ~s|href="/admin/segments/vibration_p95?range=7d&amp;metrics=samples"|
      assert html =~ ~s|href="/admin/segments"|

      html =
        render_component(&SegmentChart.charts/1,
          chart: SegmentChart.load(admin, "vibration_merged", now: @now)
        )

      assert html =~ "This segment has no tenant_id dimension"
      assert html =~ ~s|role="alert"|
    end
  end
end
