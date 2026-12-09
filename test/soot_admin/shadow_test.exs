defmodule SootAdmin.ShadowTest do
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest

  alias SootAdmin.Shadow
  alias SootAdmin.Test.Mqtt.{DeviceCommands, DeviceShadow}
  alias SootAdmin.Test.Seeds

  @opts [mqtt: Test.Mqtt, otp_app: :test]
  @commands inspect(DeviceCommands)

  setup do
    Seeds.reset!()
    Test.Mqtt.reset!()

    tenant = Ash.UUID.generate()
    other_tenant = Ash.UUID.generate()
    device = Seeds.device!(tenant, "A-1", state: :operational)

    %{
      admin: %{role: :admin, tenant_id: tenant},
      viewer: %{role: :viewer, tenant_id: tenant},
      other_admin: %{role: :admin, tenant_id: other_tenant},
      device: device
    }
  end

  defp stored(device) do
    SootCore.DeviceShadow.for_device!(device.id, authorize?: false, not_found_error?: false)
  end

  defp attribute(shadow, name), do: Enum.find(shadow.attributes, &(&1.name == name))

  describe "load/3" do
    test "a device without a shadow row: the declared attributes, nothing stored", ctx do
      shadow = Shadow.load(ctx.admin, ctx.device, @opts)

      assert %{readable?: true, version: 0, last_reported_at: nil, mqtt: :disconnected} = shadow

      # desired attributes first, then the reported ones, as the resource declares them
      assert Enum.map(shadow.attributes, & &1.name) ==
               ~w(identify report_interval_s firmware_version uptime_s)

      assert %{desired: :unset, reported: :unset, settable?: true, declared?: true, state: :unset} =
               attribute(shadow, "identify")

      assert %{settable?: false, declared?: true} = attribute(shadow, "uptime_s")

      assert Enum.map(shadow.commands, &{&1.resource, &1.name, &1.reply, &1.payload_format}) == [
               {DeviceCommands, :ping, true, :json},
               {DeviceCommands, :reboot, false, :empty}
             ]
    end

    test "desired next to reported, and whether they differ", ctx do
      Seeds.shadow!(ctx.device,
        desired: %{"identify" => true, "report_interval_s" => 60, "mode" => "eco"},
        reported: %{"identify" => false, "firmware_version" => "1.2.3", "serial_no" => 7},
        last_reported_at: ~U[2026-04-27 12:00:00.000000Z],
        version: 4
      )

      shadow = Shadow.load(ctx.admin, ctx.device, @opts)
      assert shadow.version == 4
      assert shadow.last_reported_at == ~U[2026-04-27 12:00:00.000000Z]

      assert %{desired: {:ok, true}, reported: {:ok, false}, state: :differs} =
               attribute(shadow, "identify")

      # desired, never reported, and the device does not report this attribute at all
      assert %{state: :desired_only} = attribute(shadow, "report_interval_s")

      assert %{desired: :unset, reported: {:ok, "1.2.3"}, state: :reported_only} =
               attribute(shadow, "firmware_version")

      assert %{state: :unset} = attribute(shadow, "uptime_s")

      # keys in the documents that nothing declares are shown, not hidden, and cannot be set
      assert %{declared?: false, settable?: false, desired: {:ok, "eco"}} =
               attribute(shadow, "mode")

      assert %{declared?: false, reported: {:ok, 7}} = attribute(shadow, "serial_no")
    end

    test "in sync, and desired but not yet reported", ctx do
      Seeds.shadow!(ctx.device, desired: %{"identify" => true}, reported: %{"identify" => true})
      assert %{state: :in_sync} = attribute(Shadow.load(ctx.admin, ctx.device, @opts), "identify")

      Seeds.reset!()
      device = Seeds.device!(ctx.admin.tenant_id, "A-2", state: :operational)
      Seeds.shadow!(device, desired: %{"identify" => true})

      assert %{state: :not_reported} =
               attribute(Shadow.load(ctx.admin, device, @opts), "identify")
    end

    test "the connection state is the MQTT module's", ctx do
      assert Shadow.load(ctx.admin, ctx.device, @opts).mqtt == :disconnected
      Test.Mqtt.connect!()
      assert Shadow.load(ctx.admin, ctx.device, @opts).mqtt == :connected
      assert Shadow.load(ctx.admin, ctx.device, mqtt: Not.A.Module, otp_app: :test).mqtt == :none
      assert Shadow.load(ctx.admin, ctx.device, []).mqtt == :none
    end

    test "without declarations the stored documents are shown and nothing can be set", ctx do
      Seeds.shadow!(ctx.device, desired: %{"identify" => true})
      shadow = Shadow.load(ctx.admin, ctx.device, [])

      assert [%{name: "identify", settable?: false, declared?: false}] = shadow.attributes
      assert shadow.commands == []
    end

    test "an actor the policies refuse sees nothing of the shadow", ctx do
      Seeds.shadow!(ctx.device, desired: %{"identify" => true}, version: 3)

      # The read policies filter: to these actors the row does not exist.
      for actor <- [ctx.viewer, ctx.other_admin] do
        shadow = Shadow.load(actor, ctx.device, @opts)
        assert shadow.version == 0
        assert Enum.all?(shadow.attributes, &(&1.desired == :unset and &1.reported == :unset))
      end

      refute Shadow.load(nil, ctx.device, @opts).readable?

      assert Shadow.load(ctx.admin, nil, @opts) == nil
    end
  end

  describe "set_desired/5 and clear_desired/4" do
    test "an admin of the tenant sets one key; the others stay", ctx do
      Seeds.shadow!(ctx.device, desired: %{"report_interval_s" => 60})
      Test.Mqtt.connect!()

      assert {:ok, "Desired identify set to true."} =
               Shadow.set_desired(ctx.admin, ctx.device.id, "identify", true, @opts)

      assert stored(ctx.device).desired == %{"identify" => true, "report_interval_s" => 60}

      assert {:ok, "Desired identify removed."} =
               Shadow.clear_desired(ctx.admin, ctx.device.id, "identify", @opts)

      assert stored(ctx.device).desired == %{"report_interval_s" => 60}
    end

    test "creates the shadow row when the device has none", ctx do
      assert stored(ctx.device) == nil
      assert {:ok, _} = Shadow.set_desired(ctx.admin, ctx.device.id, "identify", true, @opts)
      assert %{desired: %{"identify" => true}, version: 1} = stored(ctx.device)
    end

    test "without a broker connection it is stored, and the answer says it was not published",
         ctx do
      assert {:ok, message} =
               Shadow.set_desired(ctx.admin, ctx.device.id, "identify", true, @opts)

      assert message =~ "Desired identify set to true. It is stored but was not published"
      assert message =~ "no MQTT connection"
      assert stored(ctx.device).desired == %{"identify" => true}
    end

    test "only a declared desired attribute can be set", ctx do
      for name <- ["uptime_s", "nope", "", nil] do
        assert {:error, "No shadow resource declares a desired attribute of that name."} =
                 Shadow.set_desired(ctx.admin, ctx.device.id, name, 1, @opts)
      end

      assert {:error, _} = Shadow.set_desired(ctx.admin, ctx.device.id, "identify", true, [])
      assert stored(ctx.device) == nil
    end

    test "another tenant's admin, a user without the role and nobody are refused", ctx do
      Seeds.shadow!(ctx.device, desired: %{"identify" => false})

      for actor <- [ctx.other_admin, ctx.viewer, nil] do
        assert {:error, "Device not found, or not visible to your user."} =
                 Shadow.set_desired(actor, ctx.device.id, "identify", true, @opts)

        assert {:error, _} = Shadow.clear_desired(actor, ctx.device.id, "identify", @opts)
      end

      assert stored(ctx.device).desired == %{"identify" => false}
    end

    test "an id that is not a device", ctx do
      for id <- ["nope", Ash.UUID.generate()] do
        assert {:error, "Device not found, or not visible to your user."} =
                 Shadow.set_desired(ctx.admin, id, "identify", true, @opts)
      end
    end
  end

  describe "send_command/6" do
    test "sends a declared command and reports the device's reply", ctx do
      Test.Mqtt.connect!()

      assert {:ok, ~s|Command ping answered: "pong"|} =
               Shadow.send_command(
                 ctx.admin,
                 ctx.device.id,
                 @commands,
                 "ping",
                 %{"n" => 1},
                 @opts
               )

      assert Test.Mqtt.sent() == [{DeviceCommands, :ping, ctx.device.id, %{"n" => 1}}]

      assert {:ok, "Command reboot sent."} =
               Shadow.send_command(ctx.admin, ctx.device.id, @commands, "reboot", nil, @opts)
    end

    test "a device that does not answer", ctx do
      Test.Mqtt.connect!()
      Test.Mqtt.reply!({:error, :timeout})

      assert {:error, "No answer to ping within 5.0 s: the device is offline" <> _} =
               Shadow.send_command(ctx.admin, ctx.device.id, @commands, "ping", nil, @opts)
    end

    test "without a broker connection nothing is sent, and the answer says why", ctx do
      assert {:error, "ping was not sent: the backend has no MQTT connection."} =
               Shadow.send_command(ctx.admin, ctx.device.id, @commands, "ping", nil, @opts)

      assert {:error, "ping was not sent: the backend has no MQTT connection."} =
               Shadow.send_command(ctx.admin, ctx.device.id, @commands, "ping", nil,
                 mqtt: Not.A.Module,
                 resources: [DeviceCommands]
               )

      assert Test.Mqtt.sent() == []
    end

    test "only declared commands, named exactly", ctx do
      Test.Mqtt.connect!()

      for {resource, command} <- [
            {@commands, "format_disk"},
            {inspect(DeviceShadow), "ping"},
            {"Elixir.System", "halt"},
            {@commands, ""}
          ] do
        assert {:error, "Unknown command."} =
                 Shadow.send_command(ctx.admin, ctx.device.id, resource, command, nil, @opts)
      end

      assert Test.Mqtt.sent() == []
    end

    test "another tenant's admin, a user without the role and nobody cannot command the device",
         ctx do
      Test.Mqtt.connect!()

      for actor <- [ctx.other_admin, ctx.viewer, nil] do
        assert {:error, "Device not found, or not visible to your user."} =
                 Shadow.send_command(actor, ctx.device.id, @commands, "ping", nil, @opts)
      end

      assert Test.Mqtt.sent() == []
    end

    test "reading the device is not enough: the actor must be allowed to write its shadow", ctx do
      Test.Mqtt.connect!()
      # A device actor may read its own row and its own shadow, and write neither.
      device_actor = Ash.get!(SootCore.Device, ctx.device.id, authorize?: false)

      assert {:error, "Not allowed: your user may not send commands to this device."} =
               Shadow.send_command(device_actor, ctx.device.id, @commands, "ping", nil, @opts)

      assert Test.Mqtt.sent() == []
    end
  end

  test "parse_value/1: JSON where it is JSON, text otherwise" do
    assert Shadow.parse_value("true") === true
    assert Shadow.parse_value(" 42 ") === 42
    assert Shadow.parse_value(~s|"on"|) === "on"
    assert Shadow.parse_value(~s|{"a": [1, 2]}|) === %{"a" => [1, 2]}
    assert Shadow.parse_value("eco mode") === "eco mode"
  end

  describe "panel/1" do
    test "without a connection: says so, set stays possible, commands are disabled", ctx do
      Seeds.shadow!(ctx.device,
        desired: %{"identify" => true},
        reported: %{"identify" => false, "firmware_version" => "1.2.3"},
        last_reported_at: ~U[2026-04-27 12:00:00.000000Z]
      )

      html =
        render_component(&Shadow.panel/1,
          shadow: Shadow.load(ctx.admin, ctx.device, @opts),
          now: ~U[2026-04-27 12:05:00Z]
        )

      assert html =~ "MQTT not connected"
      assert html =~ ~s|id="soot-shadow-offline"|
      assert html =~ "SOOT_MQTT_URL is not set"
      assert html =~ "Commands cannot be sent."
      assert html =~ ~r/id="soot-shadow-attribute-identify".*differs/s
      assert html =~ "2026-04-27 12:00:00"
      assert html =~ "5m ago"
      assert html =~ ~s|id="soot-shadow-set-identify"|
      refute html =~ ~s|id="soot-shadow-set-firmware_version"|
      assert html =~ ~r/<button[^>]*disabled[^>]*>\s*Send ping/
      # ping takes a JSON payload, reboot none
      assert html =~ ~r/id="soot-shadow-command-ping".*name="payload"/s
      refute html =~ ~r/id="soot-shadow-command-reboot"[^§]*?name="payload"[^§]*?Send reboot/
    end

    test "connected: no warning, commands enabled", ctx do
      Test.Mqtt.connect!()
      html = render_component(&Shadow.panel/1, shadow: Shadow.load(ctx.admin, ctx.device, @opts))

      assert html =~ "MQTT connected"
      refute html =~ ~s|id="soot-shadow-offline"|
      refute html =~ ~r/<button[^>]*disabled/
    end

    test "controls={false}, an unreadable shadow, and no device", ctx do
      html =
        render_component(&Shadow.panel/1,
          shadow: Shadow.load(ctx.admin, ctx.device, @opts),
          controls: false
        )

      refute html =~ "<form"

      html = render_component(&Shadow.panel/1, shadow: Shadow.load(nil, ctx.device, @opts))
      assert html =~ ~s|id="soot-shadow-unavailable"|

      assert render_component(&Shadow.panel/1, shadow: nil) |> String.trim() == ""
    end
  end
end
