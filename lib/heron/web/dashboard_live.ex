if Code.ensure_loaded?(Phoenix.LiveView) do
  defmodule Heron.Web.DashboardLive do
    @moduledoc """
    The dashboard LiveView mounted by `Heron.Web.Router.heron_dashboard/2`.

    Shows the migration running now with its live progress, every migration's status, and a
    details panel per migration (latest run, error, dependencies, log, run history and dry-run
    results). Permitted users can start, stop, resume, rerun, revert and dry-run migrations.

    The filter, search and open migration live in the URL (`?status=`, `?q=`, `?m=`), so a refresh
    or a shared link restores the view. Updates arrive through `Heron.Events` when `:pubsub` is
    configured; otherwise the page polls, faster while a run is active.
    """

    use Phoenix.LiveView

    import Heron.Web.Components

    alias Heron.Config
    alias Heron.Run

    @filters ~w(incomplete running failed completed all)
    @active_poll_ms 2_000
    @idle_poll_ms 10_000
    @log_limit 50
    @history_limit 10

    @impl Phoenix.LiveView
    def mount(_params, session, socket) do
      resolver = Map.fetch!(session, "heron_resolver")
      user = resolver.resolve_user(session, socket)
      allowed? = resolver.can?(user, :view)

      socket =
        assign(socket,
          resolver: resolver,
          session: session,
          style_nonce: session["heron_style_nonce"],
          allowed?: allowed?,
          base_path: nil,
          filter: "incomplete",
          query: "",
          selected_ts: nil,
          notice: nil,
          confirmation: nil,
          dry_runs: %{},
          can: MapSet.new(),
          now: DateTime.utc_now(),
          page_title: "Data migrations"
        )

      if allowed? and connected?(socket) do
        if Config.pubsub(), do: Heron.Events.subscribe_all()
        schedule_poll(socket)
      end

      {:ok, socket}
    end

    @impl Phoenix.LiveView
    def handle_params(params, uri, socket) do
      socket =
        assign(socket,
          base_path: URI.parse(uri).path,
          filter: if(params["status"] in @filters, do: params["status"], else: "incomplete"),
          query: String.trim(params["q"] || ""),
          selected_ts: params["m"]
        )

      {:noreply, load(socket)}
    end

    @impl Phoenix.LiveView
    def render(%{allowed?: false} = assigns) do
      ~H"""
      <div class="heron h:px-8 h:pt-7 h:pb-12">
        <.styles nonce={@style_nonce} />
        <div class={card_class()}><.empty title="You are not allowed to view data migrations." /></div>
      </div>
      """
    end

    def render(assigns) do
      ~H"""
      <div class="heron h:px-8 h:pt-7 h:pb-12" id="heron-dashboard">
        <.styles nonce={@style_nonce} />

        <header class="h:mb-6 h:flex h:flex-wrap h:items-end h:justify-between h:gap-6">
          <div>
            <h1 class="h:text-2xl h:font-semibold h:tracking-tight">Data migrations</h1>
            <p class="h:mt-1 h:text-fg-2">{length(@all)} migrations · updates live</p>
          </div>
          <nav class="h:flex h:flex-wrap h:gap-2">
            <.stat label="Running" value={@counts.running} tone={:running} path={path(assigns, status: "running")} />
            <.stat label="Failed" value={@counts.failed} tone={:failed} path={path(assigns, status: "failed")} />
            <.stat
              label="Incomplete"
              value={@counts.incomplete}
              tone={:stopped}
              path={path(assigns, status: "incomplete")}
            />
            <.stat
              label="Completed"
              value={@counts.completed}
              tone={:completed}
              path={path(assigns, status: "completed")}
            />
          </nav>
        </header>

        <.active_run_card
          :for={migration <- @active}
          migration={migration}
          now={@now}
          can={@can}
          detail_path={path(assigns, m: migration.timestamp)}
        />

        <div class="h:mb-3 h:flex h:flex-wrap h:items-center h:justify-between h:gap-3">
          <nav class="h:inline-flex h:rounded-[10px] h:border h:border-line h:bg-muted h:p-[3px]">
            <.link
              :for={filter <- ~w(incomplete running failed completed all)}
              patch={path(assigns, status: filter)}
              class={[
                "h:inline-flex h:items-center h:gap-1.5 h:rounded-lg h:px-3 h:py-1.5 h:font-medium",
                if(filter == @filter,
                  do: "h:bg-surface h:text-fg h:shadow-card",
                  else: "h:text-fg-2 h:hover:text-fg"
                )
              ]}
            >
              {String.capitalize(filter)}
              <span class="h:min-w-5 h:rounded-full h:bg-line h:px-1.5 h:text-center h:text-[11px] h:font-semibold h:text-fg-2 h:tabular-nums">
                {@counts[String.to_existing_atom(filter)]}
              </span>
            </.link>
          </nav>
          <form
            id="heron-search"
            class="h:relative h:w-80 h:max-w-full"
            phx-change="search"
            phx-submit="search"
            role="search"
          >
            <.icon
              name="search"
              class="h:pointer-events-none h:absolute h:top-1/2 h:left-3 h:size-4 h:-translate-y-1/2 h:text-fg-3"
            />
            <input
              type="search"
              name="q"
              value={@query}
              placeholder="Search by name, timestamp or description"
              phx-debounce="250"
              autocomplete="off"
              aria-label="Search migrations"
              class="h:h-9 h:w-full h:rounded-lg h:border h:border-line-strong h:bg-surface h:pr-3 h:pl-9 h:text-fg h:shadow-card h:outline-none h:placeholder:text-fg-3 h:focus:border-accent h:focus:ring-3 h:focus:ring-accent-soft"
            />
          </form>
        </div>

        <section class={[card_class(), "h:overflow-hidden"]}>
          <div class={[
            row_grid_class(),
            "h:hidden h:h-10 h:border-b h:border-line h:bg-muted h:text-xs h:font-semibold h:text-fg-2 h:xl:grid"
          ]}>
            <div>Migration</div>
            <div>Status</div>
            <div>Progress</div>
            <div>Last activity</div>
            <div class="h:text-right">Actions</div>
          </div>
          <.migration_row
            :for={migration <- @migrations}
            migration={migration}
            now={@now}
            selected={migration.timestamp == @selected_ts}
            detail_path={path(assigns, m: migration.timestamp)}
            dry_running={@dry_runs[migration.timestamp] == :running}
            can={@can}
          />
          <.empty
            :if={@migrations == [] and @all == []}
            title="No migrations yet"
            body="Generate one with mix heron.gen.migration."
          />
          <.empty
            :if={@migrations == [] and @all != []}
            title="Nothing matches"
            body="Try another filter or search."
          />
        </section>

        <.drawer
          :if={@selected}
          migration={@selected}
          runs={@selected_runs}
          logs={@selected_logs}
          dry_run={@dry_runs[@selected.timestamp]}
          now={@now}
          close_path={path(assigns, m: nil)}
          path_for={&path(assigns, m: &1)}
          escape_closes={is_nil(@confirmation)}
          dry_running={@dry_runs[@selected.timestamp] == :running}
          can={@can}
        />

        <.confirm_dialog :if={@confirmation} confirmation={@confirmation} />
        <.toast :if={@notice} notice={@notice} />
      </div>
      """
    end

    attr(:label, :string, required: true)
    attr(:value, :integer, required: true)
    attr(:tone, :atom, required: true)
    attr(:path, :string, required: true)

    defp stat(assigns) do
      ~H"""
      <.link
        patch={@path}
        class={[card_class(), "h:flex h:min-w-26 h:flex-col h:px-3.5 h:py-2.5 h:hover:border-line-strong"]}
      >
        <span class={[
          "h:text-xl h:font-semibold h:tabular-nums",
          @value > 0 && stat_tone_class(@tone)
        ]}>
          {@value}
        </span>
        <span class="h:text-xs h:text-fg-2">{@label}</span>
      </.link>
      """
    end

    defp stat_tone_class(:running), do: "h:text-info"
    defp stat_tone_class(:failed), do: "h:text-danger"
    defp stat_tone_class(:stopped), do: "h:text-warning"
    defp stat_tone_class(:completed), do: "h:text-success"

    @impl Phoenix.LiveView
    def handle_event("search", %{"q" => query}, socket) do
      {:noreply, push_patch(socket, to: path(socket.assigns, q: String.trim(query)))}
    end

    def handle_event("dismiss_notice", _params, socket), do: {:noreply, assign(socket, notice: nil)}

    def handle_event("confirm", %{"action" => action} = params, socket) when action in ~w(stop revert rerun) do
      authorize(socket, permission(action), fn ->
        case confirmation(socket, action, params) do
          %{} = confirmation -> {:noreply, assign(socket, confirmation: confirmation)}
          nil -> notify(socket, :error, "Unknown migration.")
        end
      end)
    end

    def handle_event("cancel_confirm", _params, socket), do: {:noreply, assign(socket, confirmation: nil)}

    def handle_event("confirmed", _params, %{assigns: %{confirmation: %{event: event, params: params}}} = socket) do
      handle_event(event, params, assign(socket, confirmation: nil))
    end

    def handle_event("confirmed", _params, socket), do: {:noreply, socket}

    def handle_event("start", %{"timestamp" => ts}, socket) do
      with_migration(socket, :start, ts, &Heron.start/1)
    end

    def handle_event("revert", %{"timestamp" => ts} = params, socket) do
      opts = if params["allow_irreversible_dependents"] == "true", do: [allow_irreversible_dependents: true], else: []

      authorize(socket, :revert, fn ->
        case find(socket, ts) do
          %{module: module, name: name} ->
            case Heron.revert(module, opts) do
              {:error, {:dependents_not_reversible, names}} ->
                {:noreply, assign(socket, confirmation: irreversible_confirmation(ts, name, names))}

              result ->
                socket |> report(name, :revert, result) |> load() |> noreply()
            end

          nil ->
            notify(socket, :error, "Unknown migration.")
        end
      end)
    end

    def handle_event("dry_run", %{"timestamp" => ts}, socket) do
      authorize(socket, :dry_run, fn ->
        case {find(socket, ts), socket.assigns.dry_runs[ts]} do
          {%{}, :running} ->
            {:noreply, socket}

          {%{module: module}, _previous} ->
            socket
            |> update(:dry_runs, &Map.put(&1, ts, :running))
            |> start_async({:dry_run, ts}, fn -> safe_dry_run(module) end)
            |> push_patch(to: path(socket.assigns, m: ts))
            |> noreply()

          {nil, _previous} ->
            notify(socket, :error, "Unknown migration.")
        end
      end)
    end

    def handle_event("stop", %{"run_id" => run_id}, socket) do
      with_run(socket, :stop, run_id, &Heron.stop_run/1)
    end

    def handle_event("resume", %{"run_id" => run_id}, socket) do
      with_run(socket, :resume, run_id, &Heron.resume/1)
    end

    @impl Phoenix.LiveView
    # A preview shows production data, so it's shown only if the user may still see it now.
    def handle_async({:dry_run, ts}, result, socket) do
      %{resolver: resolver} = socket.assigns
      user = current_user(socket)

      cond do
        not resolver.can?(user, :view) -> {:noreply, revoke(socket)}
        not resolver.can?(user, :dry_run) -> {:noreply, update(socket, :dry_runs, &Map.delete(&1, ts))}
        true -> {:noreply, update(socket, :dry_runs, &Map.put(&1, ts, dry_run_outcome(result)))}
      end
    end

    @impl Phoenix.LiveView
    def handle_info(:poll, socket) do
      socket = load(socket)
      schedule_poll(socket)
      {:noreply, socket}
    end

    def handle_info({event, _run_id, _payload}, socket) when is_atom(event), do: {:noreply, load(socket)}

    defp schedule_poll(socket) do
      Process.send_after(
        self(),
        :poll,
        if(socket.assigns[:active] in [nil, []], do: @idle_poll_ms, else: @active_poll_ms)
      )
    end

    # Resolved again for every action and refresh, so revoking a user's access takes effect on a
    # dashboard that's already open.
    defp current_user(%{assigns: %{resolver: resolver, session: session}} = socket),
      do: resolver.resolve_user(session, socket)

    defp authorize(socket, action, fun) do
      %{resolver: resolver} = socket.assigns
      user = current_user(socket)

      cond do
        not resolver.can?(user, :view) -> {:noreply, revoke(socket)}
        not resolver.can?(user, action) -> notify(socket, :error, "You are not allowed to #{action} migrations.")
        true -> fun.()
      end
    end

    defp with_migration(socket, action, ts, fun) do
      authorize(socket, action, fn ->
        case find(socket, ts) do
          %{module: module, name: name} -> socket |> report(name, action, fun.(module)) |> load() |> noreply()
          nil -> notify(socket, :error, "Unknown migration.")
        end
      end)
    end

    defp with_run(socket, action, run_id, fun) do
      authorize(socket, action, fn ->
        case Heron.get_run(run_id) do
          %Run{} = run -> socket |> report(run.migration_name, action, fun.(run)) |> load() |> noreply()
          nil -> notify(socket, :error, "Unknown run.")
        end
      end)
    end

    defp noreply(socket), do: {:noreply, socket}

    defp permission("stop"), do: :stop
    defp permission("revert"), do: :revert
    defp permission("rerun"), do: :start

    defp confirmation(_socket, "stop", %{"run_id" => run_id}) do
      case Heron.get_run(run_id) do
        %Run{} = run ->
          %{
            event: "stop",
            params: %{"run_id" => to_string(run.id)},
            title: "Stop #{run.migration_name}?",
            body: "The batch in progress is interrupted. You can resume the run later.",
            label: "Stop",
            variant: :danger
          }

        nil ->
          nil
      end
    end

    defp confirmation(socket, "revert", %{"timestamp" => ts}) do
      with %{name: name} <- find(socket, ts) do
        %{
          event: "revert",
          params: %{"timestamp" => ts},
          title: "Revert #{name}?",
          body: "This undoes the changes it made to the records it migrated.",
          label: "Revert",
          variant: :danger
        }
      end
    end

    defp confirmation(socket, "rerun", %{"timestamp" => ts}) do
      with %{name: name} <- find(socket, ts) do
        %{
          event: "start",
          params: %{"timestamp" => ts},
          title: "Run #{name} again?",
          body: "It runs from the beginning over every record its query returns.",
          label: "Rerun",
          variant: :primary
        }
      end
    end

    defp confirmation(_socket, _action, _params), do: nil

    defp irreversible_confirmation(ts, name, names) do
      %{
        event: "revert",
        params: %{"timestamp" => ts, "allow_irreversible_dependents" => "true"},
        title: "Revert #{name} anyway?",
        body:
          "#{Enum.join(names, ", ")} can't be reverted and #{if length(names) == 1, do: "depends", else: "depend"} " <>
            "on #{name}. Their changes stay in place on top of the reverted data.",
        label: "Revert anyway",
        variant: :danger
      }
    end

    defp dry_run_outcome({:ok, result}), do: result
    defp dry_run_outcome({:exit, reason}), do: {:error, {:crashed, "exit: #{inspect(reason)}"}}

    defp safe_dry_run(module) do
      Heron.dry_run(module, budget_ms: module.query_timeout_ms())
    rescue
      error -> {:error, {:crashed, Exception.message(error)}}
    catch
      kind, reason when kind in [:exit, :throw] -> {:error, {:crashed, "#{kind}: #{inspect(reason)}"}}
    end

    defp notify(socket, tone, message), do: {:noreply, assign(socket, notice: %{tone: tone, message: message})}

    @verbs %{start: "Started", stop: "Stopped", resume: "Resumed", revert: "Reverting"}

    defp report(socket, name, action, {:ok, _}),
      do: assign(socket, notice: %{tone: :info, message: "#{@verbs[action]} #{name}."})

    defp report(socket, name, action, {:error, reason}),
      do: assign(socket, notice: %{tone: :error, message: "Could not #{action} #{name}: #{describe_error(reason)}."})

    defp describe_error({:dependencies_incomplete, names}), do: "waiting on #{Enum.join(names, ", ")}"
    defp describe_error({:dependents_not_reverted, names}), do: "revert #{Enum.join(names, ", ")} first"
    defp describe_error(:superseded), do: "a newer run exists"
    defp describe_error(reason) when is_atom(reason), do: reason |> Atom.to_string() |> String.replace("_", " ")
    defp describe_error(reason), do: Heron.friendly_count_error_message(reason)

    defp find(socket, ts), do: Enum.find(socket.assigns[:all] || [], &(&1.timestamp == ts))

    @actions [:start, :stop, :resume, :revert, :dry_run]

    defp load(socket) do
      user = current_user(socket)

      if socket.assigns.resolver.can?(user, :view) do
        socket |> assign(allowed?: true) |> load_permissions(user) |> load_allowed()
      else
        revoke(socket)
      end
    end

    # Actions the user may take now, so the page only offers those, and previews of production data
    # are dropped once the user may no longer dry-run.
    defp load_permissions(socket, user) do
      can = MapSet.new(Enum.filter(@actions, &socket.assigns.resolver.can?(user, &1)))
      dry_runs = if :dry_run in can, do: socket.assigns.dry_runs, else: %{}
      assign(socket, can: can, dry_runs: dry_runs)
    end

    defp revoke(socket) do
      assign(socket,
        allowed?: false,
        all: [],
        migrations: [],
        active: [],
        counts: counts([]),
        selected: nil,
        selected_runs: [],
        selected_logs: [],
        dry_runs: %{},
        can: MapSet.new(),
        confirmation: nil,
        notice: nil
      )
    end

    defp load_allowed(socket) do
      all = Enum.reverse(Heron.list_migrations())
      %{filter: filter, query: query, selected_ts: selected_ts} = socket.assigns
      selected = selected_ts && Enum.find(all, &(&1.timestamp == selected_ts))

      socket
      |> assign(
        now: DateTime.utc_now(),
        all: all,
        active: Enum.filter(all, &active?/1),
        counts: counts(all),
        migrations: Enum.filter(all, &(in_filter?(&1, filter) and matches?(&1, query))),
        selected: selected
      )
      |> load_selected(selected)
    end

    defp load_selected(socket, nil), do: assign(socket, selected_runs: [], selected_logs: [])

    defp load_selected(socket, migration) do
      runs = Heron.list_runs(%{migration_timestamp: migration.timestamp, limit: @history_limit})

      logs =
        case migration.latest_run do
          %Run{} = run -> Heron.list_log_entries(run, @log_limit)
          nil -> []
        end

      assign(socket, selected_runs: runs, selected_logs: logs)
    end

    defp counts(all) do
      %{
        incomplete: Enum.count(all, &in_filter?(&1, "incomplete")),
        running: Enum.count(all, &in_filter?(&1, "running")),
        failed: Enum.count(all, &in_filter?(&1, "failed")),
        completed: Enum.count(all, &in_filter?(&1, "completed")),
        all: length(all)
      }
    end

    defp in_filter?(_migration, "all"), do: true
    defp in_filter?(migration, "running"), do: active?(migration)
    defp in_filter?(migration, "failed"), do: state(migration) in [:failed, :revert_failed, :broken]
    defp in_filter?(migration, filter), do: Atom.to_string(migration.bucket_state) == filter

    defp matches?(_migration, ""), do: true

    defp matches?(migration, query) do
      query = String.downcase(query)

      fields = [migration.name, migration.timestamp, migration.description]
      fields = if Config.show_owner?(), do: [migration.owner | fields], else: fields

      Enum.any?(fields, fn text ->
        text |> to_string() |> String.downcase() |> String.contains?(query)
      end)
    end

    defp path(assigns, changes) do
      params =
        %{"status" => assigns.filter, "q" => assigns.query, "m" => assigns.selected_ts}
        |> Map.merge(Map.new(changes, fn {key, value} -> {Atom.to_string(key), value} end))
        |> Enum.reject(fn {key, value} -> value in [nil, ""] or {key, value} == {"status", "incomplete"} end)
        |> Enum.sort()

      base = assigns.base_path || ""
      if params == [], do: base, else: base <> "?" <> URI.encode_query(params)
    end
  end
end
