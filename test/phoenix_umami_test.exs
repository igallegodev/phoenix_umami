defmodule PhoenixUmamiTest do
  # Changes the global :phoenix_umami config: not async.
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test
  import ExUnit.CaptureLog

  doctest PhoenixUmami

  @umami "https://umami.example.org"

  defmodule Router do
    use Plug.Router

    plug :match
    plug :dispatch

    forward "/insights", to: PhoenixUmami.Proxy
    match _, do: send_resp(conn, 200, "app")
  end

  # Like a default Phoenix endpoint: the body is parsed before the router.
  defmodule ParsedRouter do
    use Plug.Builder

    plug Plug.Parsers,
      parsers: [:urlencoded, :multipart, :json],
      pass: ["*/*"],
      json_decoder: Jason

    plug PhoenixUmamiTest.Router
  end

  setup do
    previous = Application.get_all_env(:phoenix_umami)
    clear_env()
    Application.put_env(:phoenix_umami, :req_options, plug: {Req.Test, PhoenixUmami})
    PhoenixUmami.clear_cache()

    on_exit(fn ->
      clear_env()
      Enum.each(previous, fn {key, value} -> Application.put_env(:phoenix_umami, key, value) end)
      PhoenixUmami.clear_cache()
    end)

    :ok
  end

  defp clear_env do
    for {key, _} <- Application.get_all_env(:phoenix_umami),
        do: Application.delete_env(:phoenix_umami, key)
  end

  defp enable(extra \\ []) do
    Enum.each([url: @umami, website_id: "web-123"] ++ extra, fn {key, value} ->
      Application.put_env(:phoenix_umami, key, value)
    end)
  end

  # Reports every request to the test process; answers like Umami.
  defp stub_umami do
    test = self()

    Req.Test.stub(PhoenixUmami, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:umami, conn.method, conn.request_path, conn.req_headers, body})

      case {conn.method, conn.request_path} do
        {"GET", "/script.js"} ->
          conn
          |> Plug.Conn.put_resp_content_type("application/javascript")
          |> Plug.Conn.send_resp(200, "/* umami tracker */")

        {"POST", "/api/send"} ->
          Req.Test.json(conn, %{"cache" => "token-1"})
      end
    end)
  end

  defp request(method, path, body \\ nil, router \\ Router) do
    method |> conn(path, body) |> router.call(router.init([]))
  end

  defp render(rendered), do: Phoenix.LiveViewTest.rendered_to_string(rendered)

  # Sends a page view from remote_ip 203.0.113.9 with `headers` and the
  # tracker's `payload`; returns the IP Umami received, after checking that
  # the payload's "ip" and x-forwarded-for agree.
  defp forwarded_ip(headers, payload \\ %{"website" => "web-123", "url" => "/"}) do
    body = Jason.encode!(%{"type" => "event", "payload" => payload})

    conn =
      Enum.reduce(headers, conn(:post, "/insights/api/send", body), fn {name, value}, conn ->
        put_req_header(conn, name, value)
      end)

    assert %{conn | remote_ip: {203, 0, 113, 9}}
           |> Router.call(Router.init([]))
           |> Map.get(:status) ==
             200

    assert_received {:umami, "POST", "/api/send", umami_headers, umami_body}
    {_, ip} = List.keyfind(umami_headers, "x-forwarded-for", 0)
    assert %{"payload" => %{"ip" => ^ip}} = Jason.decode!(umami_body)
    ip
  end

  describe "configuration" do
    test "off unless both url and website_id are set and not empty" do
      refute PhoenixUmami.enabled?()

      enable(website_id: "")
      refute PhoenixUmami.enabled?()

      enable()
      assert PhoenixUmami.enabled?()
    end

    test "defaults, also for nil values" do
      enable(path: nil, script_name: nil, collect_path: nil)

      assert PhoenixUmami.path() == "/insights"
      assert PhoenixUmami.script_name() == "script.js"
      assert PhoenixUmami.collect_path() == "api/send"

      enable(path: "/stats/", script_name: "s.js", collect_path: "api/collect")
      assert PhoenixUmami.path() == "/stats"
      assert PhoenixUmami.script_name() == "s.js"
      assert PhoenixUmami.collect_path() == "api/collect"
    end
  end

  describe "proxy" do
    test "off by default: the paths do not exist and Umami is never called" do
      stub_umami()

      assert request(:get, "/insights/script.js").status == 404
      assert request(:post, "/insights/api/send", "{}").status == 404
      refute_received {:umami, _, _, _, _}
    end

    test "the tracker script is fetched from Umami and kept in memory" do
      enable()
      stub_umami()

      conn = request(:get, "/insights/script.js")
      assert conn.status == 200
      assert conn.resp_body == "/* umami tracker */"
      assert [content_type] = get_resp_header(conn, "content-type")
      assert content_type =~ "application/javascript"
      assert get_resp_header(conn, "cache-control") == ["public, max-age=3600"]
      assert_received {:umami, "GET", "/script.js", _, _}

      assert request(:get, "/insights/script.js").status == 200
      refute_received {:umami, "GET", "/script.js", _, _}
    end

    test "a cached script still serves when Umami goes down" do
      enable()
      stub_umami()
      assert request(:get, "/insights/script.js").status == 200

      # Make the copy stale, then take Umami down.
      {_, body} = :persistent_term.get({PhoenixUmami, :script})

      :persistent_term.put(
        {PhoenixUmami, :script},
        {System.monotonic_time(:millisecond) - :timer.hours(2), body}
      )

      Req.Test.stub(PhoenixUmami, &Req.Test.transport_error(&1, :econnrefused))

      conn = request(:get, "/insights/script.js")
      assert conn.status == 200
      assert conn.resp_body == "/* umami tracker */"
    end

    for {label, router} <- [{"raw body", Router}, {"body parsed by Plug.Parsers", ParsedRouter}] do
      test "page views are forwarded with the visitor's browser and address (#{label})" do
        enable()
        stub_umami()

        payload = %{
          "type" => "event",
          "payload" => %{"website" => "web-123", "url" => "/jobs", "language" => "en-GB"}
        }

        conn =
          conn(:post, "/insights/api/send", Jason.encode!(payload))
          |> Map.put(:remote_ip, {203, 0, 113, 9})
          |> put_req_header("user-agent", "Mozilla/5.0 Test")
          |> put_req_header("x-umami-cache", "token-0")
          |> put_req_header("content-type", "application/json")
          |> unquote(router).call(unquote(router).init([]))

        assert conn.status == 200
        assert [content_type] = get_resp_header(conn, "content-type")
        assert content_type =~ "application/json"
        assert Jason.decode!(conn.resp_body) == %{"cache" => "token-1"}

        assert_received {:umami, "POST", "/api/send", headers, body}
        assert Jason.decode!(body) == put_in(payload, ["payload", "ip"], "203.0.113.9")
        assert {"user-agent", "Mozilla/5.0 Test"} in headers
        assert {"x-forwarded-for", "203.0.113.9"} in headers
        assert {"x-umami-cache", "token-0"} in headers
      end
    end

    test "without a cache token, no x-umami-cache header is sent" do
      enable()
      stub_umami()

      conn =
        conn(:post, "/insights/api/send", ~s({"type":"event"}))
        |> put_req_header("content-type", "application/json")
        |> Router.call(Router.init([]))

      assert conn.status == 200
      assert_received {:umami, "POST", "/api/send", headers, _}
      refute List.keymember?(headers, "x-umami-cache", 0)
      assert {"x-forwarded-for", "127.0.0.1"} in headers
    end

    test "client_ip_header: the visitor's IP comes from the configured header" do
      enable(client_ip_header: "CF-Connecting-IP")
      stub_umami()

      assert forwarded_ip([{"cf-connecting-ip", "198.51.100.7"}]) == "198.51.100.7"
      assert forwarded_ip([{"cf-connecting-ip", " 2001:db8::1 , 10.0.0.1"}]) == "2001:db8::1"
    end

    test "client_ip_header: falls back to remote_ip if the header is missing or invalid" do
      enable(client_ip_header: "x-real-ip")
      stub_umami()

      assert forwarded_ip([]) == "203.0.113.9"
      assert forwarded_ip([{"x-real-ip", "not-an-ip"}]) == "203.0.113.9"
      assert forwarded_ip([{"x-real-ip", "1.2.3"}]) == "203.0.113.9"
    end

    test "an ip sent by the browser is overwritten with the visitor's IP" do
      enable()
      stub_umami()

      assert forwarded_ip([], %{"website" => "web-123", "ip" => "192.0.2.66"}) == "203.0.113.9"
    end

    test "a body without the tracker's payload map is forwarded untouched" do
      enable()
      stub_umami()

      assert request(:post, "/insights/api/send", ~s({"type":"event"})).status == 200
      assert_received {:umami, "POST", "/api/send", _, body}
      assert Jason.decode!(body) == %{"type" => "event"}
    end

    test "without client_ip_header, proxy headers are ignored" do
      enable(client_ip_header: "")
      stub_umami()

      assert forwarded_ip([{"cf-connecting-ip", "198.51.100.7"}, {"x-real-ip", "198.51.100.8"}]) ==
               "203.0.113.9"
    end

    test "a body that is not JSON is a 400 and never reaches Umami" do
      enable()
      stub_umami()

      assert request(:post, "/insights/api/send", "not json").status == 400
      refute_received {:umami, _, _, _, _}
    end

    test "only the two Umami paths are forwarded: not an open proxy" do
      enable()
      stub_umami()

      assert request(:get, "/insights/other.js").status == 404
      assert request(:get, "/insights/api/send").status == 404
      assert request(:post, "/insights/script.js", "{}").status == 404
      assert request(:post, "/insights/api/websites", "{}").status == 404
      assert request(:get, "/insights").status == 404
      refute_received {:umami, _, _, _, _}
    end

    test "custom script name and collect path" do
      enable(script_name: "s.js", collect_path: "api/collect")
      test = self()

      Req.Test.stub(PhoenixUmami, fn conn ->
        send(test, {:umami, conn.method, conn.request_path})
        Plug.Conn.send_resp(conn, 200, "ok")
      end)

      assert request(:get, "/insights/s.js").status == 200
      assert_received {:umami, "GET", "/s.js"}
      assert request(:get, "/insights/script.js").status == 404

      conn = request(:post, "/insights/api/collect", "{}")
      assert conn.status == 200
      assert conn.resp_body == "ok"
      assert_received {:umami, "POST", "/api/collect"}
    end

    test "if Umami cannot be reached, the proxy answers 502" do
      enable()
      Req.Test.stub(PhoenixUmami, &Req.Test.transport_error(&1, :econnrefused))

      log =
        capture_log(fn ->
          assert request(:get, "/insights/script.js").status == 502
          assert request(:post, "/insights/api/send", "{}").status == 502
        end)

      assert log =~ "could not get the tracker script"
      assert log =~ "could not forward a page view"
    end
  end

  describe "script component" do
    import Phoenix.Component, only: [sigil_H: 2]

    test "renders nothing when tracking is off" do
      assigns = %{}
      assert render(~H"<PhoenixUmami.Components.script />") |> String.trim() == ""
    end

    test "loads the tracker from this site, never from Umami's address" do
      enable()
      assigns = %{}
      html = render(~H"<PhoenixUmami.Components.script />")

      assert html =~ ~s(<script defer)
      assert html =~ ~s(src="/insights/script.js")
      assert html =~ ~s(data-website-id="web-123")
      assert html =~ ~s(data-host-url="/insights")
      refute html =~ "umami.example.org"
    end

    test "follows the configured path and passes other attributes through" do
      enable(path: "/stats", script_name: "s.js")

      assigns = %{}

      html =
        render(~H"""
        <PhoenixUmami.Components.script
          host_url="https://www.example.com/stats"
          data-domains="example.com"
          data-auto-track="false"
        />
        """)

      assert html =~ ~s(src="/stats/s.js")
      assert html =~ ~s(data-host-url="https://www.example.com/stats")
      assert html =~ ~s(data-domains="example.com")
      assert html =~ ~s(data-auto-track="false")
      refute html =~ "umami.example.org"
    end
  end

  describe "event_attrs/2" do
    test "accepts maps and keeps values as strings" do
      assert PhoenixUmami.event_attrs("open", %{"category" => :jobs}) == [
               {"data-umami-event", "open"},
               {"data-umami-event-category", "jobs"}
             ]
    end
  end
end
