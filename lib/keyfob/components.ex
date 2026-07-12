defmodule Keyfob.Components do
  @moduledoc """
  Unstyled, headless-ish function components for the two surfaces of the
  flow: the desktop QR `panel/1` and the phone `confirm_screen/1`.

  They ship minimal structural markup and Tailwind/daisyUI-friendly
  classes but assume nothing about your design system — override via the
  `class` slots or wrap them. All copy is passed in (or defaulted in
  English) so the host owns i18n.
  """
  use Phoenix.Component

  @doc """
  The desktop QR panel. Render the SVG produced by `Keyfob.QR.svg/2` and
  reflect the waiting state.

  Attributes:

    * `:qr_svg` — the inline SVG string (required unless `state != :waiting`)
    * `:state` — `:waiting | :approved | :denied | :expired` (required)
    * `:refresh_event` — `phx-click` event name for the "New code" button
      shown on `:expired`. Default `"keyfob_refresh"`.
    * `:labels` — map overriding the default copy.
  """
  attr(:qr_svg, :string, default: nil)
  attr(:state, :atom, required: true)
  attr(:refresh_event, :string, default: "keyfob_refresh")
  attr(:class, :string, default: nil)
  attr(:labels, :map, default: %{})

  def panel(assigns) do
    assigns = assign(assigns, :l, Map.merge(panel_labels(), assigns.labels))

    ~H"""
    <div class={["keyfob-panel flex flex-col items-center gap-4 text-center", @class]}>
      <div class="relative">
        <div
          class={[
            "rounded-2xl bg-white p-4 shadow-sm ring-1 ring-black/5 transition",
            @state != :waiting && "opacity-30 blur-sm"
          ]}
          aria-hidden={@state != :waiting}
        >
          {Phoenix.HTML.raw(@qr_svg)}
        </div>

        <div
          :if={@state == :approved}
          class="absolute inset-0 flex items-center justify-center"
        >
          <div class="rounded-full bg-success/15 p-3 text-success">
            <svg class="h-8 w-8" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <path stroke-linecap="round" stroke-linejoin="round" d="M4.5 12.75l6 6 9-13.5" />
            </svg>
          </div>
        </div>
      </div>

      <p :if={@state == :waiting} class="text-sm text-base-content/60 max-w-xs">
        {@l.waiting}
      </p>

      <p :if={@state == :approved} class="text-sm font-medium text-success">
        {@l.approved}
      </p>

      <div :if={@state == :denied} class="text-sm text-error">{@l.denied}</div>

      <div :if={@state == :expired} class="flex flex-col items-center gap-2">
        <p class="text-sm text-base-content/60">{@l.expired}</p>
        <button type="button" phx-click={@refresh_event} class="keyfob-refresh-btn btn btn-sm btn-primary">
          {@l.refresh}
        </button>
      </div>
    </div>
    """
  end

  @doc """
  The phone confirm screen. Shows the requesting device (from the
  request's `meta`) and Approve / Deny buttons.

  **Never** auto-approve — the whole point of this screen is the human
  check against QR-jacking.

  Attributes:

    * `:meta` — the request meta map (`:browser`, `:os`, `:ip`, etc.;
      all optional). Whatever keys you put in `create_request/1`.
    * `:state` — `:pending | :approved | :denied | :expired`
    * `:approve_event` / `:deny_event` — `phx-click` names.
    * `:labels` — copy overrides.
  """
  attr(:meta, :map, default: %{})
  attr(:state, :atom, required: true)
  attr(:approve_event, :string, default: "keyfob_approve")
  attr(:deny_event, :string, default: "keyfob_deny")
  attr(:class, :string, default: nil)
  attr(:labels, :map, default: %{})

  def confirm_screen(assigns) do
    assigns = assign(assigns, :l, Map.merge(confirm_labels(), assigns.labels))

    ~H"""
    <div class={["keyfob-confirm mx-auto flex max-w-sm flex-col gap-5 text-center", @class]}>
      <%= case @state do %>
        <% :pending -> %>
          <div>
            <div class="mx-auto mb-3 flex h-12 w-12 items-center justify-center rounded-full bg-warning/15 text-warning">
              <svg class="h-6 w-6" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8">
                <path stroke-linecap="round" stroke-linejoin="round" d="M12 9v3.75m9-.75a9 9 0 11-18 0 9 9 0 0118 0zm-9 3.75h.008v.008H12v-.008z" />
              </svg>
            </div>
            <h2 class="text-lg font-semibold">{@l.title}</h2>
            <p class="mt-1 text-sm text-base-content/60">{@l.subtitle}</p>
          </div>

          <dl class="rounded-xl bg-base-200 p-4 text-left text-sm">
            <.meta_row :if={@meta[:browser]} label={@l.browser} value={@meta[:browser]} />
            <.meta_row :if={@meta[:os]} label={@l.os} value={@meta[:os]} />
            <.meta_row :if={@meta[:ip]} label={@l.ip} value={@meta[:ip]} />
            <.meta_row :if={@meta[:location]} label={@l.location} value={@meta[:location]} />
            <.meta_row :if={@meta[:requested_at]} label={@l.requested_at} value={@meta[:requested_at]} />
          </dl>

          <p class="text-xs text-warning">{@l.warning}</p>

          <div class="flex gap-3">
            <button type="button" phx-click={@deny_event} class="keyfob-deny-btn btn flex-1 btn-ghost">
              {@l.deny}
            </button>
            <button type="button" phx-click={@approve_event} class="keyfob-approve-btn btn flex-1 btn-primary">
              {@l.approve}
            </button>
          </div>

        <% :approved -> %>
          <div class="py-6">
            <div class="mx-auto mb-3 flex h-12 w-12 items-center justify-center rounded-full bg-success/15 text-success">
              <svg class="h-6 w-6" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
                <path stroke-linecap="round" stroke-linejoin="round" d="M4.5 12.75l6 6 9-13.5" />
              </svg>
            </div>
            <h2 class="text-lg font-semibold text-success">{@l.approved}</h2>
            <p class="mt-1 text-sm text-base-content/60">{@l.approved_hint}</p>
          </div>

        <% :denied -> %>
          <p class="py-6 text-sm text-base-content/60">{@l.denied}</p>

        <% _ -> %>
          <p class="py-6 text-sm text-base-content/60">{@l.expired}</p>
      <% end %>
    </div>
    """
  end

  attr(:label, :string, required: true)
  attr(:value, :string, required: true)

  defp meta_row(assigns) do
    ~H"""
    <div class="flex justify-between gap-4 py-1">
      <dt class="text-base-content/50">{@label}</dt>
      <dd class="font-medium">{@value}</dd>
    </div>
    """
  end

  defp panel_labels do
    %{
      waiting: "Scan this code with your phone's camera, then approve the sign-in.",
      approved: "Approved — signing you in…",
      denied: "The request was denied.",
      expired: "This code expired.",
      refresh: "Show a new code"
    }
  end

  defp confirm_labels do
    %{
      title: "Approve this sign-in?",
      subtitle: "A browser is asking to sign in as you.",
      browser: "Browser",
      os: "Device",
      ip: "IP address",
      location: "Location",
      requested_at: "Requested",
      warning: "Only approve if this is you. Approving signs that browser in to your account.",
      approve: "Approve",
      deny: "Deny",
      approved: "Signed in",
      approved_hint: "You can close this page.",
      denied: "Request denied.",
      expired: "This request expired or was already used."
    }
  end
end
