defmodule AlchemyWeb.HealthSideEffectsTest do
  # S5: GET /health causes no repo-query telemetry, no event-bus
  # dispatch/subscriber telemetry traced for the request's own connection
  # process, no notifier metric change, and no new
  # AlchemyCore.Notifier.SessionRoutes binding. The whole observation (pause,
  # before snapshot, request, after snapshot) runs inside the peer as one
  # function so it never races the peer being stopped; see
  # AlchemyCore.TestPluginStartup.observe_health_request/1.
  use ExUnit.Case, async: false

  alias AlchemyCore.TestPluginStartup

  @stable_metric_keys [:queue_depth, :attempt_count, :failure_count, :dead_letter_count]

  test "GET /health has no repo, event-bus, notifier, or session-route side effects" do
    TestPluginStartup.with_web_peer([], fn peer, result ->
      assert {:ok, _started} = result

      observation =
        :peer.call(peer, TestPluginStartup, :observe_health_request, ["/health"], 30_000)

      assert {:ok, {{_proto, 200, _reason}, _headers, _body}} = observation.http_result

      assert observation.dispatches == [],
             "expected no AlchemyCore.EventBus.dispatch/2 call during the request, got: #{inspect(observation.dispatches)}"

      assert observation.repo_events == [],
             "expected no [:alchemy, :repo, :query] telemetry during the request, got: #{inspect(observation.repo_events)}"

      assert observation.bus_events == [],
             "expected no event-bus subscriber failed/dropped telemetry during the request, got: #{inspect(observation.bus_events)}"

      assert Map.take(observation.before_metrics, @stable_metric_keys) ==
               Map.take(observation.after_metrics, @stable_metric_keys)

      assert observation.before_bindings == observation.after_bindings
    end)
  end
end
