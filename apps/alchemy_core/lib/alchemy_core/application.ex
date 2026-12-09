defmodule AlchemyCore.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      AlchemyCore.Config,
      AlchemyCore.Registries,
      Alchemy.Repo,
      AlchemyCore.Notifier,
      AlchemyCore.EventBus,
      AlchemyCore.TickScheduler,
      AlchemyCore.TickScheduler.DispatchSupervisor,
      AlchemyCore.EntitySupervisor,
      AlchemyCore.PluginSupervisor,
      AlchemyCore.Entity.BootLoader,
      AlchemyCore.ConnectionSupervisor,
      AlchemyCore.TcpListener
    ]

    opts = [strategy: :one_for_one, name: AlchemyCore.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
