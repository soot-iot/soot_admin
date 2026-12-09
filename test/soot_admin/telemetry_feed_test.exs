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

  describe "feed/1" do
    test "renders figures, rows and controls", %{admin: admin, device: device} do
      html =
        render_component(&TelemetryFeed.feed/1,
          feed: TelemetryFeed.load(admin),
          device_path: "/d"
        )

      assert html =~ "3 rows"
      assert html =~ "2026-04-27T12:00:03.000Z"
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
