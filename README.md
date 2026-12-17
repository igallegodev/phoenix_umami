# PhoenixUmami

[Umami](https://umami.is) analytics for Phoenix, served through your own site.

Your pages load Umami's tracker from your own domain (`/insights/script.js`),
and the tracker sends page views back to your domain (`/insights/api/send`).
Your app forwards both requests to your Umami server.

## Why

- **Ad blockers.** Blockers recognise Umami's script and endpoint on a
  third-party host. On your own domain they are just more of your site's
  requests. This is the setup Umami itself recommends.
- **No exposed Umami address.** The Umami server's URL never appears in your
  HTML, so it cannot be used to link your site to other sites measured by the
  same Umami.
- **Privacy.** Umami uses no cookies and does not store IP addresses. It uses
  the visitor's IP only to work out the country and to tell visitors apart.

The proxy forwards only the tracker script and the page-view endpoint.
Every other path is a 404 and never reaches Umami, so this is not an open
proxy.

## Installation

```elixir
def deps do
  [
    {:phoenix_umami, "~> 0.1.0"}
  ]
end
```

`phoenix_live_view` is optional. It is needed only for the
`PhoenixUmami.Components.script/1` component, and any Phoenix app has it.

## Configuration

Configure the package at runtime, usually in `config/runtime.exs`. The package
never reads environment variables itself: your app decides where the values
come from.

```elixir
config :phoenix_umami,
  url: System.get_env("UMAMI_URL"),
  website_id: System.get_env("UMAMI_WEBSITE_ID")
```

| Key             | Default        | Meaning                                                                 |
| --------------- | -------------- | ----------------------------------------------------------------------- |
| `:url`          | —              | Your Umami server, e.g. `"https://stats.example.com"`.                   |
| `:website_id`   | —              | Your site's id in Umami.                                                 |
| `:path`         | `"/insights"`  | Where `PhoenixUmami.Proxy` is mounted in your router.                    |
| `:script_name`  | `"script.js"`  | The tracker's file name, if Umami sets `TRACKER_SCRIPT_NAME`.           |
| `:collect_path` | `"api/send"`   | The page-view endpoint, if Umami sets `COLLECT_API_ENDPOINT`.           |
| `:client_ip_header` | `nil`      | Header with the visitor's real IP, e.g. `"cf-connecting-ip"`. See [Client IP behind a proxy](#client-ip-behind-a-proxy). |
| `:req_options`  | `[]`           | Extra `Req` options, merged over `receive_timeout: 5_000, retry: false`. |

Tracking is off unless both `:url` and `:website_id` are set and not empty.
While it is off, the script tag renders nothing and every proxy path answers
404. A `nil` value for any other key means its default.

In tests, stub Umami with `Req.Test`:

```elixir
# config/test.exs
config :phoenix_umami, req_options: [plug: {Req.Test, PhoenixUmami}]
```

## Router

Forward the path to `PhoenixUmami.Proxy`. Put it outside pipelines that only
accept HTML, and before any catch-all routes that would match
`/insights/...`:

```elixir
scope "/" do
  forward "/insights", PhoenixUmami.Proxy
end
```

If you mount it somewhere else, set `:path` to the same value.

The proxy:

- serves the tracker script, fetched from Umami and kept in memory for an
  hour. If Umami is down, the last copy is still served;
- forwards page views with the visitor's user agent and IP, and returns
  Umami's answer;
- answers 502 and logs a warning when Umami cannot be reached.

It works whether or not `Plug.Parsers` has already read the request body.

You may also want to disallow the path in `robots.txt`:

```
Disallow: /insights/
```

## Layout

Render the script tag in the `<head>` of your root layout:

```heex
<PhoenixUmami.Components.script />
```

It renders:

```html
<script defer src="/insights/script.js" data-website-id="…" data-host-url="/insights"></script>
```

Render it only on the pages you want to track, for example not in an admin
area:

```heex
<PhoenixUmami.Components.script :if={!assigns[:admin]} />
```

Any other tracker attribute is passed through, such as `data-domains`,
`data-auto-track` or `data-tag`:

```heex
<PhoenixUmami.Components.script data-domains="example.com" />
```

`data-host-url` defaults to the path. Pass `host_url` if you need an
absolute URL:

```heex
<PhoenixUmami.Components.script host_url={url(~p"/insights")} />
```

## Events

Umami records an event when an element with `data-umami-event` attributes is
clicked. `PhoenixUmami.event_attrs/2` builds them:

```heex
<a href={@url} {PhoenixUmami.event_attrs("download", file: @file, lang: @lang)}>
```

```html
<a href="…" data-umami-event="download" data-umami-event-file="report.pdf" data-umami-event-lang="en">
```

`nil` values are left out. The attributes do nothing when Umami is not loaded.

**Never put personal data in event properties** (names, emails, free text
that might contain them): they are stored in Umami as they are.

## Client IP behind a proxy

Umami uses the visitor's IP for the country and for counting unique
visitors. By default `PhoenixUmami.Proxy` sends `conn.remote_ip`. It never
reads `X-Forwarded-For` from the request by itself, because anyone can forge
that header.

If your app runs behind a CDN, load balancer or reverse proxy (Cloudflare,
Fly, Railway, Heroku, nginx…), `conn.remote_ip` is the proxy's address, and
every visitor appears to come from the same place. There are two ways to fix
it.

**Tell the package which header holds the real IP.** Set `:client_ip_header`
to the header the proxy in front of your app sets:

```elixir
config :phoenix_umami,
  # ...
  client_ip_header: System.get_env("UMAMI_CLIENT_IP_HEADER")
```

| In front of your app        | Header               |
| --------------------------- | -------------------- |
| Cloudflare                  | `"cf-connecting-ip"` |
| Railway, nginx              | `"x-real-ip"`        |
| Fly.io                      | `"fly-client-ip"`    |
| Akamai, Cloudflare Enterprise | `"true-client-ip"` |

If several proxies are chained (for example Cloudflare in front of Railway),
use the outermost one's header: Cloudflare's. The package takes the first
address in the header. If the header is missing or not a valid IP, it falls
back to `conn.remote_ip`. This only changes the IP sent to Umami.

**Or fix `conn.remote_ip` in your endpoint**, before the router, for example
with [`remote_ip`](https://hex.pm/packages/remote_ip) or a small plug of your
own. Choose this if the rest of your app (rate limits, logs) also needs the
real IP. Leave `:client_ip_header` unset in that case.

> #### Only trust a header your proxy always sets {: .warning}
>
> Set `:client_ip_header` only if every request reaches your app through that
> proxy. If the app can also be reached directly, for example at your hosting
> platform's own domain (`*.up.railway.app`, `*.fly.dev`…) while Cloudflare
> sits in front of your main domain, anyone can send the header with any
> address and skew your statistics. Disable that direct domain, or restrict
> the app to the proxy's addresses.

### A reverse proxy in front of Umami

The package sends the visitor's IP to Umami in two places: the `ip` field
of the page-view payload and the `X-Forwarded-For` header. Umami (2.11 and
later) uses the payload's `ip` before any header. So it does not matter
whether `:url` points straight at Umami (`http://10.0.0.5:3000`) or at a
domain served through nginx, Caddy or Cloudflare, which may set
`X-Real-IP` to your app server's address. Any `ip` field sent by the
browser is overwritten.

With older Umami versions only the header is used. If Umami sits behind a
reverse proxy that sets `X-Real-IP` or a similar header, every visitor
appears to come from your app server: set `CLIENT_IP_HEADER=x-forwarded-for`
on the Umami server, or point `:url` straight at Umami.

## License

MIT. See the `LICENSE` file.
