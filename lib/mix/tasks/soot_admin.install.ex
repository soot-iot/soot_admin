defmodule Mix.Tasks.SootAdmin.Install.Docs do
  @moduledoc false

  def short_doc do
    "Installs the Soot admin LiveView surface into a Phoenix project"
  end

  def example do
    "mix igniter.install soot_admin"
  end

  def long_doc do
    """
    #{short_doc()}

    Generates a `/admin` scope in the operator's router, an admin layout
    and sidebar component, and one LiveView per tab: an overview
    dashboard (`SootAdmin.Overview`) plus one page per Cinder table
    shipped by `soot_admin`. Composed by `mix soot.install`; can also
    be run standalone.

    The installer assumes `ash_authentication_phoenix.install` has
    already been run, so `<Web>.LiveUserAuth`, the `/sign-in` and
    `/sign-out` routes and the `:browser` pipeline's
    `load_from_session` plug exist. If it hasn't, run
    `mix soot.install` instead.

    Every page passes the signed-in user as the Ash actor. The Soot
    resources only show rows to an actor with `role: :admin` (tenant
    scoped resources also match on the actor's `tenant_id`), so the
    user resource needs those two attributes; `mix soot.install` adds
    them. A signed-in user without the role sees empty tables.

    Re-running the installer leaves existing files and an existing
    `/admin` scope untouched.

    The pages are read-only: they list and filter, and have no controls
    that change a resource. [UI-SPEC](https://github.com/soot-iot/soot/blob/main/docs/UI-SPEC.md)
    in the `soot` repository describes the wider operator console this is the read side of.

    ## Example

    ```bash
    #{example()}
    ```

    ## Options

      * `--yes` — answer yes to dependency-fetching prompts.
    """
  end
end

if Code.ensure_loaded?(Igniter) do
  defmodule Mix.Tasks.SootAdmin.Install do
    @shortdoc "#{__MODULE__.Docs.short_doc()}"
    @moduledoc __MODULE__.Docs.long_doc()

    use Igniter.Mix.Task

    @admin_pages [
      {:overview, "Overview", "/", "OverviewLive"},
      {:devices, "Devices", "/devices", "DevicesLive"},
      {:enrollment, "Enrollment", "/enrollment", "EnrollmentLive"},
      {:certificates, "Certificates", "/certificates", "CertificatesLive"},
      {:telemetry, "Telemetry", "/telemetry", "TelemetryLive"},
      {:segments, "Segments", "/segments", "SegmentsLive"}
    ]

    @impl Igniter.Mix.Task
    def info(_argv, _composing_task) do
      %Igniter.Mix.Task.Info{
        group: :soot,
        example: __MODULE__.Docs.example(),
        only: nil,
        composes: ["cinder.install"],
        schema: [yes: :boolean],
        defaults: [yes: false],
        aliases: [y: :yes]
      }
    end

    @impl Igniter.Mix.Task
    def igniter(igniter) do
      igniter
      |> compose_cinder_install()
      |> warn_without_live_user_auth()
      |> add_admin_routes()
      |> create_admin_layout()
      |> create_admin_nav()
      |> create_admin_liveviews()
      |> note_next_steps()
    end

    # Cinder ships with `cinder.install` (Tailwind content paths,
    # `:cinder, :default_theme` config). soot_admin's LiveView
    # components are thin wrappers around `Cinder.collection`, so
    # without that wiring the admin pages compile but render unstyled
    # — the operator's Tailwind build never sees the classes Cinder
    # emits. `cinder` is already a runtime dep of soot_admin, so the
    # task is loaded; it's idempotent, so re-runs are cheap.
    defp compose_cinder_install(igniter) do
      if Mix.Task.get("cinder.install") do
        Igniter.compose_task(igniter, "cinder.install", igniter.args.argv)
      else
        Igniter.add_warning(igniter, """
        Skipping `mix cinder.install` — the task is not available.
        Cinder is a runtime dep of soot_admin, so this is unexpected.
        The admin tables may render unstyled until Tailwind is
        configured to scan `deps/cinder/**` and a default theme is
        set in config (`config :cinder, default_theme: "modern"`).
        """)
      end
    end

    # The generated router scope and LiveViews call
    # `<Web>.LiveUserAuth`, which `ash_authentication_phoenix.install`
    # creates. Without it the host app will not compile.
    defp warn_without_live_user_auth(igniter) do
      live_user_auth = Module.concat([Igniter.Libs.Phoenix.web_module(igniter), "LiveUserAuth"])
      {exists?, igniter} = Igniter.Project.Module.module_exists(igniter, live_user_auth)

      if exists? do
        igniter
      else
        Igniter.add_warning(igniter, """
        #{inspect(live_user_auth)} was not found. The generated admin
        LiveViews use its `:live_user_required` hook, so run
        `mix igniter.install ash_authentication_phoenix` (or
        `mix soot.install`) before compiling.
        """)
      end
    end

    defp add_admin_routes(igniter) do
      {igniter, router} =
        Igniter.Libs.Phoenix.select_router(
          igniter,
          "Which Phoenix router should the Soot admin LiveViews be mounted in?"
        )

      cond do
        is_nil(router) ->
          Igniter.add_warning(igniter, """
          No Phoenix router found. The Soot admin LiveViews were not
          mounted. Set up a Phoenix router and re-run
          `mix igniter.install soot_admin`.
          """)

        admin_scope_present?(igniter, router) ->
          igniter

        true ->
          mount_admin_scope(igniter, router)
      end
    end

    defp mount_admin_scope(igniter, router) do
      web_module = Igniter.Libs.Phoenix.web_module(igniter)
      live_user_auth = Module.concat([web_module, "LiveUserAuth"])

      live_routes =
        Enum.map_join(@admin_pages, "\n", fn {_id, _label, path, mod} ->
          ~s|      live #{inspect(path)}, Admin.#{mod}, :index|
        end)

      scope_body = """
      pipe_through :browser

      ash_authentication_live_session :soot_admin,
        on_mount: [{#{inspect(live_user_auth)}, :live_user_required}] do
      #{live_routes}
      end
      """

      Igniter.Libs.Phoenix.add_scope(
        igniter,
        "/admin",
        scope_body,
        arg2: web_module,
        router: router
      )
    end

    # The /admin scope is uniquely identifiable by the
    # `ash_authentication_live_session :soot_admin` call inside it.
    # Detect that to make the installer idempotent.
    defp admin_scope_present?(igniter, router) do
      {_, _source, zipper} = Igniter.Project.Module.find_module!(igniter, router)

      case Igniter.Code.Common.move_to(zipper, fn z ->
             Igniter.Code.Function.function_call?(z, :ash_authentication_live_session, [2, 3]) and
               Igniter.Code.Function.argument_equals?(z, 0, :soot_admin)
           end) do
        {:ok, _} -> true
        :error -> false
      end
    end

    defp create_admin_layout(igniter) do
      web_module = Igniter.Libs.Phoenix.web_module(igniter)
      module = Module.concat([web_module, "AdminLayouts"])
      nav = Module.concat([web_module, "AdminNav"])

      create_web_module(
        igniter,
        module,
        """
        @moduledoc \"\"\"
        Layout shell used by every Soot admin LiveView.

        Renders the sidebar (delegated to `#{inspect(nav)}`) plus a
        page-content slot. Operators can copy this module into their
        own namespace and customize freely — the framework does not
        re-touch this file once generated.
        \"\"\"

        use Phoenix.Component

        attr :active, :atom, required: true
        attr :current_user, :any, default: nil
        slot :inner_block, required: true

        def admin_layout(assigns) do
          ~H\"\"\"
          <div class="flex min-h-screen">
            <#{inspect(nav)}.nav active={@active} current_user={@current_user} />
            <main class="flex-1 p-6">
              {render_slot(@inner_block)}
            </main>
          </div>
          \"\"\"
        end
        """
      )
    end

    defp create_admin_nav(igniter) do
      web_module = Igniter.Libs.Phoenix.web_module(igniter)
      module = Module.concat([web_module, "AdminNav"])

      pages_literal =
        Enum.map_join(@admin_pages, ",\n", fn {id, label, path, _mod} ->
          ~s|    {#{inspect(id)}, "#{label}", "/admin#{path}"}|
        end)

      create_web_module(
        igniter,
        module,
        """
        @moduledoc \"\"\"
        Sidebar navigation for the Soot admin LiveViews.

        Edit `pages/0` to add operator-specific tabs. The framework
        does not re-touch this file once generated.
        \"\"\"

        use Phoenix.Component

        attr :active, :atom, required: true
        attr :current_user, :any, default: nil

        def nav(assigns) do
          assigns = assign(assigns, :pages, pages())

          ~H\"\"\"
          <nav class="w-56 bg-gray-100 p-4 flex flex-col">
            <h1 class="font-bold mb-4">Soot Admin</h1>
            <ul class="flex-1">
              <li :for={{id, label, href} <- @pages} class="mb-1">
                <.link navigate={href} class={if @active == id, do: "font-bold", else: ""}>
                  {label}
                </.link>
              </li>
            </ul>
            <div :if={@current_user} class="text-sm">
              <p :if={Map.get(@current_user, :email)}>{Map.get(@current_user, :email)}</p>
              <.link href="/sign-out">Sign out</.link>
            </div>
          </nav>
          \"\"\"
        end

        @doc \"\"\"
        Pages rendered in the sidebar. Append to this list to add
        operator-specific admin tabs.
        \"\"\"
        def pages do
          [
        #{pages_literal}
          ]
        end
        """
      )
    end

    defp create_admin_liveviews(igniter) do
      web_module = Igniter.Libs.Phoenix.web_module(igniter)
      layouts = Module.concat([web_module, "AdminLayouts"])
      live_user_auth = Module.concat([web_module, "LiveUserAuth"])

      Enum.reduce(@admin_pages, igniter, fn page, igniter ->
        create_admin_liveview(igniter, page, web_module, layouts, live_user_auth)
      end)
    end

    defp create_admin_liveview(
           igniter,
           {id, title, _path, mod},
           web_module,
           layouts,
           live_user_auth
         ) do
      module = Module.concat([web_module, "Admin", mod])

      body = liveview_body(id)

      create_web_module(
        igniter,
        module,
        """
        @moduledoc \"\"\"
        #{title} tab in the Soot admin UI.

        Reads run as the signed-in user, so the Soot resource policies
        decide what is shown. The page is read-only as generated; it is
        yours to extend with filters, panels, or controls that call the
        resource actions with `actor: @current_user`. The installer does
        not re-touch this file once generated.
        \"\"\"

        use #{inspect(web_module)}, :live_view

        on_mount {#{inspect(live_user_auth)}, :live_user_required}

        import #{inspect(layouts)}

        def mount(_params, _session, socket) do
          #{mount_body(id, title)}
        end

        def render(assigns) do
          ~H\"\"\"
          <.admin_layout active={#{inspect(id)}} current_user={@current_user}>
        #{body}
          </.admin_layout>
          \"\"\"
        end
        """
      )
    end

    defp mount_body(:overview, title) do
      """
      {:ok,
           socket
           |> assign(:page_title, #{inspect(title)})
           |> assign(:summary, SootAdmin.Overview.load(socket.assigns.current_user))}
      """
      |> String.trim()
    end

    defp mount_body(_id, title) do
      "{:ok, assign(socket, :page_title, #{inspect(title)})}"
    end

    # Generated files are the operator's to edit, so an existing module
    # is left alone (and `Igniter.create_new_file/3` would otherwise
    # refuse the re-run). Igniter picks the file location from the
    # module name and the project's `.igniter.exs`.
    defp create_web_module(igniter, module, contents) do
      {exists?, igniter} = Igniter.Project.Module.module_exists(igniter, module)

      if exists? do
        igniter
      else
        Igniter.Project.Module.create_module(igniter, module, contents)
      end
    end

    defp liveview_body(:overview) do
      ~s|    <h2 class="text-2xl mb-4">Overview</h2>
        <SootAdmin.Overview.dashboard summary={@summary} />|
    end

    defp liveview_body(:devices) do
      ~s|    <SootAdmin.DeviceTable.table actor={@current_user} />|
    end

    defp liveview_body(:enrollment) do
      ~s|    <SootAdmin.EnrollmentQueue.table actor={@current_user} />|
    end

    defp liveview_body(:certificates) do
      ~s|    <SootAdmin.CertificateTable.table actor={@current_user} />|
    end

    defp liveview_body(:telemetry) do
      ~s|    <SootAdmin.TelemetryStreamPanel.table actor={@current_user} />|
    end

    defp liveview_body(:segments) do
      ~s|    <SootAdmin.SegmentTable.table actor={@current_user} />|
    end

    defp note_next_steps(igniter) do
      Igniter.add_notice(igniter, """
      soot_admin installed.

      The admin LiveView surface is mounted at /admin. Sign in with an
      ash_authentication user whose `role` is `:admin` (the Soot
      resource policies show nothing to anyone else), then browse:

        /admin/             Overview (fleet counts, recent ingest sessions)
        /admin/devices      Device table
        /admin/enrollment   Pending enrollment queue
        /admin/certificates Certificate table
        /admin/telemetry    Telemetry stream panel
        /admin/segments     Segment table

      The generated modules are <Web>.AdminLayouts, <Web>.AdminNav and
      one <Web>.Admin.*Live per tab. Edit them freely — the installer
      will not re-touch them.
      """)
    end
  end
else
  defmodule Mix.Tasks.SootAdmin.Install do
    @shortdoc "#{__MODULE__.Docs.short_doc()} | Install `igniter` to use"
    @moduledoc __MODULE__.Docs.long_doc()

    use Mix.Task

    def run(_argv) do
      Mix.shell().error("""
      The task `soot_admin.install` requires igniter. Add
      `{:igniter, "~> 0.9"}` to your project deps and try again, or
      invoke via:

          mix igniter.install soot_admin

      For more information, see https://hexdocs.pm/igniter
      """)

      exit({:shutdown, 1})
    end
  end
end
