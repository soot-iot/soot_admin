defmodule SootAdmin.Test.Seeds do
  @moduledoc """
  Rows in the ETS-backed upstream resources for the LiveView tests.
  Written with `Ash.Seed` (test setup, no actor); every read under
  test goes through the resource policies with a real actor.
  """

  alias SootAdmin.Test.User

  @resources [
    SootCore.Device,
    SootCore.DeviceShadow,
    AshPki.Certificate,
    SootTelemetry.StreamRow,
    SootTelemetry.Schema,
    SootTelemetry.IngestSession,
    SootSegments.SegmentRow,
    User
  ]

  def reset! do
    Enum.each(@resources, &Ash.DataLayer.Ets.stop/1)
  end

  def user!(attrs) do
    Ash.Seed.seed!(
      User,
      Map.merge(
        %{email: "user-#{System.unique_integer([:positive])}@example.com", hashed_password: "x"},
        Map.new(attrs)
      )
    )
  end

  def device!(tenant_id, serial, attrs \\ %{}) do
    Ash.Seed.seed!(
      SootCore.Device,
      Map.merge(%{tenant_id: tenant_id, serial: serial, model: "sensor-1"}, Map.new(attrs))
    )
  end

  def shadow!(device, attrs \\ %{}) do
    Ash.Seed.seed!(SootCore.DeviceShadow, Map.merge(%{device_id: device.id}, Map.new(attrs)))
  end

  def certificate!(subject_dn, attrs \\ %{}) do
    Ash.Seed.seed!(
      AshPki.Certificate,
      Map.merge(
        %{
          subject_dn: subject_dn,
          serial: Integer.to_string(System.unique_integer([:positive])),
          fingerprint: "fp-" <> subject_dn,
          not_before: DateTime.utc_now(),
          not_after: DateTime.add(DateTime.utc_now(), 365 * 86_400, :second),
          status: :active
        },
        Map.new(attrs)
      )
    )
  end

  def stream!(name, attrs \\ %{}) do
    Ash.Seed.seed!(
      SootTelemetry.StreamRow,
      Map.merge(
        %{name: name, current_schema_id: Ash.UUID.generate(), clickhouse_table: "t_#{name}"},
        Map.new(attrs)
      )
    )
  end

  def segment!(name, attrs \\ %{}) do
    Ash.Seed.seed!(
      SootSegments.SegmentRow,
      Map.merge(
        %{
          name: name,
          source_stream: :vibration,
          granularity: :hour,
          current_version_id: Ash.UUID.generate(),
          target: "mv_#{name}"
        },
        Map.new(attrs)
      )
    )
  end

  def ingest_session!(tenant_id, stream_name, attrs \\ %{}) do
    Ash.Seed.seed!(
      SootTelemetry.IngestSession,
      Map.merge(
        %{
          tenant_id: tenant_id,
          device_id: Ash.UUID.generate(),
          stream_id: Ash.UUID.generate(),
          stream_name: stream_name,
          last_batch_at: DateTime.utc_now(),
          batch_count: 3,
          byte_count: 4096
        },
        Map.new(attrs)
      )
    )
  end
end
