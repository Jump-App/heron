defmodule Heron.TestRepo do
  @moduledoc false

  use Ecto.Repo, otp_app: :heron, adapter: Ecto.Adapters.Postgres
end
