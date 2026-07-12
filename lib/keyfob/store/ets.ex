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

  @impl Keyfob.Store
  def get(key) do
    case :ets.lookup(@table, key) do
      [{^key, value, expires_at}] ->
        if now_ms() <= expires_at, do: {:ok, value}, else: :error

      [] ->
        :error
    end
  end

  @impl Keyfob.Store
  def update(key, fun) when is_function(fun, 1) do
    GenServer.call(__MODULE__, {:update, key, fun})
  end

  @impl Keyfob.Store
  def take(key) do
    GenServer.call(__MODULE__, {:take, key})
  end

  @impl Keyfob.Store
  def delete(key) do
    GenServer.call(__MODULE__, {:delete, key})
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
