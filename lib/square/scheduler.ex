defmodule Square.Scheduler do
  @moduledoc "Workstation timer. Due work, permissions and execution keys live in PostgreSQL."
  use GenServer
  import Ecto.Query
  require Logger
  alias Square.{Operations, Repo, Scope}

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    if Application.get_env(:square, :scheduler, false) and
         Phoenix.Endpoint.server?(:square, SquareWeb.Endpoint) and not Scope.enabled?() do
      Process.send_after(self(), :check, 5_000)
      if local_backup?(), do: Process.send_after(self(), :backup, 15_000)
      {:ok, nil}
    else
      :ignore
    end
  end

  @impl true
  def handle_info(:check, state) do
    safely(:work, &check/0)
    Process.send_after(self(), :check, :timer.minutes(5))
    {:noreply, state}
  end

  def handle_info(:backup, state) do
    safely(:backup, fn ->
      case System.cmd(Path.expand("bin/backup"), ["--daily"], stderr_to_stdout: true) do
        {_, 0} -> :ok
        _ -> {:error, :backup}
      end
    end)

    Process.send_after(self(), :backup, :timer.hours(1))
    {:noreply, state}
  end

  def local_backup? do
    Application.get_env(:square, :local_backup, false) and
      Repo.config()[:database] == "extrana_square_dev"
  end

  def backup_time do
    if local_backup?() do
      System.get_env("SQUARE_BACKUP_DIR", Path.expand("~/.local/share/agency-square/backups"))
      |> Path.join("daily-????-??-??/verified")
      |> Path.wildcard()
      |> Enum.sort(:desc)
      |> Enum.find_value(fn path ->
        with {:ok, value} <- File.read(path),
             {:ok, date, _} <- DateTime.from_iso8601(String.trim(value)) do
          Square.Clock.local(date)
        else
          _ -> nil
        end
      end)
    end
  end

  def check do
    agency = Application.fetch_env!(:square, :public_agency_id)

    with id when is_integer(id) <-
           Repo.one(
             from a in "actors",
               where: a.agency_id == ^agency and a.role == "manager" and a.status == "active",
               select: min(a.id)
           ),
         %Scope{role: :manager} = s <- Scope.fetch(agency, id) do
      Operations.run(s, :automatic)
    end
  end

  defp safely(name, fun) do
    case fun.() do
      {:error, _} -> Logger.warning("Scheduled #{name} could not finish. Will retry.")
      _ -> :ok
    end
  rescue
    e -> Logger.error("Scheduled #{name} failed (#{inspect(e.__struct__)}). Will retry.")
  end
end
