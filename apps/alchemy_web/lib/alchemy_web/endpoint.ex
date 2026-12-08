defmodule AlchemyWeb.Endpoint do
  @moduledoc "HTTP endpoint for the web plugin. It serves only the router's routes."

  use Phoenix.Endpoint, otp_app: :alchemy_web

  plug(AlchemyWeb.Router)
end
