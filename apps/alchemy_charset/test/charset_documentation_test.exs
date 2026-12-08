defmodule AlchemyCharset.DocumentationTest do
  use ExUnit.Case, async: true

  @moduletag :docs

  test "S11 charset is off by default and the readme documents how to enable it" do
    root = Path.expand("../../..", __DIR__)
    config = File.read!(Path.join(root, "config/config.exs"))
    runtime = File.read!(Path.join(root, "config/runtime.exs"))
    refute config =~ "alchemy_charset"
    refute runtime =~ "alchemy_charset"
    # The committed default listener keeps only the baseline Telnet handler.
    assert config =~ "protocol_handlers: [:telnet_baseline]"
    refute config =~ ":charset"
    assert Application.fetch_env(:alchemy_runtime, :plugins) == {:ok, []}

    readme = File.read!(Path.join(root, "README.md"))
    parts = String.split(readme, "### CHARSET (option 42)", parts: 2)
    assert match?([_before, _section], parts)
    [_before, section] = parts
    assert section =~ ":alchemy_charset"
    assert section =~ ":charset"
    assert section =~ "protocol_handlers"
    assert section =~ ":telnet_baseline"
    assert section =~ ":alchemy_telnet"
  end
end
