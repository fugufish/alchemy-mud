defmodule AlchemyCore.Telnet.Encoder do
  @moduledoc """
  Pure base Telnet (NVT) encoder.
  """

  @iac 255
  @sb 250
  @se 240

  @doc """
  NVT-encodes text: every `0xFF` byte is doubled to `IAC IAC` and every line
  feed is sent as `CR LF`. A `CR LF` already present is kept as one `CR LF`.
  """
  @spec escape(iodata) :: binary
  def escape(iodata) do
    iodata
    |> escape_iac()
    |> :binary.replace("\r\n", "\n", [:global])
    |> :binary.replace("\n", "\r\n", [:global])
  end

  @doc """
  Builds a Telnet command: `command(:will | :wont | :do | :dont, option)`, or
  `command(:subnegotiation, {option, payload})` with `0xFF` in the payload
  doubled.
  """
  @spec command(:will | :wont | :do | :dont, byte) :: binary
  @spec command(:subnegotiation, {byte, iodata}) :: iodata
  def command(:will, option), do: <<@iac, 251, option>>
  def command(:wont, option), do: <<@iac, 252, option>>
  def command(:do, option), do: <<@iac, 253, option>>
  def command(:dont, option), do: <<@iac, 254, option>>

  def command(:subnegotiation, {option, payload}),
    do: [<<@iac, @sb, option>>, escape_iac(payload), <<@iac, @se>>]

  defp escape_iac(iodata),
    do: iodata |> IO.iodata_to_binary() |> :binary.replace(<<@iac>>, <<@iac, @iac>>, [:global])
end
