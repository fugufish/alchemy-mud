defmodule AlchemyWeb.Supervisor do
  @moduledoc """
  Supervises the web plugin's PubSub and HTTP endpoint inside the plugin
  subtree. PubSub starts first so the endpoint can rely on it.

  The web plugin's application is only loaded, never started, so its library
  applications (Phoenix, Phoenix.PubSub, Bandit and their dependencies) are
  started here, lazily, when the plugin subtree boots. A disabled plugin
  therefore starts no web listener. `:alchemy_web` itself and anything
  depending on `:alchemy_core` are deliberately not started from here: this
  runs while `:alchemy_core` is still starting, and doing so would deadlock
  the application controller.

  Before starting those libraries or the endpoint, the web plugin requires
  `SECRET_KEY_BASE` from the OS environment to be at least 64 bytes. A missing
  or short value refuses startup with a tagged `:plugin_unavailable` error.
  """

  use Supervisor

  @library_apps [:phoenix_pubsub, :phoenix, :bandit]

  def start_link(arg) do
    with :ok <- validate_secret_key_base(),
         :ok <- start_library_apps() do
      Supervisor.start_link(__MODULE__, arg, name: __MODULE__)
    end
  end

  defp validate_secret_key_base do
    case System.get_env("SECRET_KEY_BASE") do
      secret when is_binary(secret) and byte_size(secret) >= 64 -> :ok
      _ -> {:error, {:plugin_unavailable, :invalid_secret_key_base}}
    end
  end

  defp start_library_apps do
    Enum.reduce_while(@library_apps, :ok, fn app, :ok ->
      case Application.ensure_all_started(app) do
        {:ok, _started} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, {:dependency_start_failed, reason}}}
      end
    end)
  end

  @impl true
  def init(_arg) do
    children = [
      Supervisor.child_spec({Phoenix.PubSub, name: AlchemyWeb.PubSub}, id: Phoenix.PubSub),
      AlchemyWeb.Endpoint
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
