defmodule SootAdmin.Test.FakeClickHouse do
  @moduledoc """
  Stands in for the `Ch` client behind
  `SootTelemetry.ClickHouse.Reader` (`config :soot_telemetry,
  :ch_module`). It holds rows per table and answers the reader's two
  statements by applying the query parameters it is sent, so a test
  sees exactly the rows the statement's `tenant_id` / `device_id`
  parameters select, and nothing when a parameter is missing from a
  statement that should carry it.

  `down!/0` makes every query fail the way an unreachable server does.
  """

  @key {__MODULE__, :state}

  def install! do
    previous = Application.get_env(:soot_telemetry, :ch_module)
    Application.put_env(:soot_telemetry, :ch_module, __MODULE__)
    reset!()
    previous
  end

  def uninstall!(nil), do: Application.delete_env(:soot_telemetry, :ch_module)
  def uninstall!(previous), do: Application.put_env(:soot_telemetry, :ch_module, previous)

  def reset!, do: :persistent_term.put(@key, %{tables: %{}, down?: false, queries: []})

  @doc "Add `rows` (maps keyed by column name) to `table`."
  def insert!(table, rows) do
    update(fn state -> update_in(state, [:tables, Access.key(table, [])], &(&1 ++ rows)) end)
  end

  def down!, do: update(&%{&1 | down?: true})
  def up!, do: update(&%{&1 | down?: false})

  @doc "Every `{statement, params}` received so far, oldest first."
  def queries, do: Enum.reverse(state().queries)

  def query(_pool, statement, params, _opts) do
    statement = IO.iodata_to_binary(statement)
    update(&%{&1 | queries: [{statement, params} | &1.queries]})
    state = state()

    cond do
      state.down? ->
        {:error, %Mint.TransportError{reason: :econnrefused}}

      not Map.has_key?(state.tables, table(statement)) ->
        {:error,
         %RuntimeError{message: "Code: 60. DB::Exception: Unknown table #{table(statement)}"}}

      true ->
        {:ok, %{rows: answer(statement, params, Map.fetch!(state.tables, table(statement)))}}
    end
  end

  defp answer("SELECT count()" <> _ = statement, params, rows) do
    rows = select(statement, params, rows)
    newest = rows |> Enum.map(& &1["ts"]) |> Enum.max(DateTime, fn -> nil end)
    [[length(rows), newest]]
  end

  defp answer("SELECT " <> rest = statement, params, rows) do
    [columns, _] = String.split(rest, " FROM ", parts: 2)
    columns = Regex.scan(~r/`([^`]+)`/, columns, capture: :all_but_first) |> List.flatten()

    select(statement, params, rows)
    |> Enum.sort_by(& &1["ts"], {:desc, DateTime})
    |> Enum.take(Map.fetch!(params, "limit"))
    |> Enum.map(fn row -> Enum.map(columns, &Map.get(row, &1)) end)
  end

  # Only what the statement's WHERE names is applied, from the params.
  defp select(statement, params, rows) do
    Enum.filter(rows, fn row ->
      Enum.all?(~w(tenant_id device_id), fn column ->
        not String.contains?(statement, "`#{column}` = {#{column}:String}") or
          row[column] == Map.fetch!(params, column)
      end)
    end)
  end

  defp table(statement) do
    [_, table] = Regex.run(~r/ FROM `([^`]+)`/, statement)
    table
  end

  defp state, do: :persistent_term.get(@key)
  defp update(fun), do: :persistent_term.put(@key, fun.(state()))
end
