defmodule SootAdmin.Overview do
  @moduledoc """
  Dashboard summary for the admin Overview tab: fleet counts plus the
  most recent ingest sessions.

  Every figure is read from the resources the host configured
  (`SootCore.device/0`, `AshPki.certificate/0`,
  `SootTelemetry.stream_row/0`, `SootTelemetry.ingest_session/0`,
  `SootSegments.segment_row/0`), looked up on every call; the libraries'
  ETS-backed defaults are only used by an application that configured
  none.

  An ingest session carries the `soot_core` device's id. The summary
  also loads those devices (as the same actor) so the dashboard can show
  each session's device serial; a device the actor cannot read, or that
  no longer exists, is shown by its id.

  `load/2` runs every read with the given actor, so the upstream
  resource policies decide what is counted. A read the actor is not
  allowed to make yields `nil` for that figure (rendered as "—") rather
  than a number.

  ## Operator use

      def mount(_params, _session, socket) do
        {:ok, assign(socket, :summary, SootAdmin.Overview.load(socket.assigns.current_user))}
      end

      <SootAdmin.Overview.dashboard summary={@summary} />
  """

  use Phoenix.Component

  alias SootAdmin.{
    CertificateTable,
    Devices,
    DeviceTable,
    EnrollmentQueue,
    SegmentTable,
    TelemetryStreamPanel
  }

  @expiring_days 30
  @recent_sessions 10

  @type summary :: %{
          devices: non_neg_integer() | nil,
          pending_enrollment: non_neg_integer() | nil,
          active_certificates: non_neg_integer() | nil,
          expiring_certificates: non_neg_integer() | nil,
          expiring_within_days: pos_integer(),
          streams: non_neg_integer() | nil,
          segments: non_neg_integer() | nil,
          recent_ingest_sessions: [Ash.Resource.Record.t()] | nil,
          device_serials: %{optional(Ash.UUID.t()) => String.t()}
        }

  @doc """
  Load the summary as `actor`. Opts:

    * `:expiring_within_days` — window for the "expiring certificates"
      count. Default #{@expiring_days}.
    * `:recent_sessions` — how many ingest sessions to list. Default
      #{@recent_sessions}.
  """
  @spec load(actor :: term(), keyword()) :: summary()
  def load(actor, opts \\ []) do
    days = Keyword.get(opts, :expiring_within_days, @expiring_days)
    limit = Keyword.get(opts, :recent_sessions, @recent_sessions)

    sessions = recent_ingest_sessions(actor, limit)

    %{
      devices: count(DeviceTable.query(), actor),
      pending_enrollment: count(EnrollmentQueue.query(), actor),
      active_certificates: count(CertificateTable.query(status: :active), actor),
      expiring_certificates: count(CertificateTable.query(expiring_within_days: days), actor),
      expiring_within_days: days,
      streams: count(TelemetryStreamPanel.query(), actor),
      segments: count(SegmentTable.query(), actor),
      recent_ingest_sessions: sessions,
      device_serials: device_serials(sessions, actor)
    }
  end

  defp count(query, actor) do
    case Ash.count(query, actor: actor) do
      {:ok, count} -> count
      {:error, _} -> nil
    end
  end

  defp recent_ingest_sessions(actor, limit) do
    SootTelemetry.ingest_session()
    |> Ash.Query.sort(last_batch_at: :desc_nils_last)
    |> Ash.Query.limit(limit)
    |> Ash.read(actor: actor)
    |> case do
      {:ok, sessions} -> sessions
      {:error, _} -> nil
    end
  end

  # Serial by device id, for the devices the sessions name.
  defp device_serials(nil, _actor), do: %{}

  defp device_serials(sessions, actor),
    do: Devices.serials(Enum.map(sessions, & &1.device_id), actor)

  attr :summary, :map, required: true, doc: "The map returned by `load/2`."
  attr :id, :string, default: "soot-overview"

  attr :device_path, :string,
    default: nil,
    doc: "Path prefix of the device page; a session's device links to `<device_path>/<id>`."

  @doc "Render the summary returned by `load/2`."
  def dashboard(assigns) do
    ~H"""
    <div id={@id}>
      <dl class="grid grid-cols-2 md:grid-cols-3 gap-4 mb-6">
        <.stat id={"#{@id}-devices"} label="Devices" value={@summary.devices} />
        <.stat
          id={"#{@id}-pending-enrollment"}
          label="Pending enrollment"
          value={@summary.pending_enrollment}
        />
        <.stat
          id={"#{@id}-active-certificates"}
          label="Active certificates"
          value={@summary.active_certificates}
        />
        <.stat
          id={"#{@id}-expiring-certificates"}
          label={"Certificates expiring within #{@summary.expiring_within_days} days"}
          value={@summary.expiring_certificates}
        />
        <.stat id={"#{@id}-streams"} label="Telemetry streams" value={@summary.streams} />
        <.stat id={"#{@id}-segments"} label="Segments" value={@summary.segments} />
      </dl>

      <h3 class="text-lg mb-2">Recent ingest sessions</h3>
      <p :if={@summary.recent_ingest_sessions == nil} id={"#{@id}-sessions-unavailable"}>
        Not available to this user.
      </p>
      <p :if={@summary.recent_ingest_sessions == []} id={"#{@id}-sessions-empty"}>
        No ingest sessions yet.
      </p>
      <table :if={@summary.recent_ingest_sessions not in [nil, []]} id={"#{@id}-sessions"}>
        <thead>
          <tr>
            <th class="text-left pr-4">Stream</th>
            <th class="text-left pr-4">Device</th>
            <th class="text-left pr-4">Last batch</th>
            <th class="text-left pr-4">Batches</th>
            <th class="text-left pr-4">Bytes</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={session <- @summary.recent_ingest_sessions}>
            <td class="pr-4">{session.stream_name}</td>
            <td class="pr-4" title={session.device_id}>
              <.link
                :if={@device_path && @summary.device_serials[session.device_id]}
                navigate={"#{@device_path}/#{session.device_id}"}
              >
                {@summary.device_serials[session.device_id]}
              </.link>
              <span :if={!(@device_path && @summary.device_serials[session.device_id])}>
                {Map.get(@summary.device_serials, session.device_id, session.device_id)}
              </span>
            </td>
            <td class="pr-4">{session.last_batch_at}</td>
            <td class="pr-4">{session.batch_count}</td>
            <td class="pr-4">{session.byte_count}</td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :any, required: true

  defp stat(assigns) do
    ~H"""
    <div id={@id} class="border rounded p-4">
      <dt class="text-sm text-gray-600">{@label}</dt>
      <dd class="text-2xl">{if @value == nil, do: "—", else: @value}</dd>
    </div>
    """
  end
end
