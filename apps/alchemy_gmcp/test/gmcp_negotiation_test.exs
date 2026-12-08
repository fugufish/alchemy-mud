defmodule AlchemyGmcp.NegotiationTest do
  use ExUnit.Case, async: true
  import AlchemyGmcp.Wire

  defp open_offered(overrides \\ []) do
    wire = open(overrides)
    assert recv_exact(wire, will201()) == will201()
    wire
  end

  test "S2a init offers exactly WILL 201 and leaves local :wantyes" do
    wire = open()
    assert recv_exact(wire, will201()) == will201()
    no_bytes(wire)
    refute_receive {:alchemy_gmcp, :negotiated, _, _}, 200
    assert local(wire, 201) == :wantyes
  end

  test "S2b DO 201 settles local :yes without further bytes; a repeat is silent" do
    wire = open_offered()
    send_bytes(wire, do201())
    no_bytes(wire)
    assert_receive {:alchemy_gmcp, :negotiated, {:do, 201}, {:yes, :empty}}, 1_000
    assert local(wire, 201) == :yes

    send_bytes(wire, do201())
    no_bytes(wire)
    refute_receive {:alchemy_gmcp, :negotiated, _, _}, 200
  end

  test "S2c DONT 201 refuses the offer without further bytes; a repeat is silent" do
    wire = open_offered()
    send_bytes(wire, dont201())
    no_bytes(wire)
    assert_receive {:alchemy_gmcp, :negotiated, {:dont, 201}, {:no, :empty}}, 1_000
    assert local(wire, 201) == :no

    send_bytes(wire, dont201())
    no_bytes(wire)
    refute_receive {:alchemy_gmcp, :negotiated, _, _}, 200
  end

  test "S2d crossed DO 201 DO 201 settles once with no duplicate reply" do
    wire = open()
    send_bytes(wire, do201() <> do201())
    assert recv_exact(wire, will201()) == will201()
    no_bytes(wire)
    assert_receive {:alchemy_gmcp, :negotiated, {:do, 201}, {:yes, :empty}}, 1_000
    refute_receive {:alchemy_gmcp, :negotiated, _, _}, 200
    assert local(wire, 201) == :yes
  end

  test "S2e DONT 201 after enable answers exactly one WONT 201" do
    wire = open_offered()
    send_bytes(wire, do201())
    assert_receive {:alchemy_gmcp, :negotiated, {:do, 201}, {:yes, :empty}}, 1_000
    send_bytes(wire, dont201())
    assert recv_exact(wire, wont201()) == wont201()
    no_bytes(wire)
    assert local(wire, 201) == :no
  end

  test "S2f each WILL 201 draws its own DONT 201" do
    wire = open_offered()
    send_bytes(wire, <<255, 251, 201>>)
    assert recv_exact(wire, dont201()) == dont201()
    send_bytes(wire, <<255, 251, 201>>)
    assert recv_exact(wire, dont201()) == dont201()
    no_bytes(wire)
  end

  test "S2g another option draws no GMCP reply" do
    wire = open_offered()
    send_bytes(wire, <<255, 253, 99>>)
    assert recv_exact(wire, <<255, 252, 99>>) == <<255, 252, 99>>
    no_bytes(wire)
    refute_receive {:alchemy_gmcp, :negotiated, _, _}, 200
  end

  test "S2h offer timeout leaves local :no and a later DO 201 re-offers" do
    wire = open_offered(negotiation_timeout_ms: 100)
    assert_receive {:alchemy_gmcp, :negotiated, {:timeout, 201}, {:no, :empty}}, 1_000
    assert local(wire, 201) == :no

    send_bytes(wire, do201())
    assert recv_exact(wire, will201()) == will201()
    no_bytes(wire)
    assert_receive {:alchemy_gmcp, :negotiated, {:do, 201}, {:yes, :empty}}, 1_000
    assert local(wire, 201) == :yes
  end

  test "S2i the handler negotiates through AlchemyTelnet.QMethod" do
    path = :code.which(handler())
    assert is_list(path), "handler beam not found: #{inspect(path)}"
    assert {:ok, {_, [imports: imports]}} = :beam_lib.chunks(path, [:imports])
    assert {AlchemyTelnet.QMethod, :request, 4} in imports
    assert {AlchemyTelnet.QMethod, :inbound, 3} in imports
  end
end
