defmodule SootAdmin.Devices do
  @moduledoc """
  Small device lookups the admin pages share: serials for a set of
  device ids (telemetry rows and ingest sessions only carry the id) and
  the choices of a "filter by device" control.

  Both read `SootCore.device/0` as the given actor, so only devices the
  actor may read are named; any other id stays an id.
  """

  require Ash.Query

  @default_options 200

  @doc """
  Serial by id, for the devices in `ids` that `actor` can read. An
  unreadable or unknown id is left out; a failed read gives `%{}`.
  """
  @spec serials([String.t() | nil], term()) :: %{optional(String.t()) => String.t()}
  def serials(ids, actor) do
    ids = ids |> Enum.reject(&is_nil/1) |> Enum.uniq() |> Enum.filter(&uuid?/1)

    if ids == [] or is_nil(actor) do
      %{}
    else
      SootCore.device()
      |> Ash.Query.filter(id in ^ids)
      |> Ash.Query.select([:id, :serial])
      |> Ash.read(actor: actor)
      |> case do
        {:ok, devices} -> Map.new(devices, &{&1.id, &1.serial})
        {:error, _} -> %{}
      end
    end
  end

  @doc """
  `[{serial, id}]` for up to `limit` devices the actor can read, by
  serial. `[]` when the read is refused.
  """
  @spec options(term(), pos_integer()) :: [{String.t(), String.t()}]
  def options(actor, limit \\ @default_options)
  def options(nil, _limit), do: []

  def options(actor, limit) do
    SootCore.device()
    |> Ash.Query.select([:id, :serial])
    |> Ash.Query.sort(serial: :asc)
    |> Ash.Query.limit(limit)
    |> Ash.read(actor: actor)
    |> case do
      {:ok, devices} -> Enum.map(devices, &{&1.serial, &1.id})
      {:error, _} -> []
    end
  end

  @doc "Whether `value` is a UUID string."
  @spec uuid?(term()) :: boolean()
  def uuid?(value) when is_binary(value),
    do: match?({:ok, _}, Ash.Type.cast_input(Ash.Type.UUID, value))

  def uuid?(_value), do: false
end
