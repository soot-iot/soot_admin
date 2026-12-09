defmodule SootAdmin.Test.FakeClickHouse do
  @moduledoc """
  Stands in for the `Ch` client behind
  `SootTelemetry.ClickHouse.Reader` (`config :soot_telemetry,
  :ch_module`) and `SootAdmin.SegmentChart`. It holds rows per table
  and answers the reader's statements (count, latest rows, device
  ranking and time buckets) by applying the query parameters it is
  sent, so a test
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

  # The log of queries is a public ETS table: the feed reads its streams
  # in concurrent tasks, and each of them appends.
  @log __MODULE__.Log

  def reset! do
    if :ets.whereis(@log) == :undefined do
      owner = spawn(fn -> Process.sleep(:infinity) end)
      :ets.new(@log, [:named_table, :public, :ordered_set, {:heir, owner, nil}])
    end

    :ets.delete_all_objects(@log)
    :persistent_term.put(@key, %{tables: %{}, down?: false})
  end

  @doc "Add `rows` (maps keyed by column name) to `table`."
  def insert!(table, rows) do
    update(fn state -> update_in(state, [:tables, Access.key(table, [])], &(&1 ++ rows)) end)
  end

  def down!, do: update(&%{&1 | down?: true})
  def up!, do: update(&%{&1 | down?: false})

  @doc "Every `{statement, params}` received so far, oldest first."
  def queries, do: @log |> :ets.tab2list() |> Enum.map(&elem(&1, 1))

  def query(_pool, statement, params, _opts) do
    statement = IO.iodata_to_binary(statement)
    :ets.insert(@log, {System.unique_integer([:monotonic, :positive]), {statement, params}})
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

  # Reader.series/2: the devices with the most rows in the range
  defp answer("SELECT `device_id`, count() AS n" <> _ = statement, params, rows) do
    select(statement, params, rows)
    |> Enum.frequencies_by(& &1["device_id"])
    |> Enum.sort_by(fn {id, count} -> {-count, id} end)
    |> Enum.take(Map.fetch!(params, "limit"))
    |> Enum.map(fn {id, count} -> [id, count] end)
  end

  # Reader.series/2: avg, min, max and count per bucket (and device)
  defp answer("SELECT intDiv(" <> _ = statement, params, rows) do
    bucket = Map.fetch!(params, "bucket")
    by_device? = String.contains?(statement, "`device_id` AS d")

    columns =
      Regex.scan(~r/avg\(`([^`]+)`\)/, statement, capture: :all_but_first) |> List.flatten()

    select(statement, params, rows)
    |> Enum.group_by(fn row ->
      {div(DateTime.to_unix(row["ts"]), bucket) * bucket,
       if(by_device?, do: row["device_id"], else: "")}
    end)
    |> Enum.sort()
    |> Enum.map(fn {{at, device}, group} ->
      [at, device, length(group)] ++ Enum.flat_map(columns, &aggregate(group, &1))
    end)
  end

  defp aggregate(group, column) do
    case group |> Enum.map(& &1[column]) |> Enum.reject(&is_nil/1) do
      [] ->
        [nil, nil, nil, 0]

      values ->
        [Enum.sum(values) / length(values), Enum.min(values), Enum.max(values), length(values)]
    end
  end

  # SootAdmin.SegmentChart: the rows of a segment's table are stored
  # here already merged, one map per bucket (and dimension values).
  defp answer("SELECT * FROM (" <> _ = statement, params, rows) do
    [_, select_list] = Regex.run(~r/\(SELECT\n(.*?)\nFROM /s, statement)

    names =
      select_list
      |> String.split("\n", trim: true)
      |> Enum.map(fn line ->
        line |> String.trim() |> String.trim_trailing(",") |> String.split(" AS ") |> List.last()
      end)

    rows
    |> Enum.filter(fn row ->
      Enum.all?(params, fn {name, value} -> to_string(row[name]) == value end)
    end)
    |> Enum.sort_by(& &1["bucket"], DateTime)
    |> Enum.map(fn row -> Enum.map(names, &Map.get(row, &1)) end)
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
      end) and in_range?(statement, params, row) and in_devices?(statement, params, row)
    end)
  end

  defp in_range?(statement, params, row) do
    if String.contains?(statement, "`ts` >= toDateTime({from:UInt32}, 'UTC')") do
      unix = DateTime.to_unix(row["ts"])
      unix >= Map.fetch!(params, "from") and unix < Map.fetch!(params, "until")
    else
      true
    end
  end

  defp in_devices?(statement, params, row) do
    not String.contains?(statement, "`device_id` IN {devices:Array(String)}") or
      row["device_id"] in Map.fetch!(params, "devices")
  end

  defp table(statement) do
    case Regex.run(~r/ FROM `([^`]+)`/, statement) do
      [_, table] -> table
      nil -> statement |> then(&Regex.run(~r/FROM ([a-z0-9_.]+)\s/, &1)) |> List.last()
    end
  end

  defp state, do: :persistent_term.get(@key)
  defp update(fun), do: :persistent_term.put(@key, fun.(state()))
end
