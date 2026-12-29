defmodule CommandServer.Router do
  @moduledoc """
  Runs commands and transfers files inside a sandbox. Only the sandbox's own runner can reach it,
  so it has no authentication. The runner trusts nothing that it returns.
  """
  use Plug.Router

  @max_file 200_000_000

  plug(:match)
  plug(:dispatch)

  get("/health", do: send_resp(conn, 200, "ok"))

  post "/commands" do
    with {:ok, body, conn} <- read_body(conn, length: 1_000_000),
         {:ok, %{"command" => command, "seconds" => seconds}}
         when is_binary(command) and is_integer(seconds) and seconds in 1..1800 <-
           JSON.decode(body) do
      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, JSON.encode!(CommandServer.Command.run(command, seconds)))
    else
      _ -> send_resp(conn, 400, "")
    end
  end

  put "/files" do
    with {:ok, path} <- path(conn),
         :ok <- File.mkdir_p(Path.dirname(path)),
         {:ok, file} <- File.open(path, [:write, :binary]) do
      {status, conn} = receive_file(conn, file, 0)
      File.close(file)
      send_resp(conn, status, "")
    else
      _ -> send_resp(conn, 400, "")
    end
  end

  get "/files" do
    with {:ok, path} <- path(conn),
         {:ok, %File.Stat{type: :regular, size: size}} when size <= @max_file <- File.stat(path) do
      send_file(conn, 200, path)
    else
      _ -> send_resp(conn, 404, "")
    end
  end

  match(_, do: send_resp(conn, 404, ""))

  defp path(conn) do
    case fetch_query_params(conn).query_params do
      %{"path" => "/" <> _ = path} -> {:ok, path}
      _ -> :error
    end
  end

  defp receive_file(conn, file, size) do
    case read_body(conn, length: 8_000_000) do
      {_, part, conn} when size + byte_size(part) > @max_file ->
        {413, conn}

      {:more, part, conn} ->
        with :ok <- IO.binwrite(file, part), do: receive_file(conn, file, size + byte_size(part))

      {:ok, part, conn} ->
        with :ok <- IO.binwrite(file, part), do: {204, conn}

      {:error, _reason} ->
        {400, conn}
    end
  end
end
