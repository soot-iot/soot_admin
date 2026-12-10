defmodule SootAdmin.ActionsTest do
  @moduledoc """
  `SootAdmin.Actions.run/2` against the upstream resources and their
  default policies. The buttons, the confirm step and the flash are
  covered through the generated LiveViews in
  `SootAdmin.GeneratedAdminLiveTest`.
  """
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest

  alias SootAdmin.Actions
  alias SootAdmin.Test.Fixtures.VibrationStream
  alias SootAdmin.Test.Seeds

  setup do
    Seeds.reset!()
    tenant = Ash.UUID.generate()
    certificate = Seeds.certificate!("CN=A-1")

    device =
      Seeds.device!(tenant, "A-1",
        state: :operational,
        operational_certificate_id: certificate.id
      )

    {:ok, %{stream: stream}} = SootTelemetry.Registry.register(VibrationStream)

    %{
      admin: %{role: :admin, tenant_id: tenant},
      other_admin: %{role: :admin, tenant_id: Ash.UUID.generate()},
      viewer: %{role: :viewer, tenant_id: tenant},
      device: device,
      certificate: certificate,
      stream: stream
    }
  end

  defp params(kind, action, id, extra \\ %{}),
    do: Map.merge(%{"kind" => kind, "action" => action, "id" => id}, extra)

  defp state(device), do: Ash.get!(SootCore.Device, device.id, authorize?: false).state
  defp cert(certificate), do: Ash.get!(AshPki.Certificate, certificate.id, authorize?: false)
  defp status(stream), do: Ash.get!(SootTelemetry.StreamRow, stream.id, authorize?: false).status

  test "supported/0 is exactly the documented set" do
    assert Actions.supported() == [
             {"certificate", "revoke"},
             {"device", "quarantine"},
             {"device", "retire"},
             {"device", "unquarantine"},
             {"stream", "pause"},
             {"stream", "resume"}
           ]

    assert Actions.confirm?("device", "retire")
    assert Actions.confirm?("certificate", "revoke")
    refute Actions.confirm?("device", "quarantine")
    refute Actions.confirm?("stream", "pause")
    refute Actions.confirm?("device", "nope")
  end

  test "revocation reasons come from the certificate resource's revoke action" do
    reasons = Actions.revocation_reasons()
    assert :key_compromise in reasons
    assert :unspecified in reasons
  end

  describe "run/2 as the tenant's admin" do
    test "device lifecycle", %{admin: admin, device: device, certificate: certificate} do
      assert {:ok, "Device A-1 quarantined."} =
               Actions.run(admin, params("device", "quarantine", device.id))

      assert state(device) == :quarantined

      assert {:ok, "Device A-1 released from quarantine."} =
               Actions.run(admin, params("device", "unquarantine", device.id))

      assert {:ok, "Device A-1 retired."} =
               Actions.run(admin, params("device", "retire", device.id))

      assert state(device) == :retired
      assert cert(certificate).status == :revoked
    end

    test "unquarantine returns a device to the state it was quarantined in", ctx do
      # One that has not enrolled is not made operational: it has no
      # operational certificate and still has to enroll.
      waiting = Seeds.device!(ctx.admin.tenant_id, "B-1", state: :bootstrapped)

      assert {:ok, _} = Actions.run(ctx.admin, params("device", "quarantine", waiting.id))
      assert state(waiting) == :quarantined

      assert {:ok, "Device B-1 released from quarantine."} =
               Actions.run(ctx.admin, params("device", "unquarantine", waiting.id))

      assert state(waiting) == :bootstrapped

      assert {:ok, _} = Actions.run(ctx.admin, params("device", "quarantine", ctx.device.id))
      assert {:ok, _} = Actions.run(ctx.admin, params("device", "unquarantine", ctx.device.id))
      assert state(ctx.device) == :operational
    end

    test "a transition the state machine refuses", %{admin: admin, device: device} do
      assert {:error, message} = Actions.run(admin, params("device", "unquarantine", device.id))
      assert message =~ "Could not unquarantine the device"
      assert message =~ "it is operational"
      assert state(device) == :operational
    end

    test "revoke with and without a reason", %{admin: admin, certificate: certificate} do
      assert {:ok, "Certificate CN=A-1 revoked (superseded)."} =
               Actions.run(
                 admin,
                 params("certificate", "revoke", certificate.id, %{"reason" => "superseded"})
               )

      assert %{status: :revoked, revocation_reason: :superseded} = cert(certificate)

      other = Seeds.certificate!("CN=A-2")

      assert {:ok, "Certificate CN=A-2 revoked."} =
               Actions.run(admin, params("certificate", "revoke", other.id))

      assert %{status: :revoked, revocation_reason: :unspecified} = cert(other)
    end

    test "an unknown reason never becomes an atom", %{admin: admin, certificate: certificate} do
      reason = "reason_#{System.unique_integer([:positive])}"

      assert {:error, "Unknown revocation reason."} =
               Actions.run(
                 admin,
                 params("certificate", "revoke", certificate.id, %{"reason" => reason})
               )

      assert cert(certificate).status == :active
      assert_raise ArgumentError, fn -> String.to_existing_atom(reason) end
    end

    test "pause and resume", %{admin: admin, stream: stream} do
      assert {:ok, "Stream vibration paused."} =
               Actions.run(admin, params("stream", "pause", stream.id))

      assert status(stream) == :paused

      assert {:ok, "Stream vibration resumed."} =
               Actions.run(admin, params("stream", "resume", stream.id))

      assert status(stream) == :active
    end

    test "the id posted by the confirmation form (`_id`) is accepted", %{
      admin: admin,
      stream: stream
    } do
      assert {:ok, _} =
               Actions.run(admin, %{"kind" => "stream", "action" => "pause", "_id" => stream.id})
    end
  end

  describe "run/2 refuses" do
    test "a user without the admin role, on everything", ctx do
      for {kind, action, record} <- [
            {"device", "quarantine", ctx.device},
            {"device", "retire", ctx.device},
            {"certificate", "revoke", ctx.certificate},
            {"stream", "pause", ctx.stream}
          ],
          actor <- [ctx.viewer, nil, %{}] do
        assert {:error, message} = Actions.run(actor, params(kind, action, record.id))
        assert message =~ ~r/Not allowed|not found/
      end

      assert state(ctx.device) == :operational
      assert cert(ctx.certificate).status == :active
      assert status(ctx.stream) == :active
    end

    test "another tenant's admin, on a device", %{other_admin: other, device: device} do
      for action <- ~w(quarantine retire) do
        assert {:error, message} = Actions.run(other, params("device", action, device.id))
        assert message =~ ~r/Not allowed|not found/
      end

      assert state(device) == :operational
    end

    test "kinds, actions and ids it does not know", %{admin: admin, device: device} do
      assert {:error, "Unknown action."} =
               Actions.run(admin, params("device", "destroy", device.id))

      assert {:error, "Unknown action."} =
               Actions.run(admin, params("device", "touch", device.id))

      assert {:error, "Unknown action."} =
               Actions.run(admin, params("tenant", "suspend", device.id))

      assert {:error, "Unknown action."} = Actions.run(admin, %{"kind" => "device"})

      assert {:error, "Unknown action."} =
               Actions.run(admin, %{"kind" => 1, "action" => 2, "id" => 3})

      assert {:error, "Unknown action."} = Actions.run(admin, :nope)

      assert {:error, "Device not found, or not visible to your user."} =
               Actions.run(admin, params("device", "quarantine", "not-a-uuid"))

      assert {:error, "Device not found, or not visible to your user."} =
               Actions.run(admin, params("device", "quarantine", Ash.UUID.generate()))

      assert state(device) == :operational
    end
  end

  describe "components" do
    test "button/1: plain actions run, destructive ones ask" do
      html = render_component(&Actions.button/1, kind: "stream", action: "pause", id: "abc")
      assert html =~ ~s|phx-click="soot_admin:run"|
      assert html =~ ~s|phx-value-kind="stream"|
      assert html =~ ~s|phx-value-action="pause"|
      assert html =~ ~s|phx-value-id="abc"|
      assert html =~ "Pause"

      html =
        render_component(&Actions.button/1,
          kind: "device",
          action: "retire",
          id: "abc",
          name: "A-1"
        )

      assert html =~ ~s|phx-click="soot_admin:ask"|
      assert html =~ ~s|phx-value-name="A-1"|
    end

    test "button/1 refuses an action outside the supported set" do
      assert_raise ArgumentError, ~r/unsupported action/, fn ->
        render_component(&Actions.button/1, kind: "device", action: "destroy", id: "abc")
      end
    end

    test "confirmation/1 renders nothing without a pending action" do
      assert render_component(&Actions.confirmation/1, pending: nil) |> String.trim() == ""
    end

    test "flash/1 shows info and error" do
      html = render_component(&Actions.flash/1, flash: %{"info" => "done", "error" => "no"})
      assert html =~ ~s|id="soot-flash-info"|
      assert html =~ "done"
      assert html =~ ~s|role="alert"|
      assert html =~ "no"

      refute render_component(&Actions.flash/1, flash: %{}) =~ "soot-flash-info"
    end
  end
end
