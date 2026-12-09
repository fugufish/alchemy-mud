defmodule AlchemyRuntime.RuntimePluginsConfigTest do
  # S1: outside MIX_ENV=test, config/runtime.exs reads ALCHEMY_PLUGINS; under
  # :test it does not, so the committed config/test.exs value stands.
  # S3: unset or empty ALCHEMY_PLUGINS writes no :alchemy_runtime, :plugins
  # entry and no :connection override, in both :prod and :dev.
  # S5, S8: a set value becomes an ordered list of atoms, trimmed, in :prod
  # and :dev alike.
  # S6, S7: a set list that omits :alchemy_telnet clears the listener
  # protocol_handlers/handlers; a set list that includes it leaves the
  # committed :connection config standing.
  # S9: a blank segment raises with ALCHEMY_PLUGINS named in the message.
  use ExUnit.Case, async: false

  @root Path.expand("../../..", __DIR__)
  @runtime_exs Path.join(@root, "config/runtime.exs")

  setup do
    assert System.get_env("DB_PORT") not in [nil, ""],
           "export DB_PORT (set -a; . ./.env.worktree; set +a) before mix test"

    assert System.get_env("MUD_PORT") not in [nil, ""],
           "export MUD_PORT (set -a; . ./.env.worktree; set +a) before mix test"

    assert System.get_env("WEB_PORT") not in [nil, ""],
           "export WEB_PORT (set -a; . ./.env.worktree; set +a) before mix test"

    prior_alchemy_plugins = System.get_env("ALCHEMY_PLUGINS")

    on_exit(fn ->
      case prior_alchemy_plugins do
        nil -> System.delete_env("ALCHEMY_PLUGINS")
        value -> System.put_env("ALCHEMY_PLUGINS", value)
      end
    end)

    :ok
  end

  defp read_config(env, alchemy_plugins) do
    case alchemy_plugins do
      nil -> System.delete_env("ALCHEMY_PLUGINS")
      value -> System.put_env("ALCHEMY_PLUGINS", value)
    end

    Config.Reader.read!(@runtime_exs, env: env)
  end

  defp plugins_entry?(config) do
    config
    |> Keyword.get(:alchemy_runtime, [])
    |> Keyword.has_key?(:plugins)
  end

  defp plugins(config) do
    config
    |> Keyword.get(:alchemy_runtime, [])
    |> Keyword.get(:plugins)
  end

  defp tcp_listener_config(config) do
    config
    |> Keyword.get(:alchemy_core, [])
    |> Keyword.get(AlchemyCore.TcpListener, [])
  end

  test "S1: env: :test with ALCHEMY_PLUGINS set writes no :alchemy_runtime, :plugins entry" do
    config = read_config(:test, "alchemy_web")

    refute plugins_entry?(config)
  end

  @unset_or_empty [
    {:prod, nil},
    {:prod, ""},
    {:dev, nil},
    {:dev, ""}
  ]

  for {env, value} <- @unset_or_empty do
    test "S3: env: #{env} with ALCHEMY_PLUGINS=#{inspect(value)} writes no override" do
      config = read_config(unquote(env), unquote(value))

      refute plugins_entry?(config)

      listener_config = tcp_listener_config(config)
      refute Keyword.has_key?(listener_config, :connection)
      assert Keyword.has_key?(listener_config, :port)
    end
  end

  test "S5: env: :prod resolves a comma-separated list, trimmed, in order" do
    assert plugins(read_config(:prod, "alchemy_web")) == [:alchemy_web]

    assert plugins(read_config(:prod, "alchemy_web,alchemy_mccp")) ==
             [:alchemy_web, :alchemy_mccp]

    assert plugins(read_config(:prod, "alchemy_web, alchemy_mccp")) ==
             [:alchemy_web, :alchemy_mccp]
  end

  test "S6: env: :prod with a list omitting :alchemy_telnet clears the listener keys" do
    config = read_config(:prod, "alchemy_web")

    connection = Keyword.get(tcp_listener_config(config), :connection, [])

    assert Keyword.get(connection, :protocol_handlers) == []
    assert Keyword.get(connection, :handlers) == []
  end

  test "S7: env: :prod with a list including :alchemy_telnet writes no :connection override" do
    config = read_config(:prod, "alchemy_telnet")

    assert plugins(config) == [:alchemy_telnet]
    refute Keyword.has_key?(tcp_listener_config(config), :connection)
  end

  test "S8: env: :dev resolves ALCHEMY_PLUGINS the same as :prod" do
    assert plugins(read_config(:dev, "alchemy_web")) == [:alchemy_web]
  end

  @blank_segment_values ["alchemy_web,,alchemy_mccp", "alchemy_web,"]

  for value <- @blank_segment_values do
    test "S9: ALCHEMY_PLUGINS=#{value} raises with ALCHEMY_PLUGINS in the message" do
      error =
        assert_raise(RuntimeError, fn ->
          read_config(:prod, unquote(value))
        end)

      assert Exception.message(error) =~ "ALCHEMY_PLUGINS"
    end
  end
end
