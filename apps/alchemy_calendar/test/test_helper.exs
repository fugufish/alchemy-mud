support = Module.concat(["Alchemy", "TestSupport"])

try do
  apply(support, :setup_database!, [[:alchemy_calendar]])
rescue
  error in RuntimeError ->
    reraise error, __STACKTRACE__

  error in AlchemyCore.Migrator.Error ->
    case error.reason do
      {:plugin_load, _} ->
        IO.warn(Exception.message(error))
        Ecto.Adapters.SQL.Sandbox.mode(Alchemy.Repo, :manual)

      _ ->
        reraise error, __STACKTRACE__
    end
end

ExUnit.start()
