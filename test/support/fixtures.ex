defmodule SootAdmin.Test.Fixtures.VibrationStream do
  @moduledoc false
  use SootTelemetry.Stream.Definition

  telemetry_stream do
    name :vibration
    tenant_scope(:per_tenant)

    fields do
      field :ts, :timestamp_us, required: true
      field :tenant_id, :string, dictionary: true, server_set: true, required: true
      field :device_id, :string, dictionary: true, server_set: true, required: true
      field :axis_x, :float32
      field :sequence, :uint64, monotonic: true
    end

    clickhouse do
      order_by([:tenant_id, :device_id, :ts])
    end
  end
end

defmodule SootAdmin.Test.Fixtures.VibrationP95Segment do
  @moduledoc false
  use SootSegments.Segment.Definition

  segment do
    name :vibration_p95
    # By module: soot_segments checks the dimensions and metric columns
    # against the stream's fields when this compiles.
    source_stream(SootAdmin.Test.Fixtures.VibrationStream)
    granularity(:hour)

    dimensions do
      dimension(:tenant_id)
      dimension(:device_id)
    end

    metrics do
      metric(:axis_x_p95, :quantile, column: :axis_x, q: 0.95)
      metric(:samples, :count)
    end
  end
end

defmodule SootAdmin.Test.Fixtures.VibrationMergedSegment do
  @moduledoc "A rollup of a per-tenant stream without a tenant dimension: every tenant merged."
  use SootSegments.Segment.Definition

  segment do
    name :vibration_merged
    source_stream(SootAdmin.Test.Fixtures.VibrationStream)
    granularity(:hour)

    dimensions do
      dimension(:device_id)
    end

    metrics do
      metric(:samples, :count)
    end
  end
end

defmodule SootAdmin.Test.Fixtures.AmbientStream do
  @moduledoc "A shared stream: no tenant, no device."
  use SootTelemetry.Stream.Definition

  telemetry_stream do
    name :ambient
    tenant_scope(:shared)

    fields do
      field :ts, :timestamp_us, required: true
      field :temperature, :float32
    end

    clickhouse do
      order_by([:ts])
    end
  end
end

defmodule SootAdmin.Test.Fixtures.AmbientDailySegment do
  @moduledoc false
  use SootSegments.Segment.Definition

  segment do
    name :ambient_daily
    source_stream(SootAdmin.Test.Fixtures.AmbientStream)
    granularity(:day)

    metrics do
      metric(:temperature_avg, :avg, column: :temperature)
    end
  end
end
