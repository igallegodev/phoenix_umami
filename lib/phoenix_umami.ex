defmodule PhoenixUmami do
  @moduledoc """
  [Umami](https://umami.is) analytics for Phoenix, served through your own site.

  The page loads Umami's tracker from your site (`/insights/script.js` by
  default) and the tracker sends page views back to your site
  (`/insights/api/send`). `PhoenixUmami.Proxy` forwards both requests to
  the real Umami server, so its address never appears in your pages. That
  keeps the tracker from being caught by ad blockers, and the address
  cannot be used to link your site to other sites measured by the same
  Umami.

  ## Configuration

  Set this at runtime, for example in `config/runtime.exs`. The package
  never reads environment variables itself: your app decides where the
  values come from.

      config :phoenix_umami,
        url: System.get_env("UMAMI_URL"),
        website_id: System.get_env("UMAMI_WEBSITE_ID")

  Keys:

    * `:url`: the Umami server, e.g. `"https://stats.example.com"`.
    * `:website_id`: your site's id in Umami.
    * `:path`: where `PhoenixUmami.Proxy` is mounted in your router.
      Defaults to `"/insights"`.
    * `:script_name`: the tracker's file name on the Umami server.
      Defaults to `"script.js"`. Change it if Umami sets `TRACKER_SCRIPT_NAME`.
    * `:collect_path`: the page-view endpoint on the Umami server, without
      a leading slash. Defaults to `"api/send"`. Change it if Umami sets
      `COLLECT_API_ENDPOINT`.
    * `:client_ip_header`: a request header that holds the visitor's real
      IP, set by the proxy in front of your app, e.g. `"cf-connecting-ip"`
      (Cloudflare) or `"x-real-ip"`. Defaults to `nil`: use
      `conn.remote_ip`. See "Client IP" in `PhoenixUmami.Proxy`.
    * `:req_options`: extra options for `Req.new/1`, merged over the
      defaults (`receive_timeout: 5_000, retry: false`). In tests, use
      `[plug: {Req.Test, PhoenixUmami}]`.

  Tracking is off, and every proxy path answers 404, unless both `:url`
  and `:website_id` are set and not empty. A `nil` value for any other key
  means its default.
  """

  @script_ttl_ms :timer.hours(1)
  @cache_key {__MODULE__, :script}

  @doc "Whether tracking is configured: `:url` and `:website_id` are both set."
  @spec enabled?() :: boolean()
  def enabled?, do: present?(config(:url)) and present?(config(:website_id))

  @doc "Your site's id in Umami."
  @spec website_id() :: String.t() | nil
  def website_id, do: config(:website_id)

  @doc ~S(Where the proxy is mounted, without a trailing slash. Defaults to `"/insights"`.)
  @spec path() :: String.t()
  def path do
    case config(:path) do
      blank when blank in [nil, ""] -> "/insights"
      path -> String.trim_trailing(path, "/")
    end
  end

  @doc ~S(The tracker script's file name. Defaults to `"script.js"`.)
  @spec script_name() :: String.t()
  def script_name, do: config(:script_name) || "script.js"

  @doc ~S(Umami's page-view endpoint, without a leading slash. Defaults to `"api/send"`.)
  @spec collect_path() :: String.t()
  def collect_path, do: config(:collect_path) || "api/send"

  @doc """
  The request header that holds the visitor's real IP, lowercased, or `nil`
  to use `conn.remote_ip`.
  """
  @spec client_ip_header() :: String.t() | nil
  def client_ip_header do
    case config(:client_ip_header) do
      header when is_binary(header) ->
        if present?(header), do: header |> String.trim() |> String.downcase()

      _ ->
        nil
    end
  end

  @doc """
  The tracker script, fetched from Umami and kept in memory for an hour.

  If Umami cannot be reached, the last copy is served while there is one.
  `{:error, reason}` is returned only when there is no copy at all.
  """
  @spec script() :: {:ok, binary()} | {:error, term()}
  def script do
    now = System.monotonic_time(:millisecond)

    case :persistent_term.get(@cache_key, nil) do
      {fetched_at, body} when now - fetched_at < @script_ttl_ms -> {:ok, body}
      stale -> refresh_script(now, stale)
    end
  end

  # Fetches a fresh copy; on failure, the previous one (if any) still serves.
  defp refresh_script(now, stale) do
    case fetch_script() do
      {:ok, body} ->
        :persistent_term.put(@cache_key, {now, body})
        {:ok, body}

      error ->
        if stale, do: {:ok, elem(stale, 1)}, else: error
    end
  end

  @doc "Drops the cached tracker script, so the next request fetches it again."
  @spec clear_cache() :: :ok
  def clear_cache do
    :persistent_term.erase(@cache_key)
    :ok
  end

  @doc """
  Forwards a page view to Umami and returns Umami's answer.

  It sends the visitor's `user_agent`, `client_ip` and `cache_token` (the
  `x-umami-cache` header sent by the tracker, when there is one).

  The visitor's IP goes in the payload's `ip` field, which Umami (2.11 and
  later) uses before any header. That keeps it right even when a reverse
  proxy in front of Umami sets `X-Real-IP` to your server's address. Any
  `ip` sent by the browser is overwritten. It is also sent as
  `x-forwarded-for`, for older Umami versions.

  Requests are not retried: a repeated POST would count the page view twice.
  """
  @spec collect(term(), String.t() | nil, String.t(), String.t() | nil) ::
          {:ok, non_neg_integer(), term()} | {:error, Exception.t()}
  def collect(payload, user_agent, client_ip, cache_token) do
    headers =
      [
        {"content-type", "application/json"},
        {"user-agent", user_agent || ""},
        {"x-forwarded-for", client_ip}
      ] ++ if(cache_token, do: [{"x-umami-cache", cache_token}], else: [])

    payload = put_client_ip(payload, client_ip)

    case Req.post(client(), url: upstream(collect_path()), json: payload, headers: headers) do
      {:ok, %{status: status, body: body}} -> {:ok, status, body}
      {:error, exception} -> {:error, exception}
    end
  end

  # The tracker sends %{"type" => ..., "payload" => %{...}}; anything else
  # goes through untouched.
  defp put_client_ip(%{"payload" => %{} = inner} = payload, client_ip),
    do: %{payload | "payload" => Map.put(inner, "ip", client_ip)}

  defp put_client_ip(payload, _client_ip), do: payload

  @doc """
  The attributes that make Umami's tracker record an event when the
  element is clicked.

  Returns a list of `{attribute, value}` pairs for HEEx. `props` (a keyword
  list or a map) become `data-umami-event-<key>` attributes; `nil` values
  are left out.

      <a href={@url} {PhoenixUmami.event_attrs("open-original", category: @category)}>

  The values are sent to Umami as they are: never put personal data in them.

  ## Examples

      iex> PhoenixUmami.event_attrs("signup")
      [{"data-umami-event", "signup"}]

      iex> PhoenixUmami.event_attrs("download", file: "report.pdf", size: 3, lang: nil)
      [
        {"data-umami-event", "download"},
        {"data-umami-event-file", "report.pdf"},
        {"data-umami-event-size", "3"}
      ]
  """
  @spec event_attrs(String.t(), Enumerable.t()) :: [{String.t(), String.t()}]
  def event_attrs(name, props \\ []) do
    props =
      for {key, value} <- props, value != nil do
        {"data-umami-event-#{key}", to_string(value)}
      end

    [{"data-umami-event", to_string(name)} | props]
  end

  defp fetch_script do
    case Req.get(client(), url: upstream(script_name()), decode_body: false) do
      {:ok, %{status: 200, body: body}} when is_binary(body) -> {:ok, body}
      {:ok, %{status: status}} -> {:error, {:http_status, status}}
      {:error, exception} -> {:error, exception}
    end
  end

  defp upstream(path), do: String.trim_trailing(config(:url), "/") <> "/" <> path

  defp client do
    [receive_timeout: 5_000, retry: false]
    |> Keyword.merge(config(:req_options) || [])
    |> Req.new()
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  defp config(key), do: Application.get_env(:phoenix_umami, key)
end
