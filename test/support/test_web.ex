defmodule TestWeb do
  @moduledoc """
  Minimal host web module for the generated admin UI. Named `TestWeb`
  because that is the web module `Igniter.Test.test_project/1`
  resolves, so the installer's output compiles against it unchanged.
  """

  def router do
    quote do
      use Phoenix.Router, helpers: false

      import Plug.Conn
      import Phoenix.Controller
      import Phoenix.LiveView.Router
    end
  end

  def live_view do
    quote do
      use Phoenix.LiveView
    end
  end

  defmacro __using__(which) when is_atom(which) do
    apply(__MODULE__, which, [])
  end
end

defmodule TestWeb.LiveUserAuth do
  @moduledoc """
  The `:live_user_required` hook as `ash_authentication_phoenix.install`
  generates it (with a literal path instead of `~p`).
  """
  import Phoenix.Component

  def on_mount(:live_user_optional, _params, _session, socket) do
    if socket.assigns[:current_user] do
      {:cont, socket}
    else
      {:cont, assign(socket, :current_user, nil)}
    end
  end

  def on_mount(:live_user_required, _params, _session, socket) do
    if socket.assigns[:current_user] do
      {:cont, socket}
    else
      {:halt, Phoenix.LiveView.redirect(socket, to: "/sign-in")}
    end
  end
end

defmodule TestWeb.Layouts do
  @moduledoc false
  use Phoenix.Component

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html>
      <head>
        <title>{assigns[:page_title]}</title>
      </head>
      <body>{@inner_content}</body>
    </html>
    """
  end
end

defmodule TestWeb.ErrorHTML do
  @moduledoc false
  def render(template, _assigns), do: Phoenix.Controller.status_message_from_template(template)
end

defmodule TestWeb.Endpoint do
  @moduledoc false
  use Phoenix.Endpoint, otp_app: :soot_admin

  @compile {:no_warn_undefined, TestWeb.Router}

  @session_options [store: :cookie, key: "_soot_admin_test", signing_salt: "soot-admin-test"]

  socket "/live", Phoenix.LiveView.Socket, websocket: [connect_info: [session: @session_options]]

  plug Plug.Session, @session_options
  plug :router

  # The router is compiled from the installer's output when the test
  # starts, so it cannot be a compile-time module plug.
  defp router(conn, _opts), do: TestWeb.Router.call(conn, TestWeb.Router.init([]))
end
