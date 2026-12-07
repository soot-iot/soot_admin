defmodule SootAdmin.SegmentTable do
  @moduledoc """
  Cinder table over the registered segments.

  The resource is `SootSegments.segment_row/0`: the module the host
  registered under `config :soot_segments, segment_row:`
  (`mix soot_segments.install` generates `MyApp.SegmentRow`), looked up
  on every call. Only an application that configured none gets the
  library's ETS-backed `SootSegments.SegmentRow`.

  The companion `SootAdmin.SegmentChart` (separate module) renders a
  time-series chart from the corresponding ClickHouse MV via
  `SootSegments.Query.sql/2`. Charting requires an operator-supplied
  ClickHouse runner; this library produces the SQL but does not run
  it.
  """

  use Phoenix.Component

  @doc """
  Underlying Ash resource. Resolves at runtime via
  `SootSegments.segment_row/0` so the table follows
  `config :soot_segments, segment_row: MyApp.SegmentRow`.
  """
  @spec resource() :: module()
  def resource, do: SootSegments.segment_row()

  @doc """
  Column specifications: `{field, opts}` with `:label`, and optionally
  `:filter` (a Cinder filter type) and `:sort`. `table/1` renders
  exactly these columns, in this order.
  """
  @spec column_specs() :: [{atom(), keyword()}]
  def column_specs do
    [
      {:name, label: "Segment", filter: :text, sort: true},
      {:source_stream, label: "Source", filter: :text, sort: true},
      {:granularity, label: "Granularity", filter: :select, sort: true},
      {:status, label: "Status", filter: :select, sort: true},
      {:current_version_id, label: "Version id"},
      {:target, label: "MV target"}
    ]
  end

  @doc """
  Base query sorted by name. Opts:
    * `:base_query` — start from an existing `Ash.Query` instead of
      a new one on `resource/0`.
  """
  @spec query(keyword()) :: Ash.Query.t()
  def query(opts \\ []) do
    base = Keyword.get(opts, :base_query, Ash.Query.new(resource()))
    Ash.Query.sort(base, name: :asc)
  end

  attr :actor, :any, required: true
  attr :query, :any, default: nil
  attr :id, :string, default: "soot-segments"
  attr :page_size, :integer, default: 25

  @doc "Phoenix component wrapping `Cinder.collection` with the segment columns."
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
      columns={@columns}
    />
    """
  end
end
