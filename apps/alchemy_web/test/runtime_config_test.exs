defmodule AlchemyWeb.RuntimeConfigTest do
  # S1: WEB_PORT missing from the environment raises an error naming WEB_PORT.
  # S2: WEB_PORT present but invalid (non-integer, 0, 65536, negative) raises
  # an error naming WEB_PORT for each case.
  use ExUnit.Case, async: false

  @root Path.expand("../../..", __DIR__)
  @runtime_exs Path.join(@root, "config/runtime.exs")
  @required_message "WEB_PORT is required and has no default"
  @invalid_message "WEB_PORT must be an integer between 1 and 65535"

  setup do
    assert System.get_env("DB_PORT") not in [nil, ""],
           "export DB_PORT (set -a; . ./.env.worktree; set +a) before mix test"

    assert System.get_env("MUD_PORT") not in [nil, ""],
           "export MUD_PORT (set -a; . ./.env.worktree; set +a) before mix test"

    web_port = System.get_env("WEB_PORT")

    on_exit(fn ->
      case web_port do
        nil -> System.delete_env("WEB_PORT")
        value -> System.put_env("WEB_PORT", value)
      end
    end)

    :ok
  end

  defp read_runtime_config do
    Config.Reader.read!(@runtime_exs, env: :test)
    nil
  rescue
    error -> error
  end

  test "S1: WEB_PORT missing raises an error naming WEB_PORT" do
    System.delete_env("WEB_PORT")

    error = read_runtime_config()
    assert error, "expected Config.Reader.read!/2 to raise with WEB_PORT unset"
    assert Exception.message(error) =~ @required_message
  end

  @invalid_web_ports ["not-a-number", "0", "65536", "-1"]

  for value <- @invalid_web_ports do
    test "S2: WEB_PORT=#{value} raises an error naming WEB_PORT" do
      System.put_env("WEB_PORT", unquote(value))

      error = read_runtime_config()
      assert error, "expected Config.Reader.read!/2 to raise for WEB_PORT=#{unquote(value)}"
      assert Exception.message(error) =~ @invalid_message
    end
  end
end
