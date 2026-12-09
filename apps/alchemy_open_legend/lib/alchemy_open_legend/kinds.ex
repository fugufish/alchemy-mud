defmodule AlchemyOpenLegend.Kinds do
  @moduledoc "Versioned action and effect descriptors for Open Legend content."

  @spec action_kinds() :: [Alchemy.Ruleset.descriptor()]
  def action_kinds, do: [%{id: :cast, version: 1}]

  @spec effect_kinds() :: [Alchemy.Ruleset.descriptor()]
  def effect_kinds, do: [%{id: :harm, version: 1}]
end
