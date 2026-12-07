defmodule SootAdmin do
  @moduledoc """
  Admin UI building blocks for the Soot resources.

    * Table modules (`SootAdmin.DeviceTable`, `SootAdmin.EnrollmentQueue`,
      `SootAdmin.CertificateTable`, `SootAdmin.TelemetryStreamPanel`,
      `SootAdmin.SegmentTable`) each expose `resource/0`, `query/1`,
      `column_specs/0` and a `table/1` Phoenix component that renders
      those columns with `Cinder.collection`.
    * `SootAdmin.Overview` loads and renders dashboard counts.
    * `SootAdmin.SegmentChart` builds chart SQL and metadata.
    * `mix soot_admin.install` generates the `/admin` router scope,
      layout, sidebar and one LiveView per tab in the host app.

  Everything is read-only and runs as the actor passed in, so the
  upstream resource policies apply. Routing, auth and theme belong to
  the host app.
  """

  @doc """
  Validate that every column spec references an attribute that
  actually exists on the underlying Ash resource. Returns `:ok` or
  `{:error, [{field, reason}, …]}`.

  Every `table/1` component runs this against the resource it is about
  to render (the host's configured one) and raises `ArgumentError` when
  a column is missing. Call it yourself to check a custom column list
  against a resource.
  """
  @spec validate_columns(module(), [{atom() | String.t(), keyword()}]) ::
          :ok | {:error, [{atom() | String.t(), term()}]}
  def validate_columns(resource, specs) do
    fields =
      Ash.Resource.Info.attributes(resource)
      |> MapSet.new(& &1.name)

    bad =
      Enum.flat_map(specs, fn {field, _opts} ->
        atom = field_to_atom(field)
        if atom != nil and MapSet.member?(fields, atom), do: [], else: [{field, :unknown_field}]
      end)

    case bad do
      [] -> :ok
      _ -> {:error, bad}
    end
  end

  defp field_to_atom(field) when is_atom(field), do: field

  defp field_to_atom(field) when is_binary(field) do
    String.to_existing_atom(field)
  rescue
    ArgumentError -> nil
  end

  defp field_to_atom(_), do: nil
end
