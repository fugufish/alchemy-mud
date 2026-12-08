defmodule AlchemyMxp.OutputTest do
  use ExUnit.Case, async: true

  alias AlchemyMxp.Output

  @modes [:open, :secure, :locked, :reset]
  @mode_code %{open: ?0, secure: ?1, locked: ?2, reset: ?3}
  @injections ["\e[1z", "\e[3z", "\e[6z", "\e[7z"]

  @strips [
    {"<B>hi</B>", "hi"},
    {"<B>a<I>b</I>c</B>", "abc"},
    {"ok<B>yes</B><3bad>tail", "okyes<3bad>tail"},
    {"<3bad>after", "<3bad>after"},
    {"<3bad><B>x</B>", "<3bad>x"},
    {~s(<B x="u><I>y</I>), ~s(<B x="u>y)},
    {"<B", "<B"},
    {"pre<B", "pre<B"},
    {"<B ok", "<B ok"},
    {~s(<FONT color="a>b">x</FONT>), "x"},
    {~s(<FONT color="unterminated>after), ~s(<FONT color="unterminated>after)},
    {~s(<FONT color='a>b'>x</FONT>), "x"},
    {"<COLOR fore=red>hi</COLOR>", "hi"},
    {"<A href=http://x>y</A>", "y"},
    {~s(<FONT color="red" FLAG>t</FONT>), "t"},
    {"<BR>", ""},
    {"a<BR>b", "ab"},
    {"<BR/>", ""},
    {"<BR />", ""},
    {"<TAG />t", "t"},
    {"<TAG attr=1/>t", "t"},
    {~s(<TAG attr="v"/>t), "t"},
    {"<TAG/ >t", "<TAG/ >t"},
    {"<!-- secret -->kept", "kept"},
    {"<!-- a>b -->z", "z"},
    {"<!-- unterminated", "<!-- unterminated"},
    {"<!ELEMENT bold '<B>'>", ""},
    {"<!ELEMENT bold '<B>'>tail", "tail"},
    {"<!ENTITY amp '&amp;'>", ""},
    {"<!ENTITY amp '&amp;'>tail", "tail"},
    {"<!ELEMENT unterminated", "<!ELEMENT unterminated"},
    {~s(<SEND href="x">go</SEND>), "go"},
    {"a < b", "a < b"},
    {"<", "<"},
    {"<>", "<>"},
    {"< /B>", "< /B>"},
    {"<B-old>x", "<B-old>x"},
    {"<B 1=x>tail", "<B 1=x>tail"},
    {"<TAG attr=>t", "<TAG attr=>t"},
    {"<B>ok", "ok"},
    {"<B >x</B>", "x"},
    {"</B>t", "t"},
    {"</B >t", "</B >t"},
    {"<TAG attr>t</TAG>", "t"},
    {"<CUSTOM>z</CUSTOM>", "z"},
    {"before<B>mid</B>after", "beforemidafter"},
    {"&amp;lt;", "&lt;"},
    {"&amp;", "&"},
    {"&lt;", "<"},
    {"&gt;", ">"},
    {"&quot;", "\""},
    {"&apos;", "'"},
    {"&#65;&#x41;&unknown;", "&#65;&#x41;&unknown;"},
    {"&AMP;", "&AMP;"},
    {"&amp", "&amp"},
    {"&amp;lt; still", "&lt; still"}
  ]

  for mode <- @modes do
    test "S5 active #{mode} with no segments emits only its mode sequence" do
      assert Output.render(unquote(mode), [], true) == mode_bytes(unquote(mode))
    end

    test "S5 inactive #{mode} mode-only output is empty" do
      assert Output.render(unquote(mode), [], false) == <<>>
    end
  end

  test "S5 active open, secure, and reset escape text and preserve authored markup" do
    segments = [{:markup, "<B>"}, {:text, "A&B<C>D\"E"}, {:markup, "</B>"}]
    escaped = "<B>A&amp;B&lt;C&gt;D&quot;E</B>"

    for mode <- [:open, :secure, :reset] do
      assert Output.render(mode, segments, true) == mode_bytes(mode) <> escaped
    end

    assert Output.render(:open, [{:markup, "a&b<c>d\"e"}], true) ==
             mode_bytes(:open) <> "a&b<c>d\"e"

    assert Output.render(:open, [{:markup, "<B>hi</B>"}], true) ==
             mode_bytes(:open) <> "<B>hi</B>"

    assert Output.render(:open, [{:markup, "<3bad>after"}], true) ==
             mode_bytes(:open) <> "<3bad>after"
  end

  test "S5 active text keeps newlines for the handler and does not lock them" do
    assert Output.render(:open, [{:text, "a\nb"}], true) == mode_bytes(:open) <> "a\nb"
    assert Output.render(:secure, [{:text, "a\nb"}], true) == mode_bytes(:secure) <> "a\nb"
    assert Output.render(:reset, [{:text, "a\nb"}], true) == mode_bytes(:reset) <> "a\nb"
  end

  test "S5 locked text is not entity-escaped and every LF is followed by ESC[2z" do
    assert Output.render(:locked, [{:text, "a&b<c>d\"e"}], true) ==
             mode_bytes(:locked) <> "a&b<c>d\"e"

    assert Output.render(:locked, [{:text, "&lt;"}], true) == mode_bytes(:locked) <> "&lt;"

    assert Output.render(:locked, [{:text, "a\nb"}], true) ==
             mode_bytes(:locked) <> "a\n" <> mode_bytes(:locked) <> "b"

    assert Output.render(:locked, [{:text, "a\n\nb"}], true) ==
             mode_bytes(:locked) <>
               "a\n" <>
               mode_bytes(:locked) <>
               "\n" <>
               mode_bytes(:locked) <>
               "b"

    assert Output.render(:locked, [{:text, "\n"}], true) ==
             mode_bytes(:locked) <> "\n" <> mode_bytes(:locked)
  end

  test "S5 locked markup is stripped and its newlines stay locked" do
    assert Output.render(:locked, [{:markup, "<B>hi</B>"}, {:text, "x"}], true) ==
             mode_bytes(:locked) <> "hix"

    assert Output.render(:locked, [{:markup, "&amp;<BR>"}], true) == mode_bytes(:locked) <> "&"

    assert Output.render(:locked, [{:markup, "a\n<B>b</B>"}], true) ==
             mode_bytes(:locked) <> "a\n" <> mode_bytes(:locked) <> "b"

    assert Output.render(:locked, [{:markup, "<B>hi</B>"}, {:text, "a<b>\n"}], true) ==
             mode_bytes(:locked) <> "hi" <> "a<b>\n" <> mode_bytes(:locked)
  end

  test "S5 inactive markup follows the token grammar and entity policy" do
    for {markup, expected} <- @strips do
      assert Output.render(:open, [{:markup, markup}], false) == expected,
             "markup #{inspect(markup)}"
    end
  end

  test "S5 inactive output keeps text, drops mode bytes, and does not relock newlines" do
    for mode <- @modes do
      assert Output.render(mode, [{:markup, "<B>hi</B>"}], false) == "hi"

      assert Output.render(mode, [{:markup, "a\nb"}, {:text, "c\nd"}], false) == "a\nbc\nd"
    end

    assert Output.render(
             :secure,
             [{:markup, "<B>a</B>"}, {:text, "<B>"}, {:markup, "<!--z-->c"}],
             false
           ) ==
             "a<B>c"

    assert Output.render(:open, [{:text, "<&>\""}], false) == "<&>\""
    assert Output.render(:open, [{:text, "&amp;&lt;"}], false) == "&amp;&lt;"
    assert Output.render(:open, [{:text, "\e[6z"}], false) == "[6z"
    assert Output.render(:open, [{:markup, "\e[6z<B>hi</B>"}], false) == "[6zhi"
  end

  test "S6 user text is entity-escaped at tag boundaries in open, secure, and reset" do
    for mode <- [:open, :secure, :reset] do
      assert Output.render(mode, [{:text, "&<>\"'"}], true) ==
               mode_bytes(mode) <> "&amp;&lt;&gt;&quot;&apos;"

      assert Output.render(mode, [{:markup, "<B>"}, {:text, "<"}, {:markup, "</B>"}], true) ==
               mode_bytes(mode) <> "<B>&lt;</B>"

      assert Output.render(mode, [{:text, "<B>"}], true) == mode_bytes(mode) <> "&lt;B&gt;"

      assert Output.render(mode, [{:text, "&lt;"}], true) == mode_bytes(mode) <> "&amp;lt;"
    end

    assert Output.render(:secure, [{:markup, "<B>"}, {:text, "a&b"}, {:markup, ">"}], true) ==
             mode_bytes(:secure) <> "<B>a&amp;b>"
  end

  test "S6 locked text a\\n<B> stays literal and is relocked after the newline" do
    rendered = Output.render(:locked, [{:text, "a\n<B>"}], true)
    assert rendered == mode_bytes(:locked) <> "a\n" <> mode_bytes(:locked) <> "<B>"
    assert live_modes(rendered) == [?2, ?2]

    stripped = Output.render(:locked, [{:text, "a\n"}, {:markup, "<B>"}], true)
    assert stripped == mode_bytes(:locked) <> "a\n" <> mode_bytes(:locked)
    assert live_modes(stripped) == [?2, ?2]
  end

  test "S6 quoted attribute injection cannot close the authored attribute" do
    rendered =
      Output.render(
        :open,
        [{:markup, ~s(<SEND href=")}, {:text, ~s("><B>)}, {:markup, ~s(">)}],
        true
      )

    assert rendered == mode_bytes(:open) <> ~s(<SEND href="&quot;&gt;&lt;B&gt;">)
    assert live_modes(rendered) == [?0]

    single =
      Output.render(
        :open,
        [{:markup, "<SEND href='"}, {:text, "' hint='x"}, {:markup, "'>"}],
        true
      )

    assert single == mode_bytes(:open) <> "<SEND href='&apos; hint=&apos;x'>"
    assert live_modes(single) == [?0]
  end

  for seq <- @injections do
    test "S6 text #{inspect(seq)} cannot emit a live mode in open, secure, or reset" do
      seq = unquote(seq)
      literal = String.replace(seq, <<27>>, "")

      for mode <- [:open, :secure, :reset] do
        rendered = Output.render(mode, [{:text, "x" <> seq <> "y"}], true)
        assert rendered == mode_bytes(mode) <> "x" <> literal <> "y"
        assert live_modes(rendered) == [mode_code(mode)]
      end

      inactive = Output.render(:open, [{:text, seq}], false)
      assert inactive == literal
      assert live_modes(inactive) == []
    end

    test "S6 locked text #{inspect(seq)} cannot change the locked mode" do
      seq = unquote(seq)
      literal = String.replace(seq, <<27>>, "")

      rendered = Output.render(:locked, [{:text, "x" <> seq <> "y"}], true)
      assert rendered == mode_bytes(:locked) <> "x" <> literal <> "y"
      assert live_modes(rendered) == [?2]

      relocked = Output.render(:locked, [{:text, "a\n" <> seq}], true)
      assert relocked == mode_bytes(:locked) <> "a\n" <> mode_bytes(:locked) <> literal
      assert live_modes(relocked) == [?2, ?2]
    end
  end

  test "S6 ESC inside authored markup is removed and cannot change mode" do
    rendered =
      Output.render(:secure, [{:markup, "<B>\e[6z</B>"}, {:text, "\e[7z"}], true)

    assert rendered == mode_bytes(:secure) <> "<B>[6z</B>[7z"
    assert live_modes(rendered) == [?1]

    locked = Output.render(:locked, [{:markup, "\e[7z<B>a</B>"}, {:text, "\e[6z"}], true)
    assert locked == mode_bytes(:locked) <> "[7za[6z"
    assert live_modes(locked) == [?2]
  end

  defp mode_bytes(mode), do: <<27, ?[, mode_code(mode), ?z>>
  defp mode_code(mode), do: Map.fetch!(@mode_code, mode)

  defp live_modes(binary) do
    collect_modes(binary, [])
  end

  defp collect_modes(<<27, ?[, code, ?z, rest::binary>>, acc) when code in ?0..?7 do
    collect_modes(rest, [code | acc])
  end

  defp collect_modes(<<_byte, rest::binary>>, acc), do: collect_modes(rest, acc)
  defp collect_modes(<<>>, acc), do: Enum.reverse(acc)
end
