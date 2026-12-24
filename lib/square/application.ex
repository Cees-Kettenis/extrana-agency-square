defmodule Square.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    Square.Stock.LocationIndex.load!()

    children = [
      SquareWeb.Telemetry,
      Square.Repo,
      {DNSCluster, query: Application.get_env(:square, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Square.PubSub},
      # Start a worker by calling: Square.Worker.start_link(arg)
      # {Square.Worker, arg},
      # Start to serve requests, typically the last entry
      SquareWeb.Endpoint,
      Square.Scheduler
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Square.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    SquareWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
