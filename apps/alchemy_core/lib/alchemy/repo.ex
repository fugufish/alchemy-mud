defmodule Alchemy.Repo do
  @moduledoc false

  use Ecto.Repo,
    otp_app: :alchemy_core,
    adapter: Ecto.Adapters.Postgres
end
