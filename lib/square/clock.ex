defmodule Square.Clock do
  import Ecto.Query
  alias Square.Repo

  def now(s) do
    if Square.Scope.enabled?() do
      Repo.one!(
        from a in "agencies", where: a.id == ^s.agency_id, select: type(a.clock, :utc_datetime)
      )
    else
      DateTime.utc_now(:second)
    end
  end

  def today(s), do: now(s) |> local() |> NaiveDateTime.to_date()
  def local(dt), do: dt |> DateTime.add(offset(), :second) |> DateTime.to_naive()

  def utc(date, time),
    do:
      DateTime.new!(date, time) |> DateTime.add(-offset(), :second) |> DateTime.truncate(:second)

  defp offset, do: Application.get_env(:square, :utc_offset, 28800)
end
