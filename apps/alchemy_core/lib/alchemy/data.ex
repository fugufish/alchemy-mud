defmodule Alchemy.Data do
  @moduledoc """
  Transport-neutral `{:data, name, payload}` term and its name rules.

  `valid_name?/1` is the outbound message rule, at least two dotted ASCII
  segments, as in `"Room.Info"`. `valid_package?/1` is the same segment
  grammar with one or more segments, as in `"Room"` or `"Char.Skills"`.
  Both reject non-binaries, invalid UTF-8, and non-ASCII input, and neither
  raises.

      segment = [A-Za-z][A-Za-z0-9_]*
      name = segment ("." segment)+
      package = segment ("." segment)*
  """

  @typedoc "A structured outbound term. `name` is a message name, not a bare package."
  @type t :: {:data, name :: String.t(), payload :: term()}

  @name ~r/\A[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+\z/
  @package ~r/\A[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)*\z/

  @doc """
  Whether `name` may be sent as a data message.

  Requires at least two dotted ASCII segments. `"Room"`, `"Room."`,
  `".Info"`, a space, invalid UTF-8, and any non-binary are rejected.
  """
  @spec valid_name?(term()) :: boolean()
  def valid_name?(name) when is_binary(name) do
    String.valid?(name) and Regex.match?(@name, name)
  end

  def valid_name?(_name), do: false

  @doc """
  Whether `name` is a package name.

  A package is one or more dotted ASCII segments. Invalid UTF-8 and any
  non-binary are rejected.
  """
  @spec valid_package?(term()) :: boolean()
  def valid_package?(name) when is_binary(name) do
    String.valid?(name) and Regex.match?(@package, name)
  end

  def valid_package?(_name), do: false
end
