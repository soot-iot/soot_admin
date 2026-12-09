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
    with a top bar, and the LiveViews: an overview dashboard, a page per
    table shipped by `soot_admin`, a telemetry page showing the rows
    arriving in ClickHouse with charts of their values, a page per
    device (with its shadow and charts) and a page per segment. It also
    imports the admin stylesheet (`deps/soot_admin/priv/soot_admin.css`)
    into `assets/css/app.css`. Composed by `mix soot.install`; can also
    be run standalone.

    The installer assumes `ash_authentication_phoenix.install` has
    already been run, so `<Web>.LiveUserAuth`, the `/sign-in` and
    `/sign-out` routes and the `:browser` pipeline's
    `load_from_session` plug exist. If it hasn't, run
    `mix soot.install` instead.

    Every page passes the signed-in user as the Ash actor, for reads
    and for the controls (quarantine, unquarantine and retire a device,
    revoke a certificate, pause and resume a stream, set a desired
    shadow attribute, send a device command). The Soot
    resources only answer an actor with `role: :admin` (tenant scoped
    resources also match on the actor's `tenant_id`), so the user
    resource needs those two attributes; `mix soot.install` adds them.
    A signed-in user without the role sees no rows and is refused every
    action.

    ## Running it again

    The generated files are the operator's, so a module that already
    exists is never rewritten. Running the installer again:

      * creates the page modules that do not exist yet;
      * adds the `live` routes that are missing from the existing
        `/admin` scope (the block of
        `ash_authentication_live_session :soot_admin`);
      * adds the stylesheet import to `assets/css/app.css` if it is not
        there;
      * names every existing module that differs from what this version
        would generate. To take the current version of one, delete its
        file and run the installer again. "Upgrading a generated
        project" in the README has the steps.

    [UI-SPEC](https://github.com/soot-iot/soot/blob/main/docs/UI-SPEC.md)
    in the `soot` repository describes the wider operator console.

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

    # `nav: false` pages are reached from another page, not the sidebar;
    # `active` is the sidebar entry they light up.
    @admin_pages [
      %{id: :overview, title: "Overview", path: "/", module: "OverviewLive", nav: true},
      %{id: :devices, title: "Devices", path: "/devices", module: "DevicesLive", nav: true},
      %{
        id: :device,
        title: "Device",
        path: "/devices/:id",
        module: "DeviceLive",
        nav: false,
        active: :devices,
        live_action: :show
      },
      %{
        id: :enrollment,
        title: "Enrollment",
        path: "/enrollment",
        module: "EnrollmentLive",
        nav: true
      },
      %{
        id: :certificates,
        title: "Certificates",
        path: "/certificates",
        module: "CertificatesLive",
        nav: true
      },
      %{
        id: :telemetry,
        title: "Telemetry",
        path: "/telemetry",
        module: "TelemetryLive",
        nav: true
      },
      %{id: :segments, title: "Segments", path: "/segments", module: "SegmentsLive", nav: true},
      %{
        id: :segment,
        title: "Segment",
        path: "/segments/:name",
        module: "SegmentLive",
        nav: false,
        active: :segments,
        live_action: :show
      }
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
      |> add_stylesheet()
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
          add_missing_routes(igniter, router)

        true ->
          mount_admin_scope(igniter, router)
      end
    end

    defp live_route(%{path: path, module: mod} = page) do
      "live #{inspect(path)}, Admin.#{mod}, #{inspect(Map.get(page, :live_action, :index))}"
    end

    defp mount_admin_scope(igniter, router) do
      web_module = Igniter.Libs.Phoenix.web_module(igniter)
      live_user_auth = Module.concat([web_module, "LiveUserAuth"])

      live_routes = Enum.map_join(@admin_pages, "\n", &("      " <> live_route(&1)))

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

    # An /admin scope from an earlier run of the installer: the session
    # block is the operator's, so nothing in it is rewritten, but a
    # page this version generates needs its route. Each route whose
    # path is not in the block yet is appended to it.
    defp add_missing_routes(igniter, router) do
      Igniter.Project.Module.find_and_update_module!(igniter, router, fn zipper ->
        with {:ok, session} <- move_to_admin_session(zipper),
             {:ok, block} <- Igniter.Code.Common.move_to_do_block(session) do
          {:ok, Enum.reduce(@admin_pages, block, &add_route_unless_present/2)}
        else
          _ -> {:ok, zipper}
        end
      end)
    end

    defp add_route_unless_present(page, block) do
      # `block` is the first expression of the session's do block (or
      # the block itself); search the whole block from its top.
      top = Sourceror.Zipper.top(Sourceror.Zipper.subtree(block_of(block)))

      case Igniter.Code.Common.move_to(top, fn z ->
             Igniter.Code.Function.function_call?(z, :live, [2, 3, 4]) and
               Igniter.Code.Function.argument_equals?(z, 0, page.path)
           end) do
        {:ok, _} -> block
        :error -> Igniter.Code.Common.add_code(block, live_route(page))
      end
    end

    # The zipper positioned on the whole do-block body, wherever
    # `move_to_do_block/1` and `add_code/2` left it.
    defp block_of(zipper) do
      case Sourceror.Zipper.up(zipper) do
        %{node: {:__block__, _, _}} = parent -> parent
        _ -> zipper
      end
    end

    defp move_to_admin_session(zipper) do
      Igniter.Code.Common.move_to(zipper, fn z ->
        Igniter.Code.Function.function_call?(z, :ash_authentication_live_session, [2, 3]) and
          Igniter.Code.Function.argument_equals?(z, 0, :soot_admin)
      end)
    end

    # The /admin scope is uniquely identifiable by the
    # `ash_authentication_live_session :soot_admin` call inside it.
    # Detect that to make the installer idempotent.
    defp admin_scope_present?(igniter, router) do
      {_, _source, zipper} = Igniter.Project.Module.find_module!(igniter, router)
      match?({:ok, _}, move_to_admin_session(zipper))
    end

    # Every admin page is styled by one stylesheet that ships with the
    # library (`priv/soot_admin.css`). It is imported into the app's CSS
    # the way `cinder.install` imports Cinder's, after the Tailwind
    # import when there is one; it is plain CSS and does not need
    # Tailwind.
    @stylesheet_import ~s|@import "../../deps/soot_admin/priv/soot_admin.css";|
    @app_css "assets/css/app.css"

    defp add_stylesheet(igniter) do
      if Igniter.exists?(igniter, @app_css) do
        igniter = Igniter.include_glob(igniter, @app_css)
        source = Rewrite.source!(igniter.rewrite, @app_css)
        content = Rewrite.Source.get(source, :content)

        if String.contains?(content, "soot_admin.css") do
          igniter
        else
          source = Rewrite.Source.update(source, :content, import_stylesheet(content))
          %{igniter | rewrite: Rewrite.update!(igniter.rewrite, source)}
        end
      else
        Igniter.add_notice(igniter, """
        No #{@app_css} was found, so the admin stylesheet was not
        imported and the admin pages will render unstyled. Add this to
        the CSS your app serves (the path is relative to assets/css):

            #{@stylesheet_import}
        """)
      end
    end

    # After the last `@import` line (imports have to come first in a
    # CSS file), else at the top.
    @doc false
    def import_stylesheet(content) do
      lines = String.split(content, "\n")

      case lines
           |> Enum.with_index()
           |> Enum.filter(fn {line, _} ->
             String.starts_with?(String.trim_leading(line), "@import")
           end)
           |> List.last() do
        {_line, index} ->
          lines |> List.insert_at(index + 1, @stylesheet_import) |> Enum.join("\n")

        nil ->
          @stylesheet_import <> "\n" <> content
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
        The shell of every Soot admin LiveView: a slim bar across the
        top (`#{inspect(nav)}`) and the page below it, which gets the
        whole width and the rest of the height.

        All styling is in the `soot-*` classes of the stylesheet that
        `assets/css/app.css` imports from `deps/soot_admin`; see the
        "Styling" section of the soot_admin README for how to change
        it. This file is yours: the installer does not touch it again.
        \"\"\"

        use Phoenix.Component

        attr :active, :atom, required: true
        attr :current_user, :any, default: nil
        slot :inner_block, required: true

        def admin_layout(assigns) do
          ~H\"\"\"
          <div class="soot-admin">
            <#{inspect(nav)}.nav active={@active} current_user={@current_user} />
            <main class="soot-main">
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
        @admin_pages
        |> Enum.filter(& &1.nav)
        |> Enum.map_join(",\n", fn %{id: id, title: label, path: path} ->
          ~s|    {#{inspect(id)}, "#{label}", "/admin#{path}"}|
        end)

      create_web_module(
        igniter,
        module,
        """
        @moduledoc \"\"\"
        The bar across the top of the Soot admin LiveViews: the tabs,
        the signed-in user and the sign-out link.

        Edit `pages/0` to add tabs of your own. This file is yours: the
        installer does not touch it again.
        \"\"\"

        use Phoenix.Component

        attr :active, :atom, required: true
        attr :current_user, :any, default: nil

        def nav(assigns) do
          assigns = assign(assigns, :pages, pages())

          ~H\"\"\"
          <nav class="soot-bar" aria-label="Admin">
            <span class="soot-bar-title">Soot Admin</span>
            <div class="soot-nav">
              <.link
                :for={{id, label, href} <- @pages}
                navigate={href}
                aria-current={if @active == id, do: "page"}
              >
                {label}
              </.link>
            </div>
            <div :if={@current_user} class="soot-bar-user">
              <span :if={Map.get(@current_user, :email)}>{Map.get(@current_user, :email)}</span>
              <.link href="/sign-out">Sign out</.link>
            </div>
          </nav>
          \"\"\"
        end

        @doc \"\"\"
        The tabs of the bar: `{id, label, path}`. A page says which one
        it belongs to with the `active` attribute of the layout.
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

      names = %{
        web: web_module,
        mqtt: Igniter.Project.Module.module_name(igniter, "Mqtt"),
        app: Igniter.Project.Application.app_name(igniter)
      }

      Enum.reduce(@admin_pages, igniter, fn page, igniter ->
        module = Module.concat([web_module, "Admin", page.module])
        create_web_module(igniter, module, liveview(page, names))
      end)
    end

    # The whole body of a page module.
    defp liveview(page, %{web: web_module} = names) do
      layouts = Module.concat([web_module, "AdminLayouts"])
      live_user_auth = Module.concat([web_module, "LiveUserAuth"])

      """
      @moduledoc \"\"\"
      #{moduledoc(page.id)}

      Everything runs as the signed-in user, so the Soot resource
      policies decide what is shown and what may be changed. The page
      is yours to extend; the installer does not re-touch this file
      once generated.
      \"\"\"

      use #{inspect(web_module)}, :live_view

      on_mount {#{inspect(live_user_auth)}, :live_user_required}

      import #{inspect(layouts)}

      #{String.trim(callbacks(page.id, page.title, names))}

      def render(assigns) do
        ~H\"\"\"
        <.admin_layout active={#{inspect(Map.get(page, :active, page.id))}} current_user={@current_user}>
      #{String.trim_trailing(body(page.id))}
        </.admin_layout>
        \"\"\"
      end
      """
    end

    defp moduledoc(:overview) do
      """
      Overview tab in the Soot admin UI: fleet counts and recent uploads,
      read again every ten seconds.
      """
      |> String.trim()
    end

    defp moduledoc(:devices) do
      """
      Devices tab in the Soot admin UI. A serial links to the device's
      page. The table loads its rows again every ten seconds, keeping
      filters, sorting and the page.
      """
      |> String.trim()
    end

    defp moduledoc(:device) do
      """
      One device in the Soot admin UI: attributes and state, shadow
      (desired next to reported, set a desired attribute, send a
      command), certificates, ingest sessions, and per telemetry stream
      charts and the latest rows, refreshed every few seconds. The
      controls quarantine, unquarantine and retire the device and revoke
      a certificate (`SootAdmin.Actions`); the shadow controls are
      `SootAdmin.Shadow`.

      The chart range and columns are in the URL (`?range=6h&cols=...`).
      """
      |> String.trim()
    end

    defp moduledoc(:enrollment) do
      """
      Enrollment tab in the Soot admin UI: devices that have not enrolled
      yet. The table loads its rows again every ten seconds.
      """
      |> String.trim()
    end

    defp moduledoc(:certificates) do
      """
      Certificates tab in the Soot admin UI, with Revoke on each active
      certificate. The table loads its rows again after an action and
      every ten seconds.
      """
      |> String.trim()
    end

    defp moduledoc(:telemetry) do
      """
      Telemetry tab in the Soot admin UI: one stream at a time, with its
      row count, newest row, charts of its numeric columns over a time
      range and its latest rows from ClickHouse, refreshed every few
      seconds, with Pause and Resume on the stream.

      The stream, device filter, chart range, charted columns and row
      limit are in the URL
      (`?stream=cpu&device=<id>&range=6h&cols=cpu.load_1m&rows=200`).
      """
      |> String.trim()
    end

    defp moduledoc(:segments) do
      """
      Segments tab in the Soot admin UI. A segment's name links to its
      charts.
      """
      |> String.trim()
    end

    defp moduledoc(:segment) do
      """
      One segment in the Soot admin UI: a chart per metric of its rollup
      (`SootAdmin.SegmentChart`), refreshed every ten seconds. The range
      and the metrics shown are in the URL (`?range=24h&metrics=...`).
      """
      |> String.trim()
    end

    defp callbacks(:overview, title, _names) do
      """
      @refresh_ms 10_000

      def mount(_params, _session, socket) do
        if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_ms)
        {:ok, socket |> assign(:page_title, #{inspect(title)}) |> load()}
      end

      def handle_info(:refresh, socket) do
        socket = load(socket)
        Process.send_after(self(), :refresh, @refresh_ms)
        {:noreply, socket}
      end

      defp load(socket) do
        assign(socket, :summary, SootAdmin.Overview.load(socket.assigns.current_user))
      end
      """
    end

    defp callbacks(:certificates, title, _names) do
      """
      @refresh_ms 10_000
      @table "soot-certificate-table"

      def mount(_params, _session, socket) do
        if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_ms)
        {:ok, socket |> assign(:page_title, #{inspect(title)}) |> SootAdmin.Actions.init()}
      end

      def handle_event("soot_admin:" <> _ = event, params, socket) do
        socket =
          SootAdmin.Actions.handle_event(socket, event, params,
            actor: socket.assigns.current_user
          )

        # The table loads its own rows; have it load them again once an
        # action ran.
        if event == "soot_admin:run" do
          {:noreply, Cinder.refresh_table(socket, @table)}
        else
          {:noreply, socket}
        end
      end

      # Over time: the same, without the table's loading state.
      def handle_info(:refresh, socket) do
        Process.send_after(self(), :refresh, @refresh_ms)
        {:noreply, Cinder.refresh_table(socket, @table, silent: true)}
      end
      """
    end

    defp callbacks(:telemetry, title, _names) do
      """
      @refresh_ms 5_000
      @path "/admin/telemetry"

      def mount(_params, _session, socket) do
        if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_ms)

        {:ok,
         socket
         |> assign(:page_title, #{inspect(title)})
         |> assign(:feed_options, [])
         |> SootAdmin.Actions.init()}
      end

      def handle_params(params, _uri, socket) do
        {:noreply,
         socket |> assign(:feed_options, SootAdmin.TelemetryFeed.options(params)) |> load()}
      end

      def handle_event("filter", %{"device" => device}, socket) do
        to = SootAdmin.TelemetryFeed.path(@path, socket.assigns.feed, device: device)
        {:noreply, push_patch(socket, to: to)}
      end

      def handle_event("soot_admin:" <> _ = event, params, socket) do
        socket =
          SootAdmin.Actions.handle_event(socket, event, params,
            actor: socket.assigns.current_user
          )

        {:noreply, load(socket)}
      end

      # The next refresh is scheduled once this one has been read, so a
      # slow ClickHouse cannot queue refreshes up behind each other.
      def handle_info(:refresh, socket) do
        socket = load(socket)
        Process.send_after(self(), :refresh, @refresh_ms)
        {:noreply, socket}
      end

      # One stream at a time: the one named in the URL, else the first.
      defp load(socket) do
        options = Keyword.put_new(socket.assigns.feed_options, :stream, :first)

        socket
        |> assign(:feed, SootAdmin.TelemetryFeed.load(socket.assigns.current_user, options))
        |> assign(:read_at, DateTime.utc_now())
      end
      """
    end

    defp callbacks(:device, title, names) do
      """
      @refresh_ms 5_000

      # The application's MQTT module (`mix soot.install` generates it)
      # and where its resources are configured: what the shadow panel
      # reads the declared attributes and commands from. Without that
      # module the panel shows the stored shadow and no controls.
      @shadow [mqtt: #{inspect(names.mqtt)}, otp_app: #{inspect(names.app)}]

      def mount(%{"id" => id}, _session, socket) do
        if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_ms)

        {:ok,
         socket
         |> assign(:page_title, #{inspect(title)})
         |> assign(:device_id, id)
         |> assign(:feed_options, [])
         |> SootAdmin.Actions.init()}
      end

      def handle_params(params, _uri, socket) do
        options = params |> SootAdmin.TelemetryFeed.options() |> Keyword.take([:range, :columns])
        {:noreply, socket |> assign(:feed_options, options) |> load()}
      end

      def handle_event("soot_admin:" <> _ = event, params, socket) do
        socket =
          SootAdmin.Actions.handle_event(socket, event, params,
            actor: socket.assigns.current_user
          )

        {:noreply, load(socket)}
      end

      def handle_event("soot_shadow:" <> _ = event, params, socket) do
        socket =
          SootAdmin.Shadow.handle_event(
            socket,
            event,
            params,
            [actor: socket.assigns.current_user, device_id: socket.assigns.device_id] ++ @shadow
          )

        {:noreply, load(socket)}
      end

      # The next refresh is scheduled once this one has been read, so a
      # slow ClickHouse cannot queue refreshes up behind each other.
      def handle_info(:refresh, socket) do
        socket = load(socket)
        Process.send_after(self(), :refresh, @refresh_ms)
        {:noreply, socket}
      end

      defp load(socket) do
        user = socket.assigns.current_user

        detail =
          SootAdmin.DeviceDetail.load(user, socket.assigns.device_id, socket.assigns.feed_options)

        socket
        |> assign(:detail, detail)
        |> assign(:shadow, SootAdmin.Shadow.load(user, detail.device, @shadow))
        |> assign(:read_at, DateTime.utc_now())
      end
      """
    end

    defp callbacks(:segment, title, _names) do
      """
      @refresh_ms 10_000

      def mount(%{"name" => name}, _session, socket) do
        if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_ms)

        {:ok,
         socket
         |> assign(:page_title, #{inspect(title)})
         |> assign(:segment, name)
         |> assign(:chart_options, [])}
      end

      def handle_params(params, _uri, socket) do
        {:noreply,
         socket |> assign(:chart_options, SootAdmin.SegmentChart.options(params)) |> load()}
      end

      def handle_info(:refresh, socket) do
        socket = load(socket)
        Process.send_after(self(), :refresh, @refresh_ms)
        {:noreply, socket}
      end

      defp load(socket) do
        chart =
          SootAdmin.SegmentChart.load(
            socket.assigns.current_user,
            socket.assigns.segment,
            socket.assigns.chart_options
          )

        socket |> assign(:chart, chart) |> assign(:read_at, DateTime.utc_now())
      end
      """
    end

    # A page that is one Cinder table: the table loads its own rows, so
    # "refresh" means asking it to load them again.
    defp callbacks(id, title, _names) do
      """
      @refresh_ms 10_000
      @table #{inspect(table_id(id))}

      def mount(_params, _session, socket) do
        if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_ms)
        {:ok, assign(socket, :page_title, #{inspect(title)})}
      end

      # Keeps filters, sorting and the page, and shows no loading state.
      def handle_info(:refresh, socket) do
        Process.send_after(self(), :refresh, @refresh_ms)
        {:noreply, Cinder.refresh_table(socket, @table, silent: true)}
      end
      """
    end

    defp table_id(:devices), do: "soot-device-table"
    defp table_id(:enrollment), do: "soot-enrollment-queue"
    defp table_id(:segments), do: "soot-segments"

    # Generated files are the operator's to edit, so an existing module
    # is left alone (and `Igniter.create_new_file/3` would otherwise
    # refuse the re-run). One that differs from what this version would
    # write is named in a notice: it was edited, or it comes from an
    # older soot_admin and lacks what the current pages have. Igniter
    # picks the file location from the module name and the project's
    # `.igniter.exs`.
    defp create_web_module(igniter, module, contents) do
      case Igniter.Project.Module.find_module(igniter, module) do
        {:ok, {igniter, source, _zipper}} ->
          if same_code?(Rewrite.Source.get(source, :content), module, contents) do
            igniter
          else
            Igniter.add_notice(igniter, """
            #{inspect(module)} (#{Rewrite.Source.get(source, :path)}) already exists and \
            differs from what this version of soot_admin generates. It was left as it is. \
            To get the current version, delete the file and run `mix soot_admin.install` again.
            """)
          end

        {:error, igniter} ->
          Igniter.Project.Module.create_module(igniter, module, contents)
      end
    end

    # Compared as code, not text: the existing file went through the
    # project's formatter (parentheses, line breaks, the HEEx formatter
    # inside `~H`), the template did not.
    defp same_code?(existing, module, contents) do
      normal_form(existing) == normal_form("defmodule #{inspect(module)} do\n#{contents}\nend")
    end

    defp normal_form(code) do
      case Code.string_to_quoted(code) do
        {:ok, ast} ->
          Macro.prewalk(ast, fn
            text when is_binary(text) -> String.replace(text, ~r/\s+/, "")
            {form, _meta, args} -> {form, [], args}
            other -> other
          end)

        {:error, _} ->
          code
      end
    end

    defp body(:overview) do
      """
          <SootAdmin.Overview.dashboard summary={@summary} device_path="/admin/devices" />
      """
    end

    defp body(:devices) do
      """
          <div class="soot-fill">
            <SootAdmin.DeviceTable.table
              actor={@current_user}
              id="soot-device-table"
              detail_path="/admin/devices"
            />
          </div>
      """
    end

    defp body(:device) do
      """
          <SootAdmin.Actions.flash flash={@flash} />
          <SootAdmin.Actions.confirmation pending={@pending_action} />
          <SootAdmin.DeviceDetail.detail
            detail={@detail}
            back_path="/admin/devices"
            path={"/admin/devices/" <> @device_id}
            read_at={@read_at}
          >
            <SootAdmin.Shadow.panel shadow={@shadow} now={@read_at} />
          </SootAdmin.DeviceDetail.detail>
      """
    end

    defp body(:enrollment) do
      """
          <div class="soot-fill">
            <SootAdmin.EnrollmentQueue.table
              actor={@current_user}
              id="soot-enrollment-queue"
              detail_path="/admin/devices"
            />
          </div>
      """
    end

    defp body(:certificates) do
      """
          <SootAdmin.Actions.flash flash={@flash} />
          <SootAdmin.Actions.confirmation pending={@pending_action} />
          <div class="soot-fill">
            <SootAdmin.CertificateTable.table actor={@current_user} id="soot-certificate-table" actions />
          </div>
      """
    end

    defp body(:telemetry) do
      """
          <SootAdmin.Actions.flash flash={@flash} />
          <SootAdmin.TelemetryFeed.feed
            feed={@feed}
            path="/admin/telemetry"
            device_path="/admin/devices"
            read_at={@read_at}
          />
      """
    end

    defp body(:segments) do
      """
          <div class="soot-fill">
            <SootAdmin.SegmentTable.table
              actor={@current_user}
              id="soot-segments"
              detail_path="/admin/segments"
            />
          </div>
      """
    end

    defp body(:segment) do
      """
          <SootAdmin.SegmentChart.charts
            chart={@chart}
            path={"/admin/segments/" <> @segment}
            back_path="/admin/segments"
            read_at={@read_at}
          />
      """
    end

    defp note_next_steps(igniter) do
      Igniter.add_notice(igniter, """
      soot_admin installed.

      The admin LiveView surface is mounted at /admin. Sign in with an
      ash_authentication user whose `role` is `:admin` (the Soot
      resource policies show nothing to anyone else, and refuse every
      action), then browse:

        /admin/             Overview (fleet counts, recent ingest sessions)
        /admin/devices      Device table; a serial opens the device's page
        /admin/devices/:id  One device: state, shadow (desired/reported, set, commands),
                            certificates, uploads, charts and latest rows per stream;
                            quarantine / unquarantine / retire, revoke a certificate
        /admin/enrollment   Pending enrollment queue
        /admin/certificates Certificate table, with Revoke
        /admin/telemetry    One stream at a time: charts over 1h/6h/24h/7d and the
                            latest rows from ClickHouse; pause / resume
        /admin/segments     Segment table; a name opens the segment's charts
        /admin/segments/:name  One segment: a chart per metric of its rollup

      The generated modules are <Web>.AdminLayouts, <Web>.AdminNav and
      one <Web>.Admin.*Live per page. Edit them freely: the installer
      never rewrites one that exists. Their look is the stylesheet
      imported into assets/css/app.css from deps/soot_admin; the
      "Styling" section of the soot_admin README says how to change it.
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
