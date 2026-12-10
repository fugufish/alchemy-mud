defmodule AlchemyWeb.SecretKeyBaseTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.TestPluginStartup

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    :ok
  end

  for {label, env_opts} <- [
        {"absent", [unset_env_vars: ["SECRET_KEY_BASE"]]},
        {"63 bytes", [set_env_vars: [{"SECRET_KEY_BASE", :short_secret}]]}
      ] do
    test "refuses only the web plugin when the OS secret is #{label}" do
      secret = Base.encode64(:crypto.strong_rand_bytes(48)) |> binary_part(0, 63)
      assert byte_size(secret) == 63

      opts =
        unquote(Macro.escape(env_opts))
        |> Keyword.update(:set_env_vars, [], fn entries ->
          Enum.map(entries, fn {name, _} -> {name, secret} end)
        end)
        |> Keyword.merge(plugins: [:alchemy_web, :alchemy_telnet, :alchemy_accounts])

      TestPluginStartup.with_web_peer(opts, fn peer, result ->
        assert {:ok, started} = result
        assert :alchemy_core in started
        assert is_pid(:peer.call(peer, Process, :whereis, [AlchemyCore.TcpListener]))

        assert {:ok, registration} =
                 :peer.call(peer, AlchemyCore.PluginRegistry, :fetch, [
                   :protocol_handlers,
                   :telnet_baseline
                 ])

        assert registration.owner == :telnet

        loaded =
          :peer.call(peer, Application, :loaded_applications, [])
          |> Enum.map(&elem(&1, 0))

        assert :alchemy_accounts in loaded

        children = :peer.call(peer, Supervisor, :which_children, [AlchemyCore.PluginSupervisor])
        refute Enum.any?(children, fn {id, _, _, _} -> id == {:plugin, :alchemy_web} end)
      end)
    end
  end

  describe "source scan" do
    @root Path.expand("../../..", __DIR__)

    @scan_globs [
      "config/**/*.exs",
      "apps/alchemy_web/**/*.{ex,exs}",
      "apps/alchemy_accounts/**/*.{ex,exs}",
      "apps/alchemy_core/test/support/plugin_startup.ex",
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
