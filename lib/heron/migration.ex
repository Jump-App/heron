defmodule Heron.Migration do
  @moduledoc """
  Behaviour for data migrations: changes to rows of data, as opposed to the database's structure.

  A migration provides a query that returns the records still needing migration and a function that
  processes a batch of them. Heron handles batching, cursors, progress tracking, resumption and
  reversal.

  Each migration lives in its own file named `YYYYMMDDHHMMSS_name.ex`, under one of the configured
  `:namespaces` (see `Heron.Config`). The timestamp in the filename identifies the migration.

  ## Strategies

  The `:strategy` option controls how progress is tracked:

    - `:cursor` (default) - Heron orders records by `id` and stores the last processed `id` as the
      run's cursor. The query must return records with an `:id` field and must not add its own
      `order_by`.
    - `:backfill` - no cursor and no ordering. Heron fetches any `batch_size` records matching
      `query/1`, so each batch must change its records so they no longer match (the query is
      "consuming"). Best for large tables where `ORDER BY id` is expensive. For tables so large that
      even `count(*)` is impractical, pair it with `pre_start_count?: false`.

  ## Options

    - `:description` (required) - a human-readable summary of what the migration does.
    - `:owner` - who to contact about the migration, such as a username, for your notifiers
      (default: `nil`). Set `require_owner?: true` in Heron's config to make it required, and
      `ui: [show_owner?: true]` to show it in the dashboard (see `Heron.Config`).
    - `:strategy` - `:cursor` (default) or `:backfill`.
    - `:batch_size` - records per batch (default: `100`).
    - `:throttle_ms` - milliseconds to wait between batches (default: `100`). Must be positive, so a
      migration never saturates the database at the expense of normal traffic. A throttle of a second
      or more schedules the next batch's job that far ahead, rounded up to the second.
    - `:query_timeout_ms` - the timeout for Heron's own queries (default: `300_000`). With
      `batch_transaction?: true` it is also applied as the batch transaction's `statement_timeout`.
    - `:pre_start_count?` - whether to count the records to process before the first batch (default:
      `true`). Set to `false` when counting is impractical; the run starts with `total_count: nil`.
    - `:batch_transaction?` - whether to wrap each batch in a transaction (default: `false`).
    - `:dependencies` - migration modules that must be completed (or skipped) before this one can
      start (default: `[]`). This is the only ordering mechanism; timestamps do not imply order.
    - `:rerunnable?` - whether the migration may run again after it has completed (default: `false`).
      A rerun starts fresh, with no cursor or progress carried over.
    - `:start_window` - the name of a start window (see `Heron.StartWindow`) that must be open for
      the migration to be started automatically (default: `nil`, for any time).
    - `:max_records_factor` - how many times its starting count a run may process before it is
      failed as a runaway (default: `10`, `nil` to disable). See "Runaway protection".
    - `:batches_to_verify` - how many of a run's first batches to check with `verify/1` (default:
      `nil`). See "Verifying the first batches".

  Each option generates a callback of the same name, which a migration may override for dynamic
  values.

  ## Callbacks

  Required:

    - `query/1` - an `Ecto.Query` returning the records that still need migrating.
    - `migrate_batch/2` - processes a list of records returned by `query/1`.

  Optional:

    - `skip?/0` - return `true` to mark the migration completed without running it, e.g. for an
      environment it does not apply to.
    - `before_run/1` - called once when the run starts, before it's counted and before its first
      batch, so `query/1` sees what it stores. It may be called again if the run is
      resumed before it finished, so it must tolerate that. `run.metadata["resume"]` says whether the
      run already processed batches.
    - `after_run/1` - called after the last batch, before the run is marked completed. If the process
      dies between the two, the resumed run calls it again, so it must tolerate that.
    - `total_count/0` - the count shown before a `:cursor` run starts. Without it, a `:cursor` run
      starts with `total_count: nil`. A `:backfill` run counts `query/1` instead.
    - `reverse_total_count/0` - the same for a `:cursor` run that reverts. Without it, the revert
      starts with `total_count: nil`. A `:backfill` revert counts `reverse_query/1`.
    - `dry_run_total_count/1` - overrides the count shown by a dry run; return `nil` to skip it.
    - `reverse_query/1` and `reverse_batch/2` - make the migration reversible. See "Reversal".
    - `verify/1` - checks the records a batch just migrated. Requires `:batches_to_verify`.

  ## Idempotency

  Because `query/1` returns only *unprocessed* records:

    - restarting is safe: processed records no longer match, so they are skipped;
    - resuming is safe: `:cursor` continues after the stored cursor, `:backfill` takes the next batch;
    - progress is meaningful: counting `query/1` gives the remaining total.

  Stopping a run cancels its Oban jobs, including the one executing, which terminates the worker and
  closes its connection. **A callback can therefore be interrupted at any point, mid-statement
  included.** `query/1` must still exclude whatever an interrupted `migrate_batch/2` already
  finished, and a batch may run again, whether it was in flight when a node shut down or still
  finishing while a new job took the run over (see "Ownership" in `Heron.Jobs.RunMigration`). So
  `migrate_batch/2` must be idempotent. `batch_transaction?: true` additionally keeps an interrupted
  batch from leaving partial writes; it doesn't make running a batch twice safe.

  ## Reversal

  A migration is reversible when it implements both `reverse_query/1` and `reverse_batch/2`. A
  revert is an ordinary run whose direction is `:reverse`: it uses the same batching, cursor,
  progress and resume machinery, dispatching to the reverse callbacks. `reverse_query/1` has the same
  contract as `query/1`: it must return only records that still need reverting, so a revert is safe
  to restart. Reverts are never started automatically.

  The full set of dependency and reversal rules is documented in `Heron`.

  ## Verifying the first batches

  A migration that sets `batches_to_verify: n` has `verify/1` called after each of the run's first
  `n` batches, with the records that were passed to `migrate_batch/2`. If `verify/1` does not return
  `:ok`, the run fails. With `batch_transaction?: true`, `verify/1` runs inside the batch's
  transaction, so a failed verification also rolls the batch back.

  Failures are classified for notifiers by the *kind* of their reason (see `Heron.ErrorShape`), so
  prefer reasons like `{:error, {:missing_foo, ids}}` over bare strings.

  ## Runaway protection

  A `:backfill` migration whose `migrate_batch/2` silently skips some records never drains: the
  skipped rows still match `query/1`, so the same batch is fetched forever. To bound that, a run
  fails once it has processed more than `max_records_factor` times the records that matched when it
  started. A run that matched no records when it started counts again once records appear, and is
  bounded by that count. The check is skipped when there is no count.

  ## Examples

      defmodule MyApp.DataMigrations.BackfillFoo do
        use Heron.Migration,
          description: "Backfill foo on widgets",
          strategy: :backfill,
          batch_size: 1000

        alias MyApp.Repo

        @impl Heron.Migration
        def query(_run), do: from(w in "widgets", where: is_nil(w.foo), select: %{id: w.id})

        @impl Heron.Migration
        def migrate_batch(records, _run) do
          ids = Enum.map(records, & &1.id)
          from(w in "widgets", where: w.id in ^ids) |> Repo.update_all(set: [foo: "computed"])
          :ok
        end
      end

      defmodule MyApp.DataMigrations.SetFlag do
        use Heron.Migration,
          description: "Set the flag on every widget",
          dependencies: [MyApp.DataMigrations.BackfillFoo],
          batches_to_verify: 3

        alias MyApp.Repo

        @impl Heron.Migration
        def query(_run), do: from(w in "widgets", where: not w.flag, select: %{id: w.id})

        @impl Heron.Migration
        def migrate_batch(records, _run), do: set_flag(records, true)

        @impl Heron.Migration
        def verify(records) do
          ids = Enum.map(records, & &1.id)

          from(w in "widgets", where: w.id in ^ids and not w.flag, select: w.id)
          |> Repo.all()
          |> case do
            [] -> :ok
            unset -> {:error, {:flag_not_set, unset}}
          end
        end

        @impl Heron.Migration
        def reverse_query(_run), do: from(w in "widgets", where: w.flag, select: %{id: w.id})

        @impl Heron.Migration
        def reverse_batch(records, _run), do: set_flag(records, false)

        defp set_flag(records, value) do
          ids = Enum.map(records, & &1.id)
          from(w in "widgets", where: w.id in ^ids) |> Repo.update_all(set: [flag: value])
          :ok
        end
      end

  ## Wrapping

  `use Heron.Migration` may be called from another macro, so an application can add its own
  options and callbacks:

      defmodule MyApp.Migration do
        @callback team() :: atom()

        defmacro __using__(opts) do
          {team, opts} = Keyword.pop(opts, :team)

          quote do
            use Heron.Migration, unquote(opts)
            @behaviour MyApp.Migration
            def team, do: unquote(team)
          end
        end
      end

  The timestamp still comes from the file that calls `use MyApp.Migration`.
  """

  alias Heron.Run
  alias Heron.Util

  @doc """
  Whether a migration is reversible: it implements both `reverse_query/1` and `reverse_batch/2`.
  """
  @spec reversible?(module()) :: boolean()
  def reversible?(module) do
    Util.exported?(module, :reverse_query, 1) and Util.exported?(module, :reverse_batch, 2)
  end

  @type strategy :: :cursor | :backfill

  @callback strategy() :: strategy()
  @callback description() :: String.t()
  @callback owner() :: String.t() | nil
  @callback batch_size() :: pos_integer()
  @callback throttle_ms() :: pos_integer()
  @callback query_timeout_ms() :: pos_integer()
  @callback pre_start_count?() :: boolean()
  @callback query(run :: Run.t()) :: Ecto.Queryable.t()
  @callback total_count() :: non_neg_integer() | nil
  @callback reverse_total_count() :: non_neg_integer() | nil
  @callback dry_run_total_count(run :: Run.t()) :: non_neg_integer() | nil
  @callback migrate_batch(records :: [term()], run :: Run.t()) :: :ok | {:error, term()}
  @callback skip?() :: boolean()
  @callback batch_transaction?() :: boolean()
  @callback before_run(run :: Run.t()) :: :ok | {:error, term()}
  @callback after_run(run :: Run.t()) :: :ok | {:error, term()}
  @callback dependencies() :: [module()]
  @callback rerunnable?() :: boolean()
  @callback start_window() :: atom() | nil
  @callback max_records_factor() :: pos_integer() | nil
  @callback reverse_query(run :: Run.t()) :: Ecto.Queryable.t()
  @callback reverse_batch(records :: [term()], run :: Run.t()) :: :ok | {:error, term()}
  @callback verify(records :: [term()]) :: :ok | {:error, term()}
  @callback batches_to_verify() :: pos_integer() | nil

  @optional_callbacks strategy: 0,
                      description: 0,
                      owner: 0,
                      batch_size: 0,
                      throttle_ms: 0,
                      query_timeout_ms: 0,
                      pre_start_count?: 0,
                      total_count: 0,
                      reverse_total_count: 0,
                      dry_run_total_count: 1,
                      skip?: 0,
                      batch_transaction?: 0,
                      before_run: 1,
                      after_run: 1,
                      dependencies: 0,
                      rerunnable?: 0,
                      start_window: 0,
                      max_records_factor: 0,
                      reverse_query: 1,
                      reverse_batch: 2,
                      verify: 1,
                      batches_to_verify: 0

  @doc """
  Checks that a migration's `batch_size`, `query_timeout_ms` and `throttle_ms` are positive integers,
  and that `batches_to_verify` is `nil` or a positive integer, with `verify/1` implemented when set.

  These can be expressions or overridden callbacks, so they're checked when a migration starts,
  dry-runs or runs a batch, as well as at compile time when they're literals.
  """
  @spec validate_settings(module()) ::
          :ok | {:error, {:invalid_setting, atom(), term()} | {:missing_verify, pos_integer()}}
  def validate_settings(module) do
    Enum.find_value([:batch_size, :query_timeout_ms, :throttle_ms], :ok, fn key ->
      with true <- Util.exported?(module, key, 0),
           value = apply(module, key, []),
           false <- pos_integer?(value) do
        {:error, {:invalid_setting, key, value}}
      else
        _valid_or_undefined -> nil
      end
    end)
    |> case do
      :ok -> validate_batches_to_verify(module)
      error -> error
    end
  end

  defp validate_batches_to_verify(module) do
    batches = if Util.exported?(module, :batches_to_verify, 0), do: module.batches_to_verify()

    cond do
      not pos_integer_or_nil?(batches) -> {:error, {:invalid_setting, :batches_to_verify, batches}}
      is_integer(batches) and not Util.exported?(module, :verify, 1) -> {:error, {:missing_verify, batches}}
      true -> :ok
    end
  end

  @doc false
  @spec timestamp_from_file!(String.t()) :: String.t()
  def timestamp_from_file!(file) do
    filename = Path.basename(file)

    case Regex.run(~r/^(\d{14})_/, filename) do
      [_, ts] -> ts
      _ -> raise ArgumentError, "Data migration filename must match YYYYMMDDHHMMSS_name.ex, got: #{filename}"
    end
  end

  defmacro __using__(opts) do
    timestamp = timestamp_from_file!(__CALLER__.file)

    opts =
      Keyword.validate!(opts, [
        :description,
        owner: nil,
        strategy: :cursor,
        batch_size: 100,
        throttle_ms: 100,
        query_timeout_ms: 300_000,
        pre_start_count?: true,
        dependencies: [],
        rerunnable?: false,
        start_window: nil,
        max_records_factor: 10,
        batch_transaction?: false,
        batches_to_verify: nil
      ])

    validate_opts!(opts)

    quote do
      @behaviour Heron.Migration

      import Ecto.Query

      @before_compile Heron.Migration

      @doc false
      def __migration_timestamp__, do: unquote(timestamp)

      @impl Heron.Migration
      def strategy, do: unquote(opts[:strategy])

      @impl Heron.Migration
      def description, do: unquote(opts[:description])

      @impl Heron.Migration
      def owner, do: unquote(opts[:owner])

      @impl Heron.Migration
      def batch_size, do: unquote(opts[:batch_size])

      @impl Heron.Migration
      def throttle_ms, do: unquote(opts[:throttle_ms])

      @impl Heron.Migration
      def query_timeout_ms, do: unquote(opts[:query_timeout_ms])

      @impl Heron.Migration
      def pre_start_count?, do: unquote(opts[:pre_start_count?])

      @impl Heron.Migration
      def skip?, do: false

      @impl Heron.Migration
      def batch_transaction?, do: unquote(opts[:batch_transaction?])

      @impl Heron.Migration
      def before_run(_run), do: :ok

      @impl Heron.Migration
      def after_run(_run), do: :ok

      @impl Heron.Migration
      def dependencies, do: unquote(opts[:dependencies])

      @impl Heron.Migration
      def rerunnable?, do: unquote(opts[:rerunnable?])

      @impl Heron.Migration
      def start_window, do: unquote(opts[:start_window])

      @impl Heron.Migration
      def max_records_factor, do: unquote(opts[:max_records_factor])

      @impl Heron.Migration
      def batches_to_verify, do: unquote(opts[:batches_to_verify])

      defoverridable strategy: 0,
                     description: 0,
                     owner: 0,
                     batch_size: 0,
                     throttle_ms: 0,
                     query_timeout_ms: 0,
                     pre_start_count?: 0,
                     skip?: 0,
                     batch_transaction?: 0,
                     before_run: 1,
                     after_run: 1,
                     dependencies: 0,
                     rerunnable?: 0,
                     start_window: 0,
                     max_records_factor: 0,
                     batches_to_verify: 0
    end
  end

  defp validate_opts!(opts) do
    throttle_ms = opts[:throttle_ms]

    if not expression_or_pos_integer?(throttle_ms) do
      raise ArgumentError,
            "use Heron.Migration requires a positive :throttle_ms (100 is a good default) so a migration " <>
              "never crowds out normal database traffic, got: #{inspect(throttle_ms)}"
    end

    check!(is_binary(opts[:description]), :description, "a string", opts)
    check!(is_binary(opts[:owner]) or is_nil(opts[:owner]), :owner, "a string or nil", opts)
    check!(opts[:strategy] in [:cursor, :backfill], :strategy, ":cursor or :backfill", opts)
    check!(is_list(opts[:dependencies]), :dependencies, "a list", opts)
    check!(is_boolean(opts[:pre_start_count?]), :pre_start_count?, "a boolean", opts)
    check!(is_boolean(opts[:rerunnable?]), :rerunnable?, "a boolean", opts)
    check!(is_boolean(opts[:batch_transaction?]), :batch_transaction?, "a boolean", opts)
    check!(is_atom(opts[:start_window]), :start_window, "an atom or nil", opts)
    check!(pos_integer_or_nil?(opts[:max_records_factor]), :max_records_factor, "a positive integer or nil", opts)
    check!(pos_integer_or_nil?(opts[:batches_to_verify]), :batches_to_verify, "a positive integer or nil", opts)
    check!(expression_or_pos_integer?(opts[:batch_size]), :batch_size, "a positive integer", opts)
    check!(expression_or_pos_integer?(opts[:query_timeout_ms]), :query_timeout_ms, "a positive integer", opts)
  end

  # Options may be expressions such as `to_timeout(minute: 2)`, which only have a value at runtime;
  # `validate_settings/1` checks those when the migration is used.
  defp expression_or_pos_integer?(value) when is_tuple(value), do: true
  defp expression_or_pos_integer?(value), do: pos_integer?(value)

  defp check!(true, _key, _expected, _opts), do: :ok

  defp check!(false, key, expected, opts) do
    raise ArgumentError, "use Heron.Migration :#{key} must be #{expected}, got: #{inspect(opts[key])}"
  end

  defp pos_integer?(value), do: is_integer(value) and value > 0
  defp pos_integer_or_nil?(value), do: is_nil(value) or pos_integer?(value)

  defmacro __before_compile__(env) do
    defines_verify? = Module.defines?(env.module, {:verify, 1})

    case static_batches_to_verify(env.module) do
      :dynamic -> :ok
      batches -> check_verify!(env.module, not is_nil(batches), defines_verify?)
    end
  end

  # The value `batches_to_verify/0` returns, when it's a literal. Any other definition is only known
  # at runtime, where `validate_settings/1` checks it.
  defp static_batches_to_verify(module) do
    case Module.get_definition(module, {:batches_to_verify, 0}) do
      {:v1, :def, _meta, [{_clause_meta, [], [], value}]} when is_nil(value) or is_integer(value) -> value
      _other -> :dynamic
    end
  end

  defp check_verify!(module, verifies?, defines_verify?) do
    cond do
      verifies? and not defines_verify? ->
        raise ArgumentError, "#{inspect(module)} sets :batches_to_verify but does not implement verify/1"

      defines_verify? and not verifies? ->
        raise ArgumentError,
              "#{inspect(module)} implements verify/1 but does not set :batches_to_verify, " <>
                "so verify/1 would never run"

      true ->
        :ok
    end
  end
end
