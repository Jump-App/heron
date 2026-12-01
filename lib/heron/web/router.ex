if Code.ensure_loaded?(Phoenix.LiveView) do
  defmodule Heron.Web.Router do
    @moduledoc """
    Mounts the Heron dashboard in a Phoenix router.

        import Heron.Web.Router

        scope "/admin" do
          pipe_through [:browser, :require_admin]

          heron_dashboard "/data-migrations",
            resolver: MyAppWeb.HeronResolver,
            on_mount: [{MyAppWeb.UserAuth, :ensure_admin}]
        end

    The dashboard renders inside your app's root layout and connects over your app's LiveView
    socket. When a LiveView reconnects, the route's plug pipeline doesn't run again, so authenticate
    with `:on_mount` hooks, which run on every mount, and let the resolver decide what each user may
    do. Options:

      * `:resolver` (required) - a `Heron.Web.Resolver`.
      * `:on_mount` - LiveView `on_mount` hooks to run before the dashboard mounts, such as your app's
        authentication. The resolver can read what they assign.
      * `:csp_nonce_assign_key` - the conn assign holding your Content Security Policy's style nonce,
        as an atom or `%{style: key}`. The dashboard's bundled `<style>` element carries it, so a
        policy without `'unsafe-inline'` still lets it load. The dashboard uses no inline style
        attributes.
      * `:as` - the `live_session` name, for mounting more than one dashboard (default: `:heron_dashboard`).
    """

    @doc "Defines a dashboard route at `path`."
    defmacro heron_dashboard(path, opts \\ []) do
      # Expanding the module names here, as if inside a function, keeps the router from depending
      # on the resolver and on_mount modules at compile time.
      opts = Macro.expand_literals(opts, %{__CALLER__ | function: {:heron_dashboard, 2}})

      quote bind_quoted: [path: path, opts: opts] do
        resolver =
          Keyword.get(opts, :resolver) ||
            raise ArgumentError,
                  "heron_dashboard #{inspect(path)} needs a :resolver that decides who may use the dashboard; " <>
                    "see Heron.Web.Resolver"

        session_name = Keyword.get(opts, :as, :heron_dashboard)
        on_mount = Keyword.get(opts, :on_mount, [])

        nonce_key =
          case Keyword.get(opts, :csp_nonce_assign_key) do
            %{style: key} -> key
            key -> key
          end

        scope path, alias: false, as: false do
          import Phoenix.LiveView.Router, only: [live: 4, live_session: 3]

          live_session session_name,
            session: {Heron.Web.Router, :__session__, [resolver, nonce_key]},
            on_mount: on_mount do
            live("/", Heron.Web.DashboardLive, :index, as: session_name)
          end
        end
      end
    end

    @doc false
    def __session__(conn, resolver, nonce_key) do
      %{"heron_resolver" => resolver, "heron_style_nonce" => nonce_key && conn.assigns[nonce_key]}
    end
  end
end
