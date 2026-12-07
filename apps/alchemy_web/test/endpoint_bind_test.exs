defmodule AlchemyWeb.EndpointBindTest do
  # S3: with WEB_BIND unset and WEB_PORT set from the environment, the
  # endpoint binds 127.0.0.1 at an OS-assigned port distinct from the
  # numeric WEB_PORT when booted as the sole plugin in an isolated peer.
  use ExUnit.Case, async: false

  alias AlchemyCore.TestPluginStartup

  test "endpoint binds 127.0.0.1 on an OS-assigned port distinct from WEB_PORT" do
    web_port = System.get_env("WEB_PORT")
    assert web_port not in [nil, ""], "export WEB_PORT before mix test"

    TestPluginStartup.with_web_peer([], fn peer, result ->
      assert {:ok, _started} = result

      endpoint = Module.concat(["AlchemyWeb", "Endpoint"])

      assert {:ok, info} =
               :peer.call(peer, Bandit.PhoenixAdapter, :server_info, [endpoint, :http])

      assert info.ip == {127, 0, 0, 1}
      assert is_integer(info.port)
      refute info.port == String.to_integer(web_port)
    end)
  end
end
