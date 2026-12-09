# Connection settings come from the process environment. DB_PORT has no default.
import Config

db_port =
  case System.get_env("DB_PORT") do
    value when value in [nil, ""] ->
      raise "DB_PORT is required and has no default"

    value ->
      case Integer.parse(value) do
        {port, ""} when port in 1..65_535 ->
          port

        _ ->
          raise "DB_PORT must be an integer"
      end
  end

web_port =
  case System.get_env("WEB_PORT") do
    value when value in [nil, ""] ->
      raise "WEB_PORT is required and has no default"

    value ->
      case Integer.parse(value) do
        {port, ""} when port in 1..65_535 -> port
        _ -> raise "WEB_PORT must be an integer between 1 and 65535"
      end
  end

web_bind = System.get_env("WEB_BIND", "127.0.0.1")

web_ip =
  case :inet.parse_address(String.to_charlist(web_bind)) do
    {:ok, ip} -> ip
    {:error, _} -> raise "WEB_BIND must be an IP address"
  end

config :alchemy_web, AlchemyWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  server: true,
  url: [host: web_bind],
  http: [ip: web_ip, port: if(config_env() == :test, do: 0, else: web_port)]

mud_port =
  case System.get_env("MUD_PORT") do
    value when value in [nil, ""] ->
      raise "MUD_PORT is required and has no default"

    value ->
      case Integer.parse(value) do
        {port, ""} when port in 1..65_535 -> port
        _ -> raise "MUD_PORT must be an integer between 1 and 65535"
      end
  end

config :alchemy_core, :mud_port, mud_port

config :alchemy_core, AlchemyCore.TcpListener,
  port: if(config_env() == :test, do: 0, else: mud_port)

# Outside test, a set ALCHEMY_PLUGINS replaces the committed plugin list.
# Unset or "" writes nothing, so config/config.exs ([:alchemy_telnet]) stands.
# A set list that omits :alchemy_telnet also clears the telnet listener
# handlers, which would otherwise keep MUD_PORT from opening.
if config_env() != :test do
  case System.get_env("ALCHEMY_PLUGINS") do
    value when value in [nil, ""] ->
      :ok

    value ->
      plugins =
        for segment <- String.split(value, ",") do
          name = String.trim(segment)

          if Regex.match?(~r/^[a-z][a-z0-9_]*$/, name) do
            String.to_atom(name)
          else
            raise "ALCHEMY_PLUGINS segment #{inspect(segment)} is blank or not a plugin name"
          end
        end

      config :alchemy_runtime, :plugins, plugins

      if :alchemy_telnet not in plugins do
        config :alchemy_core, AlchemyCore.TcpListener,
          connection: [protocol_handlers: [], handlers: []]
      end
  end
end

username = System.get_env("POSTGRES_USER") || "postgres"
password = System.get_env("POSTGRES_PASSWORD") || "postgres"

database =
  case System.get_env("POSTGRES_DB") do
    value when value in [nil, ""] ->
      if config_env() == :test, do: "alchemy_test", else: "alchemy_dev"

    value ->
      value
  end

host =
  case System.get_env("DB_HOST") do
    "" -> nil
    value -> value
  end

connection =
  cond do
    host in [nil, "localhost", "127.0.0.1"] ->
      [hostname: host || "127.0.0.1", port: db_port]

    String.starts_with?(host, "/") ->
      [socket_dir: host, port: db_port]

    true ->
      raise "refusing non-local database host"
  end

sandbox_pool =
  if config_env() == :test do
    [pool: Ecto.Adapters.SQL.Sandbox]
  else
    []
  end

config :alchemy_core,
       Alchemy.Repo,
       [
         username: username,
         password: password,
         database: database
       ] ++ connection ++ sandbox_pool
