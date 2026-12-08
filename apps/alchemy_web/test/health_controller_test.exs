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
    TestPluginStartup.with_web_peer([], fn peer, result ->
      assert {:ok, _started} = result

      endpoint = Module.concat(["AlchemyWeb", "Endpoint"])

      assert {:ok, {{127, 0, 0, 1}, port}} =
               :peer.call(peer, Bandit.PhoenixAdapter, :server_info, [endpoint, :http])

      url = ~c"http://127.0.0.1:#{port}/health"

      assert {:ok, {{_proto, 200, _reason}, headers, body}} =
               :httpc.request(:get, {url, []}, [], [])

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
