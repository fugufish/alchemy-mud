defmodule Alchemy.Command do
  @moduledoc """
  Declaration contract for a plugin command.

  `use Alchemy.Command` records the command name and verbs and requires the
  author to implement `run/2`. `registrations/2` turns those modules into
  `:commands` entries. This module does not parse input, expand aliases,
  evaluate guards, or call `run/2`.

      defmodule MyWorld.Look do
        use Alchemy.Command, name: :look, verbs: ["look", "l"], syntax: "[target]"

        @impl true
        def run(_context, _args), do: :ok
      end

      defmodule MyWorld.Move do
        use Alchemy.Command,
          name: :move,
          verbs: ~w(north n south s east e west w up u down d)

        @impl true
        def run(_context, _args), do: :ok
      end

      registrations: Alchemy.Command.registrations(:my_world, [MyWorld.Look, MyWorld.Move])

  `name` is a non-nil atom. `verbs` is a non-empty list of unique non-empty
  strings with no whitespace, matched exactly: `"l"` matches only when it is
  listed, and `"lo"` does not acquire a prefix meaning. `syntax` defaults to
  `nil`. `overrides` defaults to `nil` and is otherwise `{owner, name}`.
  `variant` defaults to `false`. A variant cannot also set `overrides`.
  Options must be compile-time values, including module attributes set
  earlier in the caller (`verbs: @verbs`). Missing or invalid options raise
  `ArgumentError` while the caller module is compiling.

  The registration key is `{owner, name}`. Verb conflicts, dependency-backed
  overrides, runtime `:command_overrides`, and variants are resolved at
  startup. See `Alchemy.Plugin` and `Alchemy.Plugin.Registration`.
  """

  alias Alchemy.Plugin
  alias Alchemy.Plugin.Registration

  @options [:name, :verbs, :syntax, :overrides, :variant]
  @declaration_attribute :alchemy_command_declaration
  @declaration_function :__alchemy_command_declaration__

  @typedoc """
  Metadata stored on a `:commands` registration produced by this module.

  `verbs` is a non-empty list of unique non-empty strings with no
  whitespace. `syntax` is a string or `nil`. `overrides` is `nil` or
  `{owner, name}`. `variant` is a boolean.
  """
  @type metadata :: %{
          verbs: [String.t()],
          syntax: String.t() | nil,
          overrides: nil | {atom(), atom()},
          variant: boolean()
        }

  @typedoc "The declaration recorded by `use Alchemy.Command`."
  @type declaration :: %{
          name: atom(),
          verbs: [String.t()],
          syntax: String.t() | nil,
          overrides: nil | {atom(), atom()},
          variant: boolean()
        }

  @doc """
  Command body supplied by the plugin author.

  `context` is the actor context and `args` is the parsed argument map.
  Parsing and dispatch live elsewhere. The intended returns are `:ok`,
  `{:ok, context}`, or `{:error, message}`.
  """
  @callback run(context :: term(), args :: term()) :: :ok | {:ok, term()} | {:error, term()}

  @doc """
  Builds `:commands` registrations for `modules`, owned by `owner`.

  Each module must `use Alchemy.Command`. The key is `{owner, name}` from
  that module's declaration, and `metadata` is the declared verbs, syntax,
  overrides, and variant. `contract_version` is `Alchemy.Plugin.contract_version/0`.
  """
  @spec registrations(atom(), [module()]) :: [Registration.t()]
  def registrations(owner, modules)
      when is_atom(owner) and not is_nil(owner) and is_list(modules) do
    unless proper_list?(modules) do
      invalid!("registrations/2 modules must be a proper list, got: #{inspect(modules)}")
    end

    Enum.map(modules, &registration!(owner, &1))
  end

  def registrations(owner, modules) do
    invalid!(
      "registrations/2 expected a non-nil atom owner and a list of modules, " <>
        "got: #{inspect(owner)}, #{inspect(modules)}"
    )
  end

  @doc false
  defmacro __using__(opts) do
    caller = __CALLER__

    if is_nil(caller.module) do
      invalid!("use Alchemy.Command must be called inside a module")
    end

    if Module.has_attribute?(caller.module, @declaration_attribute) do
      invalid!("already declared in #{inspect(caller.module)}")
    end

    # `unquote(opts)` is compiled in the caller, so `@verbs` and `~w(...)`
    # are concrete terms before `__declaration__!/1` validates them. A bad
    # declaration raises while the caller module is compiling.
    quote do
      @behaviour unquote(__MODULE__)

      Module.put_attribute(
        __MODULE__,
        unquote(@declaration_attribute),
        unquote(__MODULE__).__declaration__!(unquote(opts))
      )

      @before_compile unquote(__MODULE__)
    end
  end

  @doc false
  @spec __declaration__!(term()) :: declaration()
  def __declaration__!(opts), do: build_declaration!(opts)

  @doc false
  defmacro __before_compile__(env) do
    declaration = Module.get_attribute(env.module, @declaration_attribute)
    function = @declaration_function

    quote do
      def unquote(function)() do
        unquote(Macro.escape(declaration))
      end
    end
  end

  @spec build_declaration!(term()) :: declaration()
  defp build_declaration!(opts) do
    opts = concrete_options!(opts)
    reject_repeated_keys!(opts)
    reject_unknown_keys!(opts)
    require_keys!(opts)

    declaration = %{
      name: validate_name!(Keyword.fetch!(opts, :name)),
      verbs: validate_verbs!(Keyword.fetch!(opts, :verbs)),
      syntax: validate_syntax!(Keyword.get(opts, :syntax, nil)),
      overrides: validate_overrides!(Keyword.get(opts, :overrides, nil)),
      variant: validate_variant!(Keyword.get(opts, :variant, false))
    }

    reject_variant_override!(declaration.variant, declaration.overrides)
    declaration
  end

  defp concrete_options!(opts) do
    if is_list(opts) and proper_list?(opts) and Keyword.keyword?(opts) do
      opts
    else
      invalid!("options must be a compile-time keyword list, got: #{inspect(opts)}")
    end
  end

  # Same rule as AlchemyCore.PluginLoader's command verb check.
  @doc false
  @spec valid_verb?(term()) :: boolean()
  def valid_verb?(verb) do
    is_binary(verb) and verb != "" and String.valid?(verb) and not String.match?(verb, ~r/\s/u)
  end

  defp reject_repeated_keys!(opts) do
    repeated =
      opts
      |> Keyword.keys()
      |> Enum.frequencies()
      |> Enum.filter(fn {_key, count} -> count > 1 end)
      |> Enum.map(&elem(&1, 0))

    unless repeated == [] do
      invalid!("options given more than once: #{inspect(repeated)}")
    end
  end

  defp reject_unknown_keys!(opts) do
    unknown = opts |> Keyword.keys() |> Enum.reject(&(&1 in @options))

    unless unknown == [] do
      invalid!("unknown options #{inspect(unknown)}; expected #{inspect(@options)}")
    end
  end

  defp require_keys!(opts) do
    missing = Enum.reject([:name, :verbs], &Keyword.has_key?(opts, &1))

    unless missing == [] do
      invalid!("missing required options #{inspect(missing)}")
    end
  end

  defp validate_name!(name) when is_atom(name) and not is_nil(name), do: name

  defp validate_name!(name) do
    invalid!(":name must be a non-nil atom, got: #{inspect(name)}")
  end

  defp validate_verbs!(verbs) when is_list(verbs) do
    cond do
      not proper_list?(verbs) or verbs == [] ->
        invalid!(":verbs must be a non-empty list of non-empty strings, got: #{inspect(verbs)}")

      true ->
        Enum.each(verbs, &validate_verb!/1)
        reject_duplicate_verbs!(verbs)
        verbs
    end
  end

  defp validate_verbs!(verbs) do
    invalid!(":verbs must be a non-empty list of non-empty strings, got: #{inspect(verbs)}")
  end

  defp validate_verb!(verb) do
    if valid_verb?(verb) do
      :ok
    else
      invalid!("verb must be a non-empty string without whitespace, got: #{display(verb)}")
    end
  end

  defp display({atom, meta, args} = value)
       when is_atom(atom) and is_list(meta) and (is_list(args) or is_atom(args)) do
    Macro.to_string(value)
  end

  defp display(value), do: inspect(value)

  defp reject_duplicate_verbs!(verbs) do
    duplicate =
      verbs
      |> Enum.frequencies()
      |> Enum.find(fn {_verb, count} -> count > 1 end)

    case duplicate do
      {verb, _count} ->
        invalid!(":verbs lists #{inspect(verb)} more than once")

      nil ->
        :ok
    end
  end

  defp validate_syntax!(nil), do: nil

  defp validate_syntax!(syntax) when is_binary(syntax) do
    if String.valid?(syntax) do
      syntax
    else
      invalid!(":syntax must be a string or nil, got: #{inspect(syntax)}")
    end
  end

  defp validate_syntax!(syntax) do
    invalid!(":syntax must be a string or nil, got: #{inspect(syntax)}")
  end

  defp validate_overrides!(nil), do: nil

  defp validate_overrides!({owner, name})
       when is_atom(owner) and not is_nil(owner) and is_atom(name) and not is_nil(name) do
    {owner, name}
  end

  defp validate_overrides!(overrides) do
    invalid!(
      ":overrides must be nil or {owner, name} with non-nil atoms, got: #{inspect(overrides)}"
    )
  end

  defp validate_variant!(variant) when is_boolean(variant), do: variant

  defp validate_variant!(variant) do
    invalid!(":variant must be a boolean, got: #{inspect(variant)}")
  end

  defp reject_variant_override!(true, overrides) when not is_nil(overrides) do
    invalid!("cannot set variant: true and overrides: together")
  end

  defp reject_variant_override!(_variant, _overrides), do: :ok

  defp registration!(owner, module) when is_atom(module) and not is_nil(module) do
    unless Code.ensure_loaded?(module) and
             function_exported?(module, @declaration_function, 0) do
      invalid!(
        "#{inspect(module)} does not use Alchemy.Command, so it has no command declaration"
      )
    end

    %{name: name, verbs: verbs, syntax: syntax, overrides: overrides, variant: variant} =
      apply(module, @declaration_function, [])

    metadata = %{verbs: verbs, syntax: syntax, overrides: overrides, variant: variant}

    %Registration{
      type: :commands,
      key: {owner, name},
      owner: owner,
      module: module,
      contract_version: Plugin.contract_version(),
      metadata: metadata
    }
  end

  defp registration!(_owner, module) do
    invalid!("registrations/2 expected a module, got: #{inspect(module)}")
  end

  defp proper_list?([]), do: true
  defp proper_list?([_head | tail]), do: proper_list?(tail)
  defp proper_list?(_other), do: false

  @spec invalid!(String.t()) :: no_return()
  defp invalid!(message) do
    raise ArgumentError, "Alchemy.Command " <> message
  end
end
