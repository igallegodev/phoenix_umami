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
visitors. `PhoenixUmami.Proxy` sends `conn.remote_ip`. It never reads
`X-Forwarded-For` from the request itself, because anyone can forge that
header.

If your app runs behind a load balancer or reverse proxy (Fly, Railway,
Heroku, nginx…), `conn.remote_ip` is the proxy's address. Fix it in your
endpoint, before the router, for example with
[`remote_ip`](https://hex.pm/packages/remote_ip) configured for the
headers your platform sets. Otherwise every visitor will appear to come from
the same address.

## License

MIT. See the `LICENSE` file.
