defmodule Keyfob.QR do
  @moduledoc """
  Renders a string as an inline SVG QR code via `eqrcode`.

  Inline SVG means no `<img>` round-trip and no JS — the QR is part of the
  LiveView diff, so rotating it (new token) is a normal re-render.
  """

  @doc """
  Returns an SVG string encoding `data`.

  Options:

    * `:size` — the SVG's pixel width/height (default `240`)
    * `:background` — background color (default `"#ffffff"`)
    * `:color` — module color (default `"#000000"`)

  The SVG carries `role="img"` and the given `:title` (default
  `"QR code"`) for accessibility.
  """
  @spec svg(String.t(), keyword()) :: String.t()
  def svg(data, opts \\ []) when is_binary(data) do
    size = Keyword.get(opts, :size, 240)
    title = Keyword.get(opts, :title, "QR code")

    svg_opts = [
      width: size,
      background_color: Keyword.get(opts, :background, "#ffffff"),
      color: Keyword.get(opts, :color, "#000000")
    ]

    data
    |> EQRCode.encode()
    |> EQRCode.svg(svg_opts)
    |> add_a11y(title)
  end

  # eqrcode emits a bare <svg>…</svg>; add role + <title> so screen readers
  # announce it rather than reading it as decorative.
  defp add_a11y(svg, title) do
    escaped = title |> to_string() |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

    String.replace(
      svg,
      ~r/<svg /,
      ~s(<svg role="img" aria-label="#{escaped}" ),
      global: false
    )
  end
end
