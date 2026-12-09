defmodule SootAdmin.DeviceDetail do
  @moduledoc """
  Everything the backend knows about one device, for a device page: its
  attributes and state, its certificates, its recent ingest sessions and
  its latest telemetry rows per stream, with the controls that change
  it.

      def mount(%{"id" => id}, _session, socket) do
        {:ok,
         socket
         |> SootAdmin.Actions.init()
         |> assign(:detail, SootAdmin.DeviceDetail.load(socket.assigns.current_user, id))}
      end

      # <SootAdmin.Actions.confirmation pending={@pending_action} />
      # <SootAdmin.DeviceDetail.detail detail={@detail} back_path="/admin/devices" />

  Every read runs as the actor: the device through `SootCore.device/0`,
  the two certificates the device row names (bootstrap and operational)
  through `AshPki.certificate/0`, the sessions through
  `SootTelemetry.ingest_session/0`, the rows through
  `SootAdmin.TelemetryFeed`. A device the actor cannot read, or that
  does not exist, loads as `device: nil` and renders as "not found";
  nothing else is read for it.

  `detail/1` shows the controls the device's state allows
  (`SootAdmin.Actions`): Quarantine while operational or bootstrapped,
  Unquarantine while quarantined, Retire until retired, and Revoke on
  each certificate that is still active. The LiveView handles their
  `soot_admin:` events.
  """

  use Phoenix.Component

  require Ash.Query

  alias SootAdmin.{Actions, Devices, Format, TelemetryFeed}

  @default_sessions 20
  @default_rows 10

  @attributes [
    {:id, "Id"},
    {:serial, "Serial"},
    {:state, "State"},
    {:model, "Model"},
    {:tenant_id, "Tenant"},
    {:batch_id, "Batch"},
    {:last_seen_at, "Last seen"},
    {:inserted_at, "Created"},
    {:updated_at, "Updated"},
    {:metadata, "Metadata"}
  ]

  @type t :: %{
          device_id: String.t(),
          device: Ash.Resource.Record.t() | nil,
          certificates: [%{role: String.t(), certificate: Ash.Resource.Record.t()}] | nil,
          sessions: [Ash.Resource.Record.t()] | nil,
          telemetry: TelemetryFeed.t() | nil
        }

  @doc """
  Load the device `device_id` as `actor`. Opts:

    * `:sessions` — how many ingest sessions to list. Default #{@default_sessions}.
    * `:rows` — telemetry rows per stream. Default #{@default_rows}.

  `certificates` and `sessions` are `nil` when the actor may read the
  device but not those.
  """
  @spec load(actor :: term(), device_id :: String.t(), keyword()) :: t()
  def load(actor, device_id, opts \\ []) do
    case device(actor, device_id) do
      nil ->
        %{device_id: device_id, device: nil, certificates: nil, sessions: nil, telemetry: nil}

      device ->
        %{
          device_id: device.id,
          device: device,
          certificates: certificates(device, actor),
          sessions: sessions(device, actor, Keyword.get(opts, :sessions, @default_sessions)),
          telemetry:
            TelemetryFeed.load(actor,
              device_id: device.id,
              limit: Keyword.get(opts, :rows, @default_rows),
              device_options: false
            )
        }
    end
  end

  defp device(nil, _device_id), do: nil

  defp device(actor, device_id) do
    with true <- Devices.uuid?(device_id),
         {:ok, %_{} = device} <-
           Ash.get(SootCore.device(), device_id, actor: actor, not_found_error?: false) do
      device
    else
      _ -> nil
    end
  end

  defp certificates(device, actor) do
    roles =
      [
        {"operational", Map.get(device, :operational_certificate_id)},
        {"bootstrap", Map.get(device, :bootstrap_certificate_id)}
      ]
      |> Enum.reject(fn {_role, id} -> is_nil(id) end)

    ids = Enum.map(roles, &elem(&1, 1))

    AshPki.certificate()
    |> Ash.Query.filter(id in ^ids)
    |> Ash.read(actor: actor)
    |> case do
      {:ok, certificates} ->
        by_id = Map.new(certificates, &{&1.id, &1})

        for {role, id} <- roles, certificate = by_id[id] do
          %{role: role, certificate: certificate}
        end

      {:error, _} ->
        nil
    end
  end

  defp sessions(device, actor, limit) do
    SootTelemetry.ingest_session()
    |> Ash.Query.filter(device_id == ^device.id)
    |> Ash.Query.sort(last_batch_at: :desc_nils_last)
    |> Ash.Query.limit(limit)
    |> Ash.read(actor: actor)
    |> case do
      {:ok, sessions} -> sessions
      {:error, _} -> nil
    end
  end

  # ─── component ─────────────────────────────────────────────────────────

  attr :detail, :map, required: true, doc: "The map returned by `load/3`."
  attr :id, :string, default: "soot-device"
  attr :back_path, :string, default: nil, doc: "Path of the device list, for a link back."
  attr :actions, :boolean, default: true, doc: "Show the `SootAdmin.Actions` controls."

  @doc "Render the device returned by `load/3`."
  def detail(%{detail: %{device: nil}} = assigns) do
    ~H"""
    <div id={@id}>
      <.link :if={@back_path} navigate={@back_path}>All devices</.link>
      <p id={"#{@id}-not-found"}>
        No device {@detail.device_id} is visible to this user.
      </p>
    </div>
    """
  end

  def detail(assigns) do
    assigns =
      assigns
      |> assign(:device, assigns.detail.device)
      |> assign(:attributes, @attributes)

    ~H"""
    <div id={@id}>
      <.link :if={@back_path} navigate={@back_path}>All devices</.link>
      <h2 class="text-2xl mb-2">
        {@device.serial}
        <span id={"#{@id}-state"} class="text-base">{@device.state}</span>
      </h2>

      <div :if={@actions} id={"#{@id}-actions"} class="mb-4">
        <Actions.button
          :if={@device.state in [:operational, :bootstrapped]}
          kind="device"
          action="quarantine"
          id={@device.id}
        />
        <Actions.button
          :if={@device.state == :quarantined}
          kind="device"
          action="unquarantine"
          id={@device.id}
        />
        <Actions.button
          :if={@device.state in [:operational, :bootstrapped, :quarantined]}
          kind="device"
          action="retire"
          id={@device.id}
          name={@device.serial}
        />
      </div>

      <dl id={"#{@id}-attributes"} class="grid grid-cols-[max-content_1fr] gap-x-4 mb-6">
        <%= for {field, label} <- @attributes, Map.has_key?(@device, field) do %>
          <dt class="text-gray-600">{label}</dt>
          <dd id={"#{@id}-attr-#{field}"}>{Format.value(Map.get(@device, field))}</dd>
        <% end %>
      </dl>

      <h3 class="text-lg font-bold mb-2">Certificates</h3>
      <p :if={@detail.certificates == nil} id={"#{@id}-certificates-unavailable"}>
        Not available to this user.
      </p>
      <p :if={@detail.certificates == []} id={"#{@id}-certificates-empty"}>
        This device has no certificate on file.
      </p>
      <table
        :if={@detail.certificates not in [nil, []]}
        id={"#{@id}-certificates"}
        class="text-sm mb-6"
      >
        <thead>
          <tr>
            <th class="text-left pr-4">Role</th>
            <th class="text-left pr-4">Subject</th>
            <th class="text-left pr-4">Status</th>
            <th class="text-left pr-4">Expires</th>
            <th class="text-left pr-4">Revoked</th>
            <th class="text-left pr-4">Fingerprint</th>
            <th></th>
          </tr>
        </thead>
        <tbody>
          <tr
            :for={%{role: role, certificate: certificate} <- @detail.certificates}
            id={"#{@id}-certificate-#{role}"}
          >
            <td class="pr-4">{role}</td>
            <td class="pr-4">{certificate.subject_dn}</td>
            <td class="pr-4">{certificate.status}</td>
            <td class="pr-4">{Format.value(certificate.not_after)}</td>
            <td class="pr-4">
              <span :if={certificate.revoked_at}>
                {Format.value(certificate.revoked_at)} ({certificate.revocation_reason})
              </span>
            </td>
            <td class="pr-4">{certificate.fingerprint}</td>
            <td>
              <Actions.button
                :if={@actions and certificate.status == :active}
                kind="certificate"
                action="revoke"
                id={certificate.id}
                name={certificate.subject_dn}
              />
            </td>
          </tr>
        </tbody>
      </table>

      <h3 class="text-lg font-bold mb-2">Ingest sessions</h3>
      <p :if={@detail.sessions == nil} id={"#{@id}-sessions-unavailable"}>
        Not available to this user.
      </p>
      <p :if={@detail.sessions == []} id={"#{@id}-sessions-empty"}>
        This device has not uploaded anything yet.
      </p>
      <table :if={@detail.sessions not in [nil, []]} id={"#{@id}-sessions"} class="text-sm mb-6">
        <thead>
          <tr>
            <th class="text-left pr-4">Stream</th>
            <th class="text-left pr-4">Last batch</th>
            <th class="text-left pr-4">Batches</th>
            <th class="text-left pr-4">Bytes</th>
            <th class="text-left pr-4">Sequence high water</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={session <- @detail.sessions}>
            <td class="pr-4">{session.stream_name}</td>
            <td class="pr-4">{Format.value(session.last_batch_at)}</td>
            <td class="pr-4">{session.batch_count}</td>
            <td class="pr-4">{session.byte_count}</td>
            <td class="pr-4">{Format.value(Map.get(session, :sequence_high_water))}</td>
          </tr>
        </tbody>
      </table>

      <h3 class="text-lg font-bold mb-2">Latest telemetry</h3>
      <TelemetryFeed.feed
        feed={@detail.telemetry}
        id={"#{@id}-telemetry"}
        filter={false}
        actions={false}
      />
    </div>
    """
  end
end
