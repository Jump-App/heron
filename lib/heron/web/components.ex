if Code.ensure_loaded?(Phoenix.LiveView) do
  defmodule Heron.Web.Components do
    @moduledoc false

    use Phoenix.Component

    alias Heron.Config
    alias Heron.Run
    alias Phoenix.LiveView.JS

    @external_resource Path.join([__DIR__, "../../../priv/static/heron.css"])
    @css File.read!(Path.join([__DIR__, "../../../priv/static/heron.css"]))

    @active [:pending, :running]

    @doc false
    def state(%{broken: message, latest_run: %Run{status: status}} = migration)
        when is_binary(message) and status in @active,
        do: state(%{migration | broken: nil})

    def state(%{broken: message}) when is_binary(message), do: :broken
    def state(%{skipped: true}), do: :skipped
    def state(%{latest_run: nil} = migration), do: if(waiting?(migration), do: :waiting, else: :not_started)
    def state(%{latest_run: %Run{direction: :reverse, status: :completed}}), do: :reverted
    def state(%{latest_run: %Run{direction: :reverse, status: status}}) when status in @active, do: :reverting
    def state(%{latest_run: %Run{direction: :reverse, status: :failed}}), do: :revert_failed
    def state(%{latest_run: %Run{direction: :reverse, status: :stopped}}), do: :revert_stopped
    def state(%{latest_run: %Run{status: status}}), do: status

    defp waiting?(migration), do: Enum.any?(migration.dependencies, &(!Map.get(&1, :applied, false)))

    @doc false
    def active?(%{latest_run: %Run{status: status}}), do: status in @active
    def active?(_migration), do: false

    @doc false
    def resumable?(%{latest_run: %Run{status: status}}), do: status in [:failed, :stopped]
    def resumable?(_migration), do: false

    @doc false
    def rerunnable?(migration), do: migration.rerunnable and migration.applied and not migration.skipped

    @doc false
    def revertable?(%{reversible: true, latest_run: %Run{direction: :forward, status: status}}),
      do: status in [:completed, :stopped, :failed]

    def revertable?(_migration), do: false

    @labels %{
      not_started: {"Not started", "gray"},
      waiting: {"Waiting on dependencies", "amber"},
      skipped: {"Skipped", "gray"},
      pending: {"Pending", "blue"},
      running: {"Running", "blue"},
      completed: {"Completed", "green"},
      failed: {"Failed", "red"},
      stopped: {"Stopped", "amber"},
      reverting: {"Reverting", "violet"},
      reverted: {"Reverted", "violet"},
      revert_failed: {"Revert failed", "red"},
      revert_stopped: {"Revert stopped", "amber"},
      preview_failed: {"Dry run failed", "red"},
      broken: {"Broken", "red"}
    }

    @doc false
    def label(state), do: @labels |> Map.get(state, {Phoenix.Naming.humanize(state), "gray"}) |> elem(0)

    @doc false
    def tone(state), do: @labels |> Map.get(state, {nil, "gray"}) |> elem(1)

    @doc false
    def done(%Run{} = run), do: max(run.records_processed - run.records_baseline, 0)

    @doc false
    def percent(%Run{status: :completed}), do: 100

    def percent(%Run{total_count: total} = run) when is_integer(total) and total > 0,
      do: min(round(done(run) * 100 / total), 100)

    def percent(%Run{total_count: 0}), do: 100
    def percent(_run), do: nil

    @doc false
    def rate(%Run{started_at: %DateTime{} = started_at} = run, now) do
      seconds = DateTime.diff(run.completed_at || now, started_at, :millisecond) / 1000
      if seconds > 1, do: done(run) / seconds
    end

    def rate(_run, _now), do: nil

    @doc false
    def eta(%Run{total_count: total} = run, now) when is_integer(total) do
      case rate(run, now) do
        rate when is_float(rate) and rate > 0 -> round(max(total - done(run), 0) / rate)
        _ -> nil
      end
    end

    def eta(_run, _now), do: nil

    @doc false
    def duration(nil), do: "—"
    def duration(seconds) when seconds < 60, do: "#{seconds}s"
    def duration(seconds) when seconds < 3600, do: "#{div(seconds, 60)}m #{rem(seconds, 60)}s"
    def duration(seconds), do: "#{div(seconds, 3600)}h #{div(rem(seconds, 3600), 60)}m"

    @doc false
    def elapsed(%Run{started_at: %DateTime{} = started_at} = run, now),
      do: duration(max(DateTime.diff(run.completed_at || now, started_at), 0))

    def elapsed(_run, _now), do: "—"

    @doc false
    def ago(nil, _now), do: "—"

    def ago(%DateTime{} = at, now) do
      case DateTime.diff(now, at) do
        s when s < 45 -> "just now"
        s when s < 3600 -> "#{max(div(s, 60), 1)}m ago"
        s when s < 86_400 -> "#{div(s, 3600)}h ago"
        s when s < 30 * 86_400 -> "#{div(s, 86_400)}d ago"
        _ -> Calendar.strftime(at, "%b %-d, %Y")
      end
    end

    @doc false
    def number(nil), do: "—"

    def number(n) when is_integer(n) do
      n
      |> Integer.to_string()
      |> String.reverse()
      |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
      |> String.reverse()
    end

    def number(n) when is_float(n) and n >= 10, do: n |> round() |> number()
    def number(n) when is_float(n), do: :erlang.float_to_binary(n, decimals: 1)

    @doc false
    def timestamp(nil), do: "—"
    def timestamp(%DateTime{} = at), do: Calendar.strftime(at, "%Y-%m-%d %H:%M:%S UTC")

    # Literal strings, so Tailwind finds them when building heron.css.

    @doc false
    def button_class(variant \\ :secondary)

    def button_class(variant) do
      [
        "h:inline-flex h:h-8 h:items-center h:justify-center h:gap-1.5 h:whitespace-nowrap h:rounded-lg h:border h:px-3",
        "h:text-[13px] h:font-semibold h:leading-none h:shadow-card h:transition-colors",
        "h:focus-visible:outline-2 h:focus-visible:outline-offset-2 h:focus-visible:outline-accent",
        "h:disabled:cursor-not-allowed h:disabled:opacity-50",
        variant_class(variant)
      ]
    end

    defp variant_class(:primary),
      do: "h:border-accent h:bg-accent h:text-white h:hover:border-accent-hover h:hover:bg-accent-hover"

    defp variant_class(:danger),
      do: "h:border-line-strong h:bg-surface h:text-danger h:hover:border-danger h:hover:bg-danger-soft"

    defp variant_class(:ghost),
      do: "h:border-transparent h:bg-transparent h:text-fg-2 h:shadow-none h:hover:bg-muted h:hover:text-fg"

    defp variant_class(:secondary), do: "h:border-line-strong h:bg-surface h:text-fg h:hover:bg-muted"

    @doc false
    def pill_class(state) do
      [
        "h:inline-flex h:items-center h:gap-1.5 h:whitespace-nowrap h:rounded-full h:py-0.5 h:pr-2.5 h:pl-2 h:text-xs h:font-semibold",
        tone_class(tone(state))
      ]
    end

    defp tone_class("gray"), do: "h:bg-neutral-soft h:text-neutral"
    defp tone_class("blue"), do: "h:bg-info-soft h:text-info"
    defp tone_class("green"), do: "h:bg-success-soft h:text-success"
    defp tone_class("red"), do: "h:bg-danger-soft h:text-danger"
    defp tone_class("amber"), do: "h:bg-warning-soft h:text-warning"
    defp tone_class("violet"), do: "h:bg-revert-soft h:text-revert"

    defp bar_class(%Run{status: :completed}), do: "h:bg-success"
    defp bar_class(%Run{status: :failed}), do: "h:bg-danger"
    defp bar_class(%Run{status: :stopped}), do: "h:bg-warning"
    defp bar_class(%Run{direction: :reverse}), do: "h:bg-revert"
    defp bar_class(_run), do: "h:bg-info"

    @doc false
    def card_class, do: "h:rounded-xl h:border h:border-line h:bg-surface h:shadow-card"

    @doc false
    def row_grid_class,
      do:
        "h:grid h:grid-cols-1 h:gap-3 h:px-5 h:xl:grid-cols-[minmax(0,1fr)_150px_190px_120px_236px] h:xl:items-center h:xl:gap-4"

    attr(:nonce, :string, default: nil)

    def styles(assigns) do
      nonce =
        if assigns.nonce, do: Phoenix.HTML.attributes_escape(nonce: assigns.nonce) |> Phoenix.HTML.safe_to_string()

      assigns = assign(assigns, :tag, "<style#{nonce}>" <> @css <> "</style>")

      ~H"""
      {Phoenix.HTML.raw(@tag)}
      """
    end

    attr(:state, :atom, required: true)

    def status_pill(assigns) do
      ~H"""
      <span class={pill_class(@state)}>
        <span class={[
          "h:size-1.5 h:rounded-full h:bg-current",
          @state in [:running, :pending, :reverting] && "h:animate-pulse"
        ]} />
        {label(@state)}
      </span>
      """
    end

    attr(:run, Run, required: true)
    attr(:small, :boolean, default: false)

    def progress_bar(assigns) do
      assigns =
        assign(assigns,
          percent: percent(assigns.run),
          indeterminate: is_nil(percent(assigns.run)) and assigns.run.status in [:pending, :running]
        )

      ~H"""
      <div class="h:flex h:items-center h:gap-2.5">
        <div class={[
          "h:relative h:flex-1 h:overflow-hidden h:rounded-full h:bg-muted",
          if(@small, do: "h:h-1.5", else: "h:h-2")
        ]}>
          <div
            :if={@percent || @indeterminate}
            class={[
              "h:h-full h:rounded-full h:transition-[width] h:duration-500",
              bar_class(@run),
              @percent && "h:w-[#{@percent}%]",
              @indeterminate && "h:w-2/5 h:animate-heron-slide"
            ]}
          />
        </div>
        <span class="h:min-w-10 h:text-right h:text-xs h:text-fg-2 h:tabular-nums">
          {if @percent, do: "#{@percent}%", else: number(done(@run))}
        </span>
      </div>
      """
    end

    attr(:migration, :map, required: true)
    attr(:now, DateTime, required: true)
    attr(:detail_path, :string, required: true)
    attr(:can, MapSet, required: true)

    def active_run_card(assigns) do
      assigns = assign(assigns, :run, assigns.migration.latest_run)

      ~H"""
      <section
        class={[card_class(), "h:mb-4 h:border-l-[3px] h:px-5 h:py-[18px]", border_class(@run)]}
        data-qa="heron-active-run"
      >
        <div class="h:mb-3.5 h:flex h:items-center h:justify-between h:gap-4">
          <div>
            <div class="h:text-[11px] h:font-semibold h:tracking-wider h:text-fg-3 h:uppercase">
              {if @run.direction == :reverse, do: "Reverting now", else: "Running now"}
            </div>
            <div class="h:mt-0.5 h:flex h:flex-wrap h:items-center h:gap-2.5 h:text-[15px] h:font-semibold">
              <.link patch={@detail_path} class="h:text-fg h:hover:text-accent">{@migration.name}</.link>
              <span class="h:font-mono h:text-xs h:font-normal h:text-fg-3">{@migration.timestamp}</span>
              <.status_pill state={state(@migration)} />
            </div>
          </div>
          <button
            :if={:stop in @can}
            class={button_class(:danger)}
            phx-click="confirm"
            phx-value-action="stop"
            phx-value-run_id={@run.id}
          >
            Stop
          </button>
        </div>
        <.progress_bar run={@run} />
        <div class="h:mt-3.5 h:grid h:grid-cols-2 h:gap-3 h:sm:grid-cols-3 h:lg:grid-cols-5">
          <.metric label="Records">
            {number(done(@run))}{if @run.total_count, do: " / #{number(@run.total_count)}"}
          </.metric>
          <.metric label="Batches">{number(@run.batches_processed)}</.metric>
          <.metric label="Rate">{if rate = rate(@run, @now), do: "#{number(rate)}/s", else: "—"}</.metric>
          <.metric label="Elapsed">{elapsed(@run, @now)}</.metric>
          <.metric label="Remaining">{duration(eta(@run, @now))}</.metric>
        </div>
      </section>
      """
    end

    defp border_class(%Run{direction: :reverse}), do: "h:border-l-revert"
    defp border_class(_run), do: "h:border-l-info"

    attr(:label, :string, required: true)
    slot(:inner_block, required: true)

    defp metric(assigns) do
      ~H"""
      <div>
        <div class="h:text-xs h:text-fg-2">{@label}</div>
        <div class="h:text-[15px] h:font-semibold h:tabular-nums">{render_slot(@inner_block)}</div>
      </div>
      """
    end

    attr(:migration, :map, required: true)
    attr(:now, DateTime, required: true)
    attr(:selected, :boolean, default: false)
    attr(:detail_path, :string, required: true)
    attr(:dry_running, :boolean, default: false)
    attr(:can, MapSet, required: true)

    def migration_row(assigns) do
      assigns = assign(assigns, :run, assigns.migration.latest_run)

      ~H"""
      <div
        class={[
          row_grid_class(),
          "h:cursor-pointer h:border-b h:border-line h:py-3.5 h:transition-colors h:last:border-b-0",
          if(@selected, do: "h:bg-accent-soft", else: "h:hover:bg-muted")
        ]}
        data-qa={"heron-migration-#{@migration.timestamp}"}
        phx-click={JS.patch(@detail_path)}
      >
        <div class="h:min-w-0">
          <div class="h:flex h:flex-wrap h:items-baseline h:gap-2 h:font-semibold">
            <.link patch={@detail_path} class="h:text-fg h:hover:text-accent">{@migration.name}</.link>
            <span class="h:font-mono h:text-xs h:font-normal h:text-fg-3">{@migration.timestamp}</span>
          </div>
          <p class="h:mt-0.5 h:line-clamp-2 h:text-[13px] h:text-fg-2">{@migration.description}</p>
          <p :if={show_owner?(@migration)} class="h:mt-0.5 h:text-xs h:text-fg-3" data-qa="heron-owner">
            Owner: {@migration.owner}
          </p>
          <p :if={@migration.broken} class="h:mt-1 h:line-clamp-2 h:text-[13px] h:text-danger" data-qa="heron-broken">
            {@migration.broken}
          </p>
          <.tags migration={@migration} />
        </div>
        <div><.status_pill state={state(@migration)} /></div>
        <div>
          <%= if @run do %>
            <.progress_bar run={@run} small />
            <div class="h:mt-1 h:text-xs h:text-fg-3 h:tabular-nums">
              {number(done(@run))}{if @run.total_count, do: " / #{number(@run.total_count)}"} records
            </div>
          <% else %>
            <span class="h:text-fg-3">—</span>
          <% end %>
        </div>
        <div class="h:text-fg-2">{ago(@run && (@run.completed_at || @run.updated_at), @now)}</div>
        <div class="h:flex h:flex-wrap h:gap-1.5 h:xl:justify-end">
          <.actions migration={@migration} dry_running={@dry_running} can={@can} />
        </div>
      </div>
      """
    end

    attr(:migration, :map, required: true)

    defp tags(assigns) do
      ~H"""
      <div class="h:mt-2 h:flex h:flex-wrap h:gap-1.5">
        <span :if={@migration.strategy} class={tag_class()}>{@migration.strategy}</span>
        <span :if={@migration.reversible} class={tag_class()}>reversible</span>
        <span :if={@migration.rerunnable} class={tag_class()}>rerunnable</span>
        <span :if={@migration.start_window} class={tag_class()}>
          starts in {@migration.start_window} window
        </span>
        <span
          :for={dep <- pending_dependencies(@migration)}
          class={[tag_class(), "h:border-transparent h:bg-warning-soft h:text-warning"]}
        >
          needs {dep.name}
        </span>
      </div>
      """
    end

    defp tag_class,
      do:
        "h:inline-flex h:items-center h:whitespace-nowrap h:rounded-md h:border h:border-line h:px-1.5 h:py-px h:text-[11px] h:font-medium h:text-fg-2"

    defp pending_dependencies(migration), do: Enum.reject(migration.dependencies, &Map.get(&1, :applied, false))

    attr(:migration, :map, required: true)
    attr(:dry_running, :boolean, default: false)
    attr(:can, MapSet, required: true)

    def actions(assigns) do
      ~H"""
      <button
        :if={:start in @can and @migration.startable and not resumable?(@migration)}
        class={button_class(:primary)}
        phx-click="start"
        phx-value-timestamp={@migration.timestamp}
      >
        Start
      </button>
      <button
        :if={:start in @can and rerunnable?(@migration) and not active?(@migration)}
        class={button_class(:primary)}
        phx-click="confirm"
        phx-value-action="rerun"
        phx-value-timestamp={@migration.timestamp}
      >
        Rerun
      </button>
      <button
        :if={:resume in @can and resumable?(@migration)}
        class={button_class(:primary)}
        phx-click="resume"
        phx-value-run_id={@migration.latest_run.id}
      >
        Resume
      </button>
      <button
        :if={:stop in @can and active?(@migration)}
        class={button_class(:danger)}
        phx-click="confirm"
        phx-value-action="stop"
        phx-value-run_id={@migration.latest_run.id}
      >
        Stop
      </button>
      <button
        :if={:revert in @can and revertable?(@migration)}
        class={button_class(:danger)}
        phx-click="confirm"
        phx-value-action="revert"
        phx-value-timestamp={@migration.timestamp}
      >
        Revert
      </button>
      <button
        :if={:dry_run in @can and !@migration.skipped and is_nil(@migration.broken)}
        class={button_class()}
        phx-click="dry_run"
        phx-value-timestamp={@migration.timestamp}
        disabled={@dry_running}
      >
        {if @dry_running, do: "Running…", else: "Dry run"}
      </button>
      """
    end

    attr(:title, :string, required: true)
    attr(:body, :string, default: nil)

    def empty(assigns) do
      ~H"""
      <div class="h:px-6 h:py-14 h:text-center h:text-fg-2">
        <div class="h:mb-1 h:font-semibold h:text-fg">{@title}</div>
        <div :if={@body}>{@body}</div>
      </div>
      """
    end

    attr(:confirmation, :map, required: true)

    def confirm_dialog(assigns) do
      ~H"""
      <div class="h:fixed h:inset-0 h:z-60 h:bg-black/35" phx-click="cancel_confirm" aria-hidden="true"></div>
      <div
        id="heron-confirm"
        role="alertdialog"
        aria-modal="true"
        aria-labelledby="heron-confirm-title"
        aria-describedby="heron-confirm-body"
        data-qa="heron-confirm"
        class="h:fixed h:top-1/2 h:left-1/2 h:z-70 h:w-[min(440px,calc(100vw-2rem))] h:-translate-x-1/2 h:-translate-y-1/2 h:rounded-xl h:border h:border-line h:bg-surface h:p-5 h:shadow-float"
        phx-window-keydown="cancel_confirm"
        phx-key="Escape"
      >
        <h2 id="heron-confirm-title" class="h:text-base h:font-semibold">{@confirmation.title}</h2>
        <p id="heron-confirm-body" class="h:mt-1.5 h:text-fg-2">{@confirmation.body}</p>
        <div class="h:mt-5 h:flex h:justify-end h:gap-2">
          <button class={button_class()} phx-click="cancel_confirm" phx-mounted={JS.focus()}>Cancel</button>
          <button class={button_class(@confirmation.variant)} phx-click="confirmed">{@confirmation.label}</button>
        </div>
      </div>
      """
    end

    attr(:notice, :map, required: true)

    def toast(assigns) do
      ~H"""
      <div
        class={[
          "h:fixed h:right-6 h:bottom-6 h:z-60 h:flex h:max-w-md h:items-start h:gap-3 h:rounded-xl h:border h:border-l-[3px]",
          "h:border-line h:bg-surface h:px-3.5 h:py-3 h:shadow-float",
          if(@notice.tone == :error, do: "h:border-l-danger", else: "h:border-l-accent")
        ]}
        role="status"
        data-qa="heron-notice"
      >
        <div class="h:flex-1">{@notice.message}</div>
        <button class={button_class(:ghost)} phx-click="dismiss_notice" aria-label="Dismiss">
          <.icon name="x" />
        </button>
      </div>
      """
    end

    attr(:name, :string, required: true)
    attr(:class, :string, default: "h:size-3.5")

    def icon(%{name: "x"} = assigns) do
      ~H"""
      <svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.8" class={@class}>
        <path d="M5 5l10 10M15 5L5 15" stroke-linecap="round" />
      </svg>
      """
    end

    def icon(%{name: "search"} = assigns) do
      ~H"""
      <svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.8" class={@class}>
        <circle cx="9" cy="9" r="6" /><path d="M13.5 13.5L17 17" stroke-linecap="round" />
      </svg>
      """
    end

    attr(:migration, :map, required: true)
    attr(:runs, :list, required: true)
    attr(:logs, :list, required: true)
    attr(:dry_run, :any, default: nil)
    attr(:now, DateTime, required: true)
    attr(:close_path, :string, required: true)
    attr(:path_for, :any, required: true)
    attr(:escape_closes, :boolean, default: true)
    attr(:dry_running, :boolean, default: false)
    attr(:can, MapSet, required: true)

    def drawer(assigns) do
      assigns = assign(assigns, :run, assigns.migration.latest_run)

      ~H"""
      <div class="h:fixed h:inset-0 h:z-40 h:bg-black/35" phx-click={JS.patch(@close_path)} aria-hidden="true"></div>
      <aside
        class="h:fixed h:inset-y-0 h:right-0 h:z-50 h:flex h:w-full h:max-w-[640px] h:flex-col h:border-l h:border-line h:bg-surface h:shadow-float"
        data-qa="heron-drawer"
        phx-window-keydown={@escape_closes && JS.patch(@close_path)}
        phx-key={@escape_closes && "Escape"}
      >
        <header class="h:flex h:items-start h:justify-between h:gap-4 h:border-b h:border-line h:px-6 h:pt-5 h:pb-4">
          <div class="h:min-w-0">
            <div class="h:font-mono h:text-xs h:text-fg-3">{@migration.timestamp}</div>
            <h2 class="h:text-lg h:font-semibold h:break-words">{@migration.name}</h2>
            <div class="h:mt-2"><.status_pill state={state(@migration)} /></div>
            <div class="h:mt-3.5 h:flex h:flex-wrap h:gap-2">
              <.actions migration={@migration} dry_running={@dry_running} can={@can} />
            </div>
          </div>
          <.link patch={@close_path} class={button_class(:ghost)} aria-label="Close"><.icon name="x" /></.link>
        </header>
        <div class="h:flex-1 h:space-y-6 h:overflow-y-auto h:px-6 h:pt-5 h:pb-8">
          <.section title="Description">
            <p class="h:whitespace-pre-wrap">{@migration.description}</p>
            <p :if={show_owner?(@migration)} class="h:mt-2 h:text-fg-2" data-qa="heron-owner">
              Owner: {@migration.owner}
            </p>
            <.tags migration={@migration} />
          </.section>

          <.section :if={@run} title="Latest run">
            <.progress_bar run={@run} />
            <dl class="h:mt-3.5 h:grid h:grid-cols-[150px_minmax(0,1fr)] h:gap-x-4 h:gap-y-2 h:tabular-nums">
              <.field label="Direction">{@run.direction}</.field>
              <.field label="Records">
                {number(done(@run))}{if @run.total_count, do: " of #{number(@run.total_count)}"}
              </.field>
              <.field label="Batches">{number(@run.batches_processed)}</.field>
              <.field label="Rate">{if rate = rate(@run, @now), do: "#{number(rate)} records/s", else: "—"}</.field>
              <.field label="Started">{timestamp(@run.started_at)}</.field>
              <.field label="Finished">{timestamp(@run.completed_at)}</.field>
              <.field label="Elapsed">{elapsed(@run, @now)}</.field>
              <.field :if={@run.cursor} label="Cursor"><span class="h:font-mono h:text-xs">{@run.cursor}</span></.field>
              <.field label="Run id"><span class="h:font-mono h:text-xs">{@run.id}</span></.field>
            </dl>
          </.section>

          <.section :if={@migration.broken} title="Can't load this migration">
            <div class={error_class()}>{@migration.broken}</div>
          </.section>

          <.section :if={@run && @run.error_message} title="Error">
            <div class={error_class()}>
              <strong :if={@run.error} class="h:block">{error_kind(@run.error)}</strong>
              {@run.error_message}
            </div>
          </.section>

          <.section :if={@migration.latest_preview_error} title="Last dry run failed">
            <div class={error_class()}>{@migration.latest_preview_error.error_message}</div>
          </.section>

          <.section :if={@dry_run} title="Dry run" qa="heron-dry-run">
            <.dry_run_result result={@dry_run} />
          </.section>

          <.section :if={@migration.dependencies != []} title="Dependencies">
            <ul class="h:flex h:flex-col h:gap-1.5">
              <li
                :for={dep <- @migration.dependencies}
                class="h:flex h:items-center h:justify-between h:gap-3 h:rounded-lg h:border h:border-line h:px-3 h:py-2"
              >
                <.link :if={dep.timestamp} patch={@path_for.(dep.timestamp)} class="h:text-accent h:hover:underline">
                  {dep.name}
                </.link>
                <span :if={!dep.timestamp}>{dep.name}</span>
                <span class={pill_class(if(Map.get(dep, :applied), do: :completed, else: :stopped))}>
                  {dependency_label(dep)}
                </span>
              </li>
            </ul>
          </.section>

          <.section :if={@logs != []} title="Log">
            <ol class="h:max-h-[360px] h:overflow-y-auto h:rounded-lg h:border h:border-line h:bg-muted h:py-2 h:font-mono h:text-xs">
              <li :for={entry <- @logs} class="h:grid h:grid-cols-[74px_54px_minmax(0,1fr)] h:gap-2.5 h:px-3 h:py-0.5">
                <span class="h:text-fg-3">{Calendar.strftime(entry.inserted_at, "%H:%M:%S")}</span>
                <span class={["h:font-semibold h:uppercase", log_level_class(entry.level)]}>{entry.level}</span>
                <span class="h:break-words h:whitespace-pre-wrap">{entry.message}</span>
              </li>
            </ol>
          </.section>

          <.section :if={length(@runs) > 1} title="Run history">
            <div class={table_wrap_class()}>
              <table class="h:w-full h:text-[13px]">
                <thead>
                  <tr>
                    <th :for={heading <- ~w(Started Direction Status Records)} class={th_class()}>{heading}</th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={run <- @runs} class="h:border-t h:border-line">
                    <td class={td_class()}>{ago(run.started_at || run.inserted_at, @now)}</td>
                    <td class={td_class()}>{run.direction}</td>
                    <td class={td_class()}><.status_pill state={state(%{latest_run: run, skipped: false})} /></td>
                    <td class={td_class()}>{number(done(run))}</td>
                  </tr>
                </tbody>
              </table>
            </div>
          </.section>
        </div>
      </aside>
      """
    end

    attr(:title, :string, required: true)
    attr(:qa, :string, default: nil)
    slot(:inner_block, required: true)

    defp section(assigns) do
      ~H"""
      <section data-qa={@qa}>
        <h3 class="h:mb-2.5 h:text-xs h:font-semibold h:tracking-wider h:text-fg-3 h:uppercase">{@title}</h3>
        {render_slot(@inner_block)}
      </section>
      """
    end

    attr(:label, :string, required: true)
    slot(:inner_block, required: true)

    defp field(assigns) do
      ~H"""
      <dt class="h:text-fg-2">{@label}</dt>
      <dd class="h:break-words">{render_slot(@inner_block)}</dd>
      """
    end

    defp error_class,
      do: "h:rounded-lg h:bg-danger-soft h:px-3.5 h:py-3 h:break-words h:whitespace-pre-wrap h:text-danger"

    defp table_wrap_class, do: "h:overflow-x-auto h:rounded-lg h:border h:border-line"
    defp th_class, do: "h:px-2.5 h:py-2 h:text-left h:text-xs h:font-semibold h:text-fg-2"
    defp td_class, do: "h:px-2.5 h:py-2 h:align-top h:tabular-nums"

    defp log_level_class(:info), do: "h:text-info"
    defp log_level_class(:warning), do: "h:text-warning"
    defp log_level_class(:error), do: "h:text-danger"

    defp error_kind(error) do
      [error["hook"], error["kind"]] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(": ")
    end

    defp dependency_label(%{known: false}), do: "unknown"
    defp dependency_label(%{status: :skipped}), do: "skipped"
    defp dependency_label(%{applied: true}), do: "completed"
    defp dependency_label(%{status: nil}), do: "not started"
    defp dependency_label(%{status: status}), do: Phoenix.Naming.humanize(status)

    attr(:result, :any, required: true)

    def dry_run_result(%{result: {:ok, result}} = assigns) do
      assigns = assign(assigns, result: result, columns: sample_columns(result.sample))

      ~H"""
      <p>
        <strong>{number(@result.total_count)}</strong>
        <span class="h:text-fg-2">records would be migrated. Showing {@result.sample_count} sampled.</span>
      </p>
      <div :if={@columns != []} class={[table_wrap_class(), "h:mt-2.5"]}>
        <table class="h:w-full h:text-[13px]">
          <thead>
            <tr>
              <th :for={column <- @columns} class={th_class()}>{column}</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={record <- Enum.take(@result.sample, 20)} class="h:border-t h:border-line">
              <td :for={column <- @columns} class={[td_class(), "h:font-mono h:text-xs"]}>
                {format_value(Map.get(record, column))}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <p :if={@columns == [] and @result.sample != []} class="h:mt-2.5 h:font-mono h:text-xs h:text-fg-2">
        {@result.sample |> Enum.take(20) |> Enum.map_join(", ", &format_value/1)}
      </p>
      """
    end

    def dry_run_result(%{result: :running} = assigns) do
      ~H"""
      <p class="h:animate-pulse h:text-fg-2">Running the dry run…</p>
      """
    end

    def dry_run_result(assigns) do
      ~H"""
      <div class={error_class()}>Dry run failed: {describe_dry_run_error(elem(@result, 1))}</div>
      """
    end

    defp sample_columns([%{} = first | _]), do: first |> Heron.Sample.columns() |> Enum.take(6)

    defp sample_columns(_sample), do: []

    defp format_value(nil), do: "—"
    defp format_value(%DateTime{} = at), do: Calendar.strftime(at, "%Y-%m-%d %H:%M")
    defp format_value(value), do: Heron.Sample.text(value)

    defp describe_dry_run_error(:timeout), do: "the query timed out"
    defp describe_dry_run_error(:unavailable), do: "the database is unavailable"
    defp describe_dry_run_error({:query_failed, message}), do: message
    defp describe_dry_run_error(:skipped), do: "the migration is skipped"
    defp describe_dry_run_error({:crashed, message}), do: message
    defp describe_dry_run_error(other), do: inspect(other)

    defp show_owner?(migration), do: Config.show_owner?() and migration.owner != nil
  end
end
