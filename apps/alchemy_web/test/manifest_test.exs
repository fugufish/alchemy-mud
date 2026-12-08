defmodule AlchemyWeb.ManifestTest do
  # S9: AlchemyWeb.Manifest's sole child is AlchemyWeb.Supervisor, which owns
  # the endpoint's lifecycle (T54 supersedes the T52 empty-shell contract).
  use ExUnit.Case, async: true

  defp manifest_module, do: Module.concat(["AlchemyWeb", "Manifest"])
  defp plugin_module, do: Module.concat(["Alchemy", "Plugin"])
  defp manifest_struct, do: Module.concat(["Alchemy", "Plugin", "Manifest"])
  defp web_supervisor, do: Module.concat(["AlchemyWeb", "Supervisor"])

  test "manifest's sole child is AlchemyWeb.Supervisor" do
    module = manifest_module()

    assert Code.ensure_loaded?(module), "expected #{inspect(module)} to be loaded"

    assert function_exported?(module, :manifest, 0),
           "expected #{inspect(module)} to export manifest/0"

    manifest = apply(module, :manifest, [])
    plugin = plugin_module()

    assert Code.ensure_loaded?(plugin)
    assert function_exported?(plugin, :contract_version, 0)
    assert manifest.__struct__ == manifest_struct()
    assert manifest.id == :alchemy_web
    assert manifest.version == "0.1.0"
    assert manifest.contract_version == apply(plugin, :contract_version, [])
    assert manifest.requires == []
    assert manifest.registrations == []
    assert manifest.children == [web_supervisor()]
    assert manifest.migrations == nil
  end
end
