defmodule AlchemyCore.PluginLoaderValidationTest do
  use ExUnit.Case

  alias AlchemyCore.TestFixtures

  test "duplicate manifest IDs are rejected" do
    TestFixtures.load([:a, :duplicate_id])
    apps = Enum.map([:a, :duplicate_id], &TestFixtures.app/1)
    assert {:error, error} = apply(AlchemyCore.PluginLoader, :load, [apps])
    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert :a in error.plugins
  end

  test "malformed manifest data is rejected" do
    TestFixtures.load([:malformed])

    assert {:error, error} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:malformed)]])

    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert Enum.any?(error.plugins, &(&1 in [:malformed, TestFixtures.app(:malformed)]))
    assert inspect(error) =~ "malformed"
  end

  test "an improper requires list is a malformed manifest" do
    TestFixtures.load([:improper_requires])

    assert {:error, error} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:improper_requires)]])

    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert match?({:malformed_manifest, _kind}, error.reason)
    assert :improper_requires in error.plugins
  end

  test "an invalid child spec is rejected and names the plugin" do
    TestFixtures.load([:invalid_child])

    assert {:error, error} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:invalid_child)]])

    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert match?({:invalid_child_spec, _detail}, error.reason)
    assert error.plugins == [:invalid_child]
    assert Exception.message(error) =~ "invalid_child"
  end

  test "a child spec map with an invalid start is rejected and names the plugin" do
    TestFixtures.load([:invalid_child_start])

    assert {:error, error} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:invalid_child_start)]])

    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert error.reason == {:invalid_child_spec, {:invalid_mfa, :invalid}}
    assert error.plugins == [:invalid_child_start]
    assert Exception.message(error) =~ "invalid_child_start"
  end

  test "a configured application without an app spec is rejected" do
    assert {:error, error} =
             apply(AlchemyCore.PluginLoader, :load, [[:alchemy_fixture_no_app_spec]])

    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert inspect(error) =~ "alchemy_fixture_no_app_spec"
  end
end

defmodule AlchemyCore.CommandValidationTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.{TestFixtures, TestPluginStartup}
  @table AlchemyCore.CommandVerbTable

  test "S2 conflicting commands stop startup before listener opens" do
    port = Application.fetch_env!(:alchemy_core, :mud_port)
    assert port == String.to_integer(System.fetch_env!("MUD_PORT"))
    {:ok, probe} = :gen_tcp.listen(port, [:binary, active: false, reuseaddr: true])
    :ok = :gen_tcp.close(probe)
    TestFixtures.load([:cmd_a, :cmd_b])

    TestPluginStartup.with_peer(
      [:cmd_a, :cmd_b],
      [:cmd_a, :cmd_b],
      [{:alchemy_core, AlchemyCore.TcpListener, [port: port]}],
      fn _peer, result, listener ->
        assert {:error, _} = result

        assert {:failed_to_start_child, AlchemyCore.PluginSupervisor, _} =
                 find_failed_plugin_supervisor(result)

        assert {:verb_conflict, "look", claimants} = find_verb_conflict(result)

        assert MapSet.new(Enum.map(claimants, & &1.key)) ==
                 MapSet.new([{:cmd_a, :look}, {:cmd_b, :inspect}])

        assert listener == nil
        assert {:error, :econnrefused} = :gen_tcp.connect(~c"127.0.0.1", port, [], 500)
      end
    )
  end

  test "S3 override without direct dependency remains a conflict" do
    a = TestFixtures.command_descriptor(:a, :look, ["look"])
    b = TestFixtures.command_descriptor(:b, :inspect, ["look"], overrides: {:a, :look})

    assert {:error, %{reason: {:verb_conflict, "look", claimants}}} =
             apply(@table, :build, [[a, b], %{}])

    assert MapSet.new(Enum.map(claimants, & &1.key)) == MapSet.new([{:a, :look}, {:b, :inspect}])
  end

  test "S3 winner must override all three claimants" do
    a = TestFixtures.command_descriptor(:a, :look, ["look"])

    b =
      TestFixtures.command_descriptor(:b, :inspect, ["look"],
        requires: [:a],
        overrides: {:a, :look}
      )

    c = TestFixtures.command_descriptor(:c, :view, ["look"])

    assert {:error, %{reason: {:verb_conflict, "look", claimants}}} =
             apply(@table, :build, [[a, b, c], %{}])

    assert MapSet.new(Enum.map(claimants, & &1.key)) ==
             MapSet.new([{:a, :look}, {:b, :inspect}, {:c, :view}])
  end

  test "S3 override target must claim the verb" do
    a = TestFixtures.command_descriptor(:a, :other, ["other"])

    b =
      TestFixtures.command_descriptor(:b, :inspect, ["look"],
        requires: [:a],
        overrides: {:a, :other}
      )

    assert {:error, %{reason: {:invalid_command_override, _}}} =
             apply(@table, :build, [[a, b], %{}])
  end

  test "S3 missing command override target is rejected" do
    b =
      TestFixtures.command_descriptor(:b, :inspect, ["look"],
        requires: [:a],
        overrides: {:a, :other}
      )

    assert {:error, %{reason: {:invalid_command_override, _}}} =
             apply(@table, :build, [[b], %{}])
  end

  test "S6 wrong owner in command key is invalid" do
    registration = TestFixtures.command_registration(:cmd_a, :look, ["look"])
    bad = %{registration | key: {:other, :look}}

    assert {:error, %{reason: {:invalid_command, _}, key: {:other, :look}, plugins: [:cmd_a]}} =
             apply(AlchemyCore.PluginLoader, :load, [[fixture_app(:cmd_a, bad)]])
  end

  test "S6 malformed verbs metadata is invalid" do
    registration = TestFixtures.command_registration(:cmd_a, :look, ["look"])
    bad = %{registration | metadata: %{registration.metadata | verbs: ["", 42]}}

    assert {:error, %{reason: {:invalid_command, _}, key: {:cmd_a, :look}, plugins: [:cmd_a]}} =
             apply(AlchemyCore.PluginLoader, :load, [[fixture_app(:cmd_a, bad)]])
  end

  test "duplicate verb strings on one command are invalid" do
    registration = TestFixtures.command_registration(:cmd_a, :look, ["look", "look"])

    assert {:error,
            %{
              reason: {:invalid_command, {:duplicate_verb, "look"}},
              key: {:cmd_a, :look},
              plugins: [:cmd_a]
            }} = apply(AlchemyCore.PluginLoader, :load, [[fixture_app(:cmd_a, registration)]])
  end

  test "command syntax must be nil or valid UTF-8" do
    registration = TestFixtures.command_registration(:cmd_a, :look, ["look"], syntax: <<255>>)

    assert {:error,
            %{
              reason: {:invalid_command, {:invalid_syntax, <<255>>}},
              key: {:cmd_a, :look},
              plugins: [:cmd_a]
            }} = apply(AlchemyCore.PluginLoader, :load, [[fixture_app(:cmd_a, registration)]])
  end

  defp find_failed_plugin_supervisor(
         {:failed_to_start_child, AlchemyCore.PluginSupervisor, _} = reason
       ),
       do: reason

  defp find_failed_plugin_supervisor(value) when is_tuple(value),
    do: value |> Tuple.to_list() |> find_failed_plugin_supervisor()

  defp find_failed_plugin_supervisor(value) when is_list(value),
    do: Enum.find_value(value, &find_failed_plugin_supervisor/1)

  defp find_failed_plugin_supervisor(value) when is_map(value),
    do: value |> Map.values() |> find_failed_plugin_supervisor()

  defp find_failed_plugin_supervisor(_), do: nil

  defp find_verb_conflict({:verb_conflict, _, _} = reason), do: reason

  defp find_verb_conflict(value) when is_tuple(value),
    do: value |> Tuple.to_list() |> find_verb_conflict()

  defp find_verb_conflict(value) when is_list(value),
    do: Enum.find_value(value, &find_verb_conflict/1)

  defp find_verb_conflict(value) when is_map(value),
    do: value |> Map.values() |> find_verb_conflict()

  defp find_verb_conflict(_), do: nil

  defp fixture_app(id, registration) do
    module =
      Module.concat([AlchemyCore, "CommandValidation#{System.unique_integer([:positive])}"])

    Code.compile_quoted(
      quote do
        defmodule unquote(module) do
          def manifest,
            do: unquote(Macro.escape(TestFixtures.manifest(id, registrations: [registration])))
        end
      end
    )

    app = :"alchemy_fixture_#{id}_#{System.unique_integer([:positive])}"

    :application.load(
      {:application, app,
       [
         vsn: ~c"0.1.0",
         modules: [module],
         applications: [:kernel, :stdlib],
         env: [plugin_manifest: module]
       ]}
    )

    app
  end
end
