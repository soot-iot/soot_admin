defmodule SootAdmin.IngestSessionsQueryTest do
  use ExUnit.Case, async: false

  alias SootAdmin.TelemetryStreamPanel
  alias SootAdmin.Test.Seeds

  setup do
    Seeds.reset!()
    :ok
  end

  test "reads one stream's sessions, newest first, within the actor's tenant" do
    tenant = Ash.UUID.generate()
    stream_id = Ash.UUID.generate()
    older = DateTime.add(DateTime.utc_now(), -3600, :second)

    Seeds.ingest_session!(tenant, :vibration, stream_id: stream_id, last_batch_at: older)
    newest = Seeds.ingest_session!(tenant, :vibration, stream_id: stream_id)
    Seeds.ingest_session!(tenant, :other)
    Seeds.ingest_session!(Ash.UUID.generate(), :vibration, stream_id: stream_id)

    query = TelemetryStreamPanel.ingest_sessions_query(stream_id)

    assert [first, _second] = Ash.read!(query, actor: %{role: :admin, tenant_id: tenant})
    assert first.id == newest.id

    assert {:error, %Ash.Error.Forbidden{}} =
             Ash.read(query, actor: %{role: :viewer, tenant_id: tenant})

    assert {:error, %Ash.Error.Forbidden{}} = Ash.read(query)
  end
end
