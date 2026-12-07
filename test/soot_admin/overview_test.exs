defmodule SootAdmin.OverviewTest do
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest

  alias SootAdmin.Overview
  alias SootAdmin.Test.Seeds

  setup do
    Seeds.reset!()
    tenant = Ash.UUID.generate()

    Seeds.device!(tenant, "A-1", state: :operational)
    Seeds.device!(tenant, "A-2")
    Seeds.device!(Ash.UUID.generate(), "B-1")

    Seeds.certificate!("CN=soon",
      not_after: DateTime.add(DateTime.utc_now(), 3 * 86_400, :second)
    )

    Seeds.certificate!("CN=later")

    older = DateTime.add(DateTime.utc_now(), -3600, :second)
    Seeds.ingest_session!(tenant, :older, last_batch_at: older)
    Seeds.ingest_session!(tenant, :newer)

    %{admin: %{role: :admin, tenant_id: tenant}}
  end

  test "load/2 counts what the actor may read", %{admin: admin} do
    summary = Overview.load(admin)

    assert summary.devices == 2
    assert summary.pending_enrollment == 1
    assert summary.active_certificates == 2
    assert summary.expiring_certificates == 1
    assert summary.expiring_within_days == 30
    assert summary.streams == 0
    assert summary.segments == 0
    assert Enum.map(summary.recent_ingest_sessions, & &1.stream_name) == [:newer, :older]
  end

  test "load/2 honours :expiring_within_days and :recent_sessions", %{admin: admin} do
    summary = Overview.load(admin, expiring_within_days: 1, recent_sessions: 1)

    assert summary.expiring_certificates == 0
    assert summary.expiring_within_days == 1
    assert Enum.map(summary.recent_ingest_sessions, & &1.stream_name) == [:newer]
  end

  test "load/2 yields nil figures when the actor is refused" do
    for actor <- [nil, %{role: :viewer, tenant_id: Ash.UUID.generate()}] do
      summary = Overview.load(actor)

      assert summary.devices == nil
      assert summary.active_certificates == nil
      assert summary.streams == nil
      assert summary.segments == nil
      assert summary.recent_ingest_sessions == nil
    end
  end

  test "dashboard/1 renders an empty session list", %{admin: admin} do
    Seeds.reset!()
    html = render_component(&Overview.dashboard/1, summary: Overview.load(admin))

    assert html =~ "No ingest sessions yet."
    assert html =~ "Certificates expiring within 30 days"
  end
end
