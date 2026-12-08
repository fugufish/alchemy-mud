defmodule AlchemyMssp.Status.Default do
  @moduledoc """
  Default `AlchemyMssp.Status` source.

  `PLAYERS` is the number of open connections under
  `AlchemyCore.ConnectionSupervisor`. This is a user-approved stand-in until
  logins exist: it also counts crawlers and connections that have not logged
  in. Plug a real source in through `AlchemyMssp.Status`.

  `UPTIME` is the start time recorded by `AlchemyMssp.StartTime`, falling
  back to the VM start time when none has been recorded.
  """

  @behaviour AlchemyMssp.Status

  @impl true
  def players(_arg) do
    DynamicSupervisor.count_children(AlchemyCore.ConnectionSupervisor).active
  catch
    :exit, _ -> 0
  end

  @impl true
  def uptime(_arg) do
    case AlchemyMssp.StartTime.started_at() do
      nil -> vm_start()
      started_at -> started_at
    end
  end

  defp vm_start do
    :erlang.convert_time_unit(
      :erlang.system_info(:start_time) + :erlang.time_offset(),
      :native,
      :second
    )
  end
end
