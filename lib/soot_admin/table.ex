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
        {Map.get(record, field)}
      </:col>
    </Cinder.collection>
    """
  end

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
