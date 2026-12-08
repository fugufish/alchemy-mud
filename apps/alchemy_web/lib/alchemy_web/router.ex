defmodule AlchemyWeb.Router do
  @moduledoc "Routes for the web plugin: a constant, stateless health check."

  use Phoenix.Router, helpers: false

  get("/health", AlchemyWeb.Router.Health, :show)
end

defmodule AlchemyWeb.Router.Health do
  @moduledoc false

  # Answers from constants only: no session, repo, notifier, event bus or PubSub.
  @behaviour Plug

  import Plug.Conn

  @body Jason.encode!(%{status: "ok"})

  @impl true
  def init(action), do: action

  @impl true
  def call(conn, :show) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, @body)
  end
end
