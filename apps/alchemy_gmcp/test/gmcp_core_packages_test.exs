defmodule AlchemyGmcp.CorePackagesTest do
  use ExUnit.Case, async: true
  import AlchemyGmcp.Wire

  @message Module.concat([AlchemyGmcp, Message])

  defp gmcp(wire, body) do
    send_bytes(wire, sb(body))
    gmcp_frame(wire)
  end

  test "S4 Core.Hello and Core.Supports.Set/Add/Remove are case-insensitive" do
    wire = open_enabled()

    hello = gmcp(wire, ~s(core.HELLO {"client":"Mudlet"}))
    assert hello.message == "core.HELLO"
    assert hello.data == {:json, %{"client" => "Mudlet"}}
    assert hello.core == :hello
    assert hello.supports == %{}

    set =
      gmcp(
        wire,
        ~s(Core.Supports.Set ["Char 1", "Char.Skills 1", "Room 1", "Char 1", "char 2"])
      )

    after_set = %{"char" => 2, "char.skills" => 1, "room" => 1}
    assert set.core == :set
    assert set.supports == after_set

    add = gmcp(wire, ~s(cOrE.sUpPoRtS.aDd ["comm 1"]))
    after_add = Map.put(after_set, "comm", 1)
    assert add.core == :add
    assert add.supports == after_add

    remove = gmcp(wire, ~s(CORE.SUPPORTS.REMOVE ["ROOM 9", "missing 1"]))
    after_remove = Map.delete(after_add, "room")
    assert remove.core == :remove
    assert remove.supports == after_remove
    assert Map.has_key?(remove.supports, "char")

    vitals = gmcp(wire, ~s(cHaR.Vitals {"hp":1}))
    assert vitals.message == "cHaR.Vitals"
    assert vitals.data == {:json, %{"hp" => 1}}
    assert vitals.supported == true
    assert vitals.core == nil
    assert vitals.supports == after_remove

    room = gmcp(wire, "Room.Info")
    assert room.supported == false
    assert room.data == :absent

    skills = gmcp(wire, "Char.Skills.List")
    assert skills.supported == true

    for {body, core} <- [
          {~s(Core.Supports.Set {"nope":true}), :set},
          {~s(Core.Supports.Set ["Char 1 extra"]), :set},
          {~s(Core.Supports.Add ["Char 1", 2]), :add}
        ] do
      rejected = gmcp(wire, body)
      assert rejected.core == core
      assert rejected.supports == after_remove
    end

    cleared = gmcp(wire, "Core.Supports.Set []")
    assert cleared.core == :set
    assert cleared.supports == %{}

    hello_list = gmcp(wire, ~s(Core.Hello ["Char 1"]))
    assert hello_list.core == :hello
    assert hello_list.supports == %{}
  end

  test "S4 Supports is capped at 256 keys and resets when GMCP is turned off" do
    assert apply(@message, :max_supports, []) == 256

    wire = open_enabled(max_frame_bytes: 8_192)
    set_body = fn n -> "Core.Supports.Set " <> JSON.encode!(for i <- 1..n, do: "P#{i} 1") end
    full = Map.new(1..256, fn i -> {"p#{i}", 1} end)

    stored = gmcp(wire, set_body.(256))
    assert stored.core == :set
    assert map_size(stored.supports) == 256
    assert stored.supports == full

    updated = gmcp(wire, ~s(Core.Supports.Add ["P1 9"]))
    capped = Map.put(full, "p1", 9)
    assert updated.supports == capped
    assert map_size(updated.supports) == 256

    over_add = gmcp(wire, ~s(Core.Supports.Add ["P257 1"]))
    assert over_add.core == :add
    assert over_add.supports == capped

    over_set = gmcp(wire, set_body.(257))
    assert over_set.core == :set
    assert over_set.supports == capped

    send_bytes(wire, dont201())
    assert recv_exact(wire, wont201()) == wont201()
    assert local(wire, 201) == :no

    send_bytes(wire, sb(~s(Core.Supports.Set ["Char 1"])))
    no_gmcp_frame(wire)

    send_bytes(wire, do201())
    assert recv_exact(wire, will201()) == will201()
    assert local(wire, 201) == :yes

    ping = gmcp(wire, "Core.Ping")
    assert ping.supports == %{}
  end
end
