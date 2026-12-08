defmodule AlchemyMxp.RegistrationTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{PluginLoader, TestPipeline, TestTransport}
  alias AlchemyTelnet.QMethod

  test "S1 manifest, loader, option 91, and core dependency closure" do
    assert %{} = QMethod.new()
    assert {:error, :in_memory} = TestTransport.listener_port(self())

    wire =
      TestPipeline.open(:test_transport,
        handlers: [{AlchemyMxp.Handler, []}],
        session: {AlchemyCore.TestSession, notify: self()}
      )

    assert is_pid(TestPipeline.conn_pid(wire))

    assert %Alchemy.Plugin.Manifest{
             id: :mxp,
             version: "0.1.0",
             requires: [],
             contract_version: version,
             registrations: [registration]
           } = AlchemyMxp.Manifest.manifest()

    assert version == Alchemy.Plugin.contract_version()
    assert registration.type == :protocol_handlers
    assert registration.key == :mxp
    assert registration.owner == :mxp
    assert registration.module == AlchemyMxp.Handler
    assert registration.contract_version == version
    assert registration.metadata == []

    assert {:ok, %{ids: [:mxp], registrations: [loaded]}} =
             PluginLoader.load([:alchemy_mxp])

    assert loaded.type == :protocol_handlers
    assert loaded.key == :mxp
    assert loaded.owner == :mxp
    assert loaded.module == AlchemyMxp.Handler
    assert loaded.contract_version == version
    assert AlchemyMxp.Handler.options() == [91]

    for app <- [:alchemy_core, :alchemy_telnet] do
      refute MapSet.member?(dependency_closure(app), :alchemy_mxp)
    end
  end

  defp dependency_closure(app, seen \\ MapSet.new()) do
    if MapSet.member?(seen, app) do
      seen
    else
      Enum.reduce(app_file_deps(app), MapSet.put(seen, app), &dependency_closure/2)
    end
  end

  defp app_file_deps(app) do
    path = Application.app_dir(app, "ebin/#{app}.app")

    case :file.consult(String.to_charlist(path)) do
      {:ok, [{:application, ^app, props}]} ->
        Keyword.get(props, :applications, []) ++
          Keyword.get(props, :included_applications, []) ++
          Keyword.get(props, :optional_applications, [])

      _other ->
        []
    end
  rescue
    ArgumentError -> []
  end
end
