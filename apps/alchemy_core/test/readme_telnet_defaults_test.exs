defmodule AlchemyCore.ReadmeTelnetDefaultsTest do
  # T57 S4: the README documents the default telnet plugin and how to turn it off.
  use ExUnit.Case, async: true

  @readme Path.expand("../../../README.md", __DIR__)

  test "documents default enablement and opt-out" do
    readme = File.read!(@readme)
    section = baseline_section(readme)

    assert section =~ "enabled by default"
    assert section =~ "config :alchemy_runtime, :plugins, [:alchemy_telnet]"
    assert section =~ "protocol_handlers: [:telnet_baseline]"
    assert section =~ "%{module: AlchemyTelnet.Handler, offer: [{:will, 3}, {:will, 0}]}"

    assert section =~ "config :alchemy_runtime, :plugins, []"
    assert section =~ "protocol_handlers: []"
    assert section =~ "handlers: []"

    refute section =~ "not enabled by default"
    refute section =~ "Do not configure the key and direct handler together"

    [runtime_bullet] =
      Regex.run(~r/^- `apps\/alchemy_runtime`.*?(?=^- |^\s*$)/ms, readme)

    assert runtime_bullet =~ "config :alchemy_runtime, :plugins, [:alchemy_telnet]"
  end

  defp baseline_section(readme) do
    [_, rest] = String.split(readme, "### Baseline Telnet options", parts: 2)
    [section | _] = String.split(rest, ~r/^### /m, parts: 2)
    # Prose wraps, so match phrases regardless of line breaks.
    String.replace(section, ~r/\s+/, " ")
  end
end
