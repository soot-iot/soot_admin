defmodule SootAdmin.TelemetryFeedTest do
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest

  alias SootAdmin.TelemetryFeed
  alias SootAdmin.Test.{FakeClickHouse, Seeds}
  alias SootAdmin.Test.Fixtures.VibrationStream

  setup do
    Seeds.reset!()
    previous = FakeClickHouse.install!()
    on_exit(fn -> FakeClickHouse.uninstall!(previous) end)

    tenant = Ash.UUID.generate()
    other_tenant = Ash.UUID.generate()
    device = Seeds.device!(tenant, "A-1", state: :operational)
    other_device = Seeds.device!(other_tenant, "B-1", state: :operational)
    {:ok, _} = SootTelemetry.Registry.register(VibrationStream)

    FakeClickHouse.insert!("telemetry_vibration", [
      row(tenant, device.id, 1, 0.1 + 0.2),
      row(tenant, device.id, 2, nil),
      row(tenant, Ash.UUID.generate(), 3, 3.0),
      row(other_tenant, other_device.id, 4, 4.0)
    ])

    %{
      admin: %{role: :admin, tenant_id: tenant},
      other_admin: %{role: :admin, tenant_id: other_tenant},
      device: device,
      other_device: other_device
    }
  end

  defp row(tenant, device_id, sequence, axis_x) do
    %{
      "ts" => DateTime.add(~U[2026-04-27 12:00:00.000000Z], sequence, :second),
      "tenant_id" => tenant,
      "device_id" => device_id,
      "axis_x" => axis_x,
      "sequence" => sequence
    }
  end

  defp vibration(feed), do: Enum.find(feed.streams, &(&1.name == "vibration"))

  describe "load/2" do
    test "the actor's tenant's rows, the stream's columns, serials of readable devices",
         %{admin: admin, device: device} do
      feed = TelemetryFeed.load(admin)

      assert %{status: :active, table: "telemetry_vibration", result: {:ok, snapshot}} =
               vibration(feed)

      assert snapshot.count == 3
      assert snapshot.newest == ~U[2026-04-27 12:00:03.000000Z]
      assert Enum.map(snapshot.rows, & &1["sequence"]) == [3, 2, 1]
      assert Enum.map(snapshot.columns, & &1.name) == ~w(ts tenant_id device_id axis_x sequence)

      # the device of row 3 does not exist: it has no serial
      assert feed.device_serials == %{device.id => "A-1"}
      assert feed.device_options == [{"A-1", device.id}]
      assert feed.limit == 50
      assert feed.device_id == nil
    end

    test "another tenant's admin reads that tenant", %{
      other_admin: other,
      other_device: other_device
    } do
      feed = TelemetryFeed.load(other)
      assert {:ok, %{count: 1, rows: [%{"sequence" => 4}]}} = vibration(feed).result
      assert feed.device_serials == %{other_device.id => "B-1"}
    end

    test ":device_id and :limit", %{admin: admin, device: device, other_device: other_device} do
      feed = TelemetryFeed.load(admin, device_id: device.id, limit: 1)
      assert feed.device_id == device.id
      assert {:ok, %{count: 2, rows: [%{"sequence" => 2}]}} = vibration(feed).result

      # another tenant's device: the tenant restriction still applies
      assert {:ok, %{count: 0, rows: []}} =
               vibration(TelemetryFeed.load(admin, device_id: other_device.id)).result
    end

    test "a device id that is not a UUID is ignored", %{admin: admin} do
      feed = TelemetryFeed.load(admin, device_id: "' OR 1=1 --")
      assert feed.device_id == nil
      assert {:ok, %{count: 3}} = vibration(feed).result
    end

    test "an actor who may not read the streams gets no stream, and ClickHouse is not asked" do
      for actor <- [%{role: :viewer, tenant_id: Ash.UUID.generate()}, nil] do
        feed = TelemetryFeed.load(actor)
        assert feed.streams == nil
        assert feed.device_options == []
        assert feed.device_serials == %{}
      end

      assert FakeClickHouse.queries() == []
    end

    test "an admin without a tenant sees the stream but none of its rows" do
      feed = TelemetryFeed.load(%{role: :admin})
      assert {:error, "Your user may not read this stream's rows."} = vibration(feed).result
      assert FakeClickHouse.queries() == []
    end

    test "ClickHouse failures are carried per stream", %{admin: admin} do
      FakeClickHouse.down!()
      assert {:error, "ClickHouse: " <> reason} = vibration(TelemetryFeed.load(admin)).result
      assert reason =~ "connection refused"

      FakeClickHouse.reset!()
      assert {:error, "ClickHouse: " <> reason} = vibration(TelemetryFeed.load(admin)).result
      assert reason =~ "Unknown table"
    end
  end

  describe "load/2, one stream at a time" do
    setup do
      {:ok, _} = SootTelemetry.Registry.register(SootAdmin.Test.Fixtures.AmbientStream)

      FakeClickHouse.insert!("telemetry_ambient", [
        %{"ts" => ~U[2026-04-27 12:00:00.000000Z], "temperature" => 21.5}
      ])

      :ok
    end

    defp named(feed, name), do: Enum.find(feed.streams, &(&1.name == name))

    test "the selected stream gets rows and charts, the others are only counted", %{admin: admin} do
      feed = TelemetryFeed.load(admin, stream: "vibration")
      assert feed.stream == "vibration"
      assert {:ok, %{count: 3, rows: [_, _, _]}} = named(feed, "vibration").result
      assert %{columns: ["axis_x"], selected: ["axis_x"]} = named(feed, "vibration").chart

      assert {:ok, %{count: 1, rows: nil, newest: ~U[2026-04-27 12:00:00.000000Z]}} =
               named(feed, "ambient").result

      assert named(feed, "ambient").chart == nil

      statements = Enum.map(FakeClickHouse.queries(), &elem(&1, 0))
      assert Enum.count(statements, &(&1 =~ "FROM `telemetry_ambient`")) == 1
    end

    test ":first and a name that is no stream select the first one", %{admin: admin} do
      assert TelemetryFeed.load(admin, stream: :first).stream == "ambient"
      assert TelemetryFeed.load(admin, stream: "nope").stream == "ambient"
      assert TelemetryFeed.load(admin).stream == nil
    end

    test "without :stream every stream is read in full", %{admin: admin} do
      feed = TelemetryFeed.load(admin)
      assert {:ok, %{rows: [_]}} = named(feed, "ambient").result
      assert {:ok, %{rows: [_, _, _]}} = named(feed, "vibration").result
      assert %{columns: ["temperature"]} = named(feed, "ambient").chart
    end
  end

  describe "load/2, charts" do
    @now ~U[2026-04-27 13:00:00Z]

    setup %{admin: admin, device: device} do
      second = Seeds.device!(admin.tenant_id, "A-2", state: :operational)

      FakeClickHouse.reset!()

      FakeClickHouse.insert!(
        "telemetry_vibration",
        # A-1: a sample a minute from 12:10 to 12:19, none 12:20..12:29, then 12:30..12:39
        # A-2: 12:50 and 12:51
        # two samples in one minute: averaged
        # the day before
        for(
          m <- Enum.to_list(10..19) ++ Enum.to_list(30..39),
          do: sample(admin, device, m, m / 10)
        ) ++
          [sample(admin, second, 50, 7.0), sample(admin, second, 51, 9.0)] ++
          [sample(admin, second, 51, 10.0, 30)] ++
          [
            %{
              "ts" => ~U[2026-04-26 20:00:00.000000Z],
              "tenant_id" => admin.tenant_id,
              "device_id" => device.id,
              "axis_x" => 100.0,
              "sequence" => 1
            }
          ]
      )

      %{second: second}
    end

    defp sample(admin, device, minute, value, second \\ 0) do
      %{
        "ts" => DateTime.add(~U[2026-04-27 12:00:00.000000Z], minute * 60 + second, :second),
        "tenant_id" => admin.tenant_id,
        "device_id" => device.id,
        "axis_x" => value,
        "sequence" => minute
      }
    end

    defp series(feed, device) do
      {:ok, result} = vibration(feed).chart.result
      Enum.find(result.series, &(&1.device_id == device.id))
    end

    test "an hour in one-minute buckets, a series per device, averaged in the bucket",
         %{admin: admin, device: device, second: second} do
      feed = TelemetryFeed.load(admin, now: @now)
      assert feed.range == "1h"

      assert {:ok, %{from: ~U[2026-04-27 12:00:00Z], until: @now, bucket: 60, other_devices: 0}} =
               vibration(feed).chart.result

      points = series(feed, device).points
      assert length(points) == 20

      assert hd(points) == %{
               at: ~U[2026-04-27 12:10:00Z],
               values: %{"axis_x" => %{avg: 1.0, min: 1.0, max: 1.0, count: 1}}
             }

      # nothing is made up for 12:20..12:29
      refute Enum.any?(points, &(&1.at == ~U[2026-04-27 12:25:00Z]))

      assert [_, %{at: ~U[2026-04-27 12:51:00Z], values: %{"axis_x" => bucket}}] =
               series(feed, second).points

      assert bucket == %{avg: 9.5, min: 9.0, max: 10.0, count: 2}
      assert feed.device_serials[second.id] == "A-2"
    end

    test "the range sets the bucket; a device filter gives one series",
         %{admin: admin, device: device} do
      feed = TelemetryFeed.load(admin, now: @now, range: "24h", device_id: device.id)

      assert {:ok, %{bucket: 900, from: ~U[2026-04-26 13:00:00Z], series: [series]}} =
               vibration(feed).chart.result

      assert series.device_id == device.id
      assert series.rows == 21

      assert %{at: ~U[2026-04-26 20:00:00Z], values: %{"axis_x" => %{avg: 100.0}}} =
               hd(series.points)

      # 12:10..12:14 in the 12:00 quarter: (1.0 + 1.1 + 1.2 + 1.3 + 1.4) / 5
      assert %{values: %{"axis_x" => %{avg: avg, min: 1.0, max: 1.4, count: 5}}} =
               Enum.at(series.points, 1)

      assert_in_delta avg, 1.2, 1.0e-9

      for {range, bucket} <- [{"6h", 300}, {"7d", 3_600}] do
        assert {:ok, %{bucket: ^bucket}} =
                 vibration(TelemetryFeed.load(admin, now: @now, range: range)).chart.result
      end

      assert_raise ArgumentError, ~r/unknown range/, fn ->
        TelemetryFeed.load(admin, range: "3 weeks")
      end
    end

    test "columns: the numeric ones without ids and the sequence number; a selection; none",
         %{admin: admin} do
      assert %{columns: ["axis_x"], selected: ["axis_x"]} =
               vibration(TelemetryFeed.load(admin, now: @now)).chart

      none = TelemetryFeed.load(admin, now: @now, columns: %{"vibration" => []})
      assert %{selected: [], result: {:ok, nil}} = vibration(none).chart

      # a name that is no numeric column of the stream never reaches the reader
      odd = TelemetryFeed.load(admin, now: @now, columns: %{"vibration" => ["device_id", "x`"]})
      assert %{selected: [], result: {:ok, nil}} = vibration(odd).chart
    end

    test "charts: false reads no series", %{admin: admin} do
      FakeClickHouse.reset!()
      FakeClickHouse.insert!("telemetry_vibration", [])
      feed = TelemetryFeed.load(admin, charts: false)
      assert vibration(feed).chart == nil
      refute Enum.any?(FakeClickHouse.queries(), fn {statement, _} -> statement =~ "intDiv" end)
    end

    test "another tenant's admin gets no series of this tenant; a failure is carried per chart",
         %{admin: admin, other_admin: other} do
      assert {:ok, %{series: []}} = vibration(TelemetryFeed.load(other, now: @now)).chart.result

      FakeClickHouse.down!()

      assert %{columns: ["axis_x"], result: {:error, "ClickHouse: " <> _}} =
               vibration(TelemetryFeed.load(admin, now: @now)).chart
    end

    test "feed/1 draws the charts with range and column links", %{admin: admin, device: device} do
      html =
        render_component(&TelemetryFeed.feed/1,
          feed: TelemetryFeed.load(admin, now: @now, stream: "vibration"),
          path: "/admin/telemetry",
          read_at: @now
        )

      assert html =~ ~s|id="soot-telemetry-stream-vibration-chart-axis_x"|
      assert html =~ "avg per 1 min"
      assert html =~ ~s|<path class="soot-chart-line"|
      assert html =~ "A-2"
      assert html =~ "read 2026-04-27 13:00:00"
      # links keep what is selected and change one thing
      assert html =~ ~s|href="/admin/telemetry?stream=vibration&amp;range=6h"|
      assert html =~ ~s|href="/admin/telemetry?stream=vibration&amp;cols=vibration."|
      assert html =~ ~s|href="/admin/telemetry?stream=vibration&amp;rows=200"|
      assert html =~ ~s|aria-current="true"|

      html =
        render_component(&TelemetryFeed.feed/1,
          feed:
            TelemetryFeed.load(admin,
              now: @now,
              stream: "vibration",
              device_id: device.id,
              range: "6h",
              columns: %{"vibration" => []}
            ),
          path: "/admin/telemetry"
        )

      refute html =~ "soot-chart-line"
      assert html =~ ~s|aria-pressed="false"|

      assert html =~
               ~s|href="/admin/telemetry?stream=vibration&amp;device=#{device.id}&amp;range=6h&amp;cols=vibration.axis_x"|
    end

    test "an error is shown in the chart's place", %{admin: admin} do
      FakeClickHouse.down!()

      html =
        render_component(&TelemetryFeed.feed/1, feed: TelemetryFeed.load(admin), path: "/t")

      assert html =~ ~s|id="soot-telemetry-stream-vibration-chart-axis_x-error" role="alert"|
    end
  end

  describe "options/1 and path/3" do
    test "reads the page's query parameters, and leaves out what it does not know" do
      id = Ash.UUID.generate()

      assert TelemetryFeed.options(%{
               "stream" => "cpu",
               "device" => id,
               "range" => "6h",
               "rows" => "200",
               "cols" => "cpu.load_1m,cpu.load_5m,memory."
             }) == [
               stream: "cpu",
               device_id: id,
               range: "6h",
               limit: 200,
               columns: %{"cpu" => ["load_1m", "load_5m"], "memory" => []}
             ]

      assert TelemetryFeed.options(%{}) == []

      assert TelemetryFeed.options(%{
               "stream" => "",
               "range" => "10y",
               "rows" => "999999",
               "cols" => "nodot",
               "device" => ["x"]
             }) == [columns: %{}]
    end

    test "path/3 writes them back; another stream starts from its default columns", %{
      admin: admin
    } do
      feed =
        TelemetryFeed.load(admin,
          stream: "vibration",
          range: "24h",
          limit: 200,
          columns: %{"vibration" => ["axis_x"]},
          charts: false
        )

      assert TelemetryFeed.path("/t", feed, []) ==
               "/t?stream=vibration&range=24h&rows=200&cols=vibration.axis_x"

      assert TelemetryFeed.path("/t", feed, stream: "other") ==
               "/t?stream=other&range=24h&rows=200"

      assert TelemetryFeed.path("/t", feed, device: "") ==
               "/t?stream=vibration&range=24h&rows=200&cols=vibration.axis_x"

      params = URI.decode_query(URI.parse(TelemetryFeed.path("/t", feed, range: "7d")).query)

      assert Keyword.take(TelemetryFeed.options(params), [:range, :limit]) == [
               range: "7d",
               limit: 200
             ]

      assert TelemetryFeed.path("/t", TelemetryFeed.load(admin, charts: false), []) == "/t"
    end
  end

  describe "feed/1" do
    test "renders figures, rows and controls", %{admin: admin, device: device} do
      html =
        render_component(&TelemetryFeed.feed/1,
          feed: TelemetryFeed.load(admin),
          device_path: "/d"
        )

      assert html =~ "3 rows"
      assert html =~ "2026-04-27 12:00:03"
      assert html =~ ~s|href="/d/#{device.id}"|
      assert html =~ "A-1"
      # a Float32 read back as a double is printed short; NULL is a dash
      assert html =~ "0.3"
      refute html =~ "0.30000000000000004"
      assert html =~ "—"
      refute html =~ ">tenant_id<"
      assert html =~ ~s|phx-change="filter"|
      assert html =~ "soot-action-stream-pause-"
    end

    test "without filter, actions or device_path", %{admin: admin, device: device} do
      html =
        render_component(&TelemetryFeed.feed/1,
          feed: TelemetryFeed.load(admin),
          filter: false,
          actions: false
        )

      refute html =~ "<form"
      refute html =~ "soot-action-"
      refute html =~ "<a "
      assert html =~ ~s|title="#{device.id}"|
    end

    test "an unreadable feed and an empty one" do
      html = render_component(&TelemetryFeed.feed/1, feed: TelemetryFeed.load(nil))
      assert html =~ "soot-telemetry-unavailable"

      Seeds.reset!()
      html = render_component(&TelemetryFeed.feed/1, feed: TelemetryFeed.load(%{role: :admin}))
      assert html =~ "soot-telemetry-empty"
    end

    test "an error is an alert, in place of the rows", %{admin: admin} do
      FakeClickHouse.down!()
      html = render_component(&TelemetryFeed.feed/1, feed: TelemetryFeed.load(admin))
      assert html =~ ~s|id="soot-telemetry-stream-vibration-error"|
      assert html =~ ~s|role="alert"|
      refute html =~ "soot-telemetry-stream-vibration-rows"
    end
  end
end
