defmodule MakeProxy.Worker.Server do
  @moduledoc """
      server worker
  """
  use ThousandIsland.Handler

  alias MakeProxy.Crypto
  @timeout :timer.minutes(10)
  @telemetry_event [:make_proxy, :connection, :server]

  @impl ThousandIsland.Handler
  def handle_connection(socket, state) do
    :ok = ThousandIsland.Socket.setopts(socket, packet: 4)
    {:continue, state, socket.read_timeout}
  end

  # first message from client
  @impl ThousandIsland.Handler
  def handle_data(request, socket, %{key: key, remote: nil} = state) do
    case connect_to_remote(request, key) do
      {:ok, remote} ->
        {:continue, %{state | remote: remote}, @timeout}

      {:error, {:connect_failure, _ip, _}} ->
        # do not trigger telemetry events for connect_failure
        {:close, state}

      error ->
        :telemetry.execute(@telemetry_event, %{}, %{
          error: error,
          remote_address: socket.span.start_metadata.remote_address,
          ctx: "invalid conn params"
        })

        {:close, state}
    end
  end

  # recv from client, then send to server
  def handle_data(request, socket, %{key: key, remote: remote} = state) do
    with {:ok, request} <- Crypto.decrypt(key, request),
         :ok <- :gen_tcp.send(remote, request) do
      {:continue, state, @timeout}
    else
      {:error, error} when error in [:closed] ->
        {:close, state}

      error ->
        error = "#{inspect(error)}"

        :telemetry.execute(@telemetry_event, %{}, %{
          error: error,
          remote_address: socket.span.start_metadata.remote_address,
          ctx: "unable to serve request"
        })

        {:error, error, state}
    end
  end

  @impl ThousandIsland.Handler
  def handle_error(reason, socket, _state) do
    :telemetry.execute(@telemetry_event, %{}, %{
      error: reason,
      remote_address: socket.span.start_metadata.remote_address,
      ctx: "handle_error/3"
    })
  end

  # recv from server, and send back to client
  @impl GenServer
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

  def handle_info(msg, {socket, _} = so_st) do
    :telemetry.execute(@telemetry_event, %{}, %{
      error: msg,
      remote_address: socket.span.start_metadata.remote_address,
      ctx: "handle_info/2 unknown msg "
    })

    {:stop, {:shutdown, :peer_closed}, so_st}
  end

  @impl ThousandIsland.Handler
  def handle_close(_socket, %{remote: remote}) do
    _ = is_port(remote) && :gen_tcp.close(remote)
  end

  defp connect_to_remote(data, key) do
    with(
      {:ok, data} <- Crypto.decrypt(key, data),
      {addr, port} <- :erlang.binary_to_term(data)
    ) do
      connect_target(addr, port)
    end
  end

  defp connect_target(addr, port) do
    connect_opts =
      case :inet.gethostbyname(addr, :inet6) do
        {:error, _} -> [:binary, active: :once]
        _ -> [:binary, :inet6, active: :once]
      end

    connect_target(addr, port, connect_opts, 2)
  end

  defp connect_target(addr, port, _, 0), do: {:error, {:connect_failure, addr, port}}

  @timeouts %{2 => 500, 1 => 5000}
  defp connect_target(addr, port, connect_opts, retry_times) do
    case :gen_tcp.connect(addr, port, connect_opts, @timeouts[retry_times]) do
      {:ok, _target_socket} = res ->
        res

      {:error, _error} ->
        connect_target(addr, port, connect_opts, retry_times - 1)
    end
  end
end
