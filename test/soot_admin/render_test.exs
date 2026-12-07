defmodule SootAdmin.RenderTest do
  @moduledoc """
  Render the public Phoenix function components statically and assert
  each column in `column_specs/0` shows up under its label. Data
  loading, filtering and authorization are covered through a real
  LiveView in `SootAdmin.GeneratedAdminLiveTest`.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias SootAdmin.{
    CertificateTable,
    DeviceTable,
    EnrollmentQueue,
    SegmentTable,
    TelemetryStreamPanel
  }

  test "DeviceTable.table renders every column declared in column_specs/0" do
    html = render_component(&DeviceTable.table/1, %{actor: nil})
    assert_columns_rendered(html, DeviceTable.column_specs())
  end

  test "CertificateTable.table renders every column declared in column_specs/0" do
    html = render_component(&CertificateTable.table/1, %{actor: nil})
    assert_columns_rendered(html, CertificateTable.column_specs())
  end

  test "EnrollmentQueue.table renders every column declared in column_specs/0" do
    html = render_component(&EnrollmentQueue.table/1, %{actor: nil})
    assert_columns_rendered(html, EnrollmentQueue.column_specs())
  end

  test "SegmentTable.table renders every column declared in column_specs/0" do
    html = render_component(&SegmentTable.table/1, %{actor: nil})
    assert_columns_rendered(html, SegmentTable.column_specs())
  end

  test "TelemetryStreamPanel.table renders every column declared in column_specs/0" do
    html = render_component(&TelemetryStreamPanel.table/1, %{actor: nil})
    assert_columns_rendered(html, TelemetryStreamPanel.column_specs())
  end

  defp assert_columns_rendered(html, specs) do
    for {field, opts} <- specs do
      label = Keyword.fetch!(opts, :label)

      assert html =~ label,
             "Expected the #{inspect(label)} header for #{inspect(field)} in the rendered output."
    end
  end
end
