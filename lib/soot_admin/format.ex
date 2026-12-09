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

  @doc "A timestamp as `2026-04-27 12:30:05` (UTC for a `DateTime`), `—` for `nil`."
  @spec time(term()) :: String.t()
  def time(nil), do: "—"

  def time(%DateTime{} = at) do
    at |> DateTime.shift_zone!("Etc/UTC") |> DateTime.to_naive() |> time()
  end

  def time(%NaiveDateTime{} = at) do
    at
    |> NaiveDateTime.truncate(:second)
    |> NaiveDateTime.to_iso8601()
    |> String.replace("T", " ")
  end

  def time(other), do: value(other)

  @doc "Like `time/1`, with milliseconds: `2026-04-27 12:30:05.250`."
  @spec time_ms(term()) :: String.t()
  def time_ms(%DateTime{} = at) do
    at |> DateTime.shift_zone!("Etc/UTC") |> DateTime.to_naive() |> time_ms()
  end

  def time_ms(%NaiveDateTime{} = at) do
    {microseconds, _precision} = at.microsecond

    %{at | microsecond: {microseconds, 3}}
    |> NaiveDateTime.to_iso8601()
    |> String.replace("T", " ")
  end

  def time_ms(other), do: value(other)

  @doc """
  How long before `now` a time was, in words: `5s ago`, `12m ago`,
  `3h ago`, `2d ago`; `in 4d` for a time after `now`.
  """
  @spec age(DateTime.t() | NaiveDateTime.t(), DateTime.t()) :: String.t()
  def age(%NaiveDateTime{} = at, now), do: age(DateTime.from_naive!(at, "Etc/UTC"), now)

  def age(%DateTime{} = at, %DateTime{} = now) do
    seconds = DateTime.diff(now, at, :second)
    if seconds >= 0, do: span(seconds) <> " ago", else: "in " <> span(-seconds)
  end

  @doc "A number of seconds as `45s`, `12m`, `3h` or `2d`."
  @spec span(non_neg_integer()) :: String.t()
  def span(seconds) when seconds < 60, do: "#{seconds}s"
  def span(seconds) when seconds < 3_600, do: "#{div(seconds, 60)}m"
  def span(seconds) when seconds < 172_800, do: "#{div(seconds, 3_600)}h"
  def span(seconds), do: "#{div(seconds, 86_400)}d"

  @doc "A byte count as `512 B`, `1.4 kB`, `3.2 MB`."
  @spec bytes(term()) :: String.t()
  def bytes(n) when is_integer(n) and n < 1_000, do: "#{n} B"
  def bytes(n) when is_integer(n) and n < 1_000_000, do: "#{Float.round(n / 1_000, 1)} kB"
  def bytes(n) when is_integer(n) and n < 1_000_000_000, do: "#{Float.round(n / 1_000_000, 1)} MB"
  def bytes(n) when is_integer(n), do: "#{Float.round(n / 1_000_000_000, 1)} GB"
  def bytes(other), do: value(other)

  @doc "An integer with thin thousands separators: `1 234 567`."
  @spec count(term()) :: String.t()
  def count(n) when is_integer(n) do
    n
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1\u202F")
    |> String.reverse()
  end

  def count(other), do: value(other)

  # Six significant digits: a Float32 column read back as a double
  # otherwise prints as 0.10000000149011612.
  defp float(value) when value == 0.0, do: "0.0"

  defp float(value) do
    magnitude = value |> abs() |> :math.log10() |> Float.floor() |> trunc()
    decimals = (5 - magnitude) |> max(0) |> min(15)
    value |> Float.round(decimals) |> Float.to_string()
  end
end
