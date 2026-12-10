defmodule SootAdmin.UITest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias SootAdmin.UI

  @now ~U[2026-04-27 12:00:00Z]

  test "status_kind/1: colour only where the status means something" do
    assert Enum.map(~w(operational active)a, &UI.status_kind/1) == [:ok, :ok]
    assert Enum.map(~w(quarantined paused expiring)a, &UI.status_kind/1) == [:warn, :warn, :warn]
    assert Enum.map(~w(revoked error)a, &UI.status_kind/1) == [:bad, :bad]
    assert Enum.map(~w(retired expired superseded)a, &UI.status_kind/1) == [:off, :off, :off]

    assert Enum.map(~w(bootstrapped unprovisioned)a ++ ["whatever"], &UI.status_kind/1) ==
             [:none, :none, :none]
  end

  test "status/1 is a dot class and the word; nil renders nothing" do
    assert render_component(&UI.status/1, %{value: :quarantined}) =~
             ~s|<span class="soot-badge soot-badge-warn">quarantined</span>|

    assert render_component(&UI.status/1, %{value: "in sync", kind: :ok}) =~ "soot-badge-ok"
    assert render_component(&UI.status/1, %{value: nil}) |> String.trim() == ""
  end

  test "id/1 keeps the whole value as text and title, so it can be read and copied" do
    id = "0b1e2f3a-0000-4000-8000-0000000000d1"
    html = render_component(&UI.id/1, %{value: id})
    assert html =~ ~s|class="soot-id|
    refute html =~ "soot-id-wide"
    assert html =~ ~s|title="#{id}"|
    assert html =~ ">#{id}</span>"

    assert render_component(&UI.id/1, %{value: id, width: :wide}) =~ "soot-id soot-id-wide"
    assert render_component(&UI.id/1, %{value: nil}) =~ "—"
  end

  test "time/1 is compact UTC, with the exact value in the title and an age when asked" do
    html = render_component(&UI.time/1, %{value: ~U[2026-04-27 11:58:30.123456Z], now: @now})
    assert html =~ "2026-04-27 11:58:30"
    assert html =~ ~s|datetime="2026-04-27T11:58:30.123Z"|
    assert html =~ ~s|title="2026-04-27T11:58:30.123Z UTC"|
    assert html =~ "1m ago"

    brief =
      render_component(&UI.time/1, %{value: ~U[2026-04-27 11:58:30Z], now: @now, brief: true})

    assert brief =~ ~r/>\s*1m ago\s*</
    refute brief =~ ">2026-04-27"
    assert brief =~ ~s|title="2026-04-27 11:58:30 UTC"|

    refute render_component(&UI.time/1, %{value: ~U[2026-04-27 11:58:30Z]}) =~ "ago"
    assert render_component(&UI.time/1, %{value: nil}) =~ "—"
  end

  test "expiry/1 flags an active certificate that is about to expire, or has" do
    soon = render_component(&UI.expiry/1, %{value: DateTime.add(@now, 5 * 86_400), now: @now})
    assert soon =~ "in 5d"
    assert soon =~ ~s|soot-badge-warn">expiring|

    far = render_component(&UI.expiry/1, %{value: DateTime.add(@now, 90 * 86_400), now: @now})
    refute far =~ "soot-badge"

    past = render_component(&UI.expiry/1, %{value: DateTime.add(@now, -86_400), now: @now})
    assert past =~ ~s|soot-badge-off">expired|

    revoked =
      render_component(&UI.expiry/1, %{
        value: DateTime.add(@now, 5 * 86_400),
        now: @now,
        active: false
      })

    refute revoked =~ "soot-badge"
  end
end
