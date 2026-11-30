defmodule Mix.Tasks.Heron.Status do
  @shortdoc "Displays the status of data migrations"

  @moduledoc """
  Displays each data migration with the status of its latest run.

      $ mix heron.status
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    if args != [], do: Mix.raise("mix heron.status takes no arguments, got: #{Enum.join(args, " ")}")

    Mix.Task.run("app.start")

    case Heron.list_migrations() do
      [] ->
        Mix.shell().info("No data migrations found.")

      migrations ->
        Mix.shell().info("")
        Mix.shell().info("  Status      | Timestamp      | Name")
        Mix.shell().info("  ------------|----------------|-----------------------------")

        Enum.each(migrations, fn migration ->
          Mix.shell().info(
            "  #{String.pad_trailing(status(migration), 11)} | #{migration.timestamp} | #{migration.name}"
          )

          if migration.broken, do: Mix.shell().error("                | can't load: #{migration.broken}")
        end)

        Mix.shell().info("")
    end
  end

  defp status(%{broken: message}) when is_binary(message), do: "broken"
  defp status(%{skipped: true}), do: "skipped"
  defp status(%{latest_run: nil}), do: "pending"
  defp status(%{latest_run: %{direction: :reverse, status: :completed}}), do: "reverted"
  defp status(%{latest_run: %{status: status}}), do: Atom.to_string(status)
end
