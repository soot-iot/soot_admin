defmodule SootAdmin.Test.Mqtt.Domain do
  @moduledoc false
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource SootAdmin.Test.Mqtt.DeviceShadow
    resource SootAdmin.Test.Mqtt.DeviceCommands
  end
end

defmodule SootAdmin.Test.Mqtt.DeviceShadow do
  @moduledoc "A shadow declaration like the one `mix soot.install --example` generates."
  use Ash.Resource, domain: SootAdmin.Test.Mqtt.Domain, extensions: [AshMqtt.Shadow]

  mqtt_shadow do
    base("tenants/:tenant_id/devices/:device_id/shadow")
    as(:device_shadow)
    qos(1)
    payload_format(:json)
    acl(:device_owned)

    desired_attributes([:identify, :report_interval_s])
    reported_attributes([:identify, :firmware_version, :uptime_s])
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule SootAdmin.Test.Mqtt.DeviceCommands do
  @moduledoc false
  use Ash.Resource, domain: SootAdmin.Test.Mqtt.Domain, extensions: [AshMqtt.Resource]

  mqtt do
    qos(1)
    payload_format(:json)

    command(:ping,
      topic: "tenants/:tenant_id/devices/:device_id/cmd/ping",
      reply: true,
      timeout: 5_000
    )

    command(:reboot,
      topic: "tenants/:tenant_id/devices/:device_id/cmd/reboot",
      payload_format: :empty
    )
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule Test.Mqtt do
  @moduledoc """
  Stands in for the `<App>.Mqtt` module `mix soot.install` generates
  (the generated device page names `Test.Mqtt`, after the test
  project's application): `connected?/0` and `send_command/5`, with the
  connection state and the device's answer set by the test.
  """

  @key {__MODULE__, :state}

  def reset!, do: :persistent_term.put(@key, %{connected?: false, reply: {:ok, "pong"}, sent: []})
  def connect!, do: update(&%{&1 | connected?: true})
  def disconnect!, do: update(&%{&1 | connected?: false})
  def reply!(reply), do: update(&%{&1 | reply: reply})

  @doc "Every `{resource, command, device id, payload}` sent so far, oldest first."
  def sent, do: Enum.reverse(state().sent)

  def connected?, do: state().connected?

  def send_command(resource, command, device, payload \\ nil, _opts \\ []) do
    if connected?() do
      update(&%{&1 | sent: [{resource, command, device.id, payload} | &1.sent]})
      if command == :reboot, do: :ok, else: state().reply
    else
      {:error, :disconnected}
    end
  end

  defp state, do: :persistent_term.get(@key, %{connected?: false, reply: {:ok, "pong"}, sent: []})
  defp update(fun), do: :persistent_term.put(@key, fun.(state()))
end
