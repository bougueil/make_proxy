defmodule MakeProxy.Worker.Server do
  @moduledoc """
      server worker
  """
  use ThousandIsland.Handler

  alias MakeProxy.Crypto
  @timeout :timer.minutes(10)
  @telemetry_event [:make_proxy, :connection, :server]

  # --- Thousand Island Handler Callbacks ---

  @impl true
  def handle_connection(socket, state) do
    # Set packet mode to read exactly 4 bytes (length-prefixed or header)
    :ok = ThousandIsland.Socket.setopts(socket, packet: 4)
    {:continue, state, socket.read_timeout}
  end

  @impl true
  # first message from client
  def handle_data(request, socket, %{key: key, remote: nil} = state) do
    case connect_to_remote(request, key) do
      {:ok, remote} ->
        {:continue, %{state | remote: remote}, @timeout}

      {:error, {:connect_failure, _ip, _port}} ->
        # Silent failure for connection issues to avoid noise in telemetry
        {:close, state}

      {:error, reason} ->
        log_error(socket, reason, "invalid conn params")
        {:close, state}
    end
  end

  # recv from client, then send to server
  @impl true
  def handle_data(request, socket, %{key: key, remote: remote} = state) do
    with {:ok, decrypted_request} <- Crypto.decrypt(key, request),
         :ok <- :gen_tcp.send(remote, decrypted_request) do
      {:continue, state, @timeout}
    else
      {:error, :closed} ->
        {:close, state}

      error ->
        log_error(socket, error, "unable to serve request")
        {:error, inspect(error), state}
    end
  end

  @impl true
  def handle_error(reason, socket, _state) do
    log_error(socket, reason, "handle_error/3")
  end

  # recv from server, and send back to client
  def handle_info({:tcp, remote, resp}, {socket, %{key: key, remote: remote} = _state} = so_st) do
    with :ok <- ThousandIsland.Socket.send(socket, Crypto.encrypt(key, resp)),
         :ok <- :inet.setopts(remote, active: :once) do
      {:noreply, so_st, @timeout}
    else
      _ ->
        {:stop, {:shutdown, :peer_closed}, so_st}
    end
  end

  def handle_info({:tcp_closed, remote}, {_, %{remote: remote}} = so_st) do
    {:stop, {:shutdown, :peer_closed}, so_st}
  end

  def handle_info(msg, {socket, _state} = so_st) do
    log_error(socket, msg, "handle_info/2 unknown msg")
    {:stop, {:shutdown, :peer_closed}, so_st}
  end

  @impl true
  def handle_close(_socket, %{remote: remote}) when is_port(remote) do
    :gen_tcp.close(remote)
  end

  def handle_close(_socket, _state) do
    :ok
  end

  # --- Private Helpers ---

  defp connect_to_remote(data, key) do
    with {:ok, decrypted_data} <- Crypto.decrypt(key, data),
         {addr, port} <- binary_to_addr_port(decrypted_data) do
      connect_target(addr, port)
    else
      :error -> {:error, :invalid_payload}
      err -> {:error, err}
    end
  end

  defp binary_to_addr_port(binary) do
    :erlang.binary_to_term(binary)
  catch
    _ -> :error
  end

  defp connect_target(addr, port) do
    opts = build_connect_opts(addr)
    connect_with_retry(addr, port, opts, 2)
  end

  defp build_connect_opts(addr) do
    base_opts = [:binary, active: :once]

    case :inet.gethostbyname(addr, :inet6) do
      {:ok, _} -> [:inet6 | base_opts]
      {:error, _} -> base_opts
    end
  end

  defp connect_with_retry(_addr, _port, _opts, 0),
    do: {:error, :connect_failure}

  defp connect_with_retry(addr, port, opts, retries) do
    timeout = retry_timeout(retries)

    case :gen_tcp.connect(addr, port, opts, timeout) do
      {:ok, socket} -> {:ok, socket}
      {:error, _reason} -> connect_with_retry(addr, port, opts, retries - 1)
    end
  end

  defp retry_timeout(2), do: 500
  defp retry_timeout(1), do: 5_000

  defp log_error(socket, error, context) do
    :telemetry.execute(@telemetry_event, %{}, %{
      error: error,
      remote_address: socket.span.start_metadata.remote_address,
      ctx: context
    })
  end
end
