import Config

if config_env() == :dev do
  config :tailwind,
    version: "4.3.5",
    heron: [
      args: ~w(--input=assets/css/heron.css --output=priv/static/heron.css),
      cd: Path.expand("..", __DIR__)
    ]
end

if config_env() == :test do
  import_config "test.exs"
end
