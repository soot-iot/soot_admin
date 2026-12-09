defmodule SootAdmin.Shadow do
  @moduledoc """
  A device's shadow on its page: the desired state (what the backend
  wants) next to the reported state (what the device last said), which
  attributes differ, and two controls: set a desired attribute, and
  send the device a declared command.

      shadow = SootAdmin.Shadow.load(actor, device, mqtt: MyApp.Mqtt, otp_app: :my_app)

      # <SootAdmin.Shadow.panel shadow={@shadow} />

      def handle_event("soot_shadow:" <> _ = event, params, socket) do
        {:noreply,
         SootAdmin.Shadow.handle_event(socket, event, params,
           actor: socket.assigns.current_user,
           device_id: socket.assigns.device_id,
           mqtt: MyApp.Mqtt,
           otp_app: :my_app
         )}
      end

  ## Where things come from

    * The two documents are the device's `SootCore.device_shadow/0`
      row, read as the actor.
    * Which attributes exist comes from the declarations, not from this
      module: every resource listed under `config :my_app, MyApp.Mqtt,
      resources: [...]` that has an `mqtt_shadow` section contributes
      its `desired_attributes` and `reported_attributes`, and every
      `command` of those resources becomes a button. Keys found in the
      stored documents that no resource declares are shown too, marked
      as undeclared. Reading the declarations needs `ash_mqtt`; without
      it (or without `:mqtt` / `:otp_app`) the documents are shown as
      stored and there are no controls.
    * `:mqtt` is the module `mix soot.install` generates
      (`connected?/0`, `send_command/5`).

  ## What the controls do

  *Set* replaces one key of the desired document through
  `SootCore.Shadows.put_desired/3` as the actor, so the shadow
  resource's policies decide (by default: an admin of the device's
  tenant). The value is read as JSON (`true`, `42`, `"text"`,
  `{"a": 1}`); anything that is not JSON is taken as a string. `soot_core`
  then tells its subscribers, which is how the generated `MyApp.Mqtt`
  publishes it to the device.

  *Send* calls `MyApp.Mqtt.send_command/5` and waits for the device's
  reply if the command declares one, for as long as the command's
  timeout. A command is only sent for an actor who may read the device
  and may create its shadow row (the same right that lets them set
  desired state); commands themselves are declarations without
  policies of their own.

  ## Without a broker connection

  The backend only talks MQTT when `SOOT_MQTT_URL` is set and the
  broker answers. While it does not, `panel/1` says so, the command
  buttons are disabled and a command that is sent anyway is refused
  with that reason. A desired value can still be set: it is stored, and
  the answer says that it was not published. The device receives it
  when it next asks for its shadow while the backend is connected.
  """

  use Phoenix.Component

  alias SootAdmin.{Devices, Format, UI}

  # `ash_mqtt` is an optional dependency: its modules are only called
  # after `ash_mqtt?/0`.
  @compile {:no_warn_undefined, [AshMqtt.Shadow.Info, AshMqtt.BrokerConfig]}

  @typedoc "One row of the comparison."
  @type attribute :: %{
          name: String.t(),
          desired: {:ok, term()} | :unset,
          reported: {:ok, term()} | :unset,
          settable?: boolean(),
          declared?: boolean(),
          state: :in_sync | :differs | :not_reported | :desired_only | :reported_only | :unset
        }

  @type command :: %{
          resource: module(),
          name: atom(),
          reply: boolean(),
          timeout: non_neg_integer() | nil,
          payload_format: atom()
        }

  @type t :: %{
          device_id: String.t(),
          readable?: boolean(),
          version: non_neg_integer(),
          last_reported_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil,
          attributes: [attribute()],
          commands: [command()],
          mqtt: :connected | :disconnected | :none
        }

  # ─── loading ───────────────────────────────────────────────────────────

  @doc """
  Load the shadow of `device` (a device record, or `nil`) as `actor`.
  Returns `nil` for no device. Opts:

    * `:mqtt` — the application's MQTT module (`MyApp.Mqtt`).
    * `:otp_app` — the application whose configuration lists that
      module's `:resources`.
    * `:resources` — the MQTT resources, instead of reading them from
      the configuration.
  """
  @spec load(term(), map() | nil, keyword()) :: t() | nil
  def load(actor, device, opts \\ [])
  def load(_actor, nil, _opts), do: nil

  def load(actor, %{id: device_id}, opts) do
    resources = resources(opts)
    declared_desired = declared(resources, :desired)
    declared_reported = declared(resources, :reported)

    {readable?, row} =
      case read(actor, device_id) do
        {:ok, row} -> {true, row}
        :error -> {false, nil}
      end

    desired = document(row, :desired)
    reported = document(row, :reported)

    names =
      Enum.uniq(
        declared_desired ++
          declared_reported ++ Enum.sort(Map.keys(desired)) ++ Enum.sort(Map.keys(reported))
      )

    %{
      device_id: device_id,
      readable?: readable?,
      version: (row && row.version) || 0,
      last_reported_at: row && Map.get(row, :last_reported_at),
      updated_at: row && Map.get(row, :updated_at),
      attributes:
        for name <- names do
          attribute(name, desired, reported, declared_desired, declared_reported)
        end,
      commands: commands(resources),
      mqtt: mqtt_state(Keyword.get(opts, :mqtt))
    }
  end

  defp read(nil, _device_id), do: :error

  defp read(actor, device_id) do
    case SootCore.device_shadow().for_device(device_id, actor: actor, not_found_error?: false) do
      {:ok, row} -> {:ok, row}
      {:error, _} -> :error
    end
  end

  defp document(nil, _key), do: %{}

  defp document(row, key) do
    case Map.get(row, key) do
      %{} = document -> Map.new(document, fn {name, value} -> {to_string(name), value} end)
      _ -> %{}
    end
  end

  defp attribute(name, desired, reported, declared_desired, declared_reported) do
    wanted = fetch(desired, name)
    said = fetch(reported, name)

    %{
      name: name,
      desired: wanted,
      reported: said,
      settable?: name in declared_desired,
      declared?: name in declared_desired or name in declared_reported,
      state: state(wanted, said, name in declared_reported or declared_reported == [])
    }
  end

  defp fetch(document, name) do
    case Map.fetch(document, name) do
      {:ok, value} -> {:ok, value}
      :error -> :unset
    end
  end

  defp state({:ok, value}, {:ok, value}, _reports?), do: :in_sync
  defp state({:ok, _}, {:ok, _}, _reports?), do: :differs
  defp state({:ok, _}, :unset, true), do: :not_reported
  defp state({:ok, _}, :unset, false), do: :desired_only
  defp state(:unset, {:ok, _}, _reports?), do: :reported_only
  defp state(:unset, :unset, _reports?), do: :unset

  # ─── declarations ──────────────────────────────────────────────────────

  defp resources(opts) do
    case Keyword.fetch(opts, :resources) do
      {:ok, resources} when is_list(resources) ->
        resources

      _ ->
        with app when not is_nil(app) <- Keyword.get(opts, :otp_app),
             mqtt when not is_nil(mqtt) <- Keyword.get(opts, :mqtt),
             config when is_list(config) <- Application.get_env(app, mqtt, []),
             resources when is_list(resources) <- Keyword.get(config, :resources, []) do
          resources
        else
          _ -> []
        end
    end
  end

  defp ash_mqtt?,
    do: Code.ensure_loaded?(AshMqtt.Shadow.Info) and Code.ensure_loaded?(AshMqtt.BrokerConfig)

  defp declared(resources, which) do
    if ash_mqtt?() do
      resources |> Enum.flat_map(&declared_by(&1, which)) |> Enum.uniq()
    else
      []
    end
  end

  defp declared_by(resource, which) do
    with true <- shadow?(resource),
         {:ok, attributes} when is_list(attributes) <- declared_attributes(resource, which) do
      Enum.map(attributes, &to_string/1)
    else
      _ -> []
    end
  end

  defp declared_attributes(resource, :desired),
    do: AshMqtt.Shadow.Info.mqtt_shadow_desired_attributes(resource)

  defp declared_attributes(resource, :reported),
    do: AshMqtt.Shadow.Info.mqtt_shadow_reported_attributes(resource)

  defp shadow?(resource) do
    Code.ensure_loaded?(resource) and function_exported?(resource, :spark_dsl_config, 0) and
      AshMqtt.Shadow in Spark.extensions(resource)
  end

  defp commands(resources) do
    if ash_mqtt?() do
      for resource <- resources,
          mqtt_resource?(resource),
          descriptor <- AshMqtt.BrokerConfig.command_descriptors(resource) do
        %{
          resource: resource,
          name: descriptor.name,
          reply: descriptor.reply,
          timeout: descriptor.timeout,
          payload_format: descriptor.payload_format
        }
      end
    else
      []
    end
  end

  defp mqtt_resource?(resource) do
    Code.ensure_loaded?(resource) and function_exported?(resource, :spark_dsl_config, 0) and
      AshMqtt.Resource in Spark.extensions(resource)
  end

  defp mqtt_state(nil), do: :none

  defp mqtt_state(mqtt) do
    cond do
      not (Code.ensure_loaded?(mqtt) and function_exported?(mqtt, :connected?, 0)) -> :none
      mqtt.connected?() -> :connected
      true -> :disconnected
    end
  catch
    :exit, _ -> :disconnected
  end

  # ─── controls ──────────────────────────────────────────────────────────

  @doc """
  Set the desired attribute `name` of the device to `value` as `actor`.
  Opts as for `load/3`. Only an attribute some shadow resource lists in
  its `desired_attributes` can be set.

  Returns `{:ok, message}` or `{:error, message}` for the person who
  pressed the button.
  """
  @spec set_desired(term(), String.t(), String.t(), term(), keyword()) ::
          {:ok, String.t()} | {:error, String.t()}
  def set_desired(actor, device_id, name, value, opts \\ []) do
    with :ok <- settable(name, opts),
         {:ok, device} <- device(actor, device_id),
         {:ok, row} <- readable(actor, device.id),
         {:ok, _state} <-
           put_desired(device.id, Map.put(document(row, :desired), name, value), actor) do
      {:ok, "Desired #{name} set to #{encode(value)}." <> unpublished(opts)}
    end
  end

  @doc "Remove the desired attribute `name` of the device as `actor`."
  @spec clear_desired(term(), String.t(), String.t(), keyword()) ::
          {:ok, String.t()} | {:error, String.t()}
  def clear_desired(actor, device_id, name, opts \\ []) do
    with :ok <- settable(name, opts),
         {:ok, device} <- device(actor, device_id),
         {:ok, row} <- readable(actor, device.id),
         {:ok, _state} <- put_desired(device.id, Map.delete(document(row, :desired), name), actor) do
      {:ok, "Desired #{name} removed." <> unpublished(opts)}
    end
  end

  defp settable(name, opts) do
    if is_binary(name) and name in declared(resources(opts), :desired),
      do: :ok,
      else: {:error, "No shadow resource declares a desired attribute of that name."}
  end

  defp device(nil, _device_id), do: {:error, not_found()}

  defp device(actor, device_id) do
    with true <- Devices.uuid?(device_id),
         {:ok, %_{} = device} <-
           Ash.get(SootCore.device(), device_id, actor: actor, not_found_error?: false) do
      {:ok, device}
    else
      _ -> {:error, not_found()}
    end
  end

  defp not_found, do: "Device not found, or not visible to your user."

  defp readable(actor, device_id) do
    case read(actor, device_id) do
      {:ok, row} -> {:ok, row}
      :error -> {:error, "Not allowed: your user may not read this device's shadow."}
    end
  end

  defp put_desired(device_id, desired, actor) do
    case SootCore.Shadows.put_desired(device_id, desired, actor: actor) do
      {:ok, state} ->
        {:ok, state}

      {:error, :unknown_device} ->
        {:error, not_found()}

      {:error, %Ash.Error.Forbidden{}} ->
        {:error, "Not allowed: your user may not change this device's shadow."}

      {:error, %{__exception__: true} = error} ->
        {:error, "Could not change the shadow: " <> Exception.message(error)}

      {:error, other} ->
        {:error, "Could not change the shadow: " <> inspect(other)}
    end
  end

  defp unpublished(opts) do
    case mqtt_state(Keyword.get(opts, :mqtt)) do
      :connected ->
        ""

      _ ->
        " It is stored but was not published: the backend has no MQTT connection. " <>
          "The device gets it when it next asks for its shadow while the backend is connected."
    end
  end

  @doc """
  Send the declared command `command` of `resource` (both as strings,
  as a client sends them) to the device as `actor`, with `payload`
  (`nil` for none). Opts as for `load/3`; `:mqtt` is required for
  anything to be sent.
  """
  @spec send_command(term(), String.t(), String.t(), String.t(), term(), keyword()) ::
          {:ok, String.t()} | {:error, String.t()}
  def send_command(actor, device_id, resource, command, payload \\ nil, opts \\ []) do
    with {:ok, spec} <- command(resource, command, opts),
         {:ok, device} <- device(actor, device_id),
         :ok <- may_command(actor, device),
         :ok <- connected(Keyword.get(opts, :mqtt), spec) do
      mqtt = Keyword.fetch!(opts, :mqtt)

      spec.resource
      |> mqtt.send_command(spec.name, device, payload, [])
      |> command_result(spec)
    end
  end

  defp command(resource, command, opts) do
    case Enum.find(commands(resources(opts)), fn spec ->
           inspect(spec.resource) == resource and Atom.to_string(spec.name) == command
         end) do
      nil -> {:error, "Unknown command."}
      spec -> {:ok, spec}
    end
  end

  # Whoever may create the device's shadow row may tell the device what
  # to do.
  defp may_command(actor, device) do
    allowed? =
      SootCore.device_shadow()
      |> Ash.Changeset.for_create(:create, %{device_id: device.id}, actor: actor)
      |> Ash.can?(actor)

    if allowed?,
      do: :ok,
      else: {:error, "Not allowed: your user may not send commands to this device."}
  end

  defp connected(mqtt, spec) do
    case mqtt_state(mqtt) do
      :connected -> :ok
      _ -> {:error, "#{spec.name} was not sent: the backend has no MQTT connection."}
    end
  end

  defp command_result(:ok, spec), do: {:ok, "Command #{spec.name} sent."}

  defp command_result({:ok, reply}, spec),
    do: {:ok, "Command #{spec.name} answered: #{encode(reply)}"}

  defp command_result({:error, :timeout}, spec) do
    {:error,
     "No answer to #{spec.name} within #{Format.value((spec.timeout || 0) / 1000)} s: " <>
       "the device is offline or does not handle the command."}
  end

  defp command_result({:error, :disconnected}, spec),
    do: {:error, "#{spec.name} was not sent: the backend has no MQTT connection."}

  defp command_result({:error, reason}, spec),
    do: {:error, "Command #{spec.name} failed: #{inspect(reason)}"}

  defp encode(value) do
    case Jason.encode(value) do
      {:ok, json} -> json
      {:error, _} -> inspect(value)
    end
  end

  @doc """
  What a typed value means: JSON when it parses as JSON (`true`, `42`,
  `"text"`, `[1]`), the text itself otherwise.
  """
  @spec parse_value(String.t()) :: term()
  def parse_value(text) when is_binary(text) do
    case Jason.decode(String.trim(text)) do
      {:ok, value} -> value
      {:error, _} -> text
    end
  end

  # ─── LiveView side ─────────────────────────────────────────────────────

  @doc """
  Handle the `soot_shadow:set`, `soot_shadow:clear` and
  `soot_shadow:command` events of `panel/1`, and put the outcome in the
  flash. Options: `:actor` and `:device_id` (required), and those of
  `load/3`. Load the shadow again afterwards.
  """
  @spec handle_event(Phoenix.LiveView.Socket.t(), String.t(), map(), keyword()) ::
          Phoenix.LiveView.Socket.t()
  def handle_event(socket, event, params, opts) do
    actor = Keyword.fetch!(opts, :actor)
    device_id = Keyword.fetch!(opts, :device_id)

    result = dispatch(event, params, actor, device_id, opts)

    {level, message} =
      case result do
        {:ok, message} -> {:info, message}
        {:error, message} -> {:error, message}
      end

    socket |> Phoenix.LiveView.clear_flash() |> Phoenix.LiveView.put_flash(level, message)
  end

  defp dispatch("soot_shadow:set", %{"attribute" => name, "value" => value}, actor, id, opts)
       when is_binary(value) do
    if String.trim(value) == "",
      do: {:error, "Enter a value for #{name}: JSON such as true, 42 or \"text\"."},
      else: set_desired(actor, id, name, parse_value(value), opts)
  end

  defp dispatch("soot_shadow:clear", %{"attribute" => name}, actor, id, opts),
    do: clear_desired(actor, id, name, opts)

  defp dispatch(
         "soot_shadow:command",
         %{"resource" => resource, "command" => command} = params,
         actor,
         id,
         opts
       ) do
    payload =
      case Map.get(params, "payload") do
        text when is_binary(text) and text != "" -> parse_value(text)
        _ -> nil
      end

    send_command(actor, id, resource, command, payload, opts)
  end

  defp dispatch(_event, _params, _actor, _id, _opts), do: {:error, "Unknown action."}

  # ─── component ─────────────────────────────────────────────────────────

  attr :shadow, :any, required: true, doc: "What `load/3` returned."
  attr :id, :string, default: "soot-shadow"
  attr :now, :any, default: nil
  attr :controls, :boolean, default: true

  @doc "The shadow panel: desired next to reported, and the controls."
  def panel(%{shadow: nil} = assigns), do: ~H""

  def panel(assigns) do
    ~H"""
    <UI.panel id={@id} title="Shadow" flush wide>
      <:head>
        <UI.status
          id={"#{@id}-mqtt"}
          value={mqtt_label(@shadow.mqtt)}
          kind={if @shadow.mqtt == :connected, do: :ok, else: :warn}
        />
        <span class="soot-muted">
          version {@shadow.version} · reported <UI.time value={@shadow.last_reported_at} now={@now} />
          · last change <UI.time value={@shadow.updated_at} now={@now} />
        </span>
      </:head>

      <div
        :if={@shadow.mqtt != :connected or !@shadow.readable? or @shadow.attributes == []}
        class="soot-panel-body"
      >
        <UI.note :if={@shadow.mqtt != :connected} id={"#{@id}-offline"} kind={:warn}>
          {offline_text(@shadow.mqtt)}
        </UI.note>
        <UI.empty :if={!@shadow.readable?} id={"#{@id}-unavailable"}>
          The shadow is not available to this user.
        </UI.empty>
        <UI.empty :if={@shadow.readable? and @shadow.attributes == []} id={"#{@id}-empty"}>
          No shadow attributes are declared, and none are stored for this device.
        </UI.empty>
      </div>

      <UI.data_table
        :if={@shadow.readable? and @shadow.attributes != []}
        id={"#{@id}-attributes"}
        rows={@shadow.attributes}
        row_id={&"#{@id}-attribute-#{&1.name}"}
      >
        <:col :let={attribute} label="Attribute">
          <span class="soot-mono">{attribute.name}</span>
          <span :if={!attribute.declared?} class="soot-muted soot-small">undeclared</span>
        </:col>
        <:col :let={attribute} label="Desired"><.value value={attribute.desired} /></:col>
        <:col :let={attribute} label="Reported"><.value value={attribute.reported} /></:col>
        <:col :let={attribute} label="">
          <UI.status
            :if={attribute.state != :unset}
            value={state_label(attribute.state)}
            kind={state_kind(attribute.state)}
          />
        </:col>
        <:col :let={attribute} label="Set desired">
          <form
            :if={@controls and attribute.settable?}
            id={"#{@id}-set-#{attribute.name}"}
            phx-submit="soot_shadow:set"
            class="soot-field"
          >
            <input type="hidden" name="attribute" value={attribute.name} />
            <input
              type="text"
              name="value"
              class="soot-input soot-mono"
              size="10"
              placeholder="true, 42, &quot;text&quot;"
              autocomplete="off"
              aria-label={"Desired #{attribute.name}"}
            />
            <button type="submit" class="soot-button">Set</button>
            <button
              :if={attribute.desired != :unset}
              type="button"
              class="soot-button"
              phx-click="soot_shadow:clear"
              phx-value-attribute={attribute.name}
            >
              Remove
            </button>
          </form>
        </:col>
      </UI.data_table>

      <div :if={@controls and @shadow.commands != []} id={"#{@id}-commands"} class="soot-panel-body">
        <div class="soot-toolbar">
          <span class="soot-label">Commands</span>
          <form
            :for={command <- @shadow.commands}
            id={"#{@id}-command-#{command.name}"}
            phx-submit="soot_shadow:command"
            class="soot-field"
          >
            <input type="hidden" name="resource" value={inspect(command.resource)} />
            <input type="hidden" name="command" value={command.name} />
            <input
              :if={command.payload_format not in [:empty, :opaque, :arrow_ipc]}
              type="text"
              name="payload"
              class="soot-input soot-mono"
              size="10"
              placeholder={"#{command.payload_format} payload"}
              autocomplete="off"
              aria-label={"Payload of #{command.name}"}
            />
            <button
              type="submit"
              class="soot-button"
              disabled={@shadow.mqtt != :connected}
              phx-disable-with={"#{command.name} …"}
              title={command_title(command)}
            >
              Send {command.name}
            </button>
          </form>
        </div>
      </div>
    </UI.panel>
    """
  end

  attr :value, :any, required: true

  defp value(%{value: :unset} = assigns), do: ~H(<span class="soot-muted">—</span>)

  defp value(%{value: {:ok, value}} = assigns) do
    assigns = assign(assigns, :text, encode(value))

    ~H"""
    <span class="soot-mono soot-clip" title={@text}>{@text}</span>
    """
  end

  defp mqtt_label(:connected), do: "MQTT connected"
  defp mqtt_label(:disconnected), do: "MQTT not connected"
  defp mqtt_label(:none), do: "no MQTT"

  defp offline_text(:disconnected) do
    "The backend is not connected to an MQTT broker (SOOT_MQTT_URL is not set, or the " <>
      "broker cannot be reached). A desired value you set is stored and reaches the device " <>
      "once the backend is connected and the device asks for its shadow. Commands cannot be sent."
  end

  defp offline_text(:none) do
    "This application has no MQTT module, so nothing set here is published and no command " <>
      "can be sent. `mix soot.install` generates one."
  end

  defp state_label(:in_sync), do: "in sync"
  defp state_label(:differs), do: "differs"
  defp state_label(:not_reported), do: "not reported"
  defp state_label(:desired_only), do: "desired only"
  defp state_label(:reported_only), do: "reported only"

  defp state_kind(:in_sync), do: :ok
  defp state_kind(state) when state in [:differs, :not_reported], do: :warn
  defp state_kind(_state), do: :none

  defp command_title(%{reply: true, timeout: timeout}) when is_integer(timeout),
    do: "Waits up to #{Format.value(timeout / 1000)} s for the device's reply"

  defp command_title(_command), do: "Sent without waiting for a reply"
end
