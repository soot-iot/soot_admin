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
  Unquarantine while quarantined (back to operational for a device that
  has enrolled, to bootstrapped for one that has not), Retire until
  retired, and Revoke on
  each certificate that is still active. The LiveView handles their
  `soot_admin:` events.
  """

  use Phoenix.Component

  require Ash.Query

  alias SootAdmin.{Actions, Devices, Format, TelemetryFeed, UI}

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
    * `:range`, `:columns`, `:charts`, `:now` — the charts of the
      device's telemetry, as in `SootAdmin.TelemetryFeed.load/2`
      (`SootAdmin.TelemetryFeed.options/1` reads `:range` and
      `:columns` from a page's query parameters).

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
            TelemetryFeed.load(
              actor,
              [
                device_id: device.id,
                limit: Keyword.get(opts, :rows, @default_rows),
                device_options: false,
                fixed: [:stream, :device, :limit]
              ] ++ Keyword.take(opts, [:range, :columns, :charts, :now])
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

  attr :path, :string,
    default: nil,
    doc: "The page's own path, for the chart range and column links of the telemetry."

  attr :read_at, :any, default: nil, doc: "When the detail was read; shown when given."

  slot :inner_block, doc: "Rendered among the panels, after the attributes (a shadow panel)."

  @doc "Render the device returned by `load/3`."
  def detail(%{detail: %{device: nil}} = assigns) do
    ~H"""
    <div id={@id}>
      <UI.toolbar>
        <.link :if={@back_path} navigate={@back_path}>All devices</.link>
      </UI.toolbar>
      <UI.empty id={"#{@id}-not-found"}>
        No device {@detail.device_id} is visible to this user.
      </UI.empty>
    </div>
    """
  end

  def detail(assigns) do
    assigns =
      assigns
      |> assign(:device, assigns.detail.device)
      |> assign(:attributes, @attributes)
      |> assign(:now, assigns.read_at || DateTime.utc_now())

    ~H"""
    <div id={@id} class="soot-device">
      <UI.toolbar>
        <.link :if={@back_path} navigate={@back_path}>All devices</.link>
        <h2 class="soot-title soot-mono">{@device.serial}</h2>
        <UI.status id={"#{@id}-state"} value={@device.state} />
        <div :if={@actions} id={"#{@id}-actions"} class="soot-field">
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
        <:actions>
          <span class="soot-muted soot-small">
            <span :if={@read_at}>read {Format.time(@read_at)} · </span>times in UTC
          </span>
        </:actions>
      </UI.toolbar>

      <div class="soot-grid">
        <UI.panel title="Device">
          <dl id={"#{@id}-attributes"} class="soot-kv">
            <%= for {field, label} <- @attributes, Map.has_key?(@device, field) do %>
              <dt>{label}</dt>
              <dd id={"#{@id}-attr-#{field}"}>
                <.attribute field={field} value={Map.get(@device, field)} now={@now} />
              </dd>
            <% end %>
          </dl>
        </UI.panel>

        {render_slot(@inner_block)}

        <UI.panel title="Certificates" wide flush={@detail.certificates not in [nil, []]}>
          <UI.empty :if={@detail.certificates == nil} id={"#{@id}-certificates-unavailable"}>
            Not available to this user.
          </UI.empty>
          <UI.empty :if={@detail.certificates == []} id={"#{@id}-certificates-empty"}>
            This device has no certificate on file.
          </UI.empty>
          <UI.data_table
            :if={@detail.certificates not in [nil, []]}
            id={"#{@id}-certificates"}
            rows={@detail.certificates}
            row_id={&"#{@id}-certificate-#{&1.role}"}
          >
            <:col :let={entry} label="Role">{entry.role}</:col>
            <:col :let={entry} label="Status">
              <UI.status value={entry.certificate.status} />
            </:col>
            <:col :let={entry} label="Expires">
              <UI.expiry
                value={entry.certificate.not_after}
                now={@now}
                active={entry.certificate.status == :active}
              />
            </:col>
            <:col :let={entry} label="Revoked">
              <span :if={entry.certificate.revoked_at}>
                {Format.time(entry.certificate.revoked_at)} ({entry.certificate.revocation_reason})
              </span>
            </:col>
            <:col :let={entry} label="Fingerprint">
              <UI.id value={entry.certificate.fingerprint} width={:wide} />
            </:col>
            <:col :let={entry} label="Subject">
              <span class="soot-clip" title={entry.certificate.subject_dn}>
                {entry.certificate.subject_dn}
              </span>
            </:col>
            <:col :let={entry} label="" class="soot-actions">
              <Actions.button
                :if={@actions and entry.certificate.status == :active}
                kind="certificate"
                action="revoke"
                id={entry.certificate.id}
                name={entry.certificate.subject_dn}
              />
            </:col>
          </UI.data_table>
        </UI.panel>

        <UI.panel title="Ingest sessions" flush={@detail.sessions not in [nil, []]}>
          <UI.empty :if={@detail.sessions == nil} id={"#{@id}-sessions-unavailable"}>
            Not available to this user.
          </UI.empty>
          <UI.empty :if={@detail.sessions == []} id={"#{@id}-sessions-empty"}>
            This device has not uploaded anything yet.
          </UI.empty>
          <UI.data_table
            :if={@detail.sessions not in [nil, []]}
            id={"#{@id}-sessions"}
            rows={@detail.sessions}
          >
            <:col :let={session} label="Stream">{session.stream_name}</:col>
            <:col :let={session} label="Last batch">
              <UI.time value={session.last_batch_at} now={@now} brief />
            </:col>
            <:col :let={session} label="Batches" class="soot-num">
              {Format.count(session.batch_count)}
            </:col>
            <:col :let={session} label="Bytes" class="soot-num">
              {Format.bytes(session.byte_count)}
            </:col>
            <:col :let={session} label="Seq. high" class="soot-num">
              {Format.value(Map.get(session, :sequence_high_water))}
            </:col>
          </UI.data_table>
        </UI.panel>
      </div>

      <TelemetryFeed.feed
        feed={@detail.telemetry}
        id={"#{@id}-telemetry"}
        path={@path}
        filter={false}
        actions={false}
      />
    </div>
    """
  end

  attr :field, :atom, required: true
  attr :value, :any, required: true
  attr :now, :any, required: true

  defp attribute(%{field: field} = assigns) when field in [:id, :tenant_id, :batch_id] do
    ~H"""
    <UI.id value={@value} width={:full} />
    """
  end

  defp attribute(%{field: :serial} = assigns), do: ~H(<span class="soot-mono">{@value}</span>)
  defp attribute(%{field: :state} = assigns), do: ~H"<UI.status value={@value} />"

  defp attribute(%{value: %DateTime{}} = assigns) do
    ~H"""
    <UI.time value={@value} now={@now} />
    """
  end

  defp attribute(assigns), do: ~H"{Format.value(@value)}"
end
