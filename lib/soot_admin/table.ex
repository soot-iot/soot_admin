defmodule SootAdmin.Table do
  @moduledoc false
  # Shared rendering for every `table/1` component: one `Cinder.collection`
  # whose `<:col>` slots are generated from the module's `column_specs/0`,
  # so the specs cannot drift from what is rendered.

  use Phoenix.Component

  alias SootAdmin.{Format, UI}

  @page_sizes [25, 50, 100, 200]

  attr :id, :string, required: true
  attr :query, :any, required: true
  attr :actor, :any, required: true
  attr :page_size, :any, required: true
  attr :columns, :list, required: true
  attr :theme, :any, default: SootAdmin.Theme

  attr :link, :any,
    default: nil,
    doc: """
    `{field, path_prefix}`: that column's cell links to
    `<path_prefix>/<record id>`; `{field, path_prefix, key}` to
    `<path_prefix>/<the record's key field>`.
    """

  attr :row_action, :any,
    default: nil,
    doc: "A function component given `record`; rendered in a last, unlabelled column."

  def collection(assigns) do
    verify_columns!(assigns.query, assigns.columns)

    assigns =
      assigns
      |> assign(:page_size, page_size(assigns.page_size))
      |> assign(:now, DateTime.utc_now())

    ~H"""
    <Cinder.collection
      id={@id}
      query={@query}
      actor={@actor}
      page_size={@page_size}
      theme={@theme}
      sort_mode="exclusive"
    >
      <:col
        :let={record}
        :for={{field, opts} <- @columns}
        field={Atom.to_string(field)}
        label={Keyword.fetch!(opts, :label)}
        filter={Keyword.get(opts, :filter, false)}
        sort={Keyword.get(opts, :sort, false)}
        class={if Keyword.get(opts, :format) == :number, do: "soot-num"}
      >
        <.link :if={linked?(@link, field)} navigate={"#{elem(@link, 1)}/#{link_key(@link, record)}"}>
          <.cell
            value={Map.get(record, field)}
            format={Keyword.get(opts, :format)}
            now={@now}
            record={record}
          />
        </.link>
        <.cell
          :if={!linked?(@link, field)}
          value={Map.get(record, field)}
          format={Keyword.get(opts, :format)}
          now={@now}
          record={record}
        />
      </:col>
      <:col :let={record} :if={@row_action} label="" class="soot-actions">
        {@row_action.(%{record: record, __changed__: nil})}
      </:col>
    </Cinder.collection>
    """
  end

  # An integer is the default of a page-size choice; anything else is
  # passed to Cinder as given.
  defp page_size(size) when is_integer(size) do
    [default: size, options: Enum.sort(Enum.uniq([size | @page_sizes]))]
  end

  defp page_size(other), do: other

  attr :value, :any, required: true
  attr :format, :atom, default: nil
  attr :now, :any, default: nil
  attr :record, :any, default: nil

  # How a column spec's `:format` renders a value: `:id` and `:id_wide`
  # (monospace, cut short), `:mono`, `:status` (badge), `:time` (UTC),
  # `:age` (UTC and how long ago), `:expiry` (that, flagged when an
  # active certificate is about to expire), `:number`; anything else as
  # text.
  defp cell(%{format: :id} = assigns), do: ~H"<UI.id value={@value} />"
  defp cell(%{format: :id_wide} = assigns), do: ~H"<UI.id value={@value} width={:wide} />"
  defp cell(%{format: :status} = assigns), do: ~H"<UI.status value={@value} />"
  defp cell(%{format: :time} = assigns), do: ~H"<UI.time value={@value} />"
  defp cell(%{format: :age} = assigns), do: ~H"<UI.time value={@value} now={@now} />"

  defp cell(%{format: :expiry} = assigns) do
    ~H"""
    <UI.expiry value={@value} now={@now} active={Map.get(@record, :status) == :active} />
    """
  end

  defp cell(%{format: :mono} = assigns) do
    ~H"""
    <span class="soot-mono">{Format.value(@value)}</span>
    """
  end

  defp cell(%{value: nil} = assigns), do: ~H(<span class="soot-muted">—</span>)

  defp cell(assigns) do
    ~H"""
    <span class="soot-clip" title={Format.value(@value)}>{Format.value(@value)}</span>
    """
  end

  defp linked?({field, prefix}, field) when is_binary(prefix), do: true
  defp linked?({field, prefix, _key}, field) when is_binary(prefix), do: true
  defp linked?(_link, _field), do: false

  defp link_key({_field, _prefix, key}, record), do: Map.get(record, key)
  defp link_key(_link, record), do: record.id

  # The resources are the host's (`config :soot_core, device: MyApp.Device`
  # and friends). One that lacks a column would render an empty cell and
  # fail later inside Cinder when the column is sorted or filtered; refuse
  # it here, by name.
  defp verify_columns!(query, columns) do
    resource = resource_of(query)

    case SootAdmin.validate_columns(resource, columns) do
      :ok ->
        :ok

      {:error, unknown} ->
        raise ArgumentError,
              "#{inspect(resource)} has no attribute " <>
                Enum.map_join(unknown, ", ", fn {field, _} -> inspect(field) end) <>
                ", which this soot_admin table shows. The resource configured for the " <>
                "table must carry the attributes of the Soot resource it replaces"
    end
  end

  defp resource_of(%Ash.Query{resource: resource}), do: resource
  defp resource_of(resource) when is_atom(resource), do: resource
end
