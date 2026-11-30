{:ok, _} = Heron.TestRepo.start_link()
{:ok, _} = Phoenix.PubSub.Supervisor.start_link(name: Heron.TestPubSub)
{:ok, _} = Oban.start_link(Application.fetch_env!(:heron, Oban))
{:ok, _} = Heron.Test.Endpoint.start_link()

Ecto.Adapters.SQL.Sandbox.mode(Heron.TestRepo, :manual)

ExUnit.start(capture_log: true)
