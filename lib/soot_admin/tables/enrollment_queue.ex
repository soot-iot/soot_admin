defmodule SootAdmin.EnrollmentQueue do
  @moduledoc """
  Devices waiting to be provisioned. Filters the device resource
  (`SootCore.device/0`: the host's configured module, else the library's
  ETS-backed `SootCore.Device`) to the states that need an operator's
  attention:

    * `:unprovisioned` — row exists, no cert. Need to mint a bootstrap
      token + bootstrap cert.
    * `:bootstrapped` — bootstrap cert issued, awaiting operational
      enrollment via `SootCore.Plug.Enroll`.
  """

  use Phoenix.Component
  require Ash.Query

  @doc """
  Underlying Ash resource. Resolves at runtime via `SootCore.device/0`
  so the queue follows `config :soot_core, device: MyApp.Device`.
  """
  @spec resource() :: module()
  def resource, do: SootCore.device()

  @doc """
  Column specifications: `{field, opts}` with `:label`, and optionally
  `:filter` (a Cinder filter type), `:sort` and `:format` (see
  `SootAdmin.DeviceTable.column_specs/0`). `table/1` renders exactly
  these columns, in this order.
  """
  @spec column_specs() :: [{atom(), keyword()}]
  def column_specs do
    [
      {:serial, label: "Serial", filter: :text, sort: true, format: :mono},
      {:state, label: "State", filter: :select, sort: true, format: :status},
      {:tenant_id,
       label: "Tenant", filter: [type: :text, operator: :equals], sort: true, format: :id},
      {:bootstrap_certificate_id, label: "Bootstrap cert", format: :id},
      {:inserted_at, label: "Created", sort: true, format: :age}
    ]
  end

  @doc """
  Base query — devices in :unprovisioned or :bootstrapped state.

  Opts:
    * `:tenant_id` — restrict to one tenant.
    * `:base_query` — start from an existing `Ash.Query` instead of
      a new one on `resource/0`.
  """
  @spec query(keyword()) :: Ash.Query.t()
  def query(opts \\ []) do
    base = Keyword.get(opts, :base_query, Ash.Query.new(resource()))
    queue_states = [:unprovisioned, :bootstrapped]

    base
    |> Ash.Query.filter(state in ^queue_states)
    |> apply_tenant(opts)
    |> Ash.Query.sort(inserted_at: :asc)
  end

  defp apply_tenant(query, opts) do
    case Keyword.get(opts, :tenant_id) do
      nil ->
        query

      id when is_binary(id) ->
        Ash.Query.filter(query, tenant_id == ^id)

      other ->
        raise ArgumentError,
              "EnrollmentQueue.query/1 :tenant_id must be a UUID string, got: #{inspect(other)}"
    end
  end

  attr :actor, :any, required: true
  attr :query, :any, default: nil
  attr :id, :string, default: "soot-enrollment-queue"

  attr :page_size, :any,
    default: 50,
    doc: "Rows per page: the default of a 25/50/100/200 choice, or a Cinder `page_size` option."

  attr :theme, :any, default: SootAdmin.Theme, doc: "A Cinder theme; see `SootAdmin.Theme`."

  attr :detail_path, :string,
    default: nil,
    doc: "Path prefix of the device page; the serial links to `<detail_path>/<device id>`."

  @doc "Phoenix component wrapping `Cinder.collection` with the enrollment queue columns."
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
      link={@detail_path && {:serial, @detail_path}}
    />
    """
  end
end
