defmodule AlchemyMtts.OfferTest do
  use ExUnit.Case, async: true
  import AlchemyMtts.Wire
  alias AlchemyCore.Connection

  for {name, spec} <- [
        {"no opts", quote(do: handler())},
        {"quiet_ms and notify", quote(do: {handler(), quiet_ms: 100, notify: self()})}
      ] do
    test "S2 the first bytes are exactly IAC DO 24 (#{name})" do
      {wire, conn} = open(handlers: [unquote(spec)])
      assert_silent(wire, 200)
      assert Connection.info(conn).options[24].remote == :wantyes
    end
  end
end
