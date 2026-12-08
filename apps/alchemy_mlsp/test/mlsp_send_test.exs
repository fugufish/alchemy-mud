defmodule AlchemyMlsp.SendTest do
  use ExUnit.Case, async: true
  import AlchemyMlsp.Wire
  alias AlchemyCore.TestPipeline

  @link Module.concat([AlchemyMlsp, Link])
  @mlsp Module.concat(["AlchemyMlsp"])
  @mtts Module.concat([AlchemyMtts, Handler])
  @menu {:menu, "shopping list",
         [
           {"a tasty donut", "buy donut"},
           {"a loaf of bread", "buy bread"},
           {"a big tomato", "buy tomato"}
         ]}
  @menu_bytes "\e]68;1;MENU;{a tasty donut}{buy donut}{a loaf of bread}{buy bread}{a big tomato}{buy tomato}\a\e[4mshopping list\e[24m"
  @links [
    {:link, "look"},
    {:send, "(click me)", "say Hello World!"},
    {:prompt, "(edit)", "tell bob "}
  ]

  @invalid [
             {:secure, "t", "c"},
             {"SEND", "t", "c"},
             {:SEND, "t", "c"},
             {:send, "t"},
             nil,
             {:menu, "t", []},
             {:menu, "t", :bad},
             {:menu, "t", [{"n", "c"} | :bad]},
             {:menu, "t", ["not a pair"]},
             {:link, ""},
             {:send, "", "c"},
             {:send, "t", ""},
             {:prompt, "", "c"},
             {:prompt, "t", ""},
             {:menu, "", [{"n", "c"}]},
             {:menu, "t", [{"", "c"}]},
             {:menu, "t", [{"n", ""}]}
           ] ++
             for(
               byte <- ["{", "}", <<7>>, <<0>>],
               position <- [:name, :command],
               do: {:menu, "t", [if(position == :name, do: {byte, "c"}, else: {"n", byte})]}
             ) ++
             for(
               byte <- [<<7>>, <<0>>],
               shape <- [:link, :send, :prompt],
               position <- [:text, :command],
               not (shape == :link and position == :command),
               do:
                 case {shape, position} do
                   {:link, :text} -> {:link, byte}
                   {label, :text} -> {label, byte, "c"}
                   {label, :command} -> {label, "t", byte}
                 end
             ) ++
             for(
               byte <- [<<27>>, <<10>>, <<13>>],
               position <- [:text, :command],
               do: if(position == :text, do: {:send, byte, "c"}, else: {:send, "t", byte})
             )

  describe "Link.encode" do
    test "S2 exact simple SEND and PROMPT bytes" do
      for link <- @links, do: assert(apply(@link, :encode, [link]) == {:ok, link_bytes(link)})
    end

    test "S3 exact ordered MENU bytes" do
      assert apply(@link, :encode, [@menu]) == {:ok, @menu_bytes}
    end

    test "S4 invalid shapes and payload bytes" do
      for link <- @invalid,
          do: assert(apply(@link, :encode, [link]) == {:error, :invalid}, inspect(link))
    end
  end

  describe "public API" do
    test "S2/S3 encode and outbound return exact bytes" do
      for link <- @links ++ [@menu] do
        expected = if link == @menu, do: @menu_bytes, else: link_bytes(link)
        assert apply(@mlsp, :encode, [link]) == {:ok, expected}
        assert apply(@mlsp, :outbound, [link]) == {:ok, {:text, expected}}
      end
    end

    test "S4 invalid inputs are rejected by both entry points" do
      for link <- @invalid do
        assert apply(@mlsp, :encode, [link]) == {:error, :invalid}, inspect(link)
        assert apply(@mlsp, :outbound, [link]) == {:error, :invalid}, inspect(link)
      end
    end
  end

  describe "send" do
    test "S2/S3 links queue exact bytes without MTTS and before its cycle" do
      for handlers <- [[], [@mtts]] do
        wire = open(handlers)
        if handlers != [], do: recv_exact(wire, do24())
        conn = TestPipeline.conn_pid(wire)

        for link <- @links ++ [@menu] do
          expected = if link == @menu, do: @menu_bytes, else: link_bytes(link)
          assert apply(@mlsp, :send, [conn, link]) == :ok
          recv_exact(wire, expected)
        end
      end
    end

    test "S4 invalid sends queue nothing" do
      wire = open([])
      conn = TestPipeline.conn_pid(wire)

      for link <- @invalid,
          do: assert(apply(@mlsp, :send, [conn, link]) == {:error, :invalid}, inspect(link))

      assert apply(@mlsp, :send, [conn, {:link, "proof"}]) == :ok
      recv_exact(wire, link_bytes({:link, "proof"}))
      assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 100))
    end
  end

  defp open(handlers) do
    TestPipeline.open(:test_transport,
      handlers: handlers,
      session: {AlchemyCore.TestSession, notify: self()}
    )
  end
end
