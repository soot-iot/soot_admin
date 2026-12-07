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

  alias SootAdmin.Test.{GeneratedAdmin, Seeds}

  @endpoint TestWeb.Endpoint

  @pages ~w(/admin /admin/devices /admin/enrollment /admin/certificates
            /admin/telemetry /admin/segments)

  setup_all do
    GeneratedAdmin.compile!()
    start_supervised!(TestWeb.Endpoint)
    :ok
  end

  setup do
    Seeds.reset!()
    tenant = Ash.UUID.generate()
    other_tenant = Ash.UUID.generate()

    Seeds.device!(tenant, "ACME-0001", state: :operational, last_seen_at: DateTime.utc_now())
    Seeds.device!(tenant, "ACME-0002", state: :bootstrapped)
    Seeds.device!(tenant, "ACME-0003", state: :unprovisioned)
    Seeds.device!(other_tenant, "OTHER-0001", state: :unprovisioned)

    Seeds.certificate!("CN=ACME-0001")

    Seeds.certificate!("CN=ACME-EXPIRING",
      not_after: DateTime.add(DateTime.utc_now(), 5 * 86_400, :second)
    )

    Seeds.certificate!("CN=ACME-REVOKED",
      status: :revoked,
      revoked_at: DateTime.utc_now(),
      revocation_reason: :key_compromise
    )

    Seeds.stream!(:vibration)
    Seeds.segment!(:vibration_p95)
    Seeds.ingest_session!(tenant, :vibration)
    Seeds.ingest_session!(other_tenant, :other_stream)

    %{
      admin: Seeds.user!(email: "admin@acme.test", role: :admin, tenant_id: tenant),
      viewer: Seeds.user!(email: "viewer@acme.test", role: :viewer, tenant_id: tenant),
      tenant: tenant,
      other_tenant: other_tenant
    }
  end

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
    test "sidebar links every tab, marks the active one, shows the user", %{admin: admin} do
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

      assert has_element?(view, ~s|nav a.font-bold[href="/admin/devices"]|)
      refute has_element?(view, ~s|nav a.font-bold[href="/admin/segments"]|)
      assert html =~ "admin@acme.test"
      assert has_element?(view, ~s|nav a[href="/sign-out"]|, "Sign out")
      assert page_title(view) =~ "Devices"
    end

    test "sidebar links navigate within the live session", %{admin: admin} do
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
      assert view |> element("#soot-overview-active-certificates dd") |> render() =~ ">2<"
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
    test "lists registered streams", %{admin: admin} do
      {_view, html} = open(admin, "/admin/telemetry")

      assert html =~ "vibration"
      assert html =~ "t_vibration"
    end

    test "refused for a user without the admin role", %{viewer: viewer} do
      {_view, html} = open(viewer, "/admin/telemetry")
      assert html =~ "An error occurred while loading data"
      refute html =~ "t_vibration"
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
end
