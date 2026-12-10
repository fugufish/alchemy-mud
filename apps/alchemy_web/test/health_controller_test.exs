defmodule AlchemyWeb.HealthControllerTest do
  # S4: GET /health against the peer-booted endpoint returns status 200,
  # a content-type of application/json (allowing a ; charset=utf-8 suffix),
  # and a decoded body of %{"status" => "ok"}.
  use ExUnit.Case, async: false

  alias AlchemyCore.TestPluginStartup

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    :ok
  end

  test "GET /health returns 200 application/json {\"status\":\"ok\"}" do
    secret = Base.encode64(:crypto.strong_rand_bytes(96))
    assert byte_size(secret) >= 64

    TestPluginStartup.with_web_peer([set_env_vars: [{"SECRET_KEY_BASE", secret}]], fn peer,
                                                                                      result ->
      assert {:ok, _started} = result

      assert {:ok, {{_proto, 200, _reason}, headers, body}} =
               :peer.call(peer, TestPluginStartup, :peer_http_get, ["/health"])

      content_type = header_value(headers, "content-type")
      assert content_type, "expected a content-type header, got: #{inspect(headers)}"
      assert String.starts_with?(content_type, "application/json")

      assert Jason.decode!(List.to_string(body)) == %{"status" => "ok"}
    end)
  end

  defp header_value(headers, key) do
    Enum.find_value(headers, fn {k, v} ->
      if String.downcase(List.to_string(k)) == key, do: List.to_string(v)
    end)
  end
end
