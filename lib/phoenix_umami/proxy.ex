defmodule PhoenixUmami.Proxy do
  @moduledoc """
  A Plug that serves Umami's two paths from your site: the tracker script
  and the page-view endpoint. Mount it in your router:

      forward "/insights", PhoenixUmami.Proxy

  The mount point must match the `:path` setting (default `"/insights"`).
  Mount it outside pipelines that only accept HTML, and before any
  catch-all routes that would match `/insights/...`.

  It answers:

    * `GET /<script_name>`: the tracker script (see `PhoenixUmami.script/0`),
      as `application/javascript` with `cache-control: public, max-age=3600`;
    * `POST /<collect_path>`: forwards the page view to Umami and answers
      with Umami's status and body.

  Anything else is a 404 and never reaches Umami: this is not an open
  proxy. Everything is a 404 when tracking is not configured. If Umami
  cannot be reached, it answers 502 and logs a warning.

  ## Request body

  If `Plug.Parsers` already ran (as in a default Phoenix endpoint), the
  parsed `conn.body_params` are forwarded. Otherwise the proxy reads the
  body and decodes it as JSON itself.

  ## Client IP

  Umami uses the visitor's IP to tell visitors apart and find their
  country. By default the proxy sends `conn.remote_ip`. It never reads
  `X-Forwarded-For` from the request by itself, because anyone can forge
  that header. Behind a load balancer or reverse proxy, `conn.remote_ip` is
  the proxy's address, so every visitor would appear to come from it. There
  are two ways to fix that:

    * Set `:client_ip_header` to the header your proxy puts the visitor's
      IP in, e.g. `"cf-connecting-ip"` for Cloudflare, `"x-real-ip"` for
      Railway or nginx, `"fly-client-ip"` for Fly.io. The proxy takes the
      first address in that header; if the header is missing or not a
      valid IP, it falls back to `conn.remote_ip`. This only changes the IP
      sent to Umami.
    * Fix `conn.remote_ip` in your endpoint, before the router, for
      example with the [`remote_ip`](https://hex.pm/packages/remote_ip)
      plug. Choose this if the rest of your app (rate limits, logs) also
      needs the real IP.

  Set `:client_ip_header` only if every request reaches your app through
  that proxy. If the app can also be reached directly (for example at your
  hosting platform's own domain, bypassing a CDN), anyone can send the
  header with any address and skew your statistics.
  """

  @behaviour Plug

  import Plug.Conn

  require Logger

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    cond do
      not PhoenixUmami.enabled?() -> not_found(conn)
      script?(conn) -> serve_script(conn)
      collect?(conn) -> forward(conn)
      true -> not_found(conn)
    end
  end

  defp script?(%{method: "GET", path_info: [file]}), do: file == PhoenixUmami.script_name()
  defp script?(_conn), do: false

  defp collect?(%{method: "POST", path_info: path}),
    do: Enum.join(path, "/") == PhoenixUmami.collect_path()

  defp collect?(_conn), do: false

  defp serve_script(conn) do
    case PhoenixUmami.script() do
      {:ok, body} ->
        conn
        |> put_resp_content_type("application/javascript")
        |> put_resp_header("cache-control", "public, max-age=3600")
        |> send_resp(200, body)
        |> halt()

      {:error, reason} ->
        Logger.warning("PhoenixUmami: could not get the tracker script: #{inspect(reason)}")
        conn |> send_resp(502, "") |> halt()
    end
  end

  defp forward(conn) do
    case payload(conn) do
      {:ok, payload, conn} -> forward(conn, payload)
      :error -> conn |> send_resp(400, "") |> halt()
    end
  end

  defp forward(conn, payload) do
    user_agent = conn |> get_req_header("user-agent") |> List.first()
    cache_token = conn |> get_req_header("x-umami-cache") |> List.first()
    client_ip = conn |> client_ip() |> :inet.ntoa() |> to_string()

    case PhoenixUmami.collect(payload, user_agent, client_ip, cache_token) do
      {:ok, status, body} when is_map(body) or is_list(body) ->
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(status, Jason.encode_to_iodata!(body))
        |> halt()

      {:ok, status, body} ->
        conn |> send_resp(status, to_string(body)) |> halt()

      {:error, reason} ->
        Logger.warning("PhoenixUmami: could not forward a page view: #{inspect(reason)}")
        conn |> send_resp(502, "") |> halt()
    end
  end

  # The configured header's first address, if valid; otherwise remote_ip.
  defp client_ip(conn) do
    with header when is_binary(header) <- PhoenixUmami.client_ip_header(),
         [value | _] <- get_req_header(conn, header),
         [first | _] <- String.split(value, ","),
         {:ok, ip} <-
           first |> String.trim() |> String.to_charlist() |> :inet.parse_strict_address() do
      ip
    else
      _ -> conn.remote_ip
    end
  end

  # Already parsed by Plug.Parsers: a JSON array or scalar comes as "_json".
  defp payload(%{body_params: %Plug.Conn.Unfetched{}} = conn) do
    with {:ok, body, conn} <- read_full_body(conn, []),
         {:ok, payload} <- Jason.decode(body) do
      {:ok, payload, conn}
    else
      _ -> :error
    end
  end

  defp payload(%{body_params: %{"_json" => payload} = params} = conn)
       when map_size(params) == 1,
       do: {:ok, payload, conn}

  defp payload(%{body_params: params} = conn), do: {:ok, params, conn}

  defp read_full_body(conn, acc) do
    case read_body(conn) do
      {:ok, body, conn} -> {:ok, IO.iodata_to_binary([acc, body]), conn}
      {:more, body, conn} -> read_full_body(conn, [acc, body])
      {:error, reason} -> {:error, reason}
    end
  end

  defp not_found(conn), do: conn |> send_resp(404, "") |> halt()
end
