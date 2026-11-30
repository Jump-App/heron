defmodule Heron.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/Jump-App/heron"

  def project do
    [
      app: :heron,
      version: @version,
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      aliases: aliases(),
      description: "Batched, resumable, reversible data migrations for Ecto and Oban.",
      package: package(),
      docs: docs(),
      source_url: @source_url
    ]
  end

  def application do
    [extra_applications: [:logger, :eex]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp deps do
    [
      {:ecto_sql, "~> 3.13"},
      {:postgrex, "~> 0.19"},
      {:oban, "~> 2.21"},
      {:jason, "~> 1.4"},
      {:nimble_options, "~> 1.1"},
      {:phoenix_live_view, "~> 1.0", optional: true},
      {:phoenix_pubsub, "~> 2.1", optional: true},
      {:parameterized_test, "~> 0.6", only: :test},
      {:lazy_html, "~> 0.1", only: :test},
      {:tailwind, "~> 0.4", only: :dev, runtime: false},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false}
    ]
  end

  defp aliases do
    [
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      "assets.build": ["tailwind.install --if-missing", "tailwind heron --minify", &namespace_tailwind_vars/1]
    ]
  end

  # Tailwind's internal custom properties (`--tw-*`) keep their names under a class prefix, so a host
  # that also uses Tailwind would share them. Renaming them keeps the dashboard's CSS self-contained.
  defp namespace_tailwind_vars(_args) do
    path = "priv/static/heron.css"
    File.write!(path, String.replace(File.read!(path), "--tw-", "--heron-tw-"))
  end

  defp package do
    [
      licenses: ["Apache-2.0"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib priv .formatter.exs mix.exs README.md LICENSE CHANGELOG.md)
    ]
  end

  defp docs do
    [
      main: "readme",
      source_ref: "v#{@version}",
      extras: ["README.md", "CHANGELOG.md"],
      groups_for_modules: [
        Core: [Heron, Heron.Migration, Heron.Run, Heron.LogEntry, Heron.Runner, Heron.Tables],
        Extensions: [Heron.Notifier, Heron.StartWindow, Heron.RunLog, Heron.RunLog.Ecto],
        Oban: [Heron.Plugin, ~r/Heron\.Jobs\..*/],
        Dashboard: [~r/Heron\.Web\..*/]
      ]
    ]
  end
end
