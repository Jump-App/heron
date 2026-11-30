defmodule Mix.Tasks.Heron.Migrate do
  @shortdoc "Runs pending data migrations"

  @moduledoc """
  Runs pending data migrations synchronously, for local databases.

      $ mix heron.migrate

  Each migration runs to completion in this process instead of through Oban, which is handy for
  setting up a local database. Migrations start with the same checks as `Heron.start/2`. They run in
  timestamp order, except that a pending migration another one depends on runs before it. In
  deployed environments, start migrations from the dashboard, with `Heron.start/2`, or
  automatically with `Heron.Plugin`.

  The task runs in any environment. To limit where it can run, wrap it in a task of your own.

  ## Options

    * `--to` — Run up to and including the given timestamp

        $ mix heron.migrate --to 20260303120000

    * `--step` — Run at most N migrations, counted in the order they run

        $ mix heron.migrate --step 1

    * `--dry-run` — Preview record counts and a sample without running

        $ mix heron.migrate --dry-run

    * `--only` — Target only these migrations, by comma-separated timestamps

        $ mix heron.migrate --dry-run --only 20260305130000
  """

  use Mix.Task

  alias Heron.Registry

  @impl Mix.Task
  def run(args) do
    opts =
      case OptionParser.parse(args, strict: [to: :string, step: :integer, dry_run: :boolean, only: :string]) do
        {opts, [], []} -> opts
        {_opts, [], invalid} -> Mix.raise("Invalid options: #{describe_invalid(invalid)}")
        {_opts, positional, _invalid} -> Mix.raise("Unexpected arguments: #{Enum.join(positional, " ")}")
      end

    Mix.Task.run("app.start")

    if opts[:dry_run] do
      migrations = target_migrations(opts)

      if migrations == [] do
        Mix.shell().info("No migrations match the given filters.")
      else
        migrations
        |> Enum.flat_map(fn {module, timestamp} ->
          case print_dry_run(module, timestamp) do
            :ok -> []
            {:error, reason} -> [{timestamp, reason}]
          end
        end)
        |> raise_failures("dry run(s)")
      end
    else
      pending = pending_migrations(opts)

      if pending == [] do
        Mix.shell().info("Already up")
      else
        pending |> run_in_order() |> raise_failures("migration(s)")
      end
    end
  end

  defp describe_invalid(invalid) do
    Enum.map_join(invalid, ", ", fn
      {option, nil} -> option
      {option, value} -> "#{option} #{value}"
    end)
  end

  defp target_migrations(opts) do
    Registry.list()
    |> apply_only_filter(opts[:only])
    |> apply_to_filter(opts[:to])
    |> apply_step_filter(opts[:step])
  end

  # A reverted run is not applied, so its migration stays pending here. `--step` counts migrations in
  # the order they will run, so a dependency comes before the migration that needs it.
  defp pending_migrations(opts) do
    entries = migration_entries()
    completed = entries |> Enum.filter(& &1.applied) |> MapSet.new(& &1.timestamp)

    Registry.list()
    |> Enum.reject(fn {_module, timestamp} -> MapSet.member?(completed, timestamp) end)
    |> apply_only_filter(opts[:only])
    |> apply_to_filter(opts[:to])
    |> in_dependency_order(entries)
    |> apply_step_filter(opts[:step])
  end

  defp migration_entries do
    Heron.list_migrations()
  rescue
    e in [Ecto.QueryError, DBConnection.ConnectionError, Postgrex.Error] ->
      Mix.raise("Could not query completed migrations: #{Exception.message(e)}")
  end

  # Repeatedly takes the earliest migration none of whose dependencies are still waiting to run. A
  # cycle leaves the rest in timestamp order, and they fail with their dependencies incomplete.
  defp in_dependency_order(migrations, entries) do
    dependencies =
      Map.new(entries, fn entry -> {entry.module, Enum.flat_map(entry.dependencies, &List.wrap(&1.module))} end)

    order(migrations, dependencies, [])
  end

  defp order([], _dependencies, ordered), do: Enum.reverse(ordered)

  defp order(remaining, dependencies, ordered) do
    waiting = MapSet.new(remaining, fn {module, _timestamp} -> module end)

    ready =
      Enum.find(remaining, fn {module, _timestamp} ->
        not Enum.any?(Map.get(dependencies, module, []), &MapSet.member?(waiting, &1))
      end)

    case ready do
      nil -> Enum.reverse(ordered, remaining)
      entry -> order(List.delete(remaining, entry), dependencies, [entry | ordered])
    end
  end

  defp apply_only_filter(migrations, nil), do: migrations

  defp apply_only_filter(migrations, timestamps) do
    only = timestamps |> String.split(",", trim: true) |> Enum.map(&String.trim/1)
    Enum.filter(migrations, fn {_module, ts} -> ts in only end)
  end

  defp apply_to_filter(migrations, nil), do: migrations

  defp apply_to_filter(migrations, to_timestamp) do
    Enum.take_while(migrations, fn {_module, timestamp} ->
      timestamp <= to_timestamp
    end)
  end

  defp apply_step_filter(migrations, nil), do: migrations
  defp apply_step_filter(migrations, step), do: Enum.take(migrations, step)

  # `pending` is in dependency order, so a migration refused for incomplete dependencies is waiting
  # on one that failed or wasn't selected; running it again wouldn't help.
  defp run_in_order(pending) do
    Enum.flat_map(pending, fn {module, timestamp} ->
      case run_migration(module, timestamp) do
        :ok -> []
        {:error, reason} -> [{timestamp, reason}]
      end
    end)
  end

  defp raise_failures([], _noun), do: :ok

  defp raise_failures(failures, noun) do
    messages = Enum.map_join(failures, "\n", fn {ts, reason} -> "  * #{ts}: #{describe(reason)}" end)
    Mix.raise("#{length(failures)} #{noun} failed:\n#{messages}")
  end

  defp describe(:timeout), do: "Database query timed out. Consider increasing query_timeout_ms."
  defp describe(:unavailable), do: "Database connection failed. Please retry."
  defp describe({:query_failed, message}), do: "Database query failed: #{message}"
  defp describe({:dependencies_incomplete, names}), do: "waiting on #{Enum.join(names, ", ")}"
  defp describe(reason) when is_binary(reason), do: reason
  defp describe(reason) when is_atom(reason), do: reason |> Atom.to_string() |> String.replace("_", " ")
  defp describe(reason), do: Heron.friendly_count_error_message(reason)

  defp run_migration(module, timestamp) do
    name = Heron.Util.short_name(module)

    Mix.shell().info("== Running #{timestamp} #{name}")

    start_time = System.monotonic_time(:millisecond)

    on_event = fn
      {:started, _run} ->
        :ok

      {:batch, run} ->
        elapsed = format_elapsed(System.monotonic_time(:millisecond) - start_time)
        Mix.shell().info("  Batch #{run.batches_processed}: #{run.records_processed} records total (#{elapsed})")

      {:completed, run} ->
        elapsed = format_elapsed(System.monotonic_time(:millisecond) - start_time)

        Mix.shell().info(
          "== Migrated #{timestamp} in #{elapsed} (#{run.records_processed} records, #{run.batches_processed} batches)"
        )

      {:failed, _run, message} ->
        Mix.shell().error("** (RuntimeError) #{message}")

      {:skipped, _run} ->
        Mix.shell().info("  ...skipped")

      {:stopped, _run} ->
        Mix.shell().info("  ...stopped")

      {:log, _run, :error, message} ->
        Mix.shell().error("  [error] #{message}")

      {:log, _run, level, message} ->
        Mix.shell().info("  [#{level}] #{message}")
    end

    result = Heron.run_now(module, on_event: on_event)

    case result do
      {:error, {:dependencies_incomplete, _names} = reason} -> Mix.shell().info("  ...#{describe(reason)}")
      _ -> :ok
    end

    Mix.shell().info("")
    result
  end

  defp print_dry_run(module, timestamp) do
    name = Heron.Util.short_name(module)

    Mix.shell().info("== [DRY RUN] #{timestamp} #{name}")

    case Heron.dry_run(module) do
      {:ok, result} ->
        Mix.shell().info("  Total records: #{result.total_count || "unavailable"}")
        Mix.shell().info("  Sample size:   #{result.sample_count}")

        if result.sample != [] do
          Mix.shell().info("  Sample records:")
          print_sample_table(result.sample)
        end

        Mix.shell().info("")

      {:error, :skipped} ->
        Mix.shell().info("  Migration is marked as skipped.\n")

      {:error, reason} = error ->
        Mix.shell().error("  Dry run failed: #{describe(reason)}\n")
        error
    end
  end

  defp print_sample_table([first | _] = sample) when is_map(first) do
    columns = Heron.Sample.columns(first)

    headers = Enum.map(columns, &to_string/1)

    rows =
      Enum.map(sample, fn record ->
        Enum.map(columns, fn col -> record |> Map.get(col) |> format_sample_value() end)
      end)

    col_widths =
      Enum.with_index(headers)
      |> Enum.map(fn {header, i} ->
        max(String.length(header), rows |> Enum.map(&(&1 |> Enum.at(i) |> String.length())) |> Enum.max(fn -> 0 end))
      end)

    header_line = headers |> Enum.zip(col_widths) |> Enum.map_join("  ", fn {h, w} -> String.pad_trailing(h, w) end)
    separator = col_widths |> Enum.map_join("  ", &String.duplicate("-", &1))

    Mix.shell().info("    #{header_line}")
    Mix.shell().info("    #{separator}")

    Enum.each(rows, fn row ->
      line = row |> Enum.zip(col_widths) |> Enum.map_join("  ", fn {v, w} -> String.pad_trailing(v, w) end)
      Mix.shell().info("    #{line}")
    end)
  end

  defp print_sample_table(sample) do
    Enum.each(sample, fn record ->
      Mix.shell().info("    #{format_sample_value(record)}")
    end)
  end

  defp format_sample_value(%DateTime{} = dt), do: Calendar.strftime(dt, "%Y-%m-%d %H:%M:%S")
  defp format_sample_value(%Date{} = d), do: Calendar.strftime(d, "%Y-%m-%d")
  defp format_sample_value(nil), do: "—"
  defp format_sample_value(val), do: Heron.Sample.text(val)

  defp format_elapsed(ms) when ms < 1000, do: "#{ms}ms"

  defp format_elapsed(ms) do
    seconds = ms / 1000
    "#{:erlang.float_to_binary(seconds, decimals: 1)}s"
  end
end
