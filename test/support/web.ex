defmodule Heron.Test.Resolver do
  @moduledoc false

  @behaviour Heron.Web.Resolver

  @impl Heron.Web.Resolver
  def resolve_user(_session, socket), do: socket.assigns[:role]

  @impl Heron.Web.Resolver
  def can?("admin", _action), do: true
  def can?("viewer", action), do: action == :view
  def can?(_user, _action), do: false
end

defmodule Heron.Test.OpenResolver do
  @moduledoc false

  @behaviour Heron.Web.Resolver

  @impl Heron.Web.Resolver
  def resolve_user(_session, _socket), do: nil

  @impl Heron.Web.Resolver
  def can?(_user, _action), do: true
end

defmodule Heron.Test.RevocableResolver do
  @moduledoc false

  # The session names an Agent holding whether the user may do anything, or the actions they may take.

  @behaviour Heron.Web.Resolver

  @impl Heron.Web.Resolver
  def resolve_user(session, _socket), do: session["permission"]

  @impl Heron.Web.Resolver
  def can?(permission, action) when is_pid(permission) do
    case Agent.get(permission, & &1) do
      actions when is_list(actions) -> action in actions
      allowed -> allowed
    end
  end

  def can?(_permission, _action), do: false
end

defmodule Heron.Test.Mounts do
  @moduledoc false

  def on_mount(:assign_role, _params, session, socket),
    do: {:cont, Phoenix.Component.assign(socket, :role, session["role"])}

  def on_mount(:halt, _params, _session, socket), do: {:halt, Phoenix.LiveView.redirect(socket, to: "/")}
end

defmodule Heron.Test.Router do
  use Phoenix.Router

  import Heron.Web.Router
  import Phoenix.LiveView.Router

  pipeline :browser do
    plug(:fetch_session)
  end

  pipeline :csp do
    plug(:put_style_nonce)
  end

  scope "/" do
    pipe_through(:browser)

    heron_dashboard("/open", resolver: Heron.Test.OpenResolver)

    heron_dashboard("/guarded",
      resolver: Heron.Test.Resolver,
      on_mount: [{Heron.Test.Mounts, :assign_role}],
      as: :guarded_dashboard
    )

    heron_dashboard("/revocable", resolver: Heron.Test.RevocableResolver, as: :revocable_dashboard)

    heron_dashboard("/halted",
      resolver: Heron.Test.OpenResolver,
      on_mount: [{Heron.Test.Mounts, :halt}],
      as: :halted_dashboard
    )
  end

  scope "/" do
    pipe_through([:browser, :csp])

    heron_dashboard("/nonced",
      resolver: Heron.Test.OpenResolver,
      csp_nonce_assign_key: %{style: :style_nonce},
      as: :nonced_dashboard
    )
  end

  defp put_style_nonce(conn, _opts), do: Plug.Conn.assign(conn, :style_nonce, "test-nonce")
end

defmodule Heron.Test.Endpoint do
  use Phoenix.Endpoint, otp_app: :heron

  @session_options [store: :cookie, key: "_heron_test", signing_salt: "heron-test"]

  socket("/live", Phoenix.LiveView.Socket, websocket: [connect_info: [session: @session_options]])

  plug(Plug.Session, @session_options)
  plug(Heron.Test.Router)
end
