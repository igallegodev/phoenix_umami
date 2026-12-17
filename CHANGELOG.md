# Changelog

## 0.1.0 (2026-12-17)

First release.

- `PhoenixUmami`: runtime configuration, the cached tracker script and
  page-view forwarding, plus `event_attrs/2` for Umami events.
- `PhoenixUmami.Proxy`: a Plug that serves the tracker script and the
  page-view endpoint from your own site.
- `PhoenixUmami.Components.script/1`: the tracker's `<script>` tag.
