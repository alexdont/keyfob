defmodule Keyfob.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/alexdont/keyfob"

  def project do
    [
      app: :keyfob,
      version: @version,
      elixir: "~> 1.15",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description: description(),
      package: package(),
      docs: docs(),
      name: "Keyfob"
    ]
  end

  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp deps do
    [
      {:eqrcode, "~> 0.2"},
      {:phoenix_live_view, "~> 1.0"},
      {:phoenix_pubsub, "~> 2.1"},
      {:telemetry, "~> 1.0"},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false}
    ]
  end

  defp description do
    "QR device-handoff login for Phoenix LiveView. Show a QR on the login " <>
      "screen, approve from an already-authenticated phone, and the waiting " <>
      "browser signs in — auth-system-agnostic: your app issues the session."
  end

  defp package do
    [
      maintainers: ["Alexander Don"],
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib mix.exs README.md LICENSE CHANGELOG.md)
    ]
  end

  defp docs do
    [
      main: "readme",
      source_url: @source_url,
      source_ref: "v#{@version}",
      extras: ["README.md", "CHANGELOG.md"]
    ]
  end
end
