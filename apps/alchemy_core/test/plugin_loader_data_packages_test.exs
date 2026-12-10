defmodule AlchemyCore.PluginLoaderDataPackagesTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.{TestFixtures, TestPluginStartup}
  alias AlchemyCore.PluginLoader.Error

  @snapshot {AlchemyCore.TestFixtures.DataPackageSnapshot, :snapshot}

  test "S3 two owners registering Room conflict when loaded" do
    assert {:error, error} = load_fixtures([:pkg_a, :pkg_b])
    assert error.reason == {:data_package_conflict, "Room", [:pkg_a, :pkg_b]}
    assert error.plugins == [:pkg_a, :pkg_b]
    assert error.key == "Room"
  end

  test "S3 two owners registering Room conflict and no listener opens" do
    with_assigned_listener([:pkg_a, :pkg_b], fn _peer, result, listener, mud_port ->
      error = boot_error(result)
      assert listener == nil
      assert {:error, :econnrefused} = :gen_tcp.connect(~c"127.0.0.1", mud_port, [], 500)
      assert error.reason == {:data_package_conflict, "Room", [:pkg_a, :pkg_b]}
      assert error.plugins == [:pkg_a, :pkg_b]
      assert error.key == "Room"
    end)
  end

  test "S3 Room and room from different owners conflict" do
    assert {:error, error} = load_fixtures([:pkg_a, :pkg_lower])
    assert error.reason == {:data_package_conflict, "Room", [:pkg_a, :pkg_lower]}
    assert error.plugins == [:pkg_a, :pkg_lower]
    assert error.key == "Room"
  end

  test "S6 a non-ASCII package name is rejected when loaded" do
    assert {:error, error} = load_fixtures([:pkg_invalid_name])

    assert error.reason == {:invalid_data_package, {:invalid_name, "Röom"}}
    assert error.plugins == [:pkg_invalid_name]
    assert error.key == {:pkg_invalid_name, "Röom"}
  end

  test "S6 a non-ASCII package name is rejected and no listener opens" do
    with_assigned_listener([:pkg_invalid_name], fn _peer, result, listener, mud_port ->
      error = boot_error(result)
      assert listener == nil
      assert {:error, :econnrefused} = :gen_tcp.connect(~c"127.0.0.1", mud_port, [], 500)
      assert error.reason == {:invalid_data_package, {:invalid_name, "Röom"}}
      assert error.plugins == [:pkg_invalid_name]
      assert error.key == {:pkg_invalid_name, "Röom"}
    end)
  end

  test "S6 an empty package segment is rejected" do
    assert {:error, error} = load_fixtures([:pkg_invalid_segment])
    assert error.reason == {:invalid_data_package, {:invalid_name, "Room."}}
    assert error.plugins == [:pkg_invalid_segment]
    assert error.key == {:pkg_invalid_segment, "Room."}
  end

  test "S6 a non-positive package version is rejected" do
    assert {:error, error} = load_fixtures([:pkg_invalid_version])
    assert error.reason == {:invalid_data_package, {:invalid_version, 0}}
    assert error.plugins == [:pkg_invalid_version]
    assert error.key == {:pkg_invalid_version, "Room"}
  end

  test "S6 a snapshot that is not an MFA is rejected" do
    assert {:error, error} = load_fixtures([:pkg_invalid_snapshot])
    assert error.reason == {:invalid_data_package, {:invalid_snapshot, :bad}}
    assert error.plugins == [:pkg_invalid_snapshot]
    assert error.key == {:pkg_invalid_snapshot, "Room"}
  end

  test "S7 the same owner registering Room twice is a duplicate key when loaded" do
    assert {:error, error} = load_fixtures([:pkg_same])
    refute match?({:data_package_conflict, _, _}, error.reason)
    assert error.reason == {:duplicate_key, :data_packages}
    assert error.plugins == [:pkg_same, :pkg_same]
    assert error.key == {:pkg_same, "Room"}
  end

  test "S7 the same owner registering Room twice is a duplicate key and no listener opens" do
    with_assigned_listener([:pkg_same], fn _peer, result, listener, mud_port ->
      error = boot_error(result)
      assert listener == nil
      assert {:error, :econnrefused} = :gen_tcp.connect(~c"127.0.0.1", mud_port, [], 500)
      refute match?({:data_package_conflict, _, _}, error.reason)
      assert error.reason == {:duplicate_key, :data_packages}
      assert error.plugins == [:pkg_same, :pkg_same]
      assert error.key == {:pkg_same, "Room"}
    end)
  end

  test "S7 the same owner registering Room and room is a package conflict" do
    assert {:error, error} = load_fixtures([:pkg_case])
    assert error.reason == {:data_package_conflict, "Room", [:pkg_case, :pkg_case]}
    assert error.plugins == [:pkg_case, :pkg_case]
    assert error.key == "Room"
  end

  test "invalid data package details are reported by the loader" do
    for {fixture, detail, key} <- [
          {:pkg_invalid_key, {:invalid_key, {:pkg_invalid_key, "Other"}},
           {:pkg_invalid_key, "Other"}},
          {:pkg_owner_mismatch, {:owner_mismatch, :other}, {:pkg_owner_mismatch, "Room"}},
          {:pkg_unknown_metadata, {:unknown_metadata_key, :extra},
           {:pkg_unknown_metadata, "Room"}},
          {:pkg_snapshot_not_exported,
           {:snapshot_not_exported, {AlchemyCore.TestFixtures.DataPackageSnapshot, :missing, 1}},
           {:pkg_snapshot_not_exported, "Room"}},
          {:pkg_invalid_metadata, {:invalid_metadata, :bad}, {:pkg_invalid_metadata, "Room"}}
        ] do
      assert {:error, %Error{} = error} = load_fixtures([fixture])
      assert error.reason == {:invalid_data_package, detail}
      assert error.plugins == [fixture]
      assert error.key == key
    end
  end

  test "conflict message lists each owner once while preserving the structured reason" do
    assert {:error, %Error{} = error} = load_fixtures([:pkg_case, :pkg_b])
    assert error.reason == {:data_package_conflict, "Room", [:pkg_case, :pkg_case, :pkg_b]}

    assert Exception.message(error) ==
             ~s(plugins :pkg_case and :pkg_b register conflicting data package "Room")
  end

  test "same-owner case conflict message explains different casing" do
    assert {:error, %Error{} = error} = load_fixtures([:pkg_case])

    assert Exception.message(error) ==
             ~s(plugin :pkg_case registers data package "Room" more than once with different casing)
  end

  test "a valid Room package boots and is fetchable" do
    with_assigned_listener([:pkg_valid], fn peer, result, listener, _mud_port ->
      assert {:ok, _} = result
      assert is_pid(listener)

      assert {:ok, registration} =
               :peer.call(peer, AlchemyCore.PluginRegistry, :fetch, [
                 :data_packages,
                 {:pkg_valid, "Room"}
               ])

      assert registration.type == :data_packages
      assert registration.owner == :pkg_valid
      assert registration.key == {:pkg_valid, "Room"}
      assert registration.module == AlchemyCore.TestFixtures.DataPackageSnapshot

      assert registration.metadata == %{
               name: "Room",
               version: 1,
               owner: :pkg_valid,
               snapshot: @snapshot
             }
    end)
  end

  defp load_fixtures(names) do
    TestFixtures.load(names)
    AlchemyCore.PluginLoader.load(Enum.map(names, &TestFixtures.app/1))
  end

  defp with_assigned_listener(names, fun) do
    mud_port = Application.fetch_env!(:alchemy_core, :mud_port)
    assert mud_port == String.to_integer(System.fetch_env!("MUD_PORT"))

    case :gen_tcp.listen(mud_port, [:binary, active: false, reuseaddr: true]) do
      {:ok, probe} ->
        :ok = :gen_tcp.close(probe)

      {:error, reason} ->
        flunk("MUD_PORT #{mud_port} is busy: #{inspect(reason)}")
    end

    TestPluginStartup.with_peer(
      names,
      names,
      [{:alchemy_core, AlchemyCore.TcpListener, [port: mud_port]}],
      fn peer, result, listener -> fun.(peer, result, listener, mud_port) end
    )
  end

  defp boot_error(result) do
    case result do
      {:error,
       {:alchemy_core,
        {{:shutdown,
          {:failed_to_start_child, AlchemyCore.PluginSupervisor, {:shutdown, %Error{} = error}}},
         _}}} ->
        error

      other ->
        flunk("boot failed with an unexpected reason:\n#{inspect(other, pretty: true)}")
    end
  end
end
