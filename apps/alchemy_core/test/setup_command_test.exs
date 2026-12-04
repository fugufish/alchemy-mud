defmodule AlchemyCore.SetupCommandTest do
  # Setup half of S4 and S5: bin/setup needs DB_PORT, refuses remote database
  # and docker hosts, and is idempotent against the worktree's env file.
  use ExUnit.Case, async: false

  @moduletag timeout: 300_000

  @root Path.expand("../../..", __DIR__)
  @script Path.join(@root, "bin/setup")
  @missing_env_file Path.join(@root, "tmp/no-such-env-file-#{System.unique_integer([:positive])}")

  # Variables that would let the caller's shell leak into a refusal case.
  @isolated [
    {"ALCHEMY_ENV_FILE", @missing_env_file},
    {"DB_PORT", nil},
    {"DB_HOST", nil},
    {"DOCKER_HOST", nil}
  ]

  defp run_setup(env) do
    assert File.regular?(@script), "expected an executable bin/setup"

    assert {:ok, %File.Stat{mode: mode}} = File.stat(@script)
    assert Bitwise.band(mode, 0o111) != 0, "bin/setup is not executable"

    System.cmd(@script, [], cd: @root, env: env, stderr_to_stdout: true)
  end

  defp with_env(overrides) do
    Enum.reduce(overrides, @isolated, fn {key, value}, acc ->
      List.keystore(acc, key, 0, {key, value})
    end)
  end

  test "exits 1 when DB_PORT is unset" do
    refute File.exists?(@missing_env_file)

    {output, status} = run_setup(with_env([]))

    assert status == 1, output
    assert output =~ "DB_PORT is required and has no default"
  end

  test "refuses a non-local database host" do
    {output, status} = run_setup(with_env([{"DB_PORT", "40123"}, {"DB_HOST", "db.example.com"}]))

    assert status == 1, output
    assert output =~ "refusing non-local database host"
  end

  test "refuses a non-local docker host" do
    {output, status} =
      run_setup(with_env([{"DB_PORT", "40123"}, {"DOCKER_HOST", "tcp://203.0.113.1:2375"}]))

    assert status == 1, output
    assert output =~ "refusing non-local docker host"
  end

  test "a second run with the default env file leaves everything in place and exits 0" do
    env = [{"ALCHEMY_ENV_FILE", nil}]

    {first, first_status} = run_setup(env)
    assert first_status == 0, first

    {second, second_status} = run_setup(env)
    assert second_status == 0, second
  end
end
