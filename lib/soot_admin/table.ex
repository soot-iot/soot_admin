defmodule SootAdmin.Table do
  @moduledoc false
  # Shared rendering for every `table/1` component: one `Cinder.collection`
  # whose `<:col>` slots are generated from the module's `column_specs/0`,
  # so the specs cannot drift from what is rendered.

  use Phoenix.Component

  attr :id, :string, required: true
  attr :query, :any, required: true
  attr :actor, :any, required: true
  attr :page_size, :integer, required: true
  attr :columns, :list, required: true

  attr :link, :any,
    default: nil,
    doc: "`{field, path_prefix}`: that column's cell links to `<path_prefix>/<record id>`."

  attr :row_action, :any,
    default: nil,
    doc: "A function component given `record`; rendered in a last, unlabelled column."

  def collection(assigns) do
    verify_columns!(assigns.query, assigns.columns)

    ~H"""
    <Cinder.collection id={@id} query={@query} actor={@actor} page_size={@page_size}>
      <:col
        :let={record}
        :for={{field, opts} <- @columns}
        field={Atom.to_string(field)}
        label={Keyword.fetch!(opts, :label)}
        filter={Keyword.get(opts, :filter, false)}
        sort={Keyword.get(opts, :sort, false)}
      >
        <.link :if={linked?(@link, field)} navigate={"#{elem(@link, 1)}/#{record.id}"}>
          {Map.get(record, field)}
        </.link>
        <span :if={!linked?(@link, field)}>{Map.get(record, field)}</span>
      </:col>
      <:col :let={record} :if={@row_action} label="">
        {@row_action.(%{record: record, __changed__: nil})}
      </:col>
    </Cinder.collection>
    """
  end

  defp linked?({field, prefix}, field) when is_binary(prefix), do: true
  defp linked?(_link, _field), do: false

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
