defmodule Heron.Web.Resolver do
  @moduledoc """
  Decides who may use the dashboard and what they may do. Every dashboard needs one.

      defmodule MyAppWeb.HeronResolver do
        @behaviour Heron.Web.Resolver

        @impl Heron.Web.Resolver
        def resolve_user(_session, socket) do
          with %{id: id} <- socket.assigns[:current_user], do: MyApp.Accounts.get_user(id)
        end

        @impl Heron.Web.Resolver
        def can?(%{admin: true}, _action), do: true
        def can?(_user, _action), do: false
      end

  `resolve_user/2` is called on every mount, including when the LiveView reconnects, and again
  for every action and refresh. It receives the LiveView session and the socket after the
  dashboard's `:on_mount` hooks have run (see `Heron.Web.Router`), so it can read what your
  authentication hooks assigned. Load the user's current permissions there, as the example does,
  rather than returning a struct assigned at mount: a role removed since then would otherwise stay
  in effect until the page is reloaded.

  `can?/2` is checked for every action and refresh, against the user `resolve_user/2` returned.
  Actions are `:view`, `:start`, `:stop`, `:resume`, `:revert` and `:dry_run`. A dry run reads
  production data with the migration's query, so gate it like the others.
  """

  @type action :: :view | :start | :stop | :resume | :revert | :dry_run

  @callback resolve_user(session :: map(), socket :: Phoenix.LiveView.Socket.t()) :: term()
  @callback can?(user :: term(), action()) :: boolean()
end
