defmodule AlchemyCore.TcpListenerConfigTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.TcpListener
  alias AlchemyCore.TestProtocol.Line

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
end
