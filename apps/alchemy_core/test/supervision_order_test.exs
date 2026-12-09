defmodule AlchemyCore.SupervisionOrderTest do
  # S2 (in process): core starts its infrastructure children in a fixed order.
  use ExUnit.Case, async: true

  @start_order [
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

  test "AlchemyCore.Supervisor starts the twelve infrastructure children in order" do
    assert is_pid(Process.whereis(AlchemyCore.Supervisor))

    # which_children/1 lists the newest child first.
    ids =
      AlchemyCore.Supervisor
      |> Supervisor.which_children()
      |> Enum.map(fn {id, _pid, _type, _modules} -> id end)
      |> Enum.reverse()

    assert ids == @start_order
  end

  test "every child is running" do
    children = Supervisor.which_children(AlchemyCore.Supervisor)

    assert length(children) == length(@start_order)
    assert Enum.all?(children, fn {_id, pid, _type, _modules} -> is_pid(pid) end)
  end

  test "core registry is a unique Registry" do
    assert is_pid(Process.whereis(AlchemyCore.Registry))
    assert {:ok, _} = Registry.register(AlchemyCore.Registry, {__MODULE__, :probe}, nil)

    assert {:error, {:already_registered, _}} =
             Registry.register(AlchemyCore.Registry, {__MODULE__, :probe}, nil)
  end
end
