defmodule Keyfob do
  @moduledoc """
  QR device-handoff login for Phoenix LiveView.

  A browser that wants in shows a QR code; an already-authenticated phone
  scans it and approves; the waiting browser signs in. Keyfob owns the
  rendezvous — request lifecycle, expiry, single-use enforcement, the
  secret split, and the PubSub signaling. It never touches your session,
  users table, or cookies: **your app issues the credential** when Keyfob
  hands it an approved, consumed request.

  ## The flow

  1. The login page calls `Keyfob.Live.init_panel/2` — a pending request is
     minted and a QR encoding your confirm URL (with the request token) is
     rendered by `Keyfob.Components.panel/1`. The LiveView waits.
  2. The phone (logged in) opens the confirm URL. Your confirm page shows
     `Keyfob.Components.confirm_screen/1` and, on the user's explicit
     Approve, calls `Keyfob.approve/3` with your user's identifier.
  3. Approval mints a **separate one-time login token** delivered over
     PubSub only to the waiting LiveView, which navigates to your
     completion endpoint.
  4. Your endpoint calls `Keyfob.consume/2` — `{:ok, user_ref}`, exactly
     once — and logs that user in with your own machinery.

  ## The secret split

  The request token travels inside a QR on a screen, so it is treated as
  semi-public: it can *identify* a request but never log anyone in. The
  login token minted at approval is the credential; it exists only in the
  PubSub message to the waiting process and dies on first `consume/2`.

  ## Configuration

      config :keyfob,
        pubsub: MyApp.PubSub,          # required (or pass pubsub: per call)
        store: Keyfob.Store.ETS        # default

  Add the default store to your supervision tree:

      children = [
        Keyfob.Store.ETS,
        ...
      ]

  The ETS store is single-node. For clustered deployments implement
  `Keyfob.Store` over a shared store (database, Redis) — PubSub already
  crosses nodes, only the request storage needs to.

  ## Security posture

  - Tokens are 256-bit random, stored hashed (SHA-256).
  - Requests expire (default 2 minutes) and are single-use.
  - Approval requires an explicit `user_ref` — there is no auto-approve,
    by design: the confirm screen is the defense against QR-jacking
    (an attacker showing a victim the attacker's login QR).
  - The login token expires fast (default 60 seconds) and `consume/2`
    deletes it atomically.

  Rate-limiting request creation (per IP) is left to the host — do it
  where you already rate-limit login attempts. Telemetry events are
  emitted for every transition (see below) so approvals are auditable.

  ## Telemetry

  - `[:keyfob, :request, :created]`
  - `[:keyfob, :request, :approved]`
  - `[:keyfob, :request, :denied]`
  - `[:keyfob, :login, :consumed]`

  Each with metadata `%{meta: request_meta}` (plus `%{user_ref: ...}` on
  approve/consume).
  """

  alias Keyfob.Request

  @default_request_ttl_ms 120_000
  @default_login_ttl_ms 60_000

  # The store keeps entries this much longer than their logical TTL, so an
  # expired-but-not-yet-swept request reports `:expired` (not `:not_found`)
  # for a useful window before the store GCs it.
  @store_grace_ms 300_000

  @type token :: String.t()
  @type user_ref :: term()

  ## ── Request lifecycle ────────────────────────────────────────────────

  @doc """
  Mints a pending login request.

  Options:

    * `:meta` — map describing the requesting device (browser, os, ip);
      shown verbatim on the confirm screen. Default `%{}`.
    * `:ttl_ms` — request lifetime. Default `#{@default_request_ttl_ms}`.
    * `:store` / `:pubsub` — override configuration.

  Returns `{:ok, %{token: token, expires_in_ms: ttl}}`. The token is the
  only handle the caller keeps; everything at rest is hashed.
  """
  @spec create_request(keyword()) :: {:ok, %{token: token(), expires_in_ms: pos_integer()}}
  def create_request(opts \\ []) do
    ttl = Keyword.get(opts, :ttl_ms, @default_request_ttl_ms)
    meta = Keyword.get(opts, :meta, %{})
    token = generate_token()

    request = %Request{
      token_hash: hash(token),
      state: :pending,
      meta: meta,
      inserted_at: now_ms(),
      expires_at: now_ms() + ttl
    }

    :ok = store(opts).put(request.token_hash, request, ttl + @store_grace_ms)
    telemetry(:request, :created, %{meta: meta})
    {:ok, %{token: token, expires_in_ms: ttl}}
  end

  @doc """
  Looks a request up by its token without changing it — for rendering the
  confirm screen. Returns `{:ok, %{state: state, meta: meta,
  expires_at_ms: ms}}` or `{:error, :not_found | :expired}`.
  """
  @spec peek(token(), keyword()) :: {:ok, map()} | {:error, :not_found | :expired}
  def peek(token, opts \\ []) do
    case fetch_live(token, opts) do
      {:ok, %Request{} = req} ->
        {:ok, %{state: req.state, meta: req.meta, expires_at_ms: req.expires_at}}

      error ->
        error
    end
  end

  @doc """
  Approves a pending request on behalf of `user_ref` (your user's stable
  identifier — an id, a uuid; Keyfob treats it as opaque).

  Mints the one-time login token, binds it to the request, and broadcasts
  `{:keyfob, token, {:approved, login_token}}` on the request's topic —
  received only by the waiting LiveView.

  Options: `:login_ttl_ms` (default `#{@default_login_ttl_ms}`), plus
  `:store` / `:pubsub` overrides.

  Returns `:ok`, or `{:error, :not_found | :expired | :not_pending}`.
  `user_ref` must not be `nil`.
  """
  @spec approve(token(), user_ref(), keyword()) ::
          :ok | {:error, :not_found | :expired | :not_pending | :invalid_user_ref}
  def approve(token, user_ref, opts \\ [])

  def approve(_token, nil, _opts), do: {:error, :invalid_user_ref}

  def approve(token, user_ref, opts) do
    login_ttl = Keyword.get(opts, :login_ttl_ms, @default_login_ttl_ms)
    login_token = generate_token()
    login_hash = hash(login_token)
    the_store = store(opts)

    result =
      the_store.update(hash(token), fn
        %Request{state: :pending} = req ->
          if now_ms() <= req.expires_at do
            {:ok,
             %{
               req
               | state: :approved,
                 user_ref: user_ref,
                 login_hash: login_hash,
                 login_expires_at: now_ms() + login_ttl
             }}
          else
            {:error, :expired}
          end

        %Request{} ->
          {:error, :not_pending}
      end)

    case result do
      {:ok, %Request{} = req} ->
        # Reverse index so consume/2 can find the request from the login
        # token alone. Kept a grace period past the logical login TTL so an
        # expired login token reports `:expired` rather than `:not_found`.
        :ok = the_store.put(login_hash, {:login_ref, req.token_hash}, login_ttl + @store_grace_ms)
        telemetry(:request, :approved, %{meta: req.meta, user_ref: user_ref})
        broadcast(token, {:approved, login_token}, opts)
        :ok

      {:error, reason} when reason in [:not_pending, :expired] ->
        {:error, reason}

      :error ->
        {:error, :not_found}
    end
  end

  @doc """
  Denies a pending request — broadcasts `{:keyfob, token, :denied}` to the
  waiting LiveView and deletes the request. Returns `:ok` regardless of
  whether the request still existed (deny is idempotent).
  """
  @spec deny(token(), keyword()) :: :ok
  def deny(token, opts \\ []) do
    case fetch_live(token, opts) do
      {:ok, %Request{} = req} ->
        store(opts).delete(req.token_hash)
        telemetry(:request, :denied, %{meta: req.meta})
        broadcast(token, :denied, opts)
        :ok

      _ ->
        :ok
    end
  end

  @doc """
  Exchanges a login token for the approved `user_ref` — exactly once.

  Call this from the completion endpoint the waiting LiveView navigates
  to. On success both the login token and the underlying request are
  deleted, so a replayed URL gets `{:error, :not_found}`.
  """
  @spec consume(token(), keyword()) :: {:ok, user_ref()} | {:error, :not_found | :expired}
  def consume(login_token, opts \\ []) do
    the_store = store(opts)
    login_hash = hash(login_token)

    # `take/1` is the single-use gate: it atomically removes the reverse
    # index, so of two racing consumers exactly one proceeds.
    with {:ok, {:login_ref, token_hash}} <- the_store.take(login_hash),
         {:ok, %Request{state: :approved, login_hash: ^login_hash} = req} <-
           the_store.get(token_hash) do
      the_store.delete(token_hash)

      if now_ms() <= req.login_expires_at do
        telemetry(:login, :consumed, %{meta: req.meta, user_ref: req.user_ref})
        {:ok, req.user_ref}
      else
        {:error, :expired}
      end
    else
      _ -> {:error, :not_found}
    end
  end

  ## ── PubSub ───────────────────────────────────────────────────────────

  @doc "The PubSub topic for a request token. Subscribe before rendering the QR."
  @spec topic(token()) :: String.t()
  def topic(token), do: "keyfob:" <> Base.url_encode64(hash(token), padding: false)

  @doc "Subscribes the calling process to a request's topic."
  @spec subscribe(token(), keyword()) :: :ok | {:error, term()}
  def subscribe(token, opts \\ []) do
    Phoenix.PubSub.subscribe(pubsub!(opts), topic(token))
  end

  @doc "Unsubscribes the calling process from a request's topic."
  @spec unsubscribe(token(), keyword()) :: :ok
  def unsubscribe(token, opts \\ []) do
    Phoenix.PubSub.unsubscribe(pubsub!(opts), topic(token))
  end

  ## ── Config ───────────────────────────────────────────────────────────

  @doc false
  def store(opts \\ []) do
    Keyword.get(opts, :store) || Application.get_env(:keyfob, :store, Keyfob.Store.ETS)
  end

  @doc false
  def pubsub!(opts \\ []) do
    Keyword.get(opts, :pubsub) || Application.get_env(:keyfob, :pubsub) ||
      raise ArgumentError, """
      no PubSub configured for Keyfob.

      Either set `config :keyfob, pubsub: MyApp.PubSub` or pass
      `pubsub: MyApp.PubSub` in the call's options.
      """
  end

  ## ── Internals ────────────────────────────────────────────────────────

  defp fetch_live(token, opts) do
    case store(opts).get(hash(token)) do
      {:ok, %Request{} = req} ->
        if now_ms() <= req.expires_at, do: {:ok, req}, else: {:error, :expired}

      _ ->
        {:error, :not_found}
    end
  end

  defp broadcast(token, payload, opts) do
    Phoenix.PubSub.broadcast(pubsub!(opts), topic(token), {:keyfob, token, payload})
  end

  defp generate_token do
    32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
  end

  defp hash(token), do: :crypto.hash(:sha256, token)

  defp now_ms, do: System.system_time(:millisecond)

  defp telemetry(scope, event, meta) do
    :telemetry.execute([:keyfob, scope, event], %{system_time: System.system_time()}, meta)
  end
end
