defmodule AlchemyMxp.Output do
  @moduledoc """
  Pure MXP formatter.

  `render/3` returns bytes that are not NVT-escaped. The handler calls
  `AlchemyCore.Telnet.Encoder.escape/1` once on the result.
  """

  @type segment :: {:markup, binary()} | {:text, binary()}

  @esc 27

  defguardp is_whitespace(char) when char in [?\s, ?\t, ?\n, ?\r, ?\f]
  defguardp is_name_start(char) when char in ?A..?Z or char in ?a..?z
  defguardp is_name_char(char) when is_name_start(char) or char in ?0..?9 or char == ?_

  defguardp is_unquoted_char(char)
            when not is_whitespace(char) and char not in [?", ?', ?=, ?<, ?>]

  @doc """
  Formats `segments` for one MXP line mode.

  Active open, secure, and reset output starts with `ESC[0z`, `ESC[1z`, or
  `ESC[3z`, escapes `&`, `<`, `>`, `"`, and `'` in text, and keeps authored markup.
  Active locked output starts with `ESC[2z`, leaves text literal, strips markup
  to plain text, and inserts another `ESC[2z` after every line feed.

  Inactive output has no mode bytes. Markup is stripped with the same token
  grammar, text is kept apart from ESC removal, and a mode-only message is `<<>>`.
  """
  @spec render(:open | :secure | :locked | :reset, [segment()], boolean()) :: binary()
  def render(mode, segments, active?)
      when mode in [:open, :secure, :locked, :reset] and is_list(segments) and
             is_boolean(active?) do
    style = if active? and mode != :locked, do: :tagged, else: :plain
    body = Enum.map_join(segments, &render_segment(&1, style))
    body = if active? and mode == :locked, do: lock_newlines(body), else: body

    if active?, do: mode_sequence(mode) <> body, else: body
  end

  defp render_segment({:text, text}, :tagged), do: text |> drop_esc() |> escape_text()
  defp render_segment({:markup, markup}, :tagged), do: drop_esc(markup)
  defp render_segment({:text, text}, :plain), do: drop_esc(text)
  defp render_segment({:markup, markup}, :plain), do: markup |> drop_esc() |> strip()

  defp mode_sequence(:open), do: <<@esc, ?[, ?0, ?z>>
  defp mode_sequence(:secure), do: <<@esc, ?[, ?1, ?z>>
  defp mode_sequence(:locked), do: <<@esc, ?[, ?2, ?z>>
  defp mode_sequence(:reset), do: <<@esc, ?[, ?3, ?z>>

  defp lock_newlines(binary) do
    :binary.replace(binary, "\n", "\n" <> mode_sequence(:locked), [:global])
  end

  # Ampersand first, so the entities introduced below stay literal.
  defp escape_text(text) do
    text
    |> :binary.replace("&", "&amp;", [:global])
    |> :binary.replace("<", "&lt;", [:global])
    |> :binary.replace(">", "&gt;", [:global])
    |> :binary.replace("\"", "&quot;", [:global])
    |> :binary.replace("'", "&apos;", [:global])
  end

  defp drop_esc(binary), do: :binary.replace(binary, <<@esc>>, <<>>, [:global])

  # A rejected token contributes only its leading "<". The following bytes are
  # scanned again, so a malformed tag cannot swallow later text. Built-in
  # entities are decoded once and the replacement is not scanned again.
  defp strip(binary), do: strip(binary, [])
  defp strip(<<>>, acc), do: IO.iodata_to_binary(Enum.reverse(acc))

  defp strip(binary, acc) do
    case :binary.match(binary, ["<", "&"]) do
      :nomatch ->
        IO.iodata_to_binary(Enum.reverse(push(acc, binary)))

      {index, 1} ->
        <<run::binary-size(^index), byte, rest::binary>> = binary

        case byte do
          ?< ->
            case take_token(rest) do
              {:ok, remaining} -> strip(remaining, push(acc, run))
              :error -> strip(rest, push(acc, run, ?<))
            end

          ?& ->
            case take_entity(rest) do
              {:ok, decoded, remaining} -> strip(remaining, push(acc, run, decoded))
              :error -> strip(rest, push(acc, run, ?&))
            end
        end
    end
  end

  defp push(acc, <<>>), do: acc
  defp push(acc, chunk), do: [chunk | acc]
  defp push(acc, <<>>, extra), do: [extra | acc]
  defp push(acc, chunk, extra), do: [extra, chunk | acc]

  defp take_entity(<<"amp;", rest::binary>>), do: {:ok, ?&, rest}
  defp take_entity(<<"lt;", rest::binary>>), do: {:ok, ?<, rest}
  defp take_entity(<<"gt;", rest::binary>>), do: {:ok, ?>, rest}
  defp take_entity(<<"quot;", rest::binary>>), do: {:ok, ?", rest}
  defp take_entity(<<"apos;", rest::binary>>), do: {:ok, ?', rest}
  defp take_entity(_rest), do: :error

  defp take_token(<<"!--", rest::binary>>), do: take_comment(rest)
  defp take_token(<<"!ELEMENT", rest::binary>>), do: take_declaration(rest)
  defp take_token(<<"!ENTITY", rest::binary>>), do: take_declaration(rest)
  defp take_token(<<?/, rest::binary>>), do: take_end_tag(rest)

  defp take_token(binary) do
    case take_name(binary) do
      {:ok, rest} -> take_tag_tail(rest)
      :error -> :error
    end
  end

  defp take_comment(rest) do
    case :binary.match(rest, "-->") do
      {pos, _len} ->
        <<_::binary-size(^pos), "-->", remaining::binary>> = rest
        {:ok, remaining}

      :nomatch ->
        :error
    end
  end

  # `<!ELEMENT` and `<!ENTITY` must end on a keyword boundary. `>` outside
  # quotes closes the declaration; an unclosed quote rejects the whole token.
  defp take_declaration(<<char, _rest::binary>>) when is_name_char(char), do: :error
  defp take_declaration(rest), do: scan_declaration(rest, :text)

  defp scan_declaration(<<>>, _quote), do: :error
  defp scan_declaration(<<?>, rest::binary>>, :text), do: {:ok, rest}
  defp scan_declaration(<<?", rest::binary>>, :text), do: scan_declaration(rest, :double)
  defp scan_declaration(<<?', rest::binary>>, :text), do: scan_declaration(rest, :single)
  defp scan_declaration(<<?", rest::binary>>, :double), do: scan_declaration(rest, :text)
  defp scan_declaration(<<?', rest::binary>>, :single), do: scan_declaration(rest, :text)

  defp scan_declaration(<<_char, rest::binary>>, quote_state),
    do: scan_declaration(rest, quote_state)

  # End tags are exactly `</Name>`. Whitespace before `>` is malformed.
  defp take_end_tag(binary) do
    case take_name(binary) do
      {:ok, <<?>, remaining::binary>>} -> {:ok, remaining}
      _other -> :error
    end
  end

  # `>` or `/>` may follow the name or a value directly. Another attribute is
  # accepted only after whitespace, and `/` counts only when it is the byte
  # immediately before `>`.
  defp take_tag_tail(<<?>, rest::binary>>), do: {:ok, rest}
  defp take_tag_tail(<<?/, ?>, rest::binary>>), do: {:ok, rest}

  defp take_tag_tail(<<char, _rest::binary>> = binary) when is_whitespace(char) do
    case skip_whitespace(binary) do
      <<?>, rest::binary>> -> {:ok, rest}
      <<?/, ?>, rest::binary>> -> {:ok, rest}
      <<char, _rest::binary>> = rest when is_name_start(char) -> take_attributes(rest)
      _other -> :error
    end
  end

  defp take_tag_tail(_binary), do: :error

  defp take_attributes(binary) do
    case take_attribute(binary) do
      {:ok, rest} -> take_tag_tail(rest)
      :error -> :error
    end
  end

  defp take_attribute(binary) do
    case take_name(binary) do
      {:ok, <<?=, rest::binary>>} -> take_value(rest)
      {:ok, rest} -> {:ok, rest}
      :error -> :error
    end
  end

  defp take_value(<<?", rest::binary>>), do: take_quoted(rest, ?")
  defp take_value(<<?', rest::binary>>), do: take_quoted(rest, ?')
  defp take_value(binary), do: take_unquoted(binary, 0)

  defp take_quoted(<<quote, rest::binary>>, quote), do: {:ok, rest}
  defp take_quoted(<<_char, rest::binary>>, quote), do: take_quoted(rest, quote)
  defp take_quoted(<<>>, _quote), do: :error

  defp take_unquoted(<<char, rest::binary>>, count) when is_unquoted_char(char) do
    take_unquoted(rest, count + 1)
  end

  defp take_unquoted(rest, count) when count > 0, do: {:ok, rest}
  defp take_unquoted(_rest, 0), do: :error

  defp take_name(<<char, rest::binary>>) when is_name_start(char), do: {:ok, drop_name(rest)}
  defp take_name(_binary), do: :error

  defp drop_name(<<char, rest::binary>>) when is_name_char(char), do: drop_name(rest)
  defp drop_name(rest), do: rest

  defp skip_whitespace(<<char, rest::binary>>) when is_whitespace(char), do: skip_whitespace(rest)
  defp skip_whitespace(rest), do: rest
end
