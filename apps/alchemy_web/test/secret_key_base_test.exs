defmodule AlchemyWeb.SecretKeyBaseTest do
  # S6: the peer boots and serves GET /health even with SECRET_KEY_BASE
  # absent from its environment, and no literal SECRET_KEY_BASE value is
  # committed to the repo.
  use ExUnit.Case, async: false

  alias AlchemyCore.TestPluginStartup

  @endpoint Module.concat(["AlchemyWeb", "Endpoint"])

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    :ok
  end

  test "boots and serves /health with SECRET_KEY_BASE absent from the peer" do
    opts = [
      omit_nested_keys: [{:alchemy_web, @endpoint, :secret_key_base}],
      unset_env_vars: ["SECRET_KEY_BASE"]
    ]

    TestPluginStartup.with_web_peer(opts, fn peer, result ->
      assert {:ok, _started} = result

      assert {:ok, {{127, 0, 0, 1}, port}} =
               :peer.call(peer, Bandit.PhoenixAdapter, :server_info, [@endpoint, :http])

      url = ~c"http://127.0.0.1:#{port}/health"

      assert {:ok, {{_proto, 200, _reason}, _headers, _body}} =
               :httpc.request(:get, {url, []}, [], [])
    end)
  end

  describe "source scan" do
    @root Path.expand("../../..", __DIR__)

    @scan_globs [
      "config/**/*.exs",
      "apps/alchemy_web/**/*.{ex,exs}",
      "rel/**/*"
    ]

    @literal_secret ~r/SECRET_KEY_BASE\s*=\s*["'][^"']+["']/

    test "no committed literal SECRET_KEY_BASE assignment" do
      offenders =
        @scan_globs
        |> Enum.flat_map(&Path.wildcard(Path.join(@root, &1)))
        |> Enum.uniq()
        |> Enum.filter(&File.regular?/1)
        |> Enum.flat_map(fn path ->
          rel = Path.relative_to(path, @root)

          path
          |> File.read!()
          |> String.split("\n")
          |> Enum.with_index(1)
          |> Enum.filter(fn {line, _n} -> Regex.match?(@literal_secret, line) end)
          |> Enum.map(fn {line, n} -> "#{rel}:#{n}: #{line}" end)
        end)

      assert offenders == []
    end
  end
end
