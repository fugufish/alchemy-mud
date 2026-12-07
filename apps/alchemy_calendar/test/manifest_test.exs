defmodule AlchemyCalendar.ManifestTest do
  use ExUnit.Case, async: false

  test "loads through the plugin loader with core; registration is explicit and starts no new repo or scheduler" do
    assert {:ok, snapshot} = AlchemyCore.PluginLoader.load([:alchemy_calendar])
    assert snapshot.ids == [:calendar]
    assert snapshot.registrations == []
    assert snapshot.children == [%{id: :calendar, specs: []}]

    manifest = apply(Module.concat(["AlchemyCalendar", "Manifest"]), :manifest, [])
    assert %Alchemy.Plugin.Manifest{id: :calendar, version: "0.1.0"} = manifest
    assert manifest.contract_version == Alchemy.Plugin.contract_version()
    assert manifest.requires == []
    assert manifest.registrations == []
    assert manifest.children == []
    assert manifest.migrations == nil
    assert Application.spec(:alchemy_calendar, :mod) == []
    assert Application.get_env(:alchemy_calendar, :ecto_repos) == nil
    assert Application.get_env(:alchemy_runtime, :plugins) == []

    refute Enum.any?(Process.registered(), fn name ->
             name |> Atom.to_string() |> String.starts_with?("Elixir.AlchemyCalendar")
           end)

    root_mix = Path.expand("../../../mix.exs", __DIR__)
    {:ok, ast} = root_mix |> File.read!() |> Code.string_to_quoted()

    {_, release_body} =
      Macro.prewalk(ast, nil, fn
        {:defp, _, [{:releases, _, _}, [do: body]]} = node, _ -> {node, body}
        node, acc -> {node, acc}
      end)

    {releases, _} = Code.eval_quoted(release_body)
    assert releases[:alchemy][:applications][:alchemy_calendar] == :load
  end
end
