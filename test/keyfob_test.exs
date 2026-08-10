defmodule KeyfobTest do
  use ExUnit.Case, async: false

  @doc false
  def forward_telemetry(event, _measure, meta, parent), do: send(parent, {:tel, event, meta})

  setup do
    # Fresh store per test: the public API targets the default-named
    # process, and its ETS table is owned by that process, so
    # start_supervised (torn down after each test) gives clean state.
    start_supervised!(Keyfob.Store.ETS)
    :ok
  end

  describe "create_request/1 + peek/2" do
    test "mints a pending request and peeks it" do
      {:ok, %{token: token, expires_in_ms: ttl}} =
        Keyfob.create_request(meta: %{browser: "Chrome"})

      assert is_binary(token)
      assert ttl == 120_000
      assert {:ok, %{state: :pending, meta: %{browser: "Chrome"}}} = Keyfob.peek(token)
    end

    test "unknown token peeks as not_found" do
      assert {:error, :not_found} = Keyfob.peek("nope")
    end

    test "expired request peeks as expired" do
      {:ok, %{token: token}} = Keyfob.create_request(ttl_ms: 1)
      Process.sleep(5)
      assert {:error, :expired} = Keyfob.peek(token)
    end
  end

  describe "approve/3 + consume/2 — the happy path" do
    test "approve broadcasts a login token that consumes to the user_ref" do
      {:ok, %{token: token}} = Keyfob.create_request()
      :ok = Keyfob.subscribe(token)

      assert :ok = Keyfob.approve(token, "user-42")

      assert_receive {:keyfob, ^token, {:approved, login_token}}
      assert is_binary(login_token)
      refute login_token == token, "login token must differ from the request token (secret split)"

      assert {:ok, "user-42"} = Keyfob.consume(login_token)
    end

    test "the request token itself is NOT a credential" do
      {:ok, %{token: token}} = Keyfob.create_request()
      :ok = Keyfob.approve(token, "user-1")
      # Feeding the QR-borne token to consume must fail — only the minted
      # login token works.
      assert {:error, :not_found} = Keyfob.consume(token)
    end
  end

  describe "single use" do
    test "a login token consumes exactly once" do
      {:ok, %{token: token}} = Keyfob.create_request()
      :ok = Keyfob.subscribe(token)
      :ok = Keyfob.approve(token, "user-1")
      assert_receive {:keyfob, ^token, {:approved, login_token}}

      assert {:ok, "user-1"} = Keyfob.consume(login_token)
      assert {:error, :not_found} = Keyfob.consume(login_token)
    end

    test "concurrent consumers: exactly one wins" do
      {:ok, %{token: token}} = Keyfob.create_request()
      :ok = Keyfob.subscribe(token)
      :ok = Keyfob.approve(token, "user-1")
      assert_receive {:keyfob, ^token, {:approved, login_token}}

      results =
        1..20
        |> Task.async_stream(fn _ -> Keyfob.consume(login_token) end,
          max_concurrency: 20,
          ordered: false
        )
        |> Enum.map(fn {:ok, r} -> r end)

      assert Enum.count(results, &match?({:ok, "user-1"}, &1)) == 1
      assert Enum.count(results, &match?({:error, :not_found}, &1)) == 19
    end
  end

  describe "approve/3 guards" do
    test "cannot approve twice (second is not_pending)" do
      {:ok, %{token: token}} = Keyfob.create_request()
      assert :ok = Keyfob.approve(token, "user-1")
      assert {:error, :not_pending} = Keyfob.approve(token, "user-2")
    end

    test "approving an unknown token is not_found" do
      assert {:error, :not_found} = Keyfob.approve("nope", "user-1")
    end

    test "approving an expired request is expired" do
      {:ok, %{token: token}} = Keyfob.create_request(ttl_ms: 1)
      Process.sleep(5)
      assert {:error, :expired} = Keyfob.approve(token, "user-1")
    end

    test "nil user_ref is rejected" do
      {:ok, %{token: token}} = Keyfob.create_request()
      assert {:error, :invalid_user_ref} = Keyfob.approve(token, nil)
    end
  end

  describe "deny/2" do
    test "broadcasts :denied and removes the request" do
      {:ok, %{token: token}} = Keyfob.create_request()
      :ok = Keyfob.subscribe(token)

      assert :ok = Keyfob.deny(token)
      assert_receive {:keyfob, ^token, :denied}
      assert {:error, :not_found} = Keyfob.peek(token)
    end

    test "denying an unknown token is a no-op :ok" do
      assert :ok = Keyfob.deny("nope")
    end

    test "a denied request cannot be approved afterwards" do
      {:ok, %{token: token}} = Keyfob.create_request()
      :ok = Keyfob.deny(token)
      assert {:error, :not_found} = Keyfob.approve(token, "user-1")
    end
  end

  describe "login token expiry" do
    test "consume fails once the login token TTL passes" do
      {:ok, %{token: token}} = Keyfob.create_request()
      :ok = Keyfob.subscribe(token)
      :ok = Keyfob.approve(token, "user-1", login_ttl_ms: 1)
      assert_receive {:keyfob, ^token, {:approved, login_token}}

      Process.sleep(5)
      assert {:error, _} = Keyfob.consume(login_token)
    end
  end

  describe "telemetry" do
    test "emits events across the lifecycle" do
      ref = make_ref()
      parent = self()

      :telemetry.attach_many(
        "kf-test-#{inspect(ref)}",
        [
          [:keyfob, :request, :created],
          [:keyfob, :request, :approved],
          [:keyfob, :login, :consumed]
        ],
        &__MODULE__.forward_telemetry/4,
        parent
      )

      {:ok, %{token: token}} = Keyfob.create_request(meta: %{browser: "X"})
      :ok = Keyfob.subscribe(token)
      :ok = Keyfob.approve(token, "u1")
      assert_receive {:keyfob, ^token, {:approved, lt}}
      {:ok, "u1"} = Keyfob.consume(lt)

      assert_receive {:tel, [:keyfob, :request, :created], %{meta: %{browser: "X"}}}
      assert_receive {:tel, [:keyfob, :request, :approved], %{user_ref: "u1"}}
      assert_receive {:tel, [:keyfob, :login, :consumed], %{user_ref: "u1"}}

      :telemetry.detach("kf-test-#{inspect(ref)}")
    end
  end

  describe "the store is not running" do
    # `Keyfob.Store` declares `get(key()) :: {:ok, value()} | :error`, and
    # `:ets.lookup/2` raises on a table that does not exist — so the built-in
    # store used to break its own contract whenever it wasn't running: before
    # the child starts, between a crash and the supervisor's restart, or in a
    # host that never added it to a supervision tree.
    #
    # Callers cannot be asked to rescue a documented lookup, and they have
    # nothing better to do with the distinction: "no live entry" and "cannot
    # reach the store" both mean the token is not actionable.
    setup do
      stop_supervised!(Keyfob.Store.ETS)
      :ok
    end

    test "get/1 answers :error rather than raising" do
      assert :error = Keyfob.Store.ETS.get("anything")
    end

    test "peek/2 reports the request as unavailable rather than raising" do
      assert {:error, :not_found} = Keyfob.peek("anything")
    end

    test "consume/2 fails closed" do
      # Whatever else happens, a store that cannot answer must not sign
      # anybody in — and it should say so rather than crashing the caller,
      # which on a web login is a 500 where "this link is invalid or has
      # expired" is both the honest answer and the same outcome.
      assert {:error, _} = Keyfob.consume("anything")
    end

    test "approve/3 reports the request as gone rather than crashing" do
      assert {:error, _} = Keyfob.approve("anything", "u1")
    end

    test "deny/2 does not crash" do
      # `deny/2` is `:ok` for an unknown token by design — the point is that
      # an unreachable store reaches that answer instead of exiting.
      assert :ok = Keyfob.deny("anything")
    end

    test "create_request/1 still fails loudly" do
      # Deliberately NOT survivable. There is no failure value in the
      # behaviour for a write, and inventing success would hand back a token
      # nothing has stored — a request that cannot be approved, failing later
      # and further from the cause.
      assert catch_exit(Keyfob.create_request(meta: %{}))
    end
  end
end
