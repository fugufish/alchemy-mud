defmodule AlchemyWeb.HealthSideEffectsTest do
  # S5: the GET /health request exercised in health_controller_test.exs
  # causes no repo-query telemetry, no event-bus dispatch/subscriber
  # telemetry traced for the request, no notifier metric change, and no new
  # AlchemyCore.Notifier.SessionRoutes binding.
  use ExUnit.Case, async: false

  alias AlchemyCore.Notifier
  alias AlchemyCore.TestPluginStartup

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    :ok
  end

  @stable_metric_keys [:queue_depth, :attempt_count, :failure_count, :dead_letter_count]

  test "GET /health has no repo, event-bus, notifier, or session-route side effects" do
    Notifier.pause()
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)

    assert {:ok, before_metrics} = Notifier.metrics()
    before_bindings = :sys.get_state(Notifier.SessionRoutes).bindings

    TestPluginStartup.with_web_peer([], fn peer, result ->
      assert {:ok, _started} = result

      endpoint = Module.concat(["AlchemyWeb", "Endpoint"])

      assert {:ok, info} =
               :peer.call(peer, Bandit.PhoenixAdapter, :server_info, [endpoint, :http])

      test_pid = self()
      repo_ref = make_ref()
      bus_ref = make_ref()

      :telemetry.attach(
        {:health_side_effects_repo, repo_ref},
        [:alchemy, :repo, :query],
        fn _event, _measurements, _metadata, _config ->
          send(test_pid, {:repo_query, repo_ref})
        end,
        nil
      )

      :telemetry.attach_many(
        {:health_side_effects_bus, bus_ref},
        [
          [:alchemy, :event_bus, :subscriber, :failed],
          [:alchemy, :event_bus, :subscriber, :dropped]
        ],
        fn event, _measurements, _metadata, _config ->
          send(test_pid, {:bus_event, bus_ref, event})
        end,
        nil
      )

      :ok = :peer.call(peer, TestPluginStartup, :start_dispatch_trace, [])

      url = ~c"http://127.0.0.1:#{info.port}/health"

      assert {:ok, {{_proto, 200, _reason}, _headers, _body}} =
               :httpc.request(:get, {url, []}, [], [])

      dispatches = :peer.call(peer, TestPluginStartup, :collect_dispatch_trace, [])

      :telemetry.detach({:health_side_effects_repo, repo_ref})
      :telemetry.detach({:health_side_effects_bus, bus_ref})

      refute_received {:repo_query, ^repo_ref}
      refute_received {:bus_event, ^bus_ref, _event}

      assert dispatches == [],
             "expected no AlchemyCore.EventBus.dispatch/2 call during the request, got: #{inspect(dispatches)}"
    end)

    assert {:ok, after_metrics} = Notifier.metrics()
    after_bindings = :sys.get_state(Notifier.SessionRoutes).bindings

    assert Map.take(before_metrics, @stable_metric_keys) ==
             Map.take(after_metrics, @stable_metric_keys)

    assert before_bindings == after_bindings
  end
end
