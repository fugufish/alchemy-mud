defmodule AlchemyMlsp.Wire do
  @moduledoc false
  import ExUnit.Assertions
  alias AlchemyCore.TestPipeline

  def do24, do: <<255, 253, 24>>
  def will24, do: <<255, 251, 24>>
  def wont24, do: <<255, 252, 24>>
  def send24, do: <<255, 250, 24, 1, 255, 240>>

  def is(payload),
    do:
      <<255, 250, 24, 0>> <>
        :binary.replace(payload, <<255>>, <<255, 255>>, [:global]) <> <<255, 240>>

  def link_bytes({:link, text}), do: "\e[4m" <> text <> "\e[24m"

  def link_bytes({label, text, command}) when label in [:send, :prompt] do
    "\e]68;1;" <>
      String.upcase(Atom.to_string(label)) <>
      ";" <>
      command <>
      "\a" <>
      link_bytes({:link, text})
  end

  def link_bytes({:menu, text, pairs}) do
    body =
      Enum.map_join(pairs, "", fn {name, command} -> "{" <> name <> "}{" <> command <> "}" end)

    "\e]68;1;MENU;" <> body <> "\a" <> link_bytes({:link, text})
  end

  def recv_exact(wire, expected, timeout \\ 1_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    assert collect(wire, byte_size(expected), deadline, <<>>) == expected
  end

  defp collect(wire, size, deadline, acc) when byte_size(acc) < size do
    remaining = max(deadline - System.monotonic_time(:millisecond), 1)

    case TestPipeline.recv(wire, remaining) do
      {:ok, bytes} -> collect(wire, size, deadline, acc <> bytes)
      other -> flunk("expected #{size} bytes, got #{inspect(acc)} then #{inspect(other)}")
    end
  end

  defp collect(_wire, _size, _deadline, acc), do: acc

  def step(wire, bytes, expected) do
    assert :ok = TestPipeline.send_bytes(wire, bytes)
    recv_exact(wire, expected)
  end
end
