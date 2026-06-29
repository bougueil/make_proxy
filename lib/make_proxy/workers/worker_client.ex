defmodule MakeProxy.Worker.Client do
  @moduledoc """
  Client-side worker for MakeProxy.
  Handles connections from browsers/clients, detects protocol (HTTP/SOCKS), 
  and establishes a tunnel to the server proxy.
  """
  use ThousandIsland.Handler

  alias MakeProxy.Crypto
  alias MakeProxy.HttpRequestHandler
  alias MakeProxy.SocksRequestHandler
  alias MakeProxy.WorkerState

  @telemetry_event [:make_proxy, :connection, :client]

  # --- Thousand Island Handler Callbacks ---

  @impl true
  def handle_connection(socket, state) do
    # Use raw packet mode to allow protocol detection
    :ok = ThousandIsland.Socket.setopts(socket, packet: :raw)
    {:continue, Map.merge(%WorkerState{}, state)}
  end

  @impl true
  def handle_data(data, socket, %{handler: nil} = state) do
    with {:ok, handler_fun} <- detect_handler(data),
         state_with_handler <- %{state | handler: handler_fun},
         {:ok, new_state} <- handler_fun.(data, socket, state_with_handler) do
      {:continue, new_state}
    else
      {:error, error} when error in [:econnrefused, :enetunreach, :ehostunreach] ->
        {:close, state}

      error ->
        log_error(socket, error, "detect_handler")
        {:error, inspect(error), state}
    end
  end

  @impl true
  def handle_data(data, socket, %{handler: handler} = state) do
    case handler.(data, socket, state) do
      {:ok, new_state} ->
        {:continue, new_state}

      error ->
        log_error(socket, error, "handle_data/3")
        {:error, inspect(error), state}
    end
  end

  # --- Async Message Handling (Note: Requires custom TI setup or wrapper) ---

  def handle_info({:tcp, remote, data}, {socket, %{key: key, remote: remote}} = so_st) do
    with {:ok, decrypted_data} <- Crypto.decrypt(key, data),
         :ok <- ThousandIsland.Socket.send(socket, decrypted_data),
         :ok <- :inet.setopts(remote, active: :once) do
      {:noreply, so_st}
    else
      {:error, error} when error in [:closed, :timeout, :einval] ->
        {:stop, {:shutdown, :peer_closed}, so_st}

      error ->
        log_error(socket, error, "decrypt")
        {:error, inspect(error), so_st}
    end
  end

  def handle_info({:tcp_closed, remote}, {_, %{remote: remote}} = so_st) do
    {:stop, {:shutdown, :peer_closed}, so_st}
  end

  def handle_info(msg, {socket, _state} = so_st) do
    log_error(socket, msg, "handle_info/2")
    {:stop, inspect(msg), so_st}
  end

  @impl true
  def handle_close(_socket, %{remote: remote}) when is_port(remote) do
    :gen_tcp.close(remote)
  end

  def handle_close(_socket, _state) do
    :ok
  end

  # --- Private Helpers ---
  @hdlr_candidates [HttpRequestHandler, SocksRequestHandler]
  defp detect_handler(<<head_byte, _::binary>>) do
    Enum.find_value(@hdlr_candidates, {:error, :no_protocol_handler}, fn hdlr ->
      if hdlr.detect_head(head_byte) do
        {:ok, &hdlr.request/3}
      else
        false
      end
    end)
  end

  defp detect_handler(_), do: {:error, :invalid_data}

  defp log_error(socket, error, context) do
    :telemetry.execute(@telemetry_event, %{}, %{
      error: error,
      remote_address: socket.span.start_metadata.remote_address,
      ctx: context
    })
  end
end
