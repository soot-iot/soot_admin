defmodule SootAdmin.TelemetryFeed do
  @moduledoc """
  The data coming in: for every registered telemetry stream, how many
  rows ClickHouse holds, when the newest one was written, and the latest
  rows themselves, newest first.

      def mount(_params, _session, socket) do
        {:ok, assign(socket, :feed, SootAdmin.TelemetryFeed.load(socket.assigns.current_user))}
      end

      # <SootAdmin.TelemetryFeed.feed feed={@feed} device_path="/admin/devices" />

  `load/2` reads the streams (`SootTelemetry.stream_row/0`) as the
  actor and then asks `SootTelemetry.ClickHouse.Reader.snapshot/2` for
  each one, again as the actor. The reader decides what the actor may
  read: with the default policies only a `role: :admin` user sees a
  stream, and only the rows of that user's own tenant. The columns are
  those of the stream's current schema.

  Each stream carries its own result, so one stream whose table is
  missing does not hide the others, and a ClickHouse that cannot be
  reached shows as an error on every stream instead of taking the page
  down. The streams are read concurrently, each read limited to a few
  seconds. Call `load/2` again on a timer to keep the page current.

  `feed/1` shows a device by serial where the actor can read the device
  (and links it when given `device_path`), and leaves out the
  `tenant_id` column: every row shown is of the actor's tenant.
  """

  use Phoenix.Component

  alias SootAdmin.{Actions, Devices, Format, TelemetryStreamPanel}
  alias SootTelemetry.ClickHouse.Reader

  @default_limit 50
  @read_timeout 3_000
  @max_concurrency 4

  @typedoc "One stream of a feed."
  @type stream :: %{
          id: String.t(),
          name: String.t(),
          status: atom(),
          table: String.t() | nil,
          result:
            {:ok, %{columns: [map()], rows: [map()], count: non_neg_integer(), newest: term()}}
            | {:error, String.t()}
        }

  @type t :: %{
          streams: [stream()] | nil,
          device_id: String.t() | nil,
          device_options: [{String.t(), String.t()}],
          device_serials: %{optional(String.t()) => String.t()},
          limit: pos_integer(),
          loaded_at: DateTime.t()
        }

  @doc """
  Load the feed as `actor`. Opts:

    * `:device_id` — only that device's rows. Anything that is not a
      UUID is ignored.
    * `:limit` — rows per stream. Default #{@default_limit}.
    * `:device_options` — `false` skips loading the choices of the
      device filter (for a page about one device).

  `streams` is `nil` when the actor may not read the streams at all.
  """
  @spec load(actor :: term(), keyword()) :: t()
  def load(actor, opts \\ []) do
    limit = Keyword.get(opts, :limit, @default_limit)
    device_id = opts |> Keyword.get(:device_id) |> uuid_or_nil()
    streams = streams(actor, device_id, limit)

    %{
      streams: streams,
      device_id: device_id,
      device_options:
        if(Keyword.get(opts, :device_options, true), do: Devices.options(actor), else: []),
      device_serials: Devices.serials(device_ids(streams, device_id), actor),
      limit: limit,
      loaded_at: DateTime.utc_now()
    }
  end

  defp uuid_or_nil(value), do: if(Devices.uuid?(value), do: value)

  defp streams(nil, _device_id, _limit), do: nil

  defp streams(actor, device_id, limit) do
    case Ash.read(TelemetryStreamPanel.query(), actor: actor) do
      {:ok, rows} -> snapshots(rows, actor, device_id, limit)
      {:error, _} -> nil
    end
  end

  # The streams are read side by side, each within `@read_timeout`, so
  # a ClickHouse that has stopped answering holds the page up for about
  # that long, not for that long per stream.
  defp snapshots(rows, actor, device_id, limit) do
    rows
    |> Task.async_stream(&stream(&1, actor, device_id, limit),
      max_concurrency: @max_concurrency,
      timeout: 2 * @read_timeout + 1_000,
      on_timeout: :kill_task,
      ordered: true
    )
    |> Enum.zip(rows)
    |> Enum.map(fn
      {{:ok, stream}, _row} ->
        stream

      {{:exit, _reason}, row} ->
        stream(row, {:error, explain({:clickhouse, "no answer in time"})})
    end)
  end

  defp stream(row, actor, device_id, limit) do
    result =
      case Reader.snapshot(row.name,
             actor: actor,
             device_id: device_id,
             limit: limit,
             timeout: @read_timeout
           ) do
        {:ok, snapshot} -> {:ok, snapshot}
        {:error, reason} -> {:error, explain(reason)}
      end

    stream(row, result)
  end

  defp stream(row, result) do
    %{
      id: row.id,
      name: to_string(row.name),
      status: Map.get(row, :status),
      table: Map.get(row, :clickhouse_table),
      result: result
    }
  end

  defp explain({:clickhouse, message}), do: "ClickHouse: " <> message
  defp explain(:forbidden), do: "Your user may not read this stream's rows."
  defp explain(:no_device_column), do: "This stream has no device_id column to filter by."
  defp explain(:unknown_stream), do: "The stream is no longer registered."
  defp explain(:invalid_descriptor), do: "The stream's schema descriptor could not be read."
  defp explain(other), do: inspect(other)

  defp device_ids(nil, device_id), do: [device_id]

  defp device_ids(streams, device_id) do
    in_rows =
      for %{result: {:ok, %{rows: rows}}} <- streams, row <- rows, do: Map.get(row, "device_id")

    [device_id | in_rows]
  end

  # ─── component ─────────────────────────────────────────────────────────

  attr :feed, :map, required: true, doc: "The map returned by `load/2`."
  attr :id, :string, default: "soot-telemetry"

  attr :device_path, :string,
    default: nil,
    doc: "Path prefix of the device page; a device is linked to `<device_path>/<id>`."

  attr :filter, :boolean,
    default: true,
    doc: "Show the device filter. Its form sends a `filter` change event with `device`."

  attr :actions, :boolean,
    default: true,
    doc: "Show Pause / Resume (`SootAdmin.Actions`) on each stream."

  @doc "Render the feed returned by `load/2`."
  def feed(assigns) do
    ~H"""
    <div id={@id}>
      <form :if={@filter} id={"#{@id}-filter"} phx-change="filter" class="mb-4">
        <label>
          Device
          <select name="device" id={"#{@id}-filter-device"}>
            <option value="">All devices</option>
            <option
              :for={{serial, id} <- @feed.device_options}
              value={id}
              selected={id == @feed.device_id}
            >
              {serial}
            </option>
          </select>
        </label>
      </form>

      <p :if={@feed.streams == nil} id={"#{@id}-unavailable"}>
        Telemetry streams are not available to this user.
      </p>
      <p :if={@feed.streams == []} id={"#{@id}-empty"}>
        No telemetry streams are registered.
      </p>

      <section
        :for={stream <- @feed.streams || []}
        id={"#{@id}-stream-#{stream.name}"}
        class="mb-8"
      >
        <h3 class="text-lg font-bold">
          {stream.name}
          <span id={"#{@id}-stream-#{stream.name}-status"} class="text-sm font-normal">
            {stream.status}
          </span>
        </h3>
        <p class="text-sm mb-2">
          <.figures id={"#{@id}-stream-#{stream.name}"} result={stream.result} />
          <span :if={stream.table} class="text-gray-600">table {stream.table}</span>
          <Actions.button
            :if={@actions and stream.status == :active}
            kind="stream"
            action="pause"
            id={stream.id}
          />
          <Actions.button
            :if={@actions and stream.status == :paused}
            kind="stream"
            action="resume"
            id={stream.id}
          />
        </p>
        <.rows
          id={"#{@id}-stream-#{stream.name}"}
          result={stream.result}
          serials={@feed.device_serials}
          device_path={@device_path}
        />
      </section>

      <p id={"#{@id}-loaded-at"} class="text-sm text-gray-600">
        Read at {Format.value(@feed.loaded_at)}, up to {@feed.limit} rows per stream.
      </p>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :result, :any, required: true

  defp figures(%{result: {:ok, snapshot}} = assigns) do
    assigns = assign(assigns, :snapshot, snapshot)

    ~H"""
    <span id={"#{@id}-count"} class="mr-4">
      {@snapshot.count} {if @snapshot.count == 1, do: "row", else: "rows"}
    </span>
    <span id={"#{@id}-newest"} class="mr-4">newest {Format.value(@snapshot.newest)}</span>
    """
  end

  defp figures(assigns), do: ~H""

  attr :id, :string, required: true
  attr :result, :any, required: true
  attr :serials, :map, required: true
  attr :device_path, :string, default: nil

  defp rows(%{result: {:error, message}} = assigns) do
    assigns = assign(assigns, :message, message)

    ~H"""
    <p id={"#{@id}-error"} role="alert" class="border border-red-700 text-red-900 rounded p-2">
      {@message}
    </p>
    """
  end

  defp rows(%{result: {:ok, %{rows: []}}} = assigns) do
    ~H"""
    <p id={"#{@id}-no-rows"}>No rows yet.</p>
    """
  end

  defp rows(%{result: {:ok, snapshot}} = assigns) do
    assigns =
      assigns
      |> assign(:columns, Enum.reject(snapshot.columns, &(&1.name == "tenant_id")))
      |> assign(:rows, snapshot.rows)

    ~H"""
    <table id={"#{@id}-rows"} class="text-sm">
      <thead>
        <tr>
          <th :for={column <- @columns} class="text-left pr-4">{column.name}</th>
        </tr>
      </thead>
      <tbody>
        <tr :for={row <- @rows}>
          <td :for={column <- @columns} class="pr-4">
            <.cell
              column={column.name}
              value={Map.get(row, column.name)}
              serials={@serials}
              device_path={@device_path}
            />
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  attr :column, :string, required: true
  attr :value, :any, required: true
  attr :serials, :map, required: true
  attr :device_path, :string, default: nil

  defp cell(%{column: "device_id", value: id} = assigns) when is_binary(id) do
    assigns = assign(assigns, :serial, Map.get(assigns.serials, id))

    ~H"""
    <.link :if={@serial && @device_path} navigate={"#{@device_path}/#{@value}"} title={@value}>
      {@serial}
    </.link>
    <span :if={!(@serial && @device_path)} title={@value}>{@serial || Format.value(@value)}</span>
    """
  end

  defp cell(assigns) do
    ~H"""
    {Format.value(@value)}
    """
  end
end
