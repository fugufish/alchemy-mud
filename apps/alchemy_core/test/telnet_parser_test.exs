defmodule AlchemyCore.Telnet.ParserTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.Telnet.{Encoder, Parser}

  @t_iac 255
  @t_will 251
  @t_wont 252
  @t_do 253
  @t_dont 254
  @t_sb 250
  @t_se 240
  @t_nop 241

  defp parser(max \\ 64, policy \\ :truncate),
    do: Parser.new(max_frame_bytes: max, oversize_policy: policy)

  defp feed_all(p, chunks) do
    Enum.reduce(chunks, {:ok, [], p}, fn
      chunk, {:ok, acc, p} ->
        {status, events, p} = Parser.feed(p, chunk)
        {status, acc ++ events, p}

      _chunk, {:disconnect, _, _} = done ->
        done
    end)
  end

  defp splits(bin) do
    size = byte_size(bin)

    two =
      for i <- 1..(size - 1)//1 do
        <<a::binary-size(^i), b::binary>> = bin
        [a, b]
      end

    bytes = [for(<<b <- bin>>, do: <<b>>)]
    two ++ bytes
  end

  defp assert_split_invariant(bin, expected) do
    assert {:ok, ^expected, _} = Parser.feed(parser(), bin)

    for chunks <- splits(bin) do
      assert {:ok, ^expected, _} = feed_all(parser(), chunks),
             "split #{inspect(chunks)} diverged"
    end
  end

  describe "every split point decodes like the unsplit feed" do
    test "IAC DO opt" do
      assert_split_invariant(<<@t_iac, @t_do, 24>>, [{:do, 24}])
    end

    test "IAC WILL / WONT / DONT opt" do
      assert_split_invariant(<<@t_iac, @t_will, 1, @t_iac, @t_wont, 3, @t_iac, @t_dont, 31>>, [
        {:will, 1},
        {:wont, 3},
        {:dont, 31}
      ])
    end

    test "IAC SB opt ... IAC IAC ... IAC SE" do
      assert_split_invariant(<<@t_iac, @t_sb, 201, "ab", @t_iac, @t_iac, "cd", @t_iac, @t_se>>, [
        {:subnegotiation, 201, <<"ab", 255, "cd">>}
      ])
    end

    test "text CR LF" do
      assert_split_invariant("hello\r\n", [{:line, "hello"}])
    end

    test "text 255 255 text CR LF" do
      assert_split_invariant(<<"ab", @t_iac, @t_iac, "cd\r\n">>, [{:line, <<"ab", 255, "cd">>}])
    end

    test "CR NUL" do
      assert_split_invariant(<<"a\r", 0, "b\r\n">>, [{:line, "a\rb"}])
    end
  end

  describe "decoding" do
    test "bare LF ends a line and lines are emitted in order" do
      assert {:ok, [{:line, "one"}, {:line, "two"}, {:line, ""}], _} =
               Parser.feed(parser(), "one\ntwo\r\n\n")
    end

    test "a line without a terminator is held until it arrives" do
      assert {:ok, [], p} = Parser.feed(parser(), "partial")
      assert {:ok, [{:line, "partial line"}], _} = Parser.feed(p, " line\n")
    end

    test "other IAC commands become command events" do
      assert {:ok, [{:command, @t_nop}, {:line, "x"}], _} =
               Parser.feed(parser(), <<@t_iac, @t_nop, "x\n">>)
    end

    test "S5 EOR in a line is a command and keeps surrounding text" do
      bytes = <<"left", 255, 239, "right\r\n">>
      expected = [{:command, 239}, {:line, "leftright"}]
      assert {:ok, ^expected, _} = Parser.feed(parser(), bytes)
      assert {:ok, ^expected, _} = feed_all(parser(), [<<"left", 255>>, <<239, "right\r\n">>])
    end

    test "S5 EOR between lines preserves both line boundaries" do
      bytes = <<"left\r\n", 255, 239, "right\r\n">>

      assert {:ok, [{:line, "left"}, {:command, 239}, {:line, "right"}], _} =
               Parser.feed(parser(), bytes)
    end

    test "negotiation inside a line does not break the line" do
      assert {:ok, [{:will, 1}, {:line, "abcd"}], _} =
               Parser.feed(parser(), <<"ab", @t_iac, @t_will, 1, "cd\r\n">>)
    end

    test "CR followed by an ordinary byte keeps the CR" do
      assert {:ok, [{:line, "a\rb"}], _} = Parser.feed(parser(), "a\rb\n")
    end
  end

  describe "line buffer limit" do
    test ":truncate keeps the first max bytes and emits only at the terminator" do
      p = parser(4, :truncate)
      assert {:ok, [], p} = Parser.feed(p, "abcdefgh")
      assert {:ok, [], p} = Parser.feed(p, "ijkl\r")
      assert {:ok, [{:line, "abcd"}], p} = Parser.feed(p, "\n")
      assert {:ok, [{:line, "ok"}], _} = Parser.feed(p, "ok\n")
    end

    test ":truncate leaves a line of exactly max bytes intact" do
      assert {:ok, [{:line, "abcd"}], _} = Parser.feed(parser(4, :truncate), "abcd\n")
    end

    test ":disconnect stops as soon as the buffer would pass the cap" do
      p = parser(4, :disconnect)
      assert {:ok, [], p} = Parser.feed(p, "abcd")
      assert {:disconnect, [], _} = Parser.feed(p, "e")
    end

    test ":disconnect returns the events decoded before the overflow" do
      assert {:disconnect, [{:line, "ok"}, {:do, 1}], _} =
               Parser.feed(parser(4, :disconnect), <<"ok\n", @t_iac, @t_do, 1, "abcde">>)
    end
  end

  describe "subnegotiation buffer limit" do
    test ":truncate keeps the first max bytes and emits only at IAC SE" do
      p = parser(3, :truncate)
      assert {:ok, [], p} = Parser.feed(p, <<@t_iac, @t_sb, 201, "abcdef", @t_iac, @t_iac>>)
      assert {:ok, [], p} = Parser.feed(p, "ghi")
      assert {:ok, [{:subnegotiation, 201, "abc"}], p} = Parser.feed(p, <<@t_iac, @t_se>>)
      assert {:ok, [{:line, "ok"}], _} = Parser.feed(p, "ok\n")
    end

    test ":disconnect stops without waiting for IAC SE" do
      assert {:disconnect, [], _} =
               Parser.feed(parser(3, :disconnect), <<@t_iac, @t_sb, 201, "abcd">>)
    end
  end

  describe "retained binaries" do
    test "the line buffer never references more than max_frame_bytes" do
      max = 1_024
      big = :binary.copy("A", 64 * 1_024)
      assert {:ok, [], p} = Parser.feed(parser(max, :truncate), big)
      assert :binary.referenced_byte_size(p.buffer) <= max
      assert {:ok, [], p} = Parser.feed(p, big)
      assert :binary.referenced_byte_size(p.buffer) <= max
    end

    test "a short partial line does not reference the inbound chunk" do
      chunk = :binary.copy("A", 8_192) <> "\nrest"
      assert {:ok, [_], p} = Parser.feed(parser(64, :truncate), chunk)
      assert p.buffer == "rest"
      assert :binary.referenced_byte_size(p.buffer) <= 64
    end

    test "the subnegotiation buffer never references more than max_frame_bytes" do
      max = 1_024
      big = <<@t_iac, @t_sb, 201>> <> :binary.copy("A", 64 * 1_024)
      assert {:ok, [], p} = Parser.feed(parser(max, :truncate), big)
      assert :binary.referenced_byte_size(p.sb_buffer) <= max
    end
  end

  describe "encoder" do
    test "escape/1 doubles IAC and turns LF into CRLF" do
      assert IO.iodata_to_binary(Encoder.escape(["a", 255, "\nb\r\n"])) ==
               <<"a", 255, 255, "\r\nb\r\n">>
    end

    test "escape/1 encodes a bare CR inside and at the end of text" do
      assert IO.iodata_to_binary(Encoder.escape("a\rb")) == "a\r\0b"
      assert IO.iodata_to_binary(Encoder.escape("ab\r")) == "ab\r\0"
    end

    test "escape/1 preserves CR LF and expands each preceding bare CR" do
      assert IO.iodata_to_binary(Encoder.escape("a\r\nb")) == "a\r\nb"
      assert IO.iodata_to_binary(Encoder.escape("a\r\r\nb")) == "a\r\0\r\nb"
      assert IO.iodata_to_binary(Encoder.escape("a\nb")) == "a\r\nb"
    end

    test "escape/1 handles IAC adjacent to CR in both orders" do
      assert IO.iodata_to_binary(Encoder.escape(<<"a\r", 255, "b">>)) ==
               <<"a\r\0", 255, 255, "b">>

      assert IO.iodata_to_binary(Encoder.escape(<<"a", 255, "\rb">>)) ==
               <<"a", 255, 255, "\r\0b">>

      assert IO.iodata_to_binary(Encoder.escape(<<255, "\r\n">>)) ==
               <<255, 255, "\r\n">>
    end

    test "command/2 builds negotiation sequences" do
      assert IO.iodata_to_binary(Encoder.command(:will, 1)) == <<@t_iac, @t_will, 1>>
      assert IO.iodata_to_binary(Encoder.command(:wont, 1)) == <<@t_iac, @t_wont, 1>>
      assert IO.iodata_to_binary(Encoder.command(:do, 1)) == <<@t_iac, @t_do, 1>>
      assert IO.iodata_to_binary(Encoder.command(:dont, 1)) == <<@t_iac, @t_dont, 1>>
    end

    test "command/2 builds subnegotiations with escaped payload" do
      assert IO.iodata_to_binary(Encoder.command(:subnegotiation, {201, [<<"a", 255>>]})) ==
               <<@t_iac, @t_sb, 201, "a", 255, 255, @t_iac, @t_se>>
    end

    test "parser decodes what the encoder produces" do
      bytes =
        IO.iodata_to_binary([
          Encoder.command(:do, 24),
          Encoder.command(:subnegotiation, {24, <<1, 255>>}),
          Encoder.escape(<<"x", 255, "y\n">>)
        ])

      assert {:ok, [{:do, 24}, {:subnegotiation, 24, <<1, 255>>}, {:line, <<"x", 255, "y">>}], _} =
               Parser.feed(parser(), bytes)
    end
  end
end
