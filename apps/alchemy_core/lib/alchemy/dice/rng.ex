defmodule Alchemy.Dice.Rng do
  @moduledoc """
  Explicit, replayable pseudo-random state for `Alchemy.Dice`.

  The generator is xoshiro256** 1.0, implemented here in Elixir so that an
  OTP upgrade cannot change a replay. It never touches a process-global
  generator: callers thread the returned `t()` through successive draws.

    * **Seed.** Exactly 32 bytes, read as four unsigned 64-bit little-endian
      words in byte order: `<<s0::little-64, s1::little-64, s2::little-64,
      s3::little-64>>`. There is no seed expansion. An all-zero seed is
      invalid for xoshiro and is rejected.
    * **Step.** All arithmetic is mod 2^64, with
      `rotl(x, k) = (x <<< k ||| x >>> (64 - k)) mod 2^64`:
      `result = rotl(s1 * 5, 7) * 9`, `t = s1 <<< 17`, then `s2 ^= s0`,
      `s3 ^= s1`, `s1 ^= s2`, `s0 ^= s3`, `s2 ^= t`, and `s3 = rotl(s3, 45)`.
    * **Uniform faces.** `uniform/2` uses exact rejection sampling: with
      `limit = 2^64 - rem(2^64, n)`, a draw `x >= limit` is discarded and
      drawn again; otherwise the face is `rem(x, n) + 1`.

  This is `version` 1 of `:xoshiro256ss`. A change to the algorithm, the seed
  word order, or the rejection method bumps `version`, and records made with
  an older version can no longer be replayed.

  `new/0` is the production default and the only impure function: it draws
  the seed from `:crypto.strong_rand_bytes(32)`. Tests inject a fixed seed
  with `seed/1`.
  """

  import Bitwise

  @algorithm :xoshiro256ss
  @version 1
  @mask 0xFFFF_FFFF_FFFF_FFFF
  @two_64 0x1_0000_0000_0000_0000
  @max_sides 1_000_000

  @enforce_keys [:seed, :state]
  defstruct algorithm: @algorithm, version: @version, seed: nil, state: nil

  @type word :: 0..0xFFFF_FFFF_FFFF_FFFF
  @type t :: %__MODULE__{
          algorithm: :xoshiro256ss,
          version: pos_integer(),
          seed: <<_::256>>,
          state: {word(), word(), word(), word()}
        }

  @doc "Returns a generator seeded from a secure 32-byte random source."
  @spec new() :: t()
  def new do
    bytes = :crypto.strong_rand_bytes(32)

    case validate_seed(bytes) do
      :ok -> seed(bytes)
      {:error, :all_zero_seed} -> new()
    end
  end

  @doc """
  Returns a generator for a 32-byte seed.

  Raises `ArgumentError` for a seed that is not 32 bytes or is all zero.
  """
  @spec seed(binary()) :: t()
  def seed(seed) do
    case validate_seed(seed) do
      :ok ->
        <<s0::little-64, s1::little-64, s2::little-64, s3::little-64>> = seed
        %__MODULE__{seed: seed, state: {s0, s1, s2, s3}}

      {:error, reason} ->
        raise ArgumentError, "invalid dice seed: #{reason}"
    end
  end

  @doc "Checks a seed without raising."
  @spec validate_seed(term()) :: :ok | {:error, :invalid_seed_size | :all_zero_seed}
  def validate_seed(<<0::256>>), do: {:error, :all_zero_seed}
  def validate_seed(<<_::binary-size(32)>>), do: :ok
  def validate_seed(_), do: {:error, :invalid_seed_size}

  @doc "Returns the next 64-bit output and the advanced generator."
  @spec next64(t()) :: {word(), t()}
  def next64(%__MODULE__{state: {s0, s1, s2, s3}} = rng) do
    result = band(rotl(band(s1 * 5, @mask), 7) * 9, @mask)
    t = band(s1 <<< 17, @mask)

    s2 = bxor(s2, s0)
    s3 = bxor(s3, s1)
    s1 = bxor(s1, s2)
    s0 = bxor(s0, s3)
    s2 = bxor(s2, t)
    s3 = rotl(s3, 45)

    {result, %{rng | state: {s0, s1, s2, s3}}}
  end

  @doc "Returns a uniform integer in `1..n`, for `n` in `1..1_000_000`."
  @spec uniform(t(), pos_integer()) :: {pos_integer(), t()}
  def uniform(%__MODULE__{} = rng, n) when is_integer(n) and n >= 1 and n <= @max_sides do
    limit = @two_64 - rem(@two_64, n)
    draw_below(rng, n, limit)
  end

  defp draw_below(rng, n, limit) do
    case next64(rng) do
      {x, rng} when x >= limit -> draw_below(rng, n, limit)
      {x, rng} -> {rem(x, n) + 1, rng}
    end
  end

  @doc "Describes the generator for a trace: its algorithm, version, and seed."
  @spec describe(t()) :: %{algorithm: :xoshiro256ss, version: pos_integer(), seed: binary()}
  def describe(%__MODULE__{algorithm: algorithm, version: version, seed: seed}) do
    %{algorithm: algorithm, version: version, seed: seed}
  end

  @doc "Names the algorithm and version this build implements."
  @spec current() :: %{algorithm: :xoshiro256ss, version: pos_integer()}
  def current, do: %{algorithm: @algorithm, version: @version}

  @doc false
  def max_sides, do: @max_sides

  defp rotl(x, k), do: band(bor(x <<< k, x >>> (64 - k)), @mask)
end
