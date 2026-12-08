defmodule AlchemyMxp.Output do
  @moduledoc """
  Pure MXP formatter.

  `render/3` returns bytes that are not NVT-escaped. The handler calls
  `AlchemyCore.Telnet.Encoder.escape/1` once on the result.
  """

  @type segment :: {:markup, binary()} | {:text, binary()}

  @spec render(:open | :secure | :locked | :reset, [segment()], boolean()) :: binary()
  def render(_mode, _segments, _active?), do: :not_implemented
end
