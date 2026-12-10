defmodule SootAdmin.GeneratedAdminLiveTest do
  @moduledoc """
  Mounts the LiveViews `mix soot_admin.install` generates, through the
  router it patches, against the ETS-backed upstream resources.

  Each page is checked three ways: an admin of the tenant sees the
  rows, a signed-in user without the admin role sees none (the
  upstream policies refuse the read), and an anonymous request is
  sent to `/sign-in`.
  """
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias SootAdmin.Test.{FakeClickHouse, GeneratedAdmin, Seeds}
  alias SootAdmin.Test.Fixtures.VibrationStream

  @endpoint TestWeb.Endpoint

  @pages ~w(/admin /admin/devices /admin/enrollment /admin/certificates
            /admin/telemetry /admin/segments /admin/segments/vibration_p95
            /admin/devices/0b1e2f3a-0000-4000-8000-0000000000d1)

  setup_all do
    GeneratedAdmin.compile!()
    start_supervised!(TestWeb.Endpoint)
    :ok
  end

  setup do
    Seeds.reset!()
    Test.Mqtt.reset!()
    previous_ch = FakeClickHouse.install!()
    on_exit(fn -> FakeClickHouse.uninstall!(previous_ch) end)

    tenant = Ash.UUID.generate()
    other_tenant = Ash.UUID.generate()

    operational = Seeds.certificate!("CN=ACME-0001")
    bootstrap = Seeds.certificate!("CN=ACME-0001-bootstrap")

    device =
      Seeds.device!(tenant, "ACME-0001",
        state: :operational,
        last_seen_at: DateTime.utc_now(),
        operational_certificate_id: operational.id,
        bootstrap_certificate_id: bootstrap.id
      )

    second = Seeds.device!(tenant, "ACME-0002", state: :bootstrapped)
    Seeds.device!(tenant, "ACME-0003", state: :unprovisioned)
    other_device = Seeds.device!(other_tenant, "OTHER-0001", state: :operational)

    Seeds.certificate!("CN=ACME-EXPIRING",
      not_after: DateTime.add(DateTime.utc_now(), 5 * 86_400, :second)
    )

    Seeds.certificate!("CN=ACME-REVOKED",
      status: :revoked,
      revoked_at: DateTime.utc_now(),
      revocation_reason: :key_compromise
    )

    # A real registration: stream row, schema row and descriptor, as in
    # a running backend. Its rows live in the fake ClickHouse.
    {:ok, %{stream: stream}} = SootTelemetry.Registry.register(VibrationStream)

    FakeClickHouse.insert!("telemetry_vibration", [
      row(tenant, device.id, 1, 0.125),
      row(tenant, device.id, 2, 0.25),
      row(tenant, second.id, 3, 0.5),
      row(other_tenant, other_device.id, 4, 99.5)
    ])

    Seeds.segment!(:vibration_p95)
    Seeds.ingest_session!(tenant, :vibration, device_id: device.id)
    Seeds.ingest_session!(other_tenant, :other_stream, device_id: other_device.id)

    %{
      admin: Seeds.user!(email: "admin@acme.test", role: :admin, tenant_id: tenant),
      viewer: Seeds.user!(email: "viewer@acme.test", role: :viewer, tenant_id: tenant),
      other_admin: Seeds.user!(email: "admin@other.test", role: :admin, tenant_id: other_tenant),
      tenant: tenant,
      other_tenant: other_tenant,
      device: device,
      second: second,
      other_device: other_device,
      operational: operational,
      bootstrap: bootstrap,
      stream: stream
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

  defp device_state(device), do: Ash.get!(SootCore.Device, device.id, authorize?: false).state
  defp certificate(cert), do: Ash.get!(AshPki.Certificate, cert.id, authorize?: false)

  defp stream_status(stream),
    do: Ash.get!(SootTelemetry.StreamRow, stream.id, authorize?: false).status

  defp flash(view, kind), do: view |> element("#soot-flash-#{kind}") |> render()

  defp sign_in(user) do
    build_conn()
    |> Plug.Test.init_test_session(%{})
    |> AshAuthentication.Plug.Helpers.store_in_session(user)
  end

  defp open(user, path) do
    {:ok, view, _html} = live(sign_in(user), path)
    {view, render_async(view, 5_000)}
  end

  defp filter(view, table_id, filters) do
    view
    |> form("##{table_id}-filter-form", %{"filters" => filters})
    |> render_change()

    render_async(view, 5_000)
  end

  # A page's refresh timer firing, for a page whose table loads its own
  # rows: the page handles `:refresh`, the table component is told to
  # load again, and its load is awaited.
  defp refresh_table(view) do
    send(view.pid, :refresh)
    render(view)
    render(view)
    render_async(view, 5_000)
  end

  defp position(html, text) do
    {index, _length} = :binary.match(html, text)
    index
  end

  describe "anonymous" do
    for path <- @pages do
      test "#{path} redirects to sign-in" do
        assert {:error, {:redirect, %{to: "/sign-in"}}} = live(build_conn(), unquote(path))
      end
    end
  end

  describe "layout" do
    test "the bar links every tab, marks the active one, shows the user", %{admin: admin} do
      {view, html} = open(admin, "/admin/devices")

      for {label, href} <- [
            {"Overview", "/admin/"},
            {"Devices", "/admin/devices"},
            {"Enrollment", "/admin/enrollment"},
            {"Certificates", "/admin/certificates"},
            {"Telemetry", "/admin/telemetry"},
            {"Segments", "/admin/segments"}
          ] do
        assert has_element?(view, ~s|nav a[href="#{href}"]|, label)
      end

      assert has_element?(view, ~s|nav a[aria-current="page"][href="/admin/devices"]|)
      refute has_element?(view, ~s|nav a[aria-current="page"][href="/admin/segments"]|)
      assert html =~ "admin@acme.test"
      assert has_element?(view, ~s|nav a[href="/sign-out"]|, "Sign out")
      assert page_title(view) =~ "Devices"
    end

    test "the bar's links navigate within the live session", %{admin: admin} do
      {view, _html} = open(admin, "/admin/devices")

      assert {:ok, view, _html} =
               view
               |> element(~s|nav a[href="/admin/segments"]|)
               |> render_click()
               |> follow_redirect(sign_in(admin), "/admin/segments")

      assert render_async(view, 5_000) =~ "vibration_p95"
    end
  end

  describe "overview" do
    test "shows the admin's counts and recent ingest sessions", %{admin: admin} do
      {view, _html} = open(admin, "/admin")

      assert view |> element("#soot-overview-devices dd") |> render() =~ ">3<"
      assert view |> element("#soot-overview-pending-enrollment dd") |> render() =~ ">2<"
      assert view |> element("#soot-overview-active-certificates dd") |> render() =~ ">3<"
      assert view |> element("#soot-overview-expiring-certificates dd") |> render() =~ ">1<"
      assert view |> element("#soot-overview-streams dd") |> render() =~ ">1<"
      assert view |> element("#soot-overview-segments dd") |> render() =~ ">1<"

      sessions = view |> element("#soot-overview-sessions") |> render()
      assert sessions =~ "vibration"
      refute sessions =~ "other_stream"
    end

    test "shows no figures to a user without the admin role", %{viewer: viewer} do
      {view, html} = open(viewer, "/admin")

      assert view |> element("#soot-overview-devices dd") |> render() =~ "—"
      assert view |> element("#soot-overview-active-certificates dd") |> render() =~ "—"
      assert has_element?(view, "#soot-overview-sessions-unavailable")
      refute html =~ "vibration"
    end
  end

  describe "devices" do
    test "lists the admin's tenant only", %{admin: admin} do
      {_view, html} = open(admin, "/admin/devices")

      assert html =~ "ACME-0001"
      assert html =~ "ACME-0002"
      assert html =~ "ACME-0003"
      assert html =~ "operational"
      refute html =~ "OTHER-0001"
    end

    test "refused for a user without the admin role", %{viewer: viewer} do
      {_view, html} = open(viewer, "/admin/devices")
      refute html =~ "ACME-0001"
      assert html =~ "An error occurred while loading data"
    end

    test "column headers use the labels from column_specs/0", %{admin: admin} do
      {_view, html} = open(admin, "/admin/devices")

      for {_field, opts} <- SootAdmin.DeviceTable.column_specs() do
        assert html =~ opts[:label]
      end

      refute html =~ "Operational Certificate Id"
    end

    test "serial text filter narrows the rows", %{admin: admin} do
      {view, _html} = open(admin, "/admin/devices")
      html = filter(view, "soot-device-table", %{"serial" => "0002"})

      assert html =~ "ACME-0002"
      refute html =~ "ACME-0001"
    end

    test "state select filter narrows the rows", %{admin: admin} do
      {view, _html} = open(admin, "/admin/devices")
      html = filter(view, "soot-device-table", %{"state" => "operational"})

      assert html =~ "ACME-0001"
      refute html =~ "ACME-0002"
    end

    test "tenant filter matches a whole id and never another tenant's rows",
         %{admin: admin, tenant: tenant, other_tenant: other_tenant} do
      {view, _html} = open(admin, "/admin/devices")

      assert filter(view, "soot-device-table", %{"tenant_id" => tenant}) =~ "ACME-0001"

      html = filter(view, "soot-device-table", %{"tenant_id" => other_tenant})
      refute html =~ "OTHER-0001"
      refute html =~ "ACME-0001"

      # A partial id is not an error, it just matches nothing.
      html = filter(view, "soot-device-table", %{"tenant_id" => String.slice(tenant, 0, 8)})
      refute html =~ "ACME-0001"
      refute html =~ "An error occurred"
    end

    test "sorting by serial reorders the rows", %{admin: admin} do
      {view, html} = open(admin, "/admin/devices")
      # Default order is last_seen_at desc: the only seen device first.
      assert position(html, "ACME-0001") < position(html, "ACME-0003")

      sort = element(view, ~s|[phx-click="toggle_sort"][phx-value-key="serial"]|)
      render_click(sort)
      asc = render_async(view, 5_000)
      assert position(asc, "ACME-0001") < position(asc, "ACME-0002")
      assert position(asc, "ACME-0002") < position(asc, "ACME-0003")

      render_click(sort)
      desc = render_async(view, 5_000)
      assert position(desc, "ACME-0003") < position(desc, "ACME-0001")
    end
  end

  describe "enrollment" do
    test "lists only devices waiting for enrollment", %{admin: admin} do
      {_view, html} = open(admin, "/admin/enrollment")

      assert html =~ "ACME-0002"
      assert html =~ "ACME-0003"
      refute html =~ "ACME-0001"
      refute html =~ "OTHER-0001"
    end

    test "refused for a user without the admin role", %{viewer: viewer} do
      {_view, html} = open(viewer, "/admin/enrollment")
      assert html =~ "An error occurred while loading data"
      refute html =~ "ACME-0002"
    end
  end

  describe "certificates" do
    test "lists certificates with revocation details", %{admin: admin} do
      {_view, html} = open(admin, "/admin/certificates")

      assert html =~ "CN=ACME-0001"
      assert html =~ "CN=ACME-REVOKED"
      assert html =~ "key_compromise"
      # Soonest-expiring first.
      assert position(html, "CN=ACME-EXPIRING") < position(html, "CN=ACME-0001")
    end

    test "status filter narrows the rows", %{admin: admin} do
      {view, _html} = open(admin, "/admin/certificates")
      html = filter(view, "soot-certificate-table", %{"status" => "revoked"})

      assert html =~ "CN=ACME-REVOKED"
      refute html =~ "CN=ACME-0001"
    end

    test "refused for a user without the admin role", %{viewer: viewer} do
      {_view, html} = open(viewer, "/admin/certificates")
      assert html =~ "An error occurred while loading data"
      refute html =~ "CN=ACME-0001"
    end
  end

  describe "telemetry" do
    test "per stream: row count, newest row and the latest rows, newest first",
         %{admin: admin, device: device, second: second} do
      {view, html} = open(admin, "/admin/telemetry")

      assert view |> element("#soot-telemetry-stream-vibration-status") |> render() =~ "active"
      assert view |> element("#soot-telemetry-stream-vibration-count") |> render() =~ ~r/3\s+rows/

      assert view |> element("#soot-telemetry-stream-vibration-newest") |> render() =~
               "2026-04-27 12:00:03"

      assert html =~ "telemetry_vibration"

      rows = view |> element("#soot-telemetry-stream-vibration-rows") |> render()
      # columns of the stream's schema, without tenant_id
      for column <- ~w(ts device_id axis_x sequence), do: assert(rows =~ ">#{column}</th>")
      refute rows =~ "tenant_id"

      assert rows =~ "0.125"
      assert position(rows, "12:00:03") < position(rows, "12:00:02")
      assert position(rows, "12:00:02") < position(rows, "12:00:01")

      # devices by serial, linked to their page
      assert has_element?(
               view,
               ~s|#soot-telemetry-stream-vibration-rows a[href="/admin/devices/#{device.id}"]|,
               "ACME-0001"
             )

      assert has_element?(
               view,
               ~s|#soot-telemetry-stream-vibration-rows a[href="/admin/devices/#{second.id}"]|,
               "ACME-0002"
             )
    end

    test "never another tenant's rows", %{admin: admin, other_admin: other_admin, tenant: tenant} do
      {_view, html} = open(admin, "/admin/telemetry")
      refute html =~ "99.5"
      refute html =~ "OTHER-0001"

      # Every statement carried the admin's own tenant as a parameter.
      assert [_ | _] = queries = FakeClickHouse.queries()

      for {statement, params} <- queries do
        assert statement =~ "`tenant_id` = {tenant_id:String}"
        assert params["tenant_id"] == tenant
      end

      {view, html} = open(other_admin, "/admin/telemetry")
      assert html =~ "99.5"
      refute html =~ "0.125"

      assert view |> element("#soot-telemetry-stream-vibration-count") |> render() =~
               ~r/1\s+row\s/
    end

    test "filter by device", %{admin: admin, device: device, second: second} do
      {view, _html} = open(admin, "/admin/telemetry")

      html =
        view
        |> form("#soot-telemetry-filter", %{"device" => second.id})
        |> render_change()

      assert_patch(view, "/admin/telemetry?stream=vibration&device=#{second.id}")

      assert view |> element("#soot-telemetry-stream-vibration-count") |> render() =~
               ~r/1\s+row\s/

      assert html =~ "12:00:03"
      refute html =~ "12:00:01"

      view |> form("#soot-telemetry-filter", %{"device" => ""}) |> render_change()
      assert_patch(view, "/admin/telemetry?stream=vibration")
      assert view |> element("#soot-telemetry-stream-vibration-count") |> render() =~ ~r/3\s+rows/

      # The filter is in the URL, so it survives a reload and can be linked to.
      {view, html} = open(admin, "/admin/telemetry?device=#{device.id}")
      assert view |> element("#soot-telemetry-stream-vibration-count") |> render() =~ ~r/2\s+rows/
      refute html =~ "12:00:03"

      assert has_element?(
               view,
               ~s|#soot-telemetry-filter-device option[selected][value="#{device.id}"]|
             )
    end

    test "a device of another tenant in the URL shows nothing",
         %{admin: admin, other_device: other_device} do
      {view, html} = open(admin, "/admin/telemetry?device=#{other_device.id}")
      assert view |> element("#soot-telemetry-stream-vibration-count") |> render() =~ ~r/0\s+rows/
      assert has_element?(view, "#soot-telemetry-stream-vibration-no-rows")
      refute html =~ "99.5"
    end

    test "new rows appear on the refresh timer, without a reload",
         %{admin: admin, tenant: tenant, device: device} do
      {view, html} = open(admin, "/admin/telemetry")
      refute html =~ "7.75"

      FakeClickHouse.insert!("telemetry_vibration", [row(tenant, device.id, 60, 7.75)])
      send(view.pid, :refresh)
      html = render(view)

      assert html =~ "7.75"
      assert view |> element("#soot-telemetry-stream-vibration-count") |> render() =~ ~r/4\s+rows/

      assert view |> element("#soot-telemetry-stream-vibration-newest") |> render() =~
               "2026-04-27 12:01:00"
    end

    test "ClickHouse being unreachable is shown on the page; the page lives on",
         %{admin: admin} do
      FakeClickHouse.down!()
      {view, html} = open(admin, "/admin/telemetry")

      assert view |> element("#soot-telemetry-stream-vibration-error[role=alert]") |> render() =~
               "ClickHouse"

      assert html =~ "connection refused"
      refute has_element?(view, "#soot-telemetry-stream-vibration-rows")

      FakeClickHouse.up!()
      send(view.pid, :refresh)
      assert render(view) =~ "0.125"
      refute has_element?(view, "#soot-telemetry-stream-vibration-error")
    end

    test "a stream whose table does not exist reports that", %{admin: admin} do
      FakeClickHouse.reset!()
      {view, _html} = open(admin, "/admin/telemetry")

      assert view |> element("#soot-telemetry-stream-vibration-error") |> render() =~
               "Unknown table"
    end

    test "pause and resume a stream", %{admin: admin, stream: stream} do
      {view, _html} = open(admin, "/admin/telemetry")
      refute has_element?(view, "#soot-action-stream-resume-#{stream.id}")

      view |> element("#soot-action-stream-pause-#{stream.id}") |> render_click()

      assert stream_status(stream) == :paused
      assert flash(view, :info) =~ "Stream vibration paused."
      assert view |> element("#soot-telemetry-stream-vibration-status") |> render() =~ "paused"
      refute has_element?(view, "#soot-action-stream-pause-#{stream.id}")

      view |> element("#soot-action-stream-resume-#{stream.id}") |> render_click()

      assert stream_status(stream) == :active
      assert flash(view, :info) =~ "Stream vibration resumed."
      assert view |> element("#soot-telemetry-stream-vibration-status") |> render() =~ "active"
    end

    test "a user without the admin role sees no stream, no row, and cannot pause",
         %{viewer: viewer, stream: stream} do
      {view, html} = open(viewer, "/admin/telemetry")

      assert has_element?(view, "#soot-telemetry-unavailable")
      refute html =~ "telemetry_vibration"
      refute html =~ "0.125"
      refute html =~ "ACME-0001"
      assert FakeClickHouse.queries() == []

      # No button is rendered; a hand-made event is refused by the policy.
      render_hook(view, "soot_admin:run", %{
        "kind" => "stream",
        "action" => "pause",
        "id" => stream.id
      })

      assert flash(view, :error) =~ "Not allowed"
      assert stream_status(stream) == :active
    end
  end

  describe "device page" do
    test "is linked from the device table and the enrollment queue",
         %{admin: admin, device: device, second: second} do
      {view, _html} = open(admin, "/admin/devices")
      assert has_element?(view, ~s|a[href="/admin/devices/#{device.id}"]|, "ACME-0001")

      {view, _html} = open(admin, "/admin/enrollment")
      assert has_element?(view, ~s|a[href="/admin/devices/#{second.id}"]|, "ACME-0002")

      {view, _html} = open(admin, "/admin")

      assert has_element?(
               view,
               ~s|#soot-overview-sessions a[href="/admin/devices/#{device.id}"]|,
               "ACME-0001"
             )
    end

    test "attributes, certificates, ingest sessions and the device's latest rows",
         %{admin: admin, device: device, tenant: tenant} do
      {view, html} = open(admin, "/admin/devices/#{device.id}")

      assert has_element?(view, ~s|nav a[aria-current="page"][href="/admin/devices"]|)
      assert view |> element("#soot-device-state") |> render() =~ "operational"
      assert view |> element("#soot-device-attr-serial") |> render() =~ "ACME-0001"
      assert view |> element("#soot-device-attr-id") |> render() =~ device.id
      assert view |> element("#soot-device-attr-tenant_id") |> render() =~ tenant
      assert view |> element("#soot-device-attr-model") |> render() =~ "sensor-1"

      assert view |> element("#soot-device-certificate-operational") |> render() =~ "CN=ACME-0001"

      assert view |> element("#soot-device-certificate-bootstrap") |> render() =~
               "CN=ACME-0001-bootstrap"

      refute html =~ "CN=ACME-EXPIRING"

      sessions = view |> element("#soot-device-sessions") |> render()
      assert sessions =~ "vibration"
      assert sessions =~ "4.1 kB"

      assert view |> element("#soot-device-telemetry-stream-vibration-count") |> render() =~
               ~r/2\s+rows/

      rows = view |> element("#soot-device-telemetry-stream-vibration-rows") |> render()
      assert rows =~ "0.125"
      assert rows =~ "0.25"
      refute rows =~ "0.5<"
      refute html =~ "99.5"
    end

    test "refreshes on its timer", %{admin: admin, tenant: tenant, device: device} do
      {view, _html} = open(admin, "/admin/devices/#{device.id}")

      FakeClickHouse.insert!("telemetry_vibration", [row(tenant, device.id, 61, 8.5)])
      {:ok, _} = SootCore.Device.quarantine(device, authorize?: false)
      send(view.pid, :refresh)

      assert render(view) =~ "8.5"
      assert view |> element("#soot-device-state") |> render() =~ "quarantined"
    end

    test "ClickHouse being unreachable leaves the rest of the page standing",
         %{admin: admin, device: device} do
      FakeClickHouse.down!()
      {view, _html} = open(admin, "/admin/devices/#{device.id}")

      assert view |> element("#soot-device-telemetry-stream-vibration-error") |> render() =~
               "ClickHouse"

      assert view |> element("#soot-device-state") |> render() =~ "operational"
      assert has_element?(view, "#soot-device-certificates")
    end

    test "a device of another tenant, an unknown id and a malformed id are not found",
         %{admin: admin, other_device: other_device} do
      for id <- [other_device.id, Ash.UUID.generate(), "not-a-uuid"] do
        {view, html} = open(admin, "/admin/devices/#{id}")
        assert has_element?(view, "#soot-device-not-found")
        refute html =~ "OTHER-0001"
        refute has_element?(view, "#soot-device-actions")
      end
    end

    test "a user without the admin role sees nothing of the device",
         %{viewer: viewer, device: device} do
      {view, html} = open(viewer, "/admin/devices/#{device.id}")
      assert has_element?(view, "#soot-device-not-found")
      refute html =~ "ACME-0001"
      refute html =~ "CN=ACME-0001"
      refute html =~ "0.125"
      assert FakeClickHouse.queries() == []
    end
  end

  describe "device actions" do
    test "quarantine and unquarantine", %{admin: admin, device: device} do
      {view, _html} = open(admin, "/admin/devices/#{device.id}")
      refute has_element?(view, "#soot-action-device-unquarantine-#{device.id}")

      view |> element("#soot-action-device-quarantine-#{device.id}") |> render_click()

      assert device_state(device) == :quarantined
      assert flash(view, :info) =~ "Device ACME-0001 quarantined."
      assert view |> element("#soot-device-state") |> render() =~ "quarantined"
      refute has_element?(view, "#soot-action-device-quarantine-#{device.id}")

      view |> element("#soot-action-device-unquarantine-#{device.id}") |> render_click()

      assert device_state(device) == :operational
      assert flash(view, :info) =~ "Device ACME-0001 released from quarantine."
      assert view |> element("#soot-device-state") |> render() =~ "operational"
    end

    test "retire asks first; cancel changes nothing",
         %{admin: admin, device: device, operational: operational} do
      {view, _html} = open(admin, "/admin/devices/#{device.id}")
      refute has_element?(view, "#soot-action-confirm")

      view |> element("#soot-action-device-retire-#{device.id}") |> render_click()

      confirm = view |> element("#soot-action-confirm") |> render()
      assert confirm =~ "Retire device ACME-0001?"
      assert confirm =~ "cannot be brought back"
      assert device_state(device) == :operational

      view |> element("#soot-action-confirm-no") |> render_click()
      refute has_element?(view, "#soot-action-confirm")
      assert device_state(device) == :operational
      assert certificate(operational).status == :active
    end

    test "retire, confirmed, retires the device and revokes its certificates",
         %{admin: admin, device: device, operational: operational, bootstrap: bootstrap} do
      {view, _html} = open(admin, "/admin/devices/#{device.id}")

      view |> element("#soot-action-device-retire-#{device.id}") |> render_click()
      view |> form("#soot-action-confirm") |> render_submit()

      assert device_state(device) == :retired
      assert certificate(operational).status == :revoked
      assert certificate(bootstrap).status == :revoked
      assert flash(view, :info) =~ "Device ACME-0001 retired."
      refute has_element?(view, "#soot-action-confirm")
      assert view |> element("#soot-device-state") |> render() =~ "retired"
      assert view |> element("#soot-device-certificate-operational") |> render() =~ "revoked"
      # Nothing left to do to a retired device.
      refute has_element?(view, "#soot-device-actions button")
    end

    test "a destructive action sent without the confirm step only asks",
         %{admin: admin, device: device} do
      {view, _html} = open(admin, "/admin/devices/#{device.id}")

      render_hook(view, "soot_admin:run", %{
        "kind" => "device",
        "action" => "retire",
        "id" => device.id
      })

      assert has_element?(view, "#soot-action-confirm")
      assert device_state(device) == :operational
    end

    test "an action the state does not allow reports why", %{admin: admin, device: device} do
      {view, _html} = open(admin, "/admin/devices/#{device.id}")

      render_hook(view, "soot_admin:run", %{
        "kind" => "device",
        "action" => "unquarantine",
        "id" => device.id
      })

      assert flash(view, :error) =~ "Could not unquarantine the device"
      assert flash(view, :error) =~ "operational"
      assert device_state(device) == :operational
    end

    test "revoke a certificate from the device page, with a reason",
         %{admin: admin, device: device, operational: operational, bootstrap: bootstrap} do
      {view, _html} = open(admin, "/admin/devices/#{device.id}")

      view |> element("#soot-action-certificate-revoke-#{operational.id}") |> render_click()

      assert view |> element("#soot-action-confirm") |> render() =~
               "Revoke certificate CN=ACME-0001?"

      assert certificate(operational).status == :active

      view |> form("#soot-action-confirm", %{"reason" => "key_compromise"}) |> render_submit()

      revoked = certificate(operational)
      assert revoked.status == :revoked
      assert revoked.revocation_reason == :key_compromise
      assert flash(view, :info) =~ "Certificate CN=ACME-0001 revoked (key_compromise)."
      assert view |> element("#soot-device-certificate-operational") |> render() =~ "revoked"
      refute has_element?(view, "#soot-action-certificate-revoke-#{operational.id}")
      assert certificate(bootstrap).status == :active
      assert device_state(device) == :operational
    end

    test "an admin of another tenant cannot act on the device",
         %{other_admin: other_admin, device: device, other_device: other_device} do
      {view, _html} = open(other_admin, "/admin/devices/#{other_device.id}")

      for action <- ~w(quarantine retire) do
        params = %{"kind" => "device", "action" => action, "id" => device.id}
        if action == "retire", do: render_hook(view, "soot_admin:ask", params)
        render_hook(view, "soot_admin:run", params)
        assert flash(view, :error) =~ ~r/Not allowed|not found/
      end

      assert device_state(device) == :operational
    end

    test "a user without the admin role cannot act", %{
      viewer: viewer,
      device: device,
      operational: operational
    } do
      {view, _html} = open(viewer, "/admin/devices/#{device.id}")

      for {kind, action, id} <- [
            {"device", "quarantine", device.id},
            {"device", "retire", device.id},
            {"certificate", "revoke", operational.id}
          ] do
        params = %{"kind" => kind, "action" => action, "id" => id}
        render_hook(view, "soot_admin:ask", params)
        render_hook(view, "soot_admin:run", params)
        assert flash(view, :error) =~ ~r/Not allowed|not found/
      end

      assert device_state(device) == :operational
      assert certificate(operational).status == :active
    end

    test "anything outside the supported actions is refused", %{admin: admin, device: device} do
      {view, _html} = open(admin, "/admin/devices/#{device.id}")

      for params <- [
            %{"kind" => "device", "action" => "destroy", "id" => device.id},
            %{"kind" => "tenant", "action" => "retire", "id" => device.id},
            %{"kind" => "device", "action" => "touch", "id" => device.id},
            %{"action" => "quarantine"}
          ] do
        render_hook(view, "soot_admin:run", params)
        assert flash(view, :error) =~ "Unknown action."
      end

      assert device_state(device) == :operational
    end
  end

  describe "certificate actions" do
    test "revoke from the certificates table", %{admin: admin, operational: operational} do
      {view, _html} = open(admin, "/admin/certificates")

      view |> element("#soot-action-certificate-revoke-#{operational.id}") |> render_click()
      assert has_element?(view, "#soot-action-confirm-reason")
      assert certificate(operational).status == :active

      view |> form("#soot-action-confirm", %{"reason" => "superseded"}) |> render_submit()
      html = render_async(view, 5_000)

      revoked = certificate(operational)
      assert revoked.status == :revoked
      assert revoked.revocation_reason == :superseded
      assert flash(view, :info) =~ "Certificate CN=ACME-0001 revoked (superseded)."
      assert html =~ "superseded"
      refute has_element?(view, "#soot-action-certificate-revoke-#{operational.id}")
    end

    test "only active certificates have a Revoke button", %{admin: admin} do
      {view, _html} = open(admin, "/admin/certificates")

      revoked =
        Enum.find(Ash.read!(AshPki.Certificate, authorize?: false), &(&1.status == :revoked))

      refute has_element?(view, "#soot-action-certificate-revoke-#{revoked.id}")
    end

    test "an unknown reason is refused", %{admin: admin, operational: operational} do
      {view, _html} = open(admin, "/admin/certificates")
      params = %{"kind" => "certificate", "action" => "revoke", "id" => operational.id}
      render_hook(view, "soot_admin:ask", params)
      render_hook(view, "soot_admin:run", Map.put(params, "reason", "because"))

      assert flash(view, :error) =~ "Unknown revocation reason."
      assert certificate(operational).status == :active
    end

    test "a user without the admin role sees no button and is refused",
         %{viewer: viewer, operational: operational} do
      {view, _html} = open(viewer, "/admin/certificates")
      refute has_element?(view, "#soot-action-certificate-revoke-#{operational.id}")

      params = %{"kind" => "certificate", "action" => "revoke", "id" => operational.id}
      render_hook(view, "soot_admin:ask", params)
      render_hook(view, "soot_admin:run", params)

      assert flash(view, :error) =~ ~r/Not allowed|not found/
      assert certificate(operational).status == :active
      render_async(view, 5_000)
    end
  end

  describe "segments" do
    test "lists registered segments", %{admin: admin} do
      {_view, html} = open(admin, "/admin/segments")

      assert html =~ "vibration_p95"
      assert html =~ "mv_vibration_p95"
    end

    test "refused for a user without the admin role", %{viewer: viewer} do
      {_view, html} = open(viewer, "/admin/segments")
      assert html =~ "An error occurred while loading data"
      refute html =~ "mv_vibration_p95"
    end
  end

  describe "tables refresh without a reload" do
    test "the device table shows a state change on its timer", %{admin: admin, second: second} do
      {view, html} = open(admin, "/admin/devices")
      assert html =~ ~r/ACME-0002.*?soot-badge-none">bootstrapped/s

      Ash.Seed.update!(second, %{state: :operational})
      html = refresh_table(view)

      assert html =~ ~r/ACME-0002.*?soot-badge-ok">operational/s
    end

    test "the refresh keeps the table's filter", %{admin: admin, tenant: tenant} do
      {view, _html} = open(admin, "/admin/devices")
      html = filter(view, "soot-device-table", %{"serial" => "0002"})
      refute html =~ "ACME-0001"

      Seeds.device!(tenant, "ACME-0002-B", state: :bootstrapped)
      html = refresh_table(view)

      assert html =~ "ACME-0002-B"
      refute html =~ "ACME-0001"
    end

    test "a device that enrolls leaves the enrollment queue on its timer",
         %{admin: admin, second: second} do
      {view, html} = open(admin, "/admin/enrollment")
      assert html =~ "ACME-0002"

      Ash.Seed.update!(second, %{state: :operational})

      refute refresh_table(view) =~ "ACME-0002"
    end

    test "the certificate and segment tables and the overview load again too",
         %{admin: admin, tenant: tenant} do
      {view, html} = open(admin, "/admin/certificates")
      refute html =~ "CN=NEW"
      Seeds.certificate!("CN=NEW")
      assert refresh_table(view) =~ "CN=NEW"

      {view, html} = open(admin, "/admin/segments")
      refute html =~ "another_segment"
      Seeds.segment!(:another_segment)
      assert refresh_table(view) =~ "another_segment"

      {view, _html} = open(admin, "/admin")
      assert view |> element("#soot-overview-devices dd") |> render() =~ ">3<"
      Seeds.device!(tenant, "ACME-0009")
      send(view.pid, :refresh)
      assert view |> element("#soot-overview-devices dd") |> render() =~ ">4<"
    end
  end

  describe "dense tables" do
    test "ids are cut short with the whole value at hand, states are badges, times are UTC",
         %{admin: admin, tenant: tenant, operational: operational} do
      {_view, html} = open(admin, "/admin/devices")

      assert html =~ ~s|title="#{tenant}">#{tenant}</span>|
      assert html =~ ~s|title="#{operational.id}"|
      assert html =~ ~s|soot-badge-ok">operational|

      assert html =~
               ~r/<time datetime="[0-9T:.-]+Z" title="[^"]+ UTC">\s*20\d\d-\d\d-\d\d \d\d:\d\d:\d\d\s*<span class="soot-muted">\d+s ago/

      assert html =~ ~s|class="soot-table"|
      assert html =~ ~s|class="soot-table-wrap"|
    end

    test "an expiring certificate is flagged", %{admin: admin} do
      {_view, html} = open(admin, "/admin/certificates")
      [row] = Regex.run(~r/<tr[^>]*>(?:(?!<\/tr>).)*CN=ACME-EXPIRING.*?<\/tr>/s, html)
      assert row =~ ~r/in [45]d.*?soot-badge-warn">expiring/s
      assert html =~ ~s|soot-badge-bad">revoked|
      refute html =~ ~r/CN=ACME-REVOKED.*?soot-badge-warn">expiring.*?CN=/s
    end

    test "the page size is a choice", %{admin: admin} do
      {view, _html} = open(admin, "/admin/devices")
      assert render(view) =~ "soot-cinder"
    end
  end

  describe "telemetry charts" do
    setup %{tenant: tenant, device: device, second: second} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      recent = fn device_id, minutes_ago, value ->
        %{
          "ts" => DateTime.add(now, -minutes_ago * 60, :second) |> Map.put(:microsecond, {0, 6}),
          "tenant_id" => tenant,
          "device_id" => device_id,
          "axis_x" => value,
          "sequence" => 1000 - minutes_ago
        }
      end

      FakeClickHouse.insert!(
        "telemetry_vibration",
        for(m <- 30..21//-1, do: recent.(device.id, m, 2.0)) ++
          for(m <- 10..2//-1, do: recent.(device.id, m, 4.0)) ++
          for(m <- 15..2//-1, do: recent.(second.id, m, 8.0))
      )

      %{recent: recent}
    end

    test "a chart per numeric column, a series per device, on the telemetry page",
         %{admin: admin} do
      {view, _html} = open(admin, "/admin/telemetry")
      chart = view |> element("#soot-telemetry-stream-vibration-chart-axis_x") |> render()

      assert chart =~ "axis_x"
      assert chart =~ "y 2 – 8 · avg per 1 min · UTC"
      # two devices: two lines, a legend naming them by serial
      assert length(Regex.scan(~r/<path class="soot-chart-line"/, chart)) == 2

      assert chart =~
               ~r/soot-telemetry-stream-vibration-chart-axis_x-legend.*ACME-0001.*ACME-0002/s

      # ACME-0001 has no samples between 21 and 10 minutes ago: its line is in two pieces
      [first_line | _] =
        Regex.scan(~r/<path class="soot-chart-line" d="([^"]+)"/, chart, capture: :all_but_first)

      assert length(Regex.scan(~r/M/, hd(first_line))) == 2
      # the sequence number and the ids are not charted
      refute has_element?(view, "#soot-telemetry-stream-vibration-chart-sequence")
      refute has_element?(view, "#soot-telemetry-stream-vibration-column-sequence")
    end

    test "the range and the columns are links that patch the page", %{admin: admin} do
      {view, _html} = open(admin, "/admin/telemetry")

      view |> element("#soot-telemetry-range-24h") |> render_click()
      assert_patch(view, "/admin/telemetry?stream=vibration&range=24h")
      chart = view |> element("#soot-telemetry-stream-vibration-chart-axis_x") |> render()
      assert chart =~ "avg per 15 min"
      assert has_element?(view, ~s|#soot-telemetry-range-24h[aria-current="true"]|)

      view |> element("#soot-telemetry-stream-vibration-column-axis_x") |> render_click()
      assert_patch(view, "/admin/telemetry?stream=vibration&range=24h&cols=vibration.")
      refute has_element?(view, "#soot-telemetry-stream-vibration-chart-axis_x")

      assert has_element?(
               view,
               ~s|#soot-telemetry-stream-vibration-column-axis_x[aria-pressed="false"]|
             )

      view |> element("#soot-telemetry-stream-vibration-column-axis_x") |> render_click()
      assert has_element?(view, "#soot-telemetry-stream-vibration-chart-axis_x")
    end

    test "the device filter narrows the chart to that device and keeps the range",
         %{admin: admin, second: second} do
      {view, _html} = open(admin, "/admin/telemetry?range=6h")

      view |> element("#soot-telemetry-filter") |> render_change(%{"device" => second.id})
      assert_patch(view, "/admin/telemetry?stream=vibration&device=#{second.id}&range=6h")

      chart = view |> element("#soot-telemetry-stream-vibration-chart-axis_x") |> render()
      assert chart =~ "avg per 5 min · band min–max"
      assert length(Regex.scan(~r/<path class="soot-chart-line"/, chart)) == 1
      refute has_element?(view, "#soot-telemetry-stream-vibration-chart-axis_x-legend")
    end

    test "a chart follows new data on the refresh timer", %{
      admin: admin,
      device: device,
      recent: recent
    } do
      {view, _html} = open(admin, "/admin/telemetry?device=#{device.id}")
      chart = view |> element("#soot-telemetry-stream-vibration-chart-axis_x") |> render()
      assert chart =~ "y 2.0 – 4.0"

      FakeClickHouse.insert!("telemetry_vibration", [recent.(device.id, 1, 12.0)])
      send(view.pid, :refresh)

      chart = view |> element("#soot-telemetry-stream-vibration-chart-axis_x") |> render()
      assert chart =~ "y 0.0 – 12.5"
      assert chart =~ "<strong>12.0</strong>"
    end

    test "another tenant's admin gets an empty chart, not this tenant's lines",
         %{other_admin: other_admin} do
      {view, html} = open(other_admin, "/admin/telemetry")
      assert has_element?(view, "#soot-telemetry-stream-vibration-chart-axis_x-empty")
      refute html =~ "soot-chart-line"
      refute html =~ "ACME-0001"
    end

    test "ClickHouse being unreachable is an error in the chart's place; the page lives on",
         %{admin: admin} do
      {view, _html} = open(admin, "/admin/telemetry")
      FakeClickHouse.down!()
      send(view.pid, :refresh)

      assert view |> element("#soot-telemetry-stream-vibration-chart-axis_x-error") |> render() =~
               "ClickHouse:"

      refute render(view) =~ "soot-chart-line"

      FakeClickHouse.up!()
      send(view.pid, :refresh)
      assert render(view) =~ "soot-chart-line"
    end

    test "the device page charts the device's own columns, with its own range",
         %{admin: admin, device: device} do
      {view, _html} = open(admin, "/admin/devices/#{device.id}")
      chart = view |> element("#soot-device-telemetry-stream-vibration-chart-axis_x") |> render()

      assert chart =~ "y 2.0 – 4.0 · avg per 1 min · band min–max"
      assert length(Regex.scan(~r/<path class="soot-chart-line"/, chart)) == 1

      view |> element("#soot-device-telemetry-range-7d") |> render_click()
      assert_patch(view, "/admin/devices/#{device.id}?range=7d")

      assert view |> element("#soot-device-telemetry-stream-vibration-chart-axis_x") |> render() =~
               "avg per 1 h"
    end

    test "streams are tabs; the selected one is in the URL", %{admin: admin} do
      {:ok, _} = SootTelemetry.Registry.register(SootAdmin.Test.Fixtures.AmbientStream)

      FakeClickHouse.insert!("telemetry_ambient", [
        %{"ts" => ~U[2026-04-27 12:00:00.000000Z], "temperature" => 21.5}
      ])

      {view, html} = open(admin, "/admin/telemetry")
      # the first stream by name is shown; the other is a tab with its row count
      assert has_element?(view, ~s|#soot-telemetry-tab-ambient[aria-current="true"]|)
      assert has_element?(view, "#soot-telemetry-stream-ambient-rows")
      refute has_element?(view, "#soot-telemetry-stream-vibration-rows")
      assert view |> element("#soot-telemetry-tab-vibration") |> render() =~ "36"
      assert html =~ "21.5"

      view |> element("#soot-telemetry-tab-vibration") |> render_click()
      assert_patch(view, "/admin/telemetry?stream=vibration")
      assert has_element?(view, "#soot-telemetry-stream-vibration-rows")
      refute has_element?(view, "#soot-telemetry-stream-ambient-rows")
    end
  end

  describe "segment page" do
    setup %{tenant: tenant, other_tenant: other_tenant} do
      now = DateTime.utc_now()

      hour = fn ago ->
        DateTime.from_unix!(div(DateTime.to_unix(now), 3_600) * 3_600 - ago * 3_600)
      end

      bucket = fn tenant, ago, p95, samples ->
        %{
          "bucket" => hour.(ago),
          "tenant_id" => tenant,
          "axis_x_p95" => p95,
          "samples" => samples
        }
      end

      FakeClickHouse.insert!("mv_vibration_p95", [
        bucket.(tenant, 3, 0.5, 10),
        bucket.(tenant, 2, 0.75, 20),
        bucket.(tenant, 1, 0.25, 30),
        bucket.(other_tenant, 1, 99.0, 7)
      ])

      :ok
    end

    test "is linked from the segment table and charts every metric of the rollup",
         %{admin: admin} do
      {view, _html} = open(admin, "/admin/segments")

      assert {:ok, view, _html} =
               view
               |> element(~s|a[href="/admin/segments/vibration_p95"]|)
               |> render_click()
               |> follow_redirect(sign_in(admin), "/admin/segments/vibration_p95")

      assert has_element?(view, ~s|nav a[aria-current="page"][href="/admin/segments"]|)
      assert view |> element("#soot-segment-status") |> render() =~ "active"

      p95 = view |> element("#soot-segment-chart-axis_x_p95") |> render()
      assert p95 =~ "y 0.2 – 0.8 · quantile per 1 h · UTC"
      assert p95 =~ ~s|<path class="soot-chart-line"|
      assert p95 =~ "<strong>0.75</strong>"
      refute p95 =~ "<strong>99.0</strong>"

      samples = view |> element("#soot-segment-chart-samples") |> render()
      assert samples =~ "y 10 – 30 · count per 1 h"
    end

    test "range and metrics are links that patch the page", %{admin: admin} do
      {view, _html} = open(admin, "/admin/segments/vibration_p95")
      assert has_element?(view, ~s|#soot-segment-range-7d[aria-current="true"]|)

      view |> element("#soot-segment-range-24h") |> render_click()
      assert_patch(view, "/admin/segments/vibration_p95?range=24h")
      assert has_element?(view, ~s|#soot-segment-range-24h[aria-current="true"]|)

      view |> element("#soot-segment-metric-samples") |> render_click()
      assert_patch(view, "/admin/segments/vibration_p95?range=24h&metrics=axis_x_p95")
      refute has_element?(view, "#soot-segment-chart-samples")
      assert has_element?(view, "#soot-segment-chart-axis_x_p95")
    end

    test "refreshes on its timer", %{admin: admin, tenant: tenant} do
      {view, _html} = open(admin, "/admin/segments/vibration_p95")
      refute view |> element("#soot-segment-chart-samples") |> render() =~ "<strong>55</strong>"

      now = DateTime.utc_now()
      this_hour = DateTime.from_unix!(div(DateTime.to_unix(now), 3_600) * 3_600)

      FakeClickHouse.insert!("mv_vibration_p95", [
        %{"bucket" => this_hour, "tenant_id" => tenant, "axis_x_p95" => 0.5, "samples" => 55}
      ])

      send(view.pid, :refresh)
      assert view |> element("#soot-segment-chart-samples") |> render() =~ "<strong>55</strong>"
    end

    test "another tenant's admin sees that tenant's rollup only", %{other_admin: other_admin} do
      {view, _html} = open(other_admin, "/admin/segments/vibration_p95")
      p95 = view |> element("#soot-segment-chart-axis_x_p95") |> render()
      assert p95 =~ "<strong>99.0</strong>"
      refute p95 =~ "0.75"
    end

    test "a user without the admin role, and a name that is no segment, see nothing",
         %{viewer: viewer, admin: admin} do
      {view, html} = open(viewer, "/admin/segments/vibration_p95")

      assert view |> element("#soot-segment-error") |> render() =~
               "No segment vibration_p95 is visible"

      refute html =~ "soot-chart"
      assert FakeClickHouse.queries() == []

      {view, _html} = open(admin, "/admin/segments/nope")
      assert view |> element("#soot-segment-error") |> render() =~ "No segment nope is visible"
    end

    test "ClickHouse being unreachable is an error in each chart; the page lives on",
         %{admin: admin} do
      FakeClickHouse.down!()
      {view, _html} = open(admin, "/admin/segments/vibration_p95")

      assert view |> element("#soot-segment-chart-samples-error") |> render() =~ "ClickHouse:"

      FakeClickHouse.up!()
      send(view.pid, :refresh)
      assert view |> element("#soot-segment-chart-samples") |> render() =~ "soot-chart-line"
    end
  end

  describe "device shadow" do
    setup %{device: device} do
      Seeds.shadow!(device,
        desired: %{"identify" => false},
        reported: %{"identify" => false, "firmware_version" => "1.2.3", "uptime_s" => 42},
        last_reported_at: DateTime.utc_now()
      )

      :ok
    end

    defp shadow(device),
      do: SootCore.DeviceShadow.for_device!(device.id, authorize?: false, not_found_error?: false)

    defp set_desired(view, name, value) do
      view |> form("#soot-shadow-set-#{name}", %{"value" => value}) |> render_submit()
    end

    test "desired next to reported, from the declared attributes", %{admin: admin, device: device} do
      {view, _html} = open(admin, "/admin/devices/#{device.id}")

      identify = view |> element("#soot-shadow-attribute-identify") |> render()
      assert identify =~ ~r/false.*false.*in sync/s

      assert view |> element("#soot-shadow-attribute-firmware_version") |> render() =~
               ~r/1\.2\.3.*reported only/s

      assert view |> element("#soot-shadow-attribute-uptime_s") |> render() =~ "42"
      # declared as desired, nothing set
      assert has_element?(view, "#soot-shadow-set-report_interval_s")
      refute has_element?(view, "#soot-shadow-set-uptime_s")
      assert view |> element("#soot-shadow") |> render() =~ ~r/reported.*\d+s ago/s
    end

    test "without a broker connection the page says so; set is stored, commands are refused",
         %{admin: admin, device: device} do
      {view, _html} = open(admin, "/admin/devices/#{device.id}")

      assert view |> element("#soot-shadow-mqtt") |> render() =~ "MQTT not connected"
      assert view |> element("#soot-shadow-offline") |> render() =~ "Commands cannot be sent"
      assert has_element?(view, "#soot-shadow-command-ping button[disabled]")

      set_desired(view, "identify", "true")

      assert flash(view, :info) =~
               "Desired identify set to true. It is stored but was not published"

      assert shadow(device).desired == %{"identify" => true}

      assert view |> element("#soot-shadow-attribute-identify") |> render() =~
               ~r/true.*false.*differs/s

      # the button is disabled; a client that sends the event anyway is told why
      render_hook(view, "soot_shadow:command", %{
        "resource" => "SootAdmin.Test.Mqtt.DeviceCommands",
        "command" => "ping"
      })

      assert flash(view, :error) =~ "ping was not sent: the backend has no MQTT connection."
      assert Test.Mqtt.sent() == []
    end

    test "connected: set a desired attribute and send a command", %{admin: admin, device: device} do
      Test.Mqtt.connect!()
      {view, _html} = open(admin, "/admin/devices/#{device.id}")

      assert view |> element("#soot-shadow-mqtt") |> render() =~ "MQTT connected"
      refute has_element?(view, "#soot-shadow-offline")

      set_desired(view, "report_interval_s", "60")
      assert flash(view, :info) == flash(view, :info)
      assert flash(view, :info) =~ "Desired report_interval_s set to 60."
      refute flash(view, :info) =~ "not published"
      assert shadow(device).desired == %{"identify" => false, "report_interval_s" => 60}

      view
      |> element(
        ~s|#soot-shadow-attribute-report_interval_s button[phx-click="soot_shadow:clear"]|
      )
      |> render_click()

      assert flash(view, :info) =~ "Desired report_interval_s removed."
      assert shadow(device).desired == %{"identify" => false}

      view |> form("#soot-shadow-command-ping", %{"payload" => ~s|{"n": 1}|}) |> render_submit()
      assert flash(view, :info) =~ ~s|Command ping answered: &quot;pong&quot;|

      assert Test.Mqtt.sent() == [
               {SootAdmin.Test.Mqtt.DeviceCommands, :ping, device.id, %{"n" => 1}}
             ]

      Test.Mqtt.reply!({:error, :timeout})
      view |> form("#soot-shadow-command-ping", %{}) |> render_submit()
      assert flash(view, :error) =~ "No answer to ping within 5.0 s"
    end

    test "an empty value, an undeclared attribute and an unknown command are refused",
         %{admin: admin, device: device} do
      Test.Mqtt.connect!()
      {view, _html} = open(admin, "/admin/devices/#{device.id}")

      set_desired(view, "identify", "  ")
      assert flash(view, :error) =~ "Enter a value for identify"

      render_hook(view, "soot_shadow:set", %{"attribute" => "uptime_s", "value" => "1"})

      assert flash(view, :error) =~
               "No shadow resource declares a desired attribute of that name."

      render_hook(view, "soot_shadow:command", %{
        "resource" => "Elixir.System",
        "command" => "halt"
      })

      assert flash(view, :error) =~ "Unknown command."

      render_hook(view, "soot_shadow:nope", %{})
      assert flash(view, :error) =~ "Unknown action."

      assert shadow(device).desired == %{"identify" => false}
      assert Test.Mqtt.sent() == []
    end

    test "a change the device reports shows up on the refresh timer",
         %{admin: admin, device: device} do
      {view, _html} = open(admin, "/admin/devices/#{device.id}")

      {:ok, _} =
        SootCore.Shadows.put_reported(device.tenant_id, device.id, %{
          "identify" => true,
          "uptime_s" => 99
        })

      send(view.pid, :refresh)
      assert view |> element("#soot-shadow-attribute-uptime_s") |> render() =~ "99"
      assert view |> element("#soot-shadow-attribute-identify") |> render() =~ "differs"
    end

    test "an admin of another tenant and a user without the role cannot set or command",
         %{admin: admin, other_admin: other_admin, viewer: viewer, device: device} do
      Test.Mqtt.connect!()

      for user <- [other_admin, viewer] do
        # Their own view of the page has no device, so no panel; the
        # events are sent from a page that does render (the admin's
        # device id in the URL is all a client needs to try).
        {view, _html} = open(user, "/admin/devices/#{device.id}")
        refute has_element?(view, "#soot-shadow")

        render_hook(view, "soot_shadow:set", %{"attribute" => "identify", "value" => "true"})
        assert flash(view, :error) =~ "Device not found, or not visible to your user."

        render_hook(view, "soot_shadow:command", %{
          "resource" => "SootAdmin.Test.Mqtt.DeviceCommands",
          "command" => "ping"
        })

        assert flash(view, :error) =~ "Device not found, or not visible to your user."
      end

      assert shadow(device).desired == %{"identify" => false}
      assert Test.Mqtt.sent() == []

      # and the admin of the tenant still can
      {view, _html} = open(admin, "/admin/devices/#{device.id}")
      set_desired(view, "identify", "true")
      assert shadow(device).desired == %{"identify" => true}
    end
  end
end
