defmodule SootAdmin.CertificateTable do
  @moduledoc """
  Cinder table over the certificate resource. Sortable by `not_after`
  so expiring certs surface at the top.

  The resource is `AshPki.certificate/0`: the module the host registered
  under `config :ash_pki, certificate:` (`mix ash_pki.install` generates
  `MyApp.Certificate`), looked up on every call. Only an application that
  configured none gets the library's ETS-backed `AshPki.Certificate`.
  """

  use Phoenix.Component
  require Ash.Query

  @doc """
  Underlying Ash resource. Resolves at runtime via `AshPki.certificate/0`
  so the table follows `config :ash_pki, certificate: MyApp.Certificate`.
  """
  @spec resource() :: module()
  def resource, do: AshPki.certificate()

  @doc """
  Column specifications: `{field, opts}` with `:label`, and optionally
  `:filter` (a Cinder filter type), `:sort` and `:format` (see
  `SootAdmin.DeviceTable.column_specs/0`). `table/1` renders exactly
  these columns, in this order.
  """
  @spec column_specs() :: [{atom(), keyword()}]
  def column_specs do
    [
      {:subject_dn, label: "Subject", filter: :text, sort: true},
      {:status, label: "Status", filter: :select, sort: true, format: :status},
      {:serial, label: "Serial", filter: :text, format: :id_wide},
      {:fingerprint, label: "Fingerprint", filter: :text, format: :id_wide},
      {:issuer_id, label: "Issuer", format: :id},
      {:not_after, label: "Expires", sort: true, format: :expiry},
      {:revoked_at, label: "Revoked at", format: :time},
      {:revocation_reason, label: "Reason", filter: :select}
    ]
  end

  @doc """
  Base query. Opts:
    * `:status` — restrict to one status (`:active`, `:revoked`, `:expired`).
    * `:issuer_id` — restrict to one issuing CA.
    * `:expiring_within_days` — only certs whose `not_after` is within N days.
    * `:base_query` — start from an existing `Ash.Query` instead of
      a new one on `resource/0`.
  """
  @spec query(keyword()) :: Ash.Query.t()
  def query(opts \\ []) do
    base = Keyword.get(opts, :base_query, Ash.Query.new(resource()))

    base
    |> apply_status(opts)
    |> apply_issuer(opts)
    |> apply_expiring(opts)
    |> Ash.Query.sort(not_after: :asc)
  end

  defp apply_status(query, opts) do
    case Keyword.get(opts, :status) do
      nil ->
        query

      status when is_atom(status) ->
        Ash.Query.filter(query, status == ^status)

      status when is_binary(status) ->
        Ash.Query.filter(query, status == ^to_existing_atom!(status, :status))

      other ->
        raise ArgumentError,
              "CertificateTable.query/1 :status must be an atom or string, got: #{inspect(other)}"
    end
  end

  defp apply_issuer(query, opts) do
    case Keyword.get(opts, :issuer_id) do
      nil ->
        query

      id when is_binary(id) ->
        Ash.Query.filter(query, issuer_id == ^id)

      other ->
        raise ArgumentError,
              "CertificateTable.query/1 :issuer_id must be a UUID string, got: #{inspect(other)}"
    end
  end

  defp apply_expiring(query, opts) do
    case Keyword.get(opts, :expiring_within_days) do
      nil ->
        query

      days when is_integer(days) ->
        cutoff = DateTime.utc_now() |> DateTime.add(days * 86_400, :second)
        Ash.Query.filter(query, not_after <= ^cutoff and status == :active)

      other ->
        raise ArgumentError,
              "CertificateTable.query/1 :expiring_within_days must be an integer, got: #{inspect(other)}"
    end
  end

  defp to_existing_atom!(value, opt_name) do
    String.to_existing_atom(value)
  rescue
    ArgumentError ->
      reraise ArgumentError,
              "CertificateTable.query/1 #{inspect(opt_name)} got unknown value #{inspect(value)}",
              __STACKTRACE__
  end

  attr :actor, :any, required: true
  attr :query, :any, default: nil
  attr :id, :string, default: "soot-certificate-table"

  attr :page_size, :any,
    default: 50,
    doc: "Rows per page: the default of a 25/50/100/200 choice, or a Cinder `page_size` option."

  attr :theme, :any, default: SootAdmin.Theme, doc: "A Cinder theme; see `SootAdmin.Theme`."

  attr :actions, :boolean,
    default: false,
    doc: """
    Show a Revoke button (`SootAdmin.Actions`) on each active
    certificate. The LiveView has to handle its `soot_admin:` events.
    """

  @doc "Phoenix component wrapping `Cinder.collection` with the certificate columns."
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
      row_action={@actions && (&revoke_button/1)}
    />
    """
  end

  defp revoke_button(assigns) do
    ~H"""
    <SootAdmin.Actions.button
      :if={@record.status == :active}
      kind="certificate"
      action="revoke"
      id={@record.id}
      name={@record.subject_dn}
    />
    """
  end
end
