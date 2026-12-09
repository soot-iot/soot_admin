defmodule SootAdmin.TelemetryStreamPanel do
  @moduledoc """
  Cinder table over the registered telemetry streams, with a sibling
  helper for showing per-(device, stream) ingest stats.

  The streams are read from `SootTelemetry.stream_row/0` and the ingest
  sessions from `SootTelemetry.ingest_session/0`: the resources the host
  registered under `config :soot_telemetry` (`mix soot_telemetry.install`
  generates `MyApp.TelemetryStream` and `MyApp.IngestSession`), looked up
  on every call. Only an application that configured none gets the
  library's ETS-backed `SootTelemetry.StreamRow` /
  `SootTelemetry.IngestSession`.
  """

  use Phoenix.Component
  require Ash.Query

  @doc """
  Underlying Ash resource. Resolves at runtime via
  `SootTelemetry.stream_row/0` so the panel follows
  `config :soot_telemetry, stream_row: MyApp.TelemetryStream`.
  """
  @spec resource() :: module()
  def resource, do: SootTelemetry.stream_row()

  @doc """
  Column specifications: `{field, opts}` with `:label`, and optionally
  `:filter` (a Cinder filter type), `:sort` and `:format` (see
  `SootAdmin.DeviceTable.column_specs/0`). `table/1` renders exactly
  these columns, in this order.
  """
  @spec column_specs() :: [{atom(), keyword()}]
  def column_specs do
    [
      {:name, label: "Stream", filter: :text, sort: true},
      {:status, label: "Status", filter: :select, sort: true, format: :status},
      {:tenant_scope, label: "Scope", filter: :select},
      {:current_schema_id, label: "Schema id", format: :id},
      {:clickhouse_table, label: "ClickHouse table", format: :mono},
      {:partitioning, label: "Partition by"}
    ]
  end

  @doc """
  Plain Ash query over the stream resource. Opts:
    * `:base_query` — start from an existing `Ash.Query` instead of
      a new one on `resource/0`.
  """
  @spec query(keyword()) :: Ash.Query.t()
  def query(opts \\ []) do
    base = Keyword.get(opts, :base_query, Ash.Query.new(resource()))
    Ash.Query.sort(base, name: :asc)
  end

  @doc """
  Build a query for ingest sessions on a given stream. Useful in a
  detail panel below the streams table. Resolves IngestSession at
  runtime via `SootTelemetry.ingest_session/0`.
  """
  @spec ingest_sessions_query(stream_id :: Ash.UUID.t()) :: Ash.Query.t()
  def ingest_sessions_query(stream_id) do
    SootTelemetry.ingest_session()
    |> Ash.Query.filter(stream_id == ^stream_id)
    |> Ash.Query.sort(last_batch_at: :desc)
  end

  attr :actor, :any, required: true
  attr :query, :any, default: nil
  attr :id, :string, default: "soot-telemetry-streams"

  attr :page_size, :any,
    default: 50,
    doc: "Rows per page: the default of a 25/50/100/200 choice, or a Cinder `page_size` option."

  attr :theme, :any, default: SootAdmin.Theme, doc: "A Cinder theme; see `SootAdmin.Theme`."

  @doc "Phoenix component wrapping `Cinder.collection` with the telemetry stream columns."
  def table(assigns) do
    assigns =
      assigns
      |> assign(:query, assigns[:query] || query())
      |> assign(:columns, column_specs())

    ~H"""
    <SootAdmin.Table.collection
      id={@id}
      query={@query}
      actor={@actor}
      page_size={@page_size}
      theme={@theme}
      columns={@columns}
    />
    """
  end
end
