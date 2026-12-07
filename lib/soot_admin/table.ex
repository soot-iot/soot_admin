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
end
