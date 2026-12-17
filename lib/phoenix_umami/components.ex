if Code.ensure_loaded?(Phoenix.Component) do
  defmodule PhoenixUmami.Components do
    @moduledoc """
    The tag that loads Umami's tracker from your site.

    Requires `phoenix_live_view`. Render it in the `<head>` of your root
    layout, only on the pages you want to track:

        <PhoenixUmami.Components.script />

    Or import the module in your `html_helpers` and write `<.script />`.
    """

    use Phoenix.Component

    @doc """
    Renders the tracker's `<script defer>` tag, or nothing when tracking is
    not configured (see `PhoenixUmami.enabled?/0`).

    The script is loaded from `PhoenixUmami.path/0` and sends page views
    there; the Umami server's address never appears in the page. Any other
    attribute, such as `data-domains`, `data-auto-track` or `data-tag`, is
    passed through to the tag.
    """
    attr :host_url, :string,
      default: nil,
      doc: """
      The `data-host-url` the tracker sends page views to. Defaults to
      `PhoenixUmami.path/0`, a path on the same site. Set an absolute URL
      (e.g. `url(~p"/insights")`) if you need one.
      """

    attr :rest, :global, doc: "Other tracker attributes, e.g. `data-domains`."

    def script(assigns) do
      path = PhoenixUmami.path()

      assigns =
        assign(assigns,
          enabled: PhoenixUmami.enabled?(),
          src: path <> "/" <> PhoenixUmami.script_name(),
          host: assigns.host_url || path,
          website_id: PhoenixUmami.website_id()
        )

      ~H"""
      <script
        :if={@enabled}
        defer
        src={@src}
        data-website-id={@website_id}
        data-host-url={@host}
        {@rest}
      >
      </script>
      """
    end
  end
end
