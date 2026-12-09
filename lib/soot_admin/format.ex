defmodule SootAdmin.Format do
  @moduledoc false
  # How the admin pages print values that come out of ClickHouse and
  # Postgres: always a string, never a raise on an odd value.

  @doc "A cell value as text. `nil` is an em dash."
  @spec value(term()) :: String.t()
  def value(nil), do: "—"
  def value(%DateTime{} = at), do: at |> DateTime.truncate(:millisecond) |> DateTime.to_iso8601()

  def value(%NaiveDateTime{} = at),
    do: at |> NaiveDateTime.truncate(:millisecond) |> NaiveDateTime.to_iso8601()

  def value(%Date{} = date), do: Date.to_iso8601(date)
  def value(value) when is_float(value), do: float(value)
  def value(value) when is_integer(value), do: Integer.to_string(value)
  def value(value) when is_boolean(value) or is_atom(value), do: to_string(value)

  def value(value) when is_binary(value) do
    if String.valid?(value), do: value, else: "0x" <> Base.encode16(value, case: :lower)
  end

  def value(value) when is_map(value) and not is_struct(value) do
    case Jason.encode(value) do
      {:ok, json} -> json
      {:error, _} -> inspect(value)
    end
  end

  def value(value) do
    if String.Chars.impl_for(value), do: to_string(value), else: inspect(value)
  end

  # Six significant digits: a Float32 column read back as a double
  # otherwise prints as 0.10000000149011612.
  defp float(value) when value == 0.0, do: "0.0"

  defp float(value) do
    magnitude = value |> abs() |> :math.log10() |> Float.floor() |> trunc()
    decimals = (5 - magnitude) |> max(0) |> min(15)
    value |> Float.round(decimals) |> Float.to_string()
  end
end
