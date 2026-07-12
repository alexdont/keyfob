defmodule Keyfob.Live do
  @moduledoc """
  LiveView glue for the desktop panel. Handles the create → subscribe →
  render → await-approval → navigate cycle so a login LiveView only has
  to render `Keyfob.Components.panel/1` and forward one message.

  ## Usage

      # mount (only when connected, so the request isn't minted twice)
      socket =
        if connected?(socket),
          do: Keyfob.Live.init_panel(socket, confirm_url: &confirm_url/1, meta: device_meta(socket)),
          else: assign(socket, keyfob: nil)

      # in render
      <Keyfob.Components.panel :if={@keyfob} qr_svg={@keyfob.qr_svg} state={@keyfob.state} />

      # forward the PubSub message + refresh click
      def handle_info({:keyfob, _t, _} = msg, socket),
        do: Keyfob.Live.handle_message(msg, socket, on_approved: &complete/2)

      def handle_event("keyfob_refresh", _p, socket),
        do: {:noreply, Keyfob.Live.refresh(socket)}

  `on_approved.(socket, login_token)` decides where to go — typically
  `push_navigate(socket, to: completion_url(login_token))`.
  """

  import Phoenix.Component, only: [assign: 3]

  @assign :keyfob

  @doc """
  Mints a request and stores panel state under the `:keyfob` assign.

  Options:

    * `:confirm_url` — `(token -> url)` building the URL encoded in the QR
      (your phone confirm page). Required.
    * `:meta` — device meta for the confirm screen. Default `%{}`.
    * `:qr` — options forwarded to `Keyfob.QR.svg/2`.
    * plus any `Keyfob.create_request/1` option (`:ttl_ms`, `:pubsub`,
      `:store`).

  Call only when the socket is connected.
  """
  def init_panel(socket, opts) do
    confirm_url = Keyword.fetch!(opts, :confirm_url)
    qr_opts = Keyword.get(opts, :qr, [])
    keyfob_opts = Keyword.take(opts, [:meta, :ttl_ms, :pubsub, :store])

    {:ok, %{token: token}} = Keyfob.create_request(keyfob_opts)
    :ok = Keyfob.subscribe(token, keyfob_opts)

    assign(socket, @assign, %{
      token: token,
      state: :waiting,
      qr_svg: Keyfob.QR.svg(confirm_url.(token), qr_opts),
      opts: opts
    })
  end

  @doc """
  Handles `{:keyfob, token, payload}` messages for the panel.

  On `{:approved, login_token}` sets state `:approved` and calls
  `opts[:on_approved].(socket, login_token)` (which should navigate). On
  `:denied` sets state `:denied`. Messages for a stale token (after a
  refresh) are ignored.
  """
  def handle_message({:keyfob, token, payload}, socket, opts \\ []) do
    kf = socket.assigns[@assign]

    cond do
      is_nil(kf) or kf.token != token ->
        {:noreply, socket}

      true ->
        case payload do
          {:approved, login_token} ->
            socket = put_state(socket, :approved)
            on_approved = Keyword.get(opts, :on_approved, fn s, _ -> {:noreply, s} end)
            on_approved.(socket, login_token)

          :denied ->
            {:noreply, put_state(socket, :denied)}

          _ ->
            {:noreply, socket}
        end
    end
  end

  @doc """
  Re-mints the request (new QR), unsubscribing the old token first. Use
  from the panel's refresh button and, if you drive it, an expiry timer.
  """
  def refresh(socket) do
    case socket.assigns[@assign] do
      %{opts: opts, token: old_token} ->
        Keyfob.unsubscribe(old_token, Keyword.take(opts, [:pubsub]))
        init_panel(socket, opts)

      _ ->
        socket
    end
  end

  @doc "Marks the panel expired (e.g. from a client/server TTL timer)."
  def expire(socket), do: put_state(socket, :expired)

  defp put_state(socket, state) do
    case socket.assigns[@assign] do
      %{} = kf -> assign(socket, @assign, %{kf | state: state})
      _ -> socket
    end
  end
end
