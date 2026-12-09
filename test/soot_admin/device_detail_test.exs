defmodule SootAdmin.DeviceDetailTest do
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest

  alias SootAdmin.DeviceDetail
  alias SootAdmin.Test.{FakeClickHouse, Seeds}
  alias SootAdmin.Test.Fixtures.VibrationStream

  setup do
    Seeds.reset!()
    previous = FakeClickHouse.install!()
    on_exit(fn -> FakeClickHouse.uninstall!(previous) end)

    tenant = Ash.UUID.generate()
    operational = Seeds.certificate!("CN=A-1")

    bootstrap =
      Seeds.certificate!("CN=A-1-bootstrap",
        status: :revoked,
        revoked_at: DateTime.utc_now(),
        revocation_reason: :superseded
      )

    Seeds.certificate!("CN=unrelated")

    device =
      Seeds.device!(tenant, "A-1",
        state: :operational,
        operational_certificate_id: operational.id,
        bootstrap_certificate_id: bootstrap.id
      )

    other = Seeds.device!(tenant, "A-2", state: :bootstrapped)
    {:ok, _} = SootTelemetry.Registry.register(VibrationStream)

    FakeClickHouse.insert!("telemetry_vibration", [
      %{
        "ts" => ~U[2026-04-27 12:00:01.000000Z],
        "tenant_id" => tenant,
        "device_id" => device.id,
        "axis_x" => 1.5,
        "sequence" => 1
      },
      %{
        "ts" => ~U[2026-04-27 12:00:02.000000Z],
        "tenant_id" => tenant,
        "device_id" => other.id,
        "axis_x" => 2.5,
        "sequence" => 2
      }
    ])

    Seeds.ingest_session!(tenant, :vibration, device_id: device.id)
    Seeds.ingest_session!(tenant, :vibration, device_id: other.id, byte_count: 777)

    %{
      admin: %{role: :admin, tenant_id: tenant},
      device: device,
      other: other,
      operational: operational,
      bootstrap: bootstrap
    }
  end

  describe "load/3" do
    test "the device, its two certificates, its sessions and its rows", ctx do
      detail = DeviceDetail.load(ctx.admin, ctx.device.id)

      assert detail.device.serial == "A-1"

      assert [
               %{role: "operational", certificate: %{subject_dn: "CN=A-1"}},
               %{role: "bootstrap", certificate: %{subject_dn: "CN=A-1-bootstrap"}}
             ] = detail.certificates

      assert [%{byte_count: 4096}] = detail.sessions

      assert [%{name: "vibration", result: {:ok, %{count: 1, rows: [%{"sequence" => 1}]}}}] =
               detail.telemetry.streams

      assert detail.telemetry.device_options == []
    end

    test "a device without certificates or uploads", ctx do
      detail = DeviceDetail.load(ctx.admin, ctx.other.id, sessions: 0)
      assert detail.certificates == []
      assert detail.sessions == []
    end

    test "nothing is read for a device the actor cannot see", ctx do
      for {actor, id} <- [
            {%{role: :admin, tenant_id: Ash.UUID.generate()}, ctx.device.id},
            {%{role: :viewer, tenant_id: ctx.admin.tenant_id}, ctx.device.id},
            {nil, ctx.device.id},
            {ctx.admin, Ash.UUID.generate()},
            {ctx.admin, "nope"}
          ] do
        assert %{device: nil, certificates: nil, sessions: nil, telemetry: nil, device_id: ^id} =
                 DeviceDetail.load(actor, id)
      end

      assert FakeClickHouse.queries() == []
    end
  end

  describe "detail/1" do
    test "controls follow the device's state and the certificates' status", ctx do
      html =
        render_component(&DeviceDetail.detail/1,
          detail: DeviceDetail.load(ctx.admin, ctx.device.id)
        )

      assert html =~ "soot-action-device-quarantine-#{ctx.device.id}"
      assert html =~ "soot-action-device-retire-#{ctx.device.id}"
      refute html =~ "soot-action-device-unquarantine-"
      assert html =~ "soot-action-certificate-revoke-#{ctx.operational.id}"
      refute html =~ "soot-action-certificate-revoke-#{ctx.bootstrap.id}"
      assert html =~ "superseded"
      refute html =~ "CN=unrelated"
      assert html =~ "1.5"
      refute html =~ "2.5"
    end

    test "actions={false} renders no control", ctx do
      html =
        render_component(&DeviceDetail.detail/1,
          detail: DeviceDetail.load(ctx.admin, ctx.device.id),
          actions: false
        )

      refute html =~ "soot-action-"
    end

    test "not found", ctx do
      html =
        render_component(&DeviceDetail.detail/1,
          detail: DeviceDetail.load(nil, ctx.device.id),
          back_path: "/admin/devices"
        )

      assert html =~ "soot-device-not-found"
      assert html =~ ~s|href="/admin/devices"|
      refute html =~ "A-1"
    end
  end
end
