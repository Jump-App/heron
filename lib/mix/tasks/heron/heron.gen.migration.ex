defmodule Mix.Tasks.Heron.Gen.Migration do
  @shortdoc "Generates a new data migration"

  @moduledoc """
  Generates a new data migration and a test for it.

      $ mix heron.gen.migration backfill_user_emails

  The migration is created under the first configured namespace (`config :heron, namespaces: [...]`),
  and its test under the matching directory in `test/`. For `MyApp.DataMigrations`:

      lib/my_app/data_migrations/20260304153022_backfill_user_emails.ex
      test/my_app/data_migrations/20260304153022_backfill_user_emails_test.exs

  Timestamps identify migrations, so the task picks one that no other migration uses, in any
  configured namespace. It also refuses a name another migration already has.

  ## Options

    * `--deps` - comma-separated short names of existing migrations this one depends on:

          $ mix heron.gen.migration cleanup_orphans --deps BackfillUserEmails,BackfillFoo

    * `--path` - the directory to create the migration in, instead of the namespace's directory.

    * `--test-path` - the directory to create the test in, instead of the namespace's directory
      under `test/`.

  ## Custom templates

  To customize the generated files, copy Heron's templates into your app at
  `priv/templates/heron.gen.migration/migration.ex.eex` and `migration_test.exs.eex`. They receive
  `@module`, `@name`, `@timestamp` and `@dependencies`.
  """

  use Mix.Task

  @template_dir "priv/templates/heron.gen.migration"

  @impl Mix.Task
  def run(args) do
    {opts, positional} =
      case OptionParser.parse(args, strict: [deps: :string, path: :string, test_path: :string]) do
        {opts, positional, []} -> {opts, positional}
        {_opts, _positional, invalid} -> Mix.raise("Invalid options: #{Enum.map_join(invalid, ", ", &elem(&1, 0))}")
      end

    Mix.Task.run("app.config")

    name =
      case positional do
        [name] -> name
        _ -> Mix.raise("Expected a single snake_case name, e.g. mix heron.gen.migration backfill_user_emails")
      end

    if !(name =~ ~r/^[a-z][a-z0-9_]*$/), do: Mix.raise("Expected a snake_case migration name, got: #{inspect(name)}")

    namespace =
      case Application.get_env(:heron, :namespaces) do
        [namespace | _] -> namespace
        _ -> Mix.raise("Configure at least one namespace: config :heron, namespaces: [MyApp.DataMigrations]")
      end

    path = opts[:path] || Path.join("lib", Macro.underscore(namespace))
    test_path = opts[:test_path] || Path.join("test", Macro.underscore(namespace))
    existing = existing_migrations(path)

    case Enum.find(existing, &(&1.name == Macro.camelize(name))) do
      nil -> :ok
      %{source: source} -> Mix.raise("A migration named #{name} already exists: #{source}")
    end

    taken = MapSet.new(existing, & &1.timestamp)
    timestamp = free_timestamp(taken, DateTime.truncate(DateTime.utc_now(), :second))
    module = Module.concat(namespace, Macro.camelize(name))

    assigns = [
      module: module,
      name: name,
      timestamp: timestamp,
      dependencies: resolve_dependencies(opts[:deps])
    ]

    migration_file = Path.join(path, "#{timestamp}_#{name}.ex")
    test_file = Path.join(test_path, "#{timestamp}_#{name}_test.exs")

    if File.exists?(migration_file), do: Mix.raise("File already exists: #{migration_file}")

    File.mkdir_p!(path)
    File.mkdir_p!(test_path)
    write!(migration_file, render("migration.ex.eex", assigns))
    write!(test_file, render("migration_test.exs.eex", assigns))
  end

  defp write!(file, contents) do
    File.write!(file, contents)
    Mix.shell().info("* creating #{file}")
  end

  defp render(template, assigns) do
    local = Path.join(@template_dir, template)
    source = if File.exists?(local), do: local, else: Application.app_dir(:heron, Path.join(@template_dir, template))
    EEx.eval_file(source, assigns: assigns)
  end

  defp resolve_dependencies(nil), do: []

  defp resolve_dependencies(raw) do
    by_short_name = Enum.group_by(Heron.Registry.list(), fn {mod, _ts} -> Heron.Util.short_name(mod) end, &elem(&1, 0))

    raw
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.map(fn name ->
      case Map.fetch(by_short_name, name) do
        {:ok, [module]} ->
          module

        {:ok, modules} ->
          Mix.raise(
            "Ambiguous migration dependency #{inspect(name)}: matches #{Enum.map_join(modules, ", ", &inspect/1)}"
          )

        :error ->
          available = by_short_name |> Map.keys() |> Enum.sort() |> Enum.join(", ")
          Mix.raise("Unknown migration dependency #{inspect(name)}. Available: #{available}")
      end
    end)
  end

  # Timestamps identify migrations across every namespace. Registered migrations cover compiled code;
  # the namespace directories and `path` also catch files that haven't been compiled yet.
  defp existing_migrations(path) do
    registered =
      Enum.map(Heron.Registry.list(), fn {module, timestamp} ->
        %{name: Heron.Util.short_name(module), timestamp: timestamp, source: inspect(module)}
      end)

    files =
      [path | Enum.map(Heron.Config.namespaces(), &Path.join("lib", Macro.underscore(&1)))]
      |> Enum.uniq()
      |> Enum.flat_map(&Path.wildcard(Path.join(&1, "*.ex")))
      |> Enum.flat_map(fn file ->
        case Regex.run(~r/^(\d{14})_(.+)\.ex$/, Path.basename(file)) do
          [_, timestamp, name] -> [%{name: Macro.camelize(name), timestamp: timestamp, source: file}]
          nil -> []
        end
      end)

    registered ++ files
  end

  defp free_timestamp(taken, at) do
    timestamp = Calendar.strftime(at, "%Y%m%d%H%M%S")
    if MapSet.member?(taken, timestamp), do: free_timestamp(taken, DateTime.add(at, 1)), else: timestamp
  end
end
