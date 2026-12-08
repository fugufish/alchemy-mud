defmodule AlchemyCore.TcpListenerConfigTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.PluginRegistry
  alias AlchemyCore.TcpListener
  alias AlchemyCore.TestFixtures
  alias AlchemyCore.TestProtocol.{Gated, Line}

  test "duplicate option owners fail before starting the listener" do
    assert {:error, {:duplicate_option_owner, 230, Line, Line}} =
             TcpListener.start_link(
               name: :duplicate_option_listener_test,
               port: 0,
               connection: [handlers: [Line, Line]]
             )

    assert Process.whereis(:duplicate_option_listener_test) == nil
  end

  test "missing protocol registration fails before starting the listener" do
    assert {:error, {:missing_protocol_handler, :missing_listener_handler_test}} =
             TcpListener.start_link(
               name: :missing_protocol_listener_test,
               port: 0,
               connection: [protocol_handlers: [:missing_listener_handler_test]]
             )

    assert Process.whereis(:missing_protocol_listener_test) == nil
  end

  test "a handler without options/0 fails before starting the listener" do
    assert {:error, {:invalid_protocol_handler, AlchemyCore.Session.Noop}} =
             TcpListener.start_link(
               name: :invalid_protocol_listener_test,
               port: 0,
               connection: [handlers: [AlchemyCore.Session.Noop]]
             )

    assert {:error, {:invalid_protocol_handler, AlchemyCore.NoSuchHandler}} =
             TcpListener.start_link(
               name: :invalid_protocol_listener_test,
               port: 0,
               connection: [handlers: [AlchemyCore.NoSuchHandler]]
             )

    assert Process.whereis(:invalid_protocol_listener_test) == nil
  end

  test "a non-list handlers value fails before starting the listener" do
    assert {:error, {:invalid_option, :handlers, nil}} =
             TcpListener.start_link(
               name: :non_list_handlers_listener_test,
               port: 0,
               connection: [handlers: nil]
             )

    assert Process.whereis(:non_list_handlers_listener_test) == nil
  end

  test "a direct tuple overlays a registered handler in place and direct opts win" do
    gated_key = :listener_overlay_tuple_gated
    line_key = :listener_overlay_tuple_line

    with_registrations(
      [
        registration(gated_key, Gated, []),
        registration(line_key, Line, keep: :registered, notify: :meta)
      ],
      fn ->
        assert {:ok, pid} =
                 start_listener(:overlay_tuple_listener,
                   protocol_handlers: [gated_key, line_key],
                   handlers: [{Line, [notify: :direct]}]
                 )

        assert listener_handlers(pid) == [
                 {Gated, []},
                 {Line, [keep: :registered, notify: :direct]}
               ]
      end
    )
  end

  test "a handler map overlays a registered handler in place and direct opts win" do
    gated_key = :listener_overlay_map_gated
    line_key = :listener_overlay_map_line

    with_registrations(
      [
        registration(gated_key, Gated, []),
        registration(line_key, Line, keep: :registered, notify: :meta)
      ],
      fn ->
        assert {:ok, pid} =
                 start_listener(:overlay_map_listener,
                   protocol_handlers: [gated_key, line_key],
                   handlers: [%{module: Line, notify: :from_map}]
                 )

        assert listener_handlers(pid) == [
                 {Gated, []},
                 {Line, [keep: :registered, notify: :from_map]}
               ]
      end
    )
  end

  test "a handler map with a non-atom key is rejected" do
    spec = %{"notify" => :direct, module: Line}

    assert {:error, {:invalid_protocol_handler, ^spec}} =
             TcpListener.start_link(
               name: :invalid_map_key_listener_test,
               port: 0,
               connection: [handlers: [spec]]
             )

    assert Process.whereis(:invalid_map_key_listener_test) == nil
  end

  test "a map opts pair and a 3-tuple handler are rejected" do
    assert {:error, {:invalid_protocol_handler, {Line, %{}}}} =
             TcpListener.start_link(
               name: :invalid_map_opts_listener_test,
               port: 0,
               connection: [handlers: [{Line, %{}}]]
             )

    assert {:error, {:invalid_protocol_handler, {Line, [], :extra}}} =
             TcpListener.start_link(
               name: :invalid_map_opts_listener_test,
               port: 0,
               connection: [handlers: [{Line, [], :extra}]]
             )

    assert Process.whereis(:invalid_map_opts_listener_test) == nil
  end

  test "a bare module that repeats a registered handler is a duplicate owner" do
    key = :listener_bare_duplicate_line

    with_registrations([registration(key, Line, [])], fn ->
      assert {:error, {:duplicate_option_owner, 230, Line, Line}} =
               TcpListener.start_link(
                 name: :bare_duplicate_listener_test,
                 port: 0,
                 connection: [protocol_handlers: [key], handlers: [Line]]
               )

      assert Process.whereis(:bare_duplicate_listener_test) == nil
    end)
  end

  test "a second direct entry for a registered module is a duplicate owner" do
    key = :listener_second_direct_line

    with_registrations([registration(key, Line, [])], fn ->
      assert {:error, {:duplicate_option_owner, 230, Line, Line}} =
               TcpListener.start_link(
                 name: :second_direct_listener_test,
                 port: 0,
                 connection: [
                   protocol_handlers: [key],
                   handlers: [{Line, [notify: :first]}, {Line, [notify: :second]}]
                 ]
               )

      assert Process.whereis(:second_direct_listener_test) == nil
    end)
  end

  test "non-keyword registration metadata fails instead of crashing" do
    key = :listener_bad_metadata_line
    metadata = %{keep: true}

    with_registrations([registration(key, Line, metadata)], fn ->
      assert {:error, {:invalid_protocol_handler, {Line, ^metadata}}} =
               TcpListener.start_link(
                 name: :bad_metadata_listener_test,
                 port: 0,
                 connection: [
                   protocol_handlers: [key],
                   handlers: [{Line, [notify: :direct]}]
                 ]
               )

      assert Process.whereis(:bad_metadata_listener_test) == nil
    end)
  end

  defp registration(key, module, metadata) do
    TestFixtures.registration(:protocol_handlers, key, :listener_config, module, metadata)
  end

  defp with_registrations(registrations, fun) do
    Enum.each(registrations, &insert_registration/1)

    try do
      fun.()
    after
      Enum.each(registrations, &delete_registration/1)
    end
  end

  defp insert_registration(registration) do
    registry_update(fn table ->
      true = :ets.insert(table, {{:protocol_handlers, registration.key}, registration})
    end)
  end

  defp delete_registration(registration) do
    registry_update(fn table ->
      true = :ets.delete(table, {:protocol_handlers, registration.key})
    end)
  end

  defp registry_update(fun) do
    table = PluginRegistry.table_name()
    owner = :ets.info(table, :owner)

    :sys.replace_state(owner, fn state ->
      fun.(table)
      state
    end)
  end

  defp start_listener(name, connection) do
    result =
      TcpListener.start_link(
        name: name,
        port: 0,
        connection: connection
      )

    with {:ok, pid} <- result do
      on_exit(fn -> stop_listener(pid) end)
      result
    end
  end

  defp stop_listener(pid) do
    if Process.alive?(pid) do
      ref = Process.monitor(pid)

      try do
        Supervisor.stop(pid)
      catch
        :exit, _reason -> :ok
      end

      receive do
        {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
      after
        5_000 ->
          Process.exit(pid, :kill)

          receive do
            {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
          end
      end
    end
  end

  defp listener_handlers(server) do
    server
    |> :sys.get_state()
    |> find_handlers()
  end

  defp find_handlers(%{connection: connection}) when is_list(connection) do
    Keyword.get(connection, :handlers)
  end

  defp find_handlers(list) when is_list(list) do
    Enum.find_value(list, &find_handlers/1)
  end

  defp find_handlers(tuple) when is_tuple(tuple) do
    tuple |> Tuple.to_list() |> find_handlers()
  end

  defp find_handlers(%{} = map) do
    map |> Map.values() |> find_handlers()
  end

  defp find_handlers(_other), do: nil
end
