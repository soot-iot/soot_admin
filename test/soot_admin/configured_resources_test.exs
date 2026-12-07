defmodule SootAdmin.ConfiguredResourcesTest do
  @moduledoc """
  An installed application registers its own resources with the sibling
  libraries. Every table, the overview and the ingest-session helper
  have to read those, not the libraries' ETS-backed defaults, which stay
  empty in such an application.
  """
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest

  alias SootAdmin.{
    CertificateTable,
    DeviceTable,
    EnrollmentQueue,
    Overview,
    SegmentTable,
    TelemetryStreamPanel
  }

  alias SootAdmin.Test.{Host, Seeds}

  @admin %{role: :admin}

  setup do
    Seeds.reset!()
    Host.reset!()
    previous = Host.configure!()

    on_exit(fn ->
      Host.restore!(previous)
      Host.reset!()
      Seeds.reset!()
    end)

    tenant = Ash.UUID.generate()
    stream_id = Ash.UUID.generate()

    device =
      Ash.Seed.seed!(Host.Device, %{serial: "HOST-1", state: :bootstrapped, tenant_id: tenant})

    Ash.Seed.seed!(Host.Certificate, %{
      subject_dn: "CN=host-cert",
      status: :active,
      not_after: DateTime.add(DateTime.utc_now(), 86_400, :second)
    })

    Ash.Seed.seed!(Host.TelemetryStream, %{id: stream_id, name: :host_stream, status: :active})

    Ash.Seed.seed!(Host.IngestSession, %{
      stream_id: stream_id,
      stream_name: :host_stream,
      device_id: device.id,
      last_batch_at: DateTime.utc_now(),
      batch_count: 1,
      byte_count: 10
    })

    Ash.Seed.seed!(Host.SegmentRow, %{name: :host_segment, status: :active})

    # One row in each library default: none of them may show up.
    Seeds.device!(tenant, "LIBRARY-1")
    Seeds.certificate!("CN=library-cert")
    Seeds.stream!(:library_stream)
    Seeds.segment!(:library_segment)
    Seeds.ingest_session!(tenant, :library_stream, stream_id: stream_id)

    %{device: device, stream_id: stream_id}
  end

  test "resource/0 of every table is the configured module" do
    assert DeviceTable.resource() == Host.Device
    assert EnrollmentQueue.resource() == Host.Device
    assert CertificateTable.resource() == Host.Certificate
    assert TelemetryStreamPanel.resource() == Host.TelemetryStream
    assert SegmentTable.resource() == Host.SegmentRow
  end

  test "the default queries read the configured resources' rows" do
    assert [%Host.Device{serial: "HOST-1"}] = Ash.read!(DeviceTable.query(), actor: @admin)
    assert [%Host.Device{serial: "HOST-1"}] = Ash.read!(EnrollmentQueue.query(), actor: @admin)

    assert [%Host.Certificate{subject_dn: "CN=host-cert"}] =
             Ash.read!(CertificateTable.query(), actor: @admin)

    assert [%Host.Certificate{}] =
             Ash.read!(CertificateTable.query(expiring_within_days: 30), actor: @admin)

    assert [%Host.TelemetryStream{name: :host_stream}] =
             Ash.read!(TelemetryStreamPanel.query(), actor: @admin)

    assert [%Host.SegmentRow{name: :host_segment}] =
             Ash.read!(SegmentTable.query(), actor: @admin)
  end

  test "ingest_sessions_query/1 reads the configured IngestSession", %{stream_id: stream_id} do
    assert [%Host.IngestSession{stream_name: :host_stream}] =
             stream_id |> TelemetryStreamPanel.ingest_sessions_query() |> Ash.read!(actor: @admin)
  end

  test "the overview counts the configured resources and names their devices", %{device: device} do
    summary = Overview.load(@admin)

    assert %{
             devices: 1,
             pending_enrollment: 1,
             active_certificates: 1,
             expiring_certificates: 1,
             streams: 1,
             segments: 1,
             recent_ingest_sessions: [%Host.IngestSession{}]
           } = summary

    assert summary.device_serials == %{device.id => "HOST-1"}
  end

  test "every table component renders, and checks its columns, against the configured resource" do
    for {component, specs} <- [
          {&DeviceTable.table/1, DeviceTable.column_specs()},
          {&EnrollmentQueue.table/1, EnrollmentQueue.column_specs()},
          {&CertificateTable.table/1, CertificateTable.column_specs()},
          {&TelemetryStreamPanel.table/1, TelemetryStreamPanel.column_specs()},
          {&SegmentTable.table/1, SegmentTable.column_specs()}
        ] do
      html = render_component(component, %{actor: @admin})
      for {_field, opts} <- specs, do: assert(html =~ Keyword.fetch!(opts, :label))
    end
  end
end
