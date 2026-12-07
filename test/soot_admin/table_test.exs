defmodule SootAdmin.TableTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  test "a table refuses a resource that lacks one of its columns" do
    # Certificates have no `serial`-style device columns.
    error =
      assert_raise ArgumentError, fn ->
        render_component(&SootAdmin.DeviceTable.table/1,
          actor: %{role: :admin},
          query: Ash.Query.new(AshPki.Certificate)
        )
      end

    assert error.message =~ "AshPki.Certificate has no attribute"
    assert error.message =~ ":model"
    refute error.message =~ ":serial,"
  end
end
