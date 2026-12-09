defmodule AlchemyCore.CommandVerbTable do
  @moduledoc """
  Pure resolution of command verbs to the commands that answer them.

  `build/2` takes ordered descriptors `%{registration: registration, requires:
  direct_requires}`, where `requires` is the declaring manifest's direct
  dependency list, plus the runtime `command_overrides` map of verb string to
  `{owner, name}`. Only `:commands` registrations whose metadata has a
  `:verbs` key take part; others are ignored. It creates no ETS table.

  Verbs match exactly. A verb with one ordinary claimant maps to that
  registration. A verb whose claimants all declare `variant: true` maps to
  that ordered list, including a single variant claimant. Several ordinary
  claimants are settled only by:

    * a runtime override naming one of the verb's claimants, or
    * a command whose `overrides` target is the sole other claimant, with
      that owner on the declaring manifest's direct `requires`.

  Three or more ordinary claimants need a runtime override, or `variant:
  true` on every claimant. An override cannot settle two commands of the
  same plugin. A verb claimed by both variant and ordinary commands is
  always `{:verb_conflict, verb, claimants}`; no override settles it. A
  `command_overrides` entry whose target is a claimant of an all-variant
  verb fails with `{:command_override_conflict, verb, details}` and does not
  narrow the list. `details` includes the configured key and the variant
  keys.
  Load order never selects a winner. Anything else is
  `{:verb_conflict, verb, claimants}`. A declared or runtime override whose
  target is missing or does not claim the verb is
  `{:invalid_command_override, detail}`; a runtime choice that contradicts a
  valid declared override is `{:command_override_conflict, verb, details}`;
  a variant that declares `overrides` is `{:invalid_command, detail}`.
  """

  alias Alchemy.Plugin.Registration
  alias AlchemyCore.PluginLoader.Error

  @type descriptor :: %{registration: Registration.t(), requires: [atom()]}
  @type entry :: Registration.t() | [Registration.t()]
  @type t :: %{optional(String.t()) => entry()}

  @doc """
  Resolves every declared verb, or returns the first resolution error.
  """
  @spec build([descriptor()], term()) :: {:ok, t()} | {:error, Error.t()}
  def build(descriptors, command_overrides) when is_list(descriptors) do
    commands = Enum.filter(descriptors, &command?(&1.registration))

    with :ok <- validate_config(command_overrides),
         :ok <- validate_declarations(commands) do
      resolve(commands, command_overrides)
    end
  end

  @doc """
  Exact-match lookup. Returns one registration for an ordinary verb, the
  ordered list for any variant verb (including a single claimant), or `:error`.
  """
  @spec lookup(t(), String.t()) :: entry() | :error
  def lookup(table, verb) when is_map(table), do: Map.get(table, verb, :error)

  defp command?(%Registration{type: :commands, metadata: metadata}) when is_map(metadata),
    do: Map.has_key?(metadata, :verbs)

  defp command?(_registration), do: false

  defp validate_config(config) when is_map(config) do
    Enum.find_value(config, :ok, fn
      {verb, {owner, name}}
      when is_binary(verb) and verb != "" and is_atom(owner) and not is_nil(owner) and
             is_atom(name) and not is_nil(name) ->
        nil

      {verb, target} ->
        config_error({:invalid_entry, verb, target}, binary_key(verb))
    end)
  end

  defp validate_config(config), do: config_error({:invalid_config, config}, nil)

  defp binary_key(verb) when is_binary(verb), do: verb
  defp binary_key(_verb), do: nil

  defp validate_declarations(commands) do
    by_key = Map.new(commands, &{&1.registration.key, &1.registration})

    Enum.find_value(commands, :ok, fn %{registration: registration} ->
      target = overrides(registration)

      cond do
        is_nil(target) ->
          nil

        variant?(registration) ->
          {:error,
           %Error{
             reason: {:invalid_command, {:variant_with_override, target}},
             plugins: [registration.owner],
             key: registration.key
           }}

        not Map.has_key?(by_key, target) ->
          declared_override_error({:missing_target, target}, registration)

        MapSet.disjoint?(verb_set(registration), verb_set(Map.fetch!(by_key, target))) ->
          declared_override_error({:nonclaiming_target, target}, registration)

        true ->
          nil
      end
    end)
  end

  defp resolve(commands, config) do
    claims = claims_by_verb(commands)

    with :ok <- validate_unclaimed_config(claims, config) do
      claims
      |> Enum.reduce_while({:ok, %{}}, fn {verb, claimants}, {:ok, table} ->
        case resolve_verb(verb, claimants, Map.get(config, verb)) do
          {:ok, entry} -> {:cont, {:ok, Map.put(table, verb, entry)}}
          {:error, _error} = error -> {:halt, error}
        end
      end)
    end
  end

  # Sorted by verb for a deterministic first error; claimants keep descriptor order.
  defp claims_by_verb(commands) do
    commands
    |> Enum.flat_map(fn descriptor ->
      descriptor.registration |> verbs() |> Enum.uniq() |> Enum.map(&{&1, descriptor})
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort()
  end

  defp validate_unclaimed_config(claims, config) do
    claimed = MapSet.new(claims, &elem(&1, 0))

    Enum.find_value(config, :ok, fn {verb, target} ->
      unless MapSet.member?(claimed, verb),
        do: config_error({:nonclaiming_target, verb, target}, verb)
    end)
  end

  defp resolve_verb(verb, claimants, runtime) do
    registrations = Enum.map(claimants, & &1.registration)
    declared = declared_winner(claimants)
    variant_count = Enum.count(registrations, &variant?/1)
    all_variants? = variant_count > 0 and variant_count == length(registrations)

    cond do
      # A mix of variant and ordinary claimants is never settled by any override.
      variant_count > 0 and not all_variants? ->
        verb_conflict(verb, registrations)

      # Validate the target before refusing to narrow the variant list.
      all_variants? and not is_nil(runtime) ->
        resolve_variant_runtime(verb, registrations, runtime)

      not is_nil(runtime) ->
        resolve_runtime(verb, registrations, runtime, declared)

      declared ->
        {:ok, declared}

      all_variants? ->
        {:ok, registrations}

      match?([_one], registrations) ->
        {:ok, hd(registrations)}

      true ->
        verb_conflict(verb, registrations)
    end
  end

  defp resolve_variant_runtime(verb, registrations, target) do
    if Enum.any?(registrations, &(&1.key == target)) do
      variant_runtime_conflict(verb, registrations, target)
    else
      config_error({:nonclaiming_target, verb, target}, verb)
    end
  end

  defp variant_runtime_conflict(verb, registrations, target) do
    {:error,
     %Error{
       reason:
         {:command_override_conflict, verb,
          %{configured: target, variants: Enum.map(registrations, & &1.key)}},
       plugins: registrations |> Enum.map(& &1.owner) |> Enum.uniq(),
       key: verb
     }}
  end

  defp verb_conflict(verb, registrations) do
    {:error,
     %Error{
       reason: {:verb_conflict, verb, registrations},
       plugins: registrations |> Enum.map(& &1.owner) |> Enum.uniq(),
       key: verb
     }}
  end

  defp resolve_runtime(verb, registrations, target, declared) do
    case Enum.find(registrations, &(&1.key == target)) do
      nil ->
        config_error({:nonclaiming_target, verb, target}, verb)

      chosen when is_nil(declared) or declared == chosen ->
        {:ok, chosen}

      _chosen ->
        {:error,
         %Error{
           reason:
             {:command_override_conflict, verb, %{configured: target, declared: declared.key}},
           plugins: Enum.uniq([elem(target, 0), declared.owner]),
           key: verb
         }}
    end
  end

  # A declared winner overrides every other claimant of the verb, and directly
  # requires each overridden owner. With one `overrides` target per command,
  # that is only possible when the verb has exactly two claimants.
  defp declared_winner(claimants) do
    Enum.find_value(claimants, fn %{registration: registration, requires: requires} ->
      others = Enum.reject(claimants, &(&1.registration == registration))

      if others != [] and
           Enum.all?(others, fn %{registration: other} ->
             overrides(registration) == other.key and other.owner in requires
           end),
         do: registration
    end)
  end

  defp declared_override_error(detail, registration) do
    {:error,
     %Error{
       reason: {:invalid_command_override, detail},
       plugins: [registration.owner],
       key: registration.key
     }}
  end

  defp config_error(detail, verb) do
    {:error, %Error{reason: {:invalid_command_override, detail}, plugins: [], key: verb}}
  end

  defp verbs(%Registration{metadata: metadata}), do: Map.get(metadata, :verbs, [])
  defp verb_set(registration), do: MapSet.new(verbs(registration))
  defp overrides(%Registration{metadata: metadata}), do: Map.get(metadata, :overrides)
  defp variant?(%Registration{metadata: metadata}), do: Map.get(metadata, :variant, false) == true
end
