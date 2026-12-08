defmodule AlchemyCore.ConnectionWantnoTest do
  # Synchronous so the fixture module below is loaded before any test runs.
  use ExUnit.Case, async: false

  alias AlchemyCore.{Connection, TestPipeline}
  alias AlchemyCore.WantnoFixture

  # Option 42 is the fixture's local (WILL/WONT) option, 43 its remote
  # (DO/DONT) option. A request on option 44 makes the fixture emit a verb
  # for option 42 outside a request for 42, so owner-emitted verbs at
  # :wantno are observed separately from request_option/3's own queue update.

  test "S14 restore then re-suppress queues WILL until the peer DONT, then settles :yes" do
    {wire, conn} = settle_local_yes()

    assert :ok = request(conn, :wont, 42)
    assert TestPipeline.recv(wire) == {:ok, iac(:wont, 42)}
    assert_receive {:wantno_fixture, {:request, :wont, 42}, %{us: {:wantno, :empty}}}
    assert local(conn, 42) == :wantno
    refute_output(wire)

    assert :ok = request(conn, :will, 42)
    assert_receive {:wantno_fixture, {:request, :will, 42}, %{us: {:wantno, :opposite}}}
    assert local(conn, 42) == :wantno
    refute_output(wire)

    # The WILL can only reach the wire if core settled :no before the owner ran.
    assert :ok = TestPipeline.send_bytes(wire, iac(:dont, 42))
    assert TestPipeline.recv(wire) == {:ok, iac(:will, 42)}
    assert_receive {:wantno_fixture, {:dont, 42}, %{us: {:wantyes, :empty}}}
    assert local(conn, 42) == :wantyes
    refute_output(wire)

    assert :ok = TestPipeline.send_bytes(wire, iac(:do, 42))
    assert_receive {:wantno_fixture, {:do, 42}, %{us: {:yes, :empty}}}
    assert local(conn, 42) == :yes
    refute_output(wire)
    assert Process.alive?(conn)
  end

  test "S14 peer DONT at local :wantno with an empty queue settles :no with no reply" do
    {wire, conn} = enter_wantno_empty()

    assert :ok = TestPipeline.send_bytes(wire, iac(:dont, 42))
    assert_receive {:wantno_fixture, {:dont, 42}, %{us: {:no, :empty}}}
    assert local(conn, 42) == :no
    refute_output(wire)
  end

  test "S14 peer WONT at remote :wantno with a queued opposite sends one DO" do
    {wire, conn} = enter_remote_wantno_opposite()

    assert :ok = TestPipeline.send_bytes(wire, iac(:wont, 43))
    assert TestPipeline.recv(wire) == {:ok, iac(:do, 43)}
    assert_receive {:wantno_fixture, {:wont, 43}, %{him: {:wantyes, :empty}}}
    assert remote(conn, 43) == :wantyes
    refute_output(wire)
  end

  test "S15 peer DONT at :wantyes settles :no with no WONT" do
    wire = open(offer: [{:will, 42}])
    conn = TestPipeline.conn_pid(wire)
    assert TestPipeline.recv(wire) == {:ok, iac(:will, 42)}
    assert local(conn, 42) == :wantyes

    assert :ok = TestPipeline.send_bytes(wire, iac(:dont, 42))
    assert_receive {:wantno_fixture, {:dont, 42}, %{us: {:no, :empty}}}
    assert local(conn, 42) == :no
    refute_output(wire)
    assert Process.alive?(conn)
  end

  # :wantno is decided from the side's state after core applies the inbound
  # verb, at the start of the owner call. A peer DONT at :yes has already
  # moved the side to :no, so the owner's WONT is not a disable from :yes.
  test "S15 peer DONT at :yes sends exactly one WONT and settles :no" do
    {wire, conn} = settle_local_yes()

    assert :ok = TestPipeline.send_bytes(wire, iac(:dont, 42))
    assert TestPipeline.recv(wire) == {:ok, iac(:wont, 42)}
    assert_receive {:wantno_fixture, {:dont, 42}, %{us: {:no, :empty}}}
    assert local(conn, 42) == :no
    refute_output(wire)
    assert Process.alive?(conn)
  end

  test "S17 peer DO at local :wantno with an empty queue settles :no with no reply" do
    {wire, conn} = enter_wantno_empty()

    assert :ok = TestPipeline.send_bytes(wire, iac(:do, 42))
    assert_receive {:wantno_fixture, {:do, 42}, %{us: {:no, :empty}}}
    assert local(conn, 42) == :no
    refute_output(wire)
    assert Process.alive?(conn)
  end

  test "S17 peer DO at local :wantno with a queued opposite settles :yes with no reply" do
    {wire, conn} = enter_wantno_opposite()

    assert :ok = TestPipeline.send_bytes(wire, iac(:do, 42))
    assert_receive {:wantno_fixture, {:do, 42}, %{us: {:yes, :empty}}}
    assert local(conn, 42) == :yes
    refute_output(wire)
    assert Process.alive?(conn)
  end

  test "S17 peer WILL at remote :wantno with an empty queue settles :no with no reply" do
    {wire, conn} = enter_remote_wantno_empty()

    assert :ok = TestPipeline.send_bytes(wire, iac(:will, 43))
    assert_receive {:wantno_fixture, {:will, 43}, %{him: {:no, :empty}}}
    assert remote(conn, 43) == :no
    refute_output(wire)
    assert Process.alive?(conn)
  end

  test "S17 peer WILL at remote :wantno with a queued opposite settles :yes with no reply" do
    {wire, conn} = enter_remote_wantno_opposite()

    assert :ok = TestPipeline.send_bytes(wire, iac(:will, 43))
    assert_receive {:wantno_fixture, {:will, 43}, %{him: {:yes, :empty}}}
    assert remote(conn, 43) == :yes
    refute_output(wire)
    assert Process.alive?(conn)
  end

  test "S18 an owner-emitted WILL at :wantno is held as :opposite and not sent" do
    {wire, conn} = enter_wantno_empty()

    assert :ok = request(conn, :will, 44)
    assert_receive {:wantno_fixture, {:request, :will, 44}, %{us: {:wantno, :opposite}}}
    assert local(conn, 42) == :wantno
    refute_output(wire)

    assert :ok = TestPipeline.send_bytes(wire, iac(:do, 42))
    assert_receive {:wantno_fixture, {:do, 42}, %{us: {:yes, :empty}}}
    assert local(conn, 42) == :yes
    refute_output(wire)
  end

  test "S18 an owner-emitted WONT at :wantno sends nothing and clears :opposite" do
    {wire, conn} = enter_wantno_opposite()

    assert :ok = request(conn, :wont, 44)
    assert_receive {:wantno_fixture, {:request, :wont, 44}, %{us: {:wantno, :empty}}}
    assert local(conn, 42) == :wantno
    refute_output(wire)

    assert :ok = TestPipeline.send_bytes(wire, iac(:do, 42))
    assert_receive {:wantno_fixture, {:do, 42}, %{us: {:no, :empty}}}
    assert local(conn, 42) == :no
    refute_output(wire)
  end

  test "S18 a repeated request_option(:will) at :wantno keeps :opposite without a verb" do
    {wire, conn} = enter_wantno_opposite()

    assert :ok = request(conn, :will, 42)
    assert_receive {:wantno_fixture, {:request, :will, 42}, %{us: {:wantno, :opposite}}}
    assert local(conn, 42) == :wantno
    refute_output(wire)

    assert :ok = TestPipeline.send_bytes(wire, iac(:dont, 42))
    assert TestPipeline.recv(wire) == {:ok, iac(:will, 42)}
    assert_receive {:wantno_fixture, {:dont, 42}, %{us: {:wantyes, :empty}}}
    assert local(conn, 42) == :wantyes
    refute_output(wire)
  end

  test "S18 request_option(:wont) at :wantno clears :opposite with no duplicate WONT" do
    {wire, conn} = enter_wantno_opposite()

    assert :ok = request(conn, :wont, 42)
    assert_receive {:wantno_fixture, {:request, :wont, 42}, %{us: {:wantno, :empty}}}
    assert :ok = request(conn, :wont, 42)
    assert_receive {:wantno_fixture, {:request, :wont, 42}, %{us: {:wantno, :empty}}}
    assert local(conn, 42) == :wantno
    refute_output(wire)

    assert :ok = TestPipeline.send_bytes(wire, iac(:do, 42))
    assert_receive {:wantno_fixture, {:do, 42}, %{us: {:no, :empty}}}
    assert local(conn, 42) == :no
    refute_output(wire)
  end

  # The plan: a positive request at :wantno records :opposite in core and
  # then calls the owner. An owner that ignores the request leaves its own
  # queue :empty, so the next DO settles core :yes while that owner ends :no.
  # Keeping the two in step is the owner's obligation.
  test "S18 a positive request an owner ignores is still queued by core" do
    {wire, conn} = enter_wantno_empty(ignore_positive_request: true)

    assert :ok = request(conn, :will, 42)
    assert_receive {:wantno_fixture, {:request, :will, 42}, %{us: {:wantno, :empty}}}
    assert local(conn, 42) == :wantno
    refute_output(wire)

    assert :ok = TestPipeline.send_bytes(wire, iac(:do, 42))
    assert_receive {:wantno_fixture, {:do, 42}, %{us: {:no, :empty}}}
    assert local(conn, 42) == :yes
    refute_output(wire)
    assert Process.alive?(conn)
  end

  test "S18 :wantno has no timer: it outlasts negotiation_timeout_ms without a verb" do
    {wire, conn} = enter_wantno_empty(negotiation_timeout_ms: 50)

    refute_receive {:wantno_fixture, {:timeout, 42}, _}, 250
    assert local(conn, 42) == :wantno
    refute_output(wire)

    assert :ok = request(conn, :will, 42)
    assert_receive {:wantno_fixture, {:request, :will, 42}, %{us: {:wantno, :opposite}}}
    refute_receive {:wantno_fixture, {:timeout, 42}, _}, 250
    assert local(conn, 42) == :wantno
    refute_output(wire)
    assert Process.alive?(conn)
  end

  # Peer-initiated enables reach :yes from :requested, so no :wantyes timer
  # is armed while a test waits.
  defp settle_local_yes(opts \\ []) do
    wire = open(opts)
    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, iac(:do, 42))
    assert TestPipeline.recv(wire) == {:ok, iac(:will, 42)}
    assert_receive {:wantno_fixture, {:do, 42}, %{us: {:yes, :empty}}}
    assert local(conn, 42) == :yes
    refute_output(wire)
    {wire, conn}
  end

  defp enter_wantno_empty(opts \\ []) do
    {wire, conn} = settle_local_yes(opts)
    assert :ok = request(conn, :wont, 42)
    assert TestPipeline.recv(wire) == {:ok, iac(:wont, 42)}
    assert_receive {:wantno_fixture, {:request, :wont, 42}, %{us: {:wantno, :empty}}}
    assert local(conn, 42) == :wantno
    refute_output(wire)
    {wire, conn}
  end

  defp enter_wantno_opposite do
    {wire, conn} = enter_wantno_empty()
    assert :ok = request(conn, :will, 42)
    assert_receive {:wantno_fixture, {:request, :will, 42}, %{us: {:wantno, :opposite}}}
    assert local(conn, 42) == :wantno
    refute_output(wire)
    {wire, conn}
  end

  defp settle_remote_yes do
    wire = open([])
    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, iac(:will, 43))
    assert TestPipeline.recv(wire) == {:ok, iac(:do, 43)}
    assert_receive {:wantno_fixture, {:will, 43}, %{him: {:yes, :empty}}}
    assert remote(conn, 43) == :yes
    refute_output(wire)
    {wire, conn}
  end

  defp enter_remote_wantno_empty do
    {wire, conn} = settle_remote_yes()
    assert :ok = request(conn, :dont, 43)
    assert TestPipeline.recv(wire) == {:ok, iac(:dont, 43)}
    assert_receive {:wantno_fixture, {:request, :dont, 43}, %{him: {:wantno, :empty}}}
    assert remote(conn, 43) == :wantno
    refute_output(wire)
    {wire, conn}
  end

  defp enter_remote_wantno_opposite do
    {wire, conn} = enter_remote_wantno_empty()
    assert :ok = request(conn, :do, 43)
    assert_receive {:wantno_fixture, {:request, :do, 43}, %{him: {:wantno, :opposite}}}
    assert remote(conn, 43) == :wantno
    refute_output(wire)
    {wire, conn}
  end

  defp open(opts) do
    TestPipeline.open(:test_transport,
      handlers: [
        {WantnoFixture,
         notify: self(),
         offer: Keyword.get(opts, :offer, []),
         ignore_positive_request: Keyword.get(opts, :ignore_positive_request, false)}
      ],
      session: {AlchemyCore.TestSession, notify: self()},
      negotiation_timeout_ms: Keyword.get(opts, :negotiation_timeout_ms, 5_000)
    )
  end

  defp request(conn, verb, option), do: apply(Connection, :request_option, [conn, verb, option])

  defp local(conn, option), do: Connection.info(conn).options[option].local
  defp remote(conn, option), do: Connection.info(conn).options[option].remote

  defp iac(:will, option), do: <<255, 251, option>>
  defp iac(:wont, option), do: <<255, 252, option>>
  defp iac(:do, option), do: <<255, 253, option>>
  defp iac(:dont, option), do: <<255, 254, option>>

  defp refute_output(wire) do
    Process.sleep(30)
    assert wire.client |> :sys.get_state() |> Map.fetch!(:output) |> :queue.to_list() == []
  end
end

defmodule AlchemyCore.WantnoFixture do
  @moduledoc false
  # A generic owner keeping its own RFC 1143 state, independent of any
  # protocol plugin. It accepts every peer enable from :no.
  @behaviour Alchemy.Protocol.Handler

  @impl true
  def options, do: [42, 43, 44]

  @impl true
  def init(opts) do
    {q, outs} =
      Enum.reduce(Keyword.get(opts, :offer, []), {%{}, []}, fn {verb, option}, {q, outs} ->
        {q, more} = request(q, side(verb), option, action(verb))
        {q, outs ++ more}
      end)

    {:ok,
     %{
       q: q,
       notify: Keyword.get(opts, :notify),
       ignore_positive_request: Keyword.get(opts, :ignore_positive_request, false)
     }, outs}
  end

  @impl true
  def negotiate({:request, verb, 44} = event, state) when verb in [:will, :wont] do
    {q, _outs} = request(state.q, :us, 42, action(verb))
    state = %{state | q: q}
    notify(state, event, 42)
    {:ok, state, [{verb, 42}]}
  end

  def negotiate({:request, verb, option} = event, %{ignore_positive_request: true} = state)
      when verb in [:will, :do] do
    notify(state, event, option)
    {:ok, state, []}
  end

  def negotiate({:request, verb, option} = event, state)
      when verb in [:will, :wont, :do, :dont] do
    {q, outs} = request(state.q, side(verb), option, action(verb))
    state = %{state | q: q}
    notify(state, event, option)
    {:ok, state, outs}
  end

  def negotiate({:timeout, option} = event, state) do
    q =
      Enum.reduce([:us, :him], state.q, fn side, q ->
        case get(q, side, option) do
          {:wantyes, _queue} -> Map.put(q, {side, option}, {:no, :empty})
          _other -> q
        end
      end)

    state = %{state | q: q}
    notify(state, event, option)
    {:ok, state, []}
  end

  def negotiate({verb, option} = event, state) when verb in [:will, :wont, :do, :dont] do
    side = if verb in [:do, :dont], do: :us, else: :him

    {next, outs} =
      if verb in [:will, :do],
        do: on_positive(get(state.q, side, option), side, option),
        else: on_negative(get(state.q, side, option), side, option)

    state = %{state | q: Map.put(state.q, {side, option}, next)}
    notify(state, event, option)
    {:ok, state, outs}
  end

  @impl true
  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode(_message, _state), do: :pass

  defp request(q, side, option, action) do
    {next, outs} = on_request(get(q, side, option), action, side, option)
    {Map.put(q, {side, option}, next), outs}
  end

  defp on_request({:no, _}, :enable, side, option),
    do: {{:wantyes, :empty}, [{enable(side), option}]}

  defp on_request({:yes, _}, :enable, _side, _option), do: {{:yes, :empty}, []}
  defp on_request({:wantno, _}, :enable, _side, _option), do: {{:wantno, :opposite}, []}
  defp on_request({:wantyes, _}, :enable, _side, _option), do: {{:wantyes, :empty}, []}
  defp on_request({:no, _}, :disable, _side, _option), do: {{:no, :empty}, []}

  defp on_request({:yes, _}, :disable, side, option),
    do: {{:wantno, :empty}, [{disable(side), option}]}

  defp on_request({:wantno, _}, :disable, _side, _option), do: {{:wantno, :empty}, []}
  defp on_request({:wantyes, _}, :disable, _side, _option), do: {{:wantyes, :opposite}, []}

  defp on_positive({:no, _}, side, option), do: {{:yes, :empty}, [{enable(side), option}]}
  defp on_positive({:yes, _}, _side, _option), do: {{:yes, :empty}, []}
  defp on_positive({:wantno, :empty}, _side, _option), do: {{:no, :empty}, []}
  defp on_positive({:wantno, :opposite}, _side, _option), do: {{:yes, :empty}, []}
  defp on_positive({:wantyes, :empty}, _side, _option), do: {{:yes, :empty}, []}

  defp on_positive({:wantyes, :opposite}, side, option),
    do: {{:wantno, :empty}, [{disable(side), option}]}

  defp on_negative({:no, _}, _side, _option), do: {{:no, :empty}, []}
  defp on_negative({:yes, _}, side, option), do: {{:no, :empty}, [{disable(side), option}]}
  defp on_negative({:wantno, :empty}, _side, _option), do: {{:no, :empty}, []}

  defp on_negative({:wantno, :opposite}, side, option),
    do: {{:wantyes, :empty}, [{enable(side), option}]}

  defp on_negative({:wantyes, _}, _side, _option), do: {{:no, :empty}, []}

  defp get(q, side, option), do: Map.get(q, {side, option}, {:no, :empty})

  defp side(verb) when verb in [:will, :wont], do: :us
  defp side(verb) when verb in [:do, :dont], do: :him

  defp action(verb) when verb in [:will, :do], do: :enable
  defp action(verb) when verb in [:wont, :dont], do: :disable

  defp enable(:us), do: :will
  defp enable(:him), do: :do
  defp disable(:us), do: :wont
  defp disable(:him), do: :dont

  defp notify(%{notify: pid} = state, event, option) when is_pid(pid) do
    snapshot = %{us: get(state.q, :us, option), him: get(state.q, :him, option)}
    send(pid, {:wantno_fixture, event, snapshot})
  end

  defp notify(_state, _event, _option), do: :ok
end
