defmodule Square.Scope do
  import Ecto.Query
  alias Square.Repo
  defstruct [:agency_id, :actor_id, :role, :name]
  @type t :: %__MODULE__{}
  def manager?(scope), do: scope.role == :manager
  def allowed?(scope, agent_id), do: manager?(scope) or scope.actor_id == agent_id

  def agents(s),
    do:
      Repo.all(
        from a in "actors",
          where: a.agency_id == ^s.agency_id and a.status == "active",
          order_by: a.id,
          select: %{id: a.id, name: a.name, role: a.role}
      )

  def names(s),
    do:
      Map.new(
        Repo.all(from a in "actors", where: a.agency_id == ^s.agency_id, select: {a.id, a.name})
      )

  def agent?(s, id), do: Enum.any?(agents(s), &(&1.id == id))

  def fetch(agency_id, actor_id) do
    case Repo.one(
           from a in "actors",
             where: a.agency_id == ^agency_id and a.id == ^actor_id and a.status == "active",
             select: {a.name, a.role}
         ) do
      nil ->
        nil

      {name, role} ->
        %__MODULE__{
          agency_id: agency_id,
          actor_id: actor_id,
          name: name,
          role: if(role == "manager", do: :manager, else: :agent)
        }
    end
  end

  def demo(id \\ 1), do: fetch(1, id)
  def enabled?, do: Application.get_env(:square, :demo, false)
end
