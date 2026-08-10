defmodule Keyfob.Store.ETS do
  @moduledoc """
  The built-in single-node store: one ETS table owned by a GenServer.

  Reads (`get/1`) hit ETS directly; writes and the atomicity-sensitive
  operations (`update/2`, `take/1`) serialize through the GenServer —
  login traffic is low-volume, so a single serialization point is the
  simplest correct design. Expired entries are treated as missing on
  read and swept every `:sweep_interval_ms` (default 30s).

  Add it to your supervision tree:

      children = [
        Keyfob.Store.ETS,
        ...
      ]

  Single-node only: requests created on one node are invisible to
  another. For clusters, implement `Keyfob.Store` over shared storage.
  """

  @behaviour Keyfob.Store

  use GenServer

  @table __MODULE__
  @default_sweep_ms 30_000

  ## ── Client / behaviour ───────────────────────────────────────────────

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @impl Keyfob.Store
  def put(key, value, ttl_ms) do
    GenServer.call(__MODULE__, {:put, key, value, ttl_ms})
  end

  # `:error` when there is no table, not a raise.
  #
  # The behaviour declares `get(key()) :: {:ok, value()} | :error`, and
  # `:ets.lookup/2` raises ArgumentError on a table that doesn't exist — so
  # this broke its own contract whenever the store wasn't running: during
  # startup before this child begins, after it crashes and before the
  # supervisor restarts it, or in a host that never added it to a supervision
  # tree at all.
  #
  # Callers cannot reasonably be asked to rescue a documented lookup, and they
  # have nothing better to do with the distinction anyway: "no live entry" and
  # "cannot reach the store" both mean the token is not actionable, which is
  # what `:error` already says. Reads are total; writes below still fail
  # loudly, deliberately — a write that did not happen must never report
  # success, since that hands out a token nothing has stored.
  @impl Keyfob.Store
  def get(key) do
    case :ets.lookup(@table, key) do
      [{^key, value, expires_at}] ->
        if now_ms() <= expires_at, do: {:ok, value}, else: :error

      [] ->
        :error
    end
  rescue
    ArgumentError -> :error
  end

  @impl Keyfob.Store
  def update(key, fun) when is_function(fun, 1) do
    call({:update, key, fun}, :error)
  end

  @impl Keyfob.Store
  def take(key) do
    call({:take, key}, :error)
  end

  @impl Keyfob.Store
  def delete(key) do
    # An entry in a store that is gone is gone, so `:ok` is the truth here —
    # and this runs as cleanup after a successful `take`, where exiting would
    # fail a flow that had already succeeded.
    call({:delete, key}, :ok)
  end

  # A call to a store that isn't running exits. For the operations that can
  # already report failure, that exit is worse than the failure they declare:
  # `take/1` backs `consume/2`, so an unreachable store crashed the caller
  # instead of simply not signing anyone in — a 500 where "this link is
  # invalid or has expired" was the honest answer, and the same outcome.
  #
  # `put/3` is deliberately NOT routed through here. It has no failure value
  # in the behaviour, and inventing `:ok` for a write that did not happen
  # would hand out a token nothing has stored — a request that cannot be
  # approved, failing later and further away. Losing the store on a write
  # should be loud.
  defp call(message, unreachable) do
    GenServer.call(__MODULE__, message)
  catch
    :exit, _ -> unreachable
  end

  ## ── Server ───────────────────────────────────────────────────────────

  @impl GenServer
  def init(opts) do
    :ets.new(@table, [:named_table, :set, :protected, read_concurrency: true])
    sweep_ms = Keyword.get(opts, :sweep_interval_ms, @default_sweep_ms)
    schedule_sweep(sweep_ms)
    {:ok, %{sweep_ms: sweep_ms}}
  end

  @impl GenServer
  def handle_call({:put, key, value, ttl_ms}, _from, state) do
    :ets.insert(@table, {key, value, now_ms() + ttl_ms})
    {:reply, :ok, state}
  end

  def handle_call({:update, key, fun}, _from, state) do
    reply =
      case live_lookup(key) do
        {:ok, value, expires_at} ->
          case fun.(value) do
            {:ok, new_value} ->
              :ets.insert(@table, {key, new_value, expires_at})
              {:ok, new_value}

            {:error, reason} ->
              {:error, reason}
          end

        :error ->
          :error
      end

    {:reply, reply, state}
  end

  def handle_call({:take, key}, _from, state) do
    reply =
      case live_lookup(key) do
        {:ok, value, _expires_at} ->
          :ets.delete(@table, key)
          {:ok, value}

        :error ->
          :error
      end

    {:reply, reply, state}
  end

  def handle_call({:delete, key}, _from, state) do
    :ets.delete(@table, key)
    {:reply, :ok, state}
  end

  @impl GenServer
  def handle_info(:sweep, state) do
    now = now_ms()
    :ets.select_delete(@table, [{{:_, :_, :"$1"}, [{:<, :"$1", now}], [true]}])
    schedule_sweep(state.sweep_ms)
    {:noreply, state}
  end

  ## ── Internals ────────────────────────────────────────────────────────

  defp live_lookup(key) do
    case :ets.lookup(@table, key) do
      [{^key, value, expires_at}] ->
        if now_ms() <= expires_at, do: {:ok, value, expires_at}, else: :error

      [] ->
        :error
    end
  end

  defp schedule_sweep(ms), do: Process.send_after(self(), :sweep, ms)

  defp now_ms, do: System.system_time(:millisecond)
end
