import Config

config :heron, ecto_repos: [Heron.TestRepo]

config :heron, Heron.TestRepo,
  username: System.get_env("POSTGRES_USER", "postgres"),
  password: System.get_env("POSTGRES_PASSWORD", "postgres"),
  hostname: System.get_env("POSTGRES_HOST", "localhost"),
  database: "heron_test",
  pool: Ecto.Adapters.SQL.Sandbox,
  priv: "test/support/repo"

config :heron,
  repo: Heron.TestRepo,
  otp_app: :heron,
  namespaces: [Heron.Test.Migrations, Heron.Test.Fixtures],
  pubsub: Heron.TestPubSub,
  start_windows: %{off_peak: Heron.Test.OffPeak, broken: Heron.Test.BrokenWindow}

config :heron, Oban,
  repo: Heron.TestRepo,
  testing: :manual

config :logger, level: :warning

config :heron, Heron.Test.Endpoint,
  url: [host: "localhost"],
  secret_key_base: String.duplicate("heron-test-secret-key-base", 4),
  live_view: [signing_salt: "heron-test-lv"],
  server: false

config :phoenix, :json_library, Jason
