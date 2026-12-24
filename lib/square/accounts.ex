defmodule Square.Accounts do
  @moduledoc "Staff access for one configured agency per host. Credentials always use wall time."
  import Ecto.Query
  import Square.I18n, only: [t: 1, t_mark: 1, ui_text: 1]
  import Ecto.Changeset, only: [change: 2]
  alias Square.{Repo, Scope, Activity}
  alias Square.Accounts.{Handover, Member, Password}

  @denied t_mark("You cannot make that change.")
  @invalid t_mark("Check your email and password. After five failed attempts, wait 15 minutes.")
  @expired t_mark("Invalid or expired code. Ask your manager for a new setup code.")
  defp now, do: DateTime.utc_now(:second)
  defp digest(token), do: :crypto.hash(:sha256, token)
  defp random, do: Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
  defp agency, do: Application.fetch_env!(:square, :public_agency_id)

  defp staff do
    from m in Member,
      join: a in "agencies",
      on: a.id == m.agency_id,
      where: m.agency_id == ^agency() and a.demo == ^Scope.enabled?()
  end

  def demo_roles do
    if Scope.enabled?() and agency() == 1 do
      Repo.all(
        from m in staff(),
          where: m.status == "active" and m.id in [1, 2, 3],
          order_by: m.id,
          select: %{id: m.id, name: m.name, role: m.role}
      )
    else
      []
    end
  end

  def scope(%{"staff_token" => token}) when is_binary(token) do
    case Repo.one(
           from m in staff(),
             join: t in "staff_sessions",
             on: t.actor_id == m.id,
             where: t.digest == ^digest(token) and t.expires_at > ^now() and m.status == "active",
             select: m.id
         ) do
      nil -> nil
      id -> Scope.fetch(agency(), id)
    end
  end

  def scope(%{"actor_id" => id}) when id in 1..3 do
    if Enum.any?(demo_roles(), &(&1.id == id)), do: Scope.demo(id)
  end

  def scope(_), do: nil

  def member(s), do: Repo.get_by(Member, agency_id: s.agency_id, id: s.actor_id)

  def team(s) do
    if manager?(s) do
      Repo.all(
        from m in Member,
          where: m.agency_id == ^s.agency_id,
          order_by: m.id,
          select: map(m, [:id, :name, :email, :role, :status, :last_login, :setup_until])
      )
    else
      []
    end
  end

  defp manager?(s),
    do: Scope.manager?(s) and match?(%Scope{role: :manager}, Scope.fetch(s.agency_id, s.actor_id))

  def invite(s, params) do
    manage(s, fn ->
      with {:ok, m} <-
             Repo.insert(
               Member.invitation(%Member{agency_id: s.agency_id, status: "invited"}, params)
             ) do
        issue(s, m, "Invited #{m.role}")
      end
    end)
  end

  def update(s, id, params) do
    manage(s, fn ->
      m =
        Repo.one(
          from m in Member, where: m.agency_id == ^s.agency_id and m.id == ^id, lock: "FOR UPDATE"
        )

      cond do
        !m or id == s.actor_id or (Scope.enabled?() and id == 1) -> {:error, ui_text(@denied)}
        true -> edit(s, m, params)
      end
    end)
  end

  defp edit(s, %{email: email, status: status} = m, %{"action" => "profile"} = p)
       when not is_nil(email) and status != "disabled" do
    with {:ok, updated} <- Repo.update(Member.invitation(m, Map.take(p, ["name", "email"]))) do
      if updated.email != email do
        issue(s, updated, "Changed sign-in address and issued a setup code")
      else
        log(s, updated, "Edited team profile")
      end
    end
  end

  defp edit(_, %{role: same}, %{"action" => "role", "role" => same}),
    do: {:error, t("Choose a different role to save a change.")}

  defp edit(s, m, %{"action" => "role", "role" => role})
       when role in ["agent", "manager"] and m.role != role and m.status != "disabled" do
    invalidate(m)
    Repo.update!(change(m, role: role))
    log(s, m, "Changed role from #{m.role} to #{role}")
  end

  defp edit(s, %{status: "active"} = m, %{"action" => "disable"} = p) do
    replacement = Square.Dashboard.id(p["replacement_id"])

    if replacement && replacement != m.id && Scope.agent?(s, replacement) do
      with :ok <- Handover.transfer(s, m.id, replacement) do
        disable(
          s,
          m,
          "Disabled and transferred work to #{Scope.fetch(s.agency_id, replacement).name}"
        )
      end
    else
      {:error, t("Choose an active colleague to take over.")}
    end
  end

  defp edit(s, %{status: "invited"} = m, %{"action" => "disable"}),
    do: disable(s, m, "Cancelled invitation")

  defp edit(s, %{status: "disabled", email: nil} = m, %{"action" => "restore"}) do
    Repo.update!(change(m, status: "active"))
    log(s, m, "Restored demo access")
  end

  defp edit(s, %{status: "disabled"} = m, %{"action" => "restore"}), do: issue(s, m, "Reinvited")

  defp edit(s, %{email: email, status: status} = m, %{"action" => "reset"})
       when not is_nil(email) and status != "disabled" do
    issue(s, m, "Issued new setup code")
  end

  defp edit(_, _, _), do: {:error, ui_text(@denied)}

  defp disable(s, m, action) do
    invalidate(m)

    Repo.update!(
      change(m, status: "disabled", password_hash: nil, setup_hash: nil, setup_until: nil)
    )

    log(s, m, action)
  end

  defp issue(s, m, action) do
    code = random()
    invalidate(m)
    # A reset does not unassign existing work.
    status = if m.status == "active", do: "active", else: "invited"

    Repo.update!(
      change(m,
        status: status,
        password_hash: nil,
        setup_hash: digest(code),
        setup_until: DateTime.add(now(), 1, :day),
        failures: 0,
        locked_until: nil
      )
    )

    log(s, m, action)
    {:ok, %{email: m.email, code: code}}
  end

  defp log(s, m, action) do
    Activity.log(s, "staff", m.id, action, m.name)
    {:ok, :saved}
  end

  defp manage(s, fun) do
    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])
        if manager?(s), do: fun.(), else: {:error, ui_text(@denied)}
      end)

    if match?({:ok, _}, result), do: Activity.notify(s)
    result
  end

  def activate(%{"setup_code" => code} = p) when is_binary(code) and byte_size(code) in 32..50 do
    result =
      Repo.transact(fn ->
        m =
          Repo.one(
            from m in staff(),
              where:
                m.setup_hash == ^digest(String.trim(code)) and m.setup_until > ^now() and
                  m.status != "disabled",
              lock: fragment("FOR UPDATE OF ?", m)
          )

        if m do
          with :ok <- Password.validate(p), do: set_password(m, p["password"])
        else
          {:error, ui_text(@expired)}
        end
      end)

    if match?({:ok, _}, result), do: Activity.notify(%{agency_id: agency()})
    result
  end

  def activate(_), do: {:error, ui_text(@expired)}

  def change_password(s, params) do
    result =
      Repo.transact(fn ->
        m =
          Repo.one(
            from m in staff(),
              where: m.id == ^s.actor_id and m.agency_id == ^s.agency_id and m.status == "active",
              lock: fragment("FOR UPDATE OF ?", m)
          )

        if m && m.password_hash && Password.valid?(params["current_password"], m.password_hash) do
          with :ok <- Password.validate(params), do: set_password(m, params["password"])
        else
          {:error, t("Check your current password.")}
        end
      end)

    if match?({:ok, _}, result), do: Activity.notify(s)
    result
  end

  defp set_password(m, password) do
    invalidate(m)

    Repo.update!(
      change(m,
        password_hash: Password.hash(password),
        setup_hash: nil,
        setup_until: nil,
        status: "active",
        failures: 0,
        locked_until: nil
      )
    )

    log(%{agency_id: m.agency_id, actor_id: m.id}, m, "Set password")
  end

  def sign_in(params) do
    email = Member.normalize(params["email"])

    Repo.transact(fn ->
      m =
        Repo.one(
          from m in staff(),
            where: m.email == ^email and m.status == "active",
            lock: fragment("FOR UPDATE OF ?", m)
        )

      cond do
        m && m.locked_until && DateTime.after?(m.locked_until, now()) ->
          {:ok, :denied}

        Password.valid?(params["password"], m && m.password_hash) ->
          token = random()
          Repo.delete_all(from t in "staff_sessions", where: t.expires_at <= ^now())

          Repo.insert_all("staff_sessions", [
            %{actor_id: m.id, digest: digest(token), expires_at: DateTime.add(now(), 12, :hour)}
          ])

          Repo.update!(change(m, last_login: now(), failures: 0, locked_until: nil))
          {:ok, token}

        m ->
          updates =
            if m.failures >= 4,
              do: [failures: 0, locked_until: DateTime.add(now(), 15, :minute)],
              else: [failures: m.failures + 1]

          Repo.update!(change(m, updates))
          {:ok, :denied}

        true ->
          {:ok, :denied}
      end
    end)
    |> case do
      {:ok, :denied} -> {:error, ui_text(@invalid)}
      other -> other
    end
  end

  def sign_out(token) when is_binary(token) do
    Repo.delete_all(from t in "staff_sessions", where: t.digest == ^digest(token))
    Activity.notify(%{agency_id: agency()})
  end

  def sign_out(_), do: :ok

  defp invalidate(m) do
    Square.Appointments.Feed.invalidate(m.agency_id, m.id)
    Repo.delete_all(from t in "staff_sessions", where: t.actor_id == ^m.id)
  end

  # No HTTP endpoint. Only reissue a pending first invitation before anyone has signed in.
  def reissue_first(email) do
    id = agency()

    Repo.transact(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock($1)", [id])

      with false <- Scope.enabled?(),
           [%Member{status: "invited", role: "manager"} = m] <-
             Repo.all(from m in staff(), lock: fragment("FOR UPDATE OF ?", m)),
           true <- m.email == Member.normalize(email) do
        issue(%{agency_id: id, actor_id: m.id}, m, "Reissued first manager invitation")
      else
        _ -> {:error, t("No matching pending first manager.")}
      end
    end)
  end

  def agency_name do
    Repo.one(from a in "agencies", where: a.id == ^agency(), select: a.name) ||
      Application.fetch_env!(:square, :agency_name)
  end

  def unconfigured? do
    !Scope.enabled?() and agency() > 1 and
      !Repo.exists?(from a in "agencies", where: a.id == ^agency())
  end

  def bootstrap(params) do
    create_workspace(Application.fetch_env!(:square, :agency_name), params, fn m ->
      issue(%{agency_id: m.agency_id, actor_id: m.id}, m, "Created first manager")
    end)
  end

  def register_manager(%{"agency_name" => name} = params) when is_binary(name) do
    name = String.trim(name)

    with true <- String.length(name) in 2..70,
         :ok <- Password.validate(params) do
      create_workspace(name, params, fn m ->
        with {:ok, _} <- set_password(m, params["password"]) do
          log(%{agency_id: m.agency_id, actor_id: m.id}, m, "Created first manager")
          sign_in(params)
        end
      end)
    else
      false -> {:error, t("Use 2 to 70 characters for the agency name.")}
      error -> error
    end
  end

  def register_manager(_), do: {:error, t("Enter an agency name.")}

  defp create_workspace(name, params, complete) do
    id = agency()

    Repo.transact(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock($1)", [id])

      if unconfigured?() do
        Repo.insert_all("agencies", [%{id: id, name: name, clock: now()}])

        with {:ok, m} <-
               Repo.insert(
                 Member.invitation(
                   %Member{agency_id: id, status: "invited"},
                   Map.put(params, "role", "manager")
                 )
               ) do
          complete.(m)
        end
      else
        {:error, t("This agency is already set up.")}
      end
    end)
  end
end
