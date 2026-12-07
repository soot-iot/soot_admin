defmodule SootAdmin.Test.Host do
  @moduledoc """
  Stand-ins for the resources the sibling installers generate in a host
  application (`MyApp.Device`, `MyApp.Certificate`,
  `MyApp.TelemetryStream`, `MyApp.IngestSession`, `MyApp.SegmentRow`).
  They carry the attributes the admin tables show and nothing else, and
  keep their rows apart from the libraries' own ETS-backed resources, so
  a test can tell which of the two a component read.
  """
  use Ash.Domain, otp_app: :soot_admin, validate_config_inclusion?: false

  resources do
    resource SootAdmin.Test.Host.Device
    resource SootAdmin.Test.Host.Certificate
    resource SootAdmin.Test.Host.TelemetryStream
    resource SootAdmin.Test.Host.IngestSession
    resource SootAdmin.Test.Host.SegmentRow
  end

  @resources [
    SootAdmin.Test.Host.Device,
    SootAdmin.Test.Host.Certificate,
    SootAdmin.Test.Host.TelemetryStream,
    SootAdmin.Test.Host.IngestSession,
    SootAdmin.Test.Host.SegmentRow
  ]

  @config [
    {:soot_core, :device, SootAdmin.Test.Host.Device},
    {:ash_pki, :certificate, SootAdmin.Test.Host.Certificate},
    {:soot_telemetry, :stream_row, SootAdmin.Test.Host.TelemetryStream},
    {:soot_telemetry, :ingest_session, SootAdmin.Test.Host.IngestSession},
    {:soot_segments, :segment_row, SootAdmin.Test.Host.SegmentRow}
  ]

  @doc "Register the stand-ins the way the installers do. Returns the previous values."
  def configure! do
    for {app, key, module} <- @config do
      previous = Application.fetch_env(app, key)
      Application.put_env(app, key, module)
      {app, key, previous}
    end
  end

  @doc "Undo `configure!/0`."
  def restore!(previous) do
    for {app, key, value} <- previous do
      case value do
        {:ok, module} -> Application.put_env(app, key, module)
        :error -> Application.delete_env(app, key)
      end
    end

    :ok
  end

  def reset!, do: Enum.each(@resources, &Ash.DataLayer.Ets.stop/1)
end

defmodule SootAdmin.Test.Host.Device do
  @moduledoc false
  use Ash.Resource, domain: SootAdmin.Test.Host, data_layer: Ash.DataLayer.Ets

  ets do
    private? false
  end

  actions do
    defaults [:read]
  end

  attributes do
    uuid_primary_key :id
    attribute :serial, :string, public?: true
    attribute :state, :atom, public?: true
    attribute :tenant_id, :uuid, public?: true
    attribute :model, :string, public?: true
    attribute :batch_id, :uuid, public?: true
    attribute :last_seen_at, :utc_datetime_usec, public?: true
    attribute :operational_certificate_id, :uuid, public?: true
    attribute :bootstrap_certificate_id, :uuid, public?: true
    create_timestamp :inserted_at, public?: true
  end
end

defmodule SootAdmin.Test.Host.Certificate do
  @moduledoc false
  use Ash.Resource, domain: SootAdmin.Test.Host, data_layer: Ash.DataLayer.Ets

  ets do
    private? false
  end

  actions do
    defaults [:read]
  end

  attributes do
    uuid_primary_key :id
    attribute :subject_dn, :string, public?: true
    attribute :status, :atom, public?: true
    attribute :serial, :string, public?: true
    attribute :fingerprint, :string, public?: true
    attribute :issuer_id, :uuid, public?: true
    attribute :not_after, :utc_datetime_usec, public?: true
    attribute :revoked_at, :utc_datetime_usec, public?: true
    attribute :revocation_reason, :atom, public?: true
  end
end

defmodule SootAdmin.Test.Host.TelemetryStream do
  @moduledoc false
  use Ash.Resource, domain: SootAdmin.Test.Host, data_layer: Ash.DataLayer.Ets

  ets do
    private? false
  end

  actions do
    defaults [:read]
  end

  attributes do
    uuid_primary_key :id
    attribute :name, :atom, public?: true
    attribute :status, :atom, public?: true
    attribute :tenant_scope, :atom, public?: true
    attribute :current_schema_id, :uuid, public?: true
    attribute :clickhouse_table, :string, public?: true
    attribute :partitioning, :string, public?: true
  end
end

defmodule SootAdmin.Test.Host.IngestSession do
  @moduledoc false
  use Ash.Resource, domain: SootAdmin.Test.Host, data_layer: Ash.DataLayer.Ets

  ets do
    private? false
  end

  actions do
    defaults [:read]
  end

  attributes do
    uuid_primary_key :id
    attribute :stream_id, :uuid, public?: true
    attribute :stream_name, :atom, public?: true
    attribute :device_id, :uuid, public?: true
    attribute :last_batch_at, :utc_datetime_usec, public?: true
    attribute :batch_count, :integer, public?: true
    attribute :byte_count, :integer, public?: true
  end
end

defmodule SootAdmin.Test.Host.SegmentRow do
  @moduledoc false
  use Ash.Resource, domain: SootAdmin.Test.Host, data_layer: Ash.DataLayer.Ets

  ets do
    private? false
  end

  actions do
    defaults [:read]
  end

  attributes do
    uuid_primary_key :id
    attribute :name, :atom, public?: true
    attribute :source_stream, :string, public?: true
    attribute :granularity, :atom, public?: true
    attribute :status, :atom, public?: true
    attribute :current_version_id, :uuid, public?: true
    attribute :target, :string, public?: true
  end
end
