defmodule SootAdmin.DeviceTable do
  @moduledoc """
  Cinder table over the device resource: `SootCore.device/0`, which is
  the module the host registered under `config :soot_core, device:`
  (`mix soot_core.install` generates `MyApp.Device`), looked up on every
  call. Only an application that configured none gets the library's
  ETS-backed `SootCore.Device`.

  Defaults to all devices visible to the actor, sortable by
  `last_seen_at` and filterable by `state` / `tenant_id` / `model`.

  ## Operator use

      <SootAdmin.DeviceTable.table actor={@current_user} />

  Or, with a base filter (e.g. only this tenant's devices):

      query = SootAdmin.DeviceTable.query(tenant_id: @tenant.id)
      <SootAdmin.DeviceTable.table query={query} actor={@current_user} />
  """

  use Phoenix.Component
  require Ash.Query

  @doc """
  Underlying Ash resource.

  Resolves at runtime via `SootCore.device/0` so the table follows the
  operator's `config :soot_core, device: MyApp.Device` override
  instead of pinning to the ETS-backed library default.
  """
  @spec resource() :: module()
  def resource, do: SootCore.device()

  @doc """
  Column specifications: `{field, opts}` with `:label`, and optionally
  `:filter` (a Cinder filter type), `:sort` and `:format` (how the
  cell is shown: `:id`, `:id_wide`, `:mono`, `:status`, `:time`, `:age`,
  `:expiry` or `:number`). `table/1` renders exactly these columns, in this order.
  """
  @spec column_specs() :: [{atom(), keyword()}]
  def column_specs do
    [
      {:serial, label: "Serial", filter: :text, sort: true, format: :mono},
      {:state, label: "State", filter: :select, sort: true, format: :status},
      {:tenant_id,
       label: "Tenant", filter: [type: :text, operator: :equals], sort: true, format: :id},
      {:model, label: "Model", filter: :text, sort: true},
      {:batch_id, label: "Batch", filter: [type: :text, operator: :equals], format: :id},
      {:last_seen_at, label: "Last seen", sort: true, format: :age},
      {:operational_certificate_id, label: "Operational cert", format: :id}
    ]
  end

  @doc """
  Build the base query. Optional opts:
    * `:tenant_id` — restrict to one tenant.
    * `:state` — restrict to one state.
    * `:base_query` — start from an existing `Ash.Query` instead of
      a new one on `resource/0`.
  """
  @spec query(keyword()) :: Ash.Query.t()
  def query(opts \\ []) do
    base = Keyword.get(opts, :base_query, Ash.Query.new(resource()))

    base
    |> apply_tenant(opts)
    |> apply_state(opts)
    |> Ash.Query.sort(last_seen_at: :desc_nils_last)
  end

  defp apply_tenant(query, opts) do
    case Keyword.get(opts, :tenant_id) do
      nil ->
        query

      id when is_binary(id) ->
        Ash.Query.filter(query, tenant_id == ^id)

      other ->
        raise ArgumentError,
              "DeviceTable.query/1 :tenant_id must be a UUID string, got: #{inspect(other)}"
    end
  end

  defp apply_state(query, opts) do
    case Keyword.get(opts, :state) do
      nil ->
        query

      state when is_atom(state) ->
        Ash.Query.filter(query, state == ^state)

      state when is_binary(state) ->
        Ash.Query.filter(query, state == ^to_existing_atom!(state, :state))

      other ->
        raise ArgumentError,
              "DeviceTable.query/1 :state must be an atom or string, got: #{inspect(other)}"
    end
  end

  defp to_existing_atom!(value, opt_name) do
    String.to_existing_atom(value)
  rescue
    ArgumentError ->
      reraise ArgumentError,
              "DeviceTable.query/1 #{inspect(opt_name)} got unknown value #{inspect(value)}",
              __STACKTRACE__
  end

  attr :actor, :any, required: true
  attr :query, :any, default: nil
  attr :id, :string, default: "soot-device-table"

  attr :page_size, :any,
    default: 50,
    doc: "Rows per page: the default of a 25/50/100/200 choice, or a Cinder `page_size` option."

  attr :theme, :any, default: SootAdmin.Theme, doc: "A Cinder theme; see `SootAdmin.Theme`."

  attr :detail_path, :string,
    default: nil,
    doc: "Path prefix of the device page; the serial links to `<detail_path>/<device id>`."

  @doc "Phoenix component wrapping `Cinder.collection` with the device columns."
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
