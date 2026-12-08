defmodule AlchemyMxp.TestSession do
  @moduledoc false
  @behaviour Alchemy.Session

  @active {:mxp, :secure, [{:markup, "<B>"}, {:text, "Ada"}, {:markup, "</B>"}]}

  @impl true
  def init(%{connection: conn, peer: peer}, opts) do
    notify = if is_list(opts), do: opts[:notify]

    if notify, do: send(notify, {:session_started, conn, peer})

    {:ok, %{conn: conn, notify: notify}, []}
  end

  @impl true
  def handle_frame(frame, state) do
    if state.notify, do: send(state.notify, {:session_frame, state.conn, frame})

    messages =
      case frame do
        {:mxp, :active} -> [@active]
        {:mxp, :inactive} -> [@active]
        _other -> []
      end

    {:ok, state, messages}
  end

  def active_message, do: @active
  def active_bytes, do: <<27, "[1z<B>Ada</B>">>
  def inactive_bytes, do: "Ada"
end
