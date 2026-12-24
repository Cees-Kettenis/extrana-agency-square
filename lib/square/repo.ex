defmodule Square.Repo do
  use Ecto.Repo,
    otp_app: :square,
    adapter: Ecto.Adapters.Postgres
end
