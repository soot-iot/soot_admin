defmodule SootAdmin.Test.GeneratedAdmin do
  @moduledoc """
  Runs `mix soot_admin.install` against an in-memory host project and
  compiles what it wrote (the patched router, layout, nav and every
  LiveView) into the running VM, so tests drive the installer's real
  output rather than a hand-maintained copy.

  `TestWeb`, `TestWeb.LiveUserAuth`, `TestWeb.Layouts` and
  `TestWeb.Endpoint` in `test/support/test_web.ex` stand in for the
  parts `phx.new` and `ash_authentication_phoenix.install` provide.
  """

  import Igniter.Test

  # The host router as it looks after `ash_authentication_phoenix.install`.
  @router """
  defmodule TestWeb.Router do
    use TestWeb, :router
    use AshAuthentication.Phoenix.Router

    pipeline :browser do
      plug :accepts, ["html"]
      plug :fetch_session
      plug :fetch_live_flash
      plug :put_root_layout, html: {TestWeb.Layouts, :root}
      plug :protect_from_forgery
      plug :put_secure_browser_headers
      plug :load_from_session
    end
  end
  """

  @endpoint """
  defmodule TestWeb.Endpoint do
    use Phoenix.Endpoint, otp_app: :test

    plug TestWeb.Router
  end
  """

  @doc "The host project the installer is run against."
  def host_project do
    test_project(
      files: %{
        "lib/test_web/endpoint.ex" => @endpoint,
        "lib/test_web/router.ex" => @router
      }
    )
    |> Igniter.Project.Application.create_app(Test.Application)
    |> apply_igniter!()
    # `test_project` leaves the rewrite empty after `apply_igniter!`;
    # include the files module discovery has to find.
    |> Igniter.include_existing_file("lib/test_web/router.ex")
    |> Igniter.include_existing_file("lib/test_web/endpoint.ex")
  end

  @doc "Run the installer and return `%{path => source}` for the web files."
  def install do
    igniter = Igniter.compose_task(host_project(), "soot_admin.install", [])

    igniter.rewrite
    |> Rewrite.sources()
    |> Enum.filter(&String.starts_with?(&1.path, "lib/test_web/"))
    |> Enum.reject(&(&1.path == "lib/test_web/endpoint.ex"))
    |> Map.new(&{&1.path, Rewrite.Source.get(&1, :content)})
  end

  @doc """
  Compile the installer's output. Components first, then LiveViews,
  then the router that references them.
  """
  def compile!(sources \\ install()) do
    sources
    |> Enum.sort_by(fn {path, _} -> compile_rank(path) end)
    |> Enum.each(fn {path, source} -> Code.compile_string(source, path) end)

    sources
  end

  defp compile_rank("lib/test_web/admin_nav.ex"), do: 0
  defp compile_rank("lib/test_web/admin_layouts.ex"), do: 1
  defp compile_rank("lib/test_web/admin/" <> _), do: 2
  defp compile_rank("lib/test_web/router.ex"), do: 3
end
