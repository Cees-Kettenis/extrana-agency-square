defmodule Square.Brand do
  @moduledoc """
  Manager-owned agency identity and subscription records. The public API projects
  only published contact details. Subscription records never trigger a payment.
  """
  import Ecto.Query
  import Square.I18n, only: [t: 1]
  import Ecto.Changeset, only: [change: 2, force_change: 3]
  alias Square.{Accounts, Activity, Clock, Dashboard, Money, Repo, Scope}
  alias Square.Brand.{Agent, Invoice, Logo, Profile, Subscription}

  defp configured, do: Application.fetch_env!(:square, :public_agency_id)

  def public(agency_id) do
    if agency_id == configured() do
      case Repo.get(Profile, agency_id) do
        nil ->
          %{name: Accounts.agency_name(), tagline: nil, phone: nil, logo: nil}

        profile ->
          %{
            name: profile.name,
            tagline: profile.tagline,
            phone: profile.public_phone,
            logo: logo_path(profile)
          }
      end
    end
  end

  def logo_path(%{logo_key: nil}), do: nil
  def logo_path(%{logo_key: key}), do: "/brand/logo/" <> key

  def logo(key) when is_binary(key) and byte_size(key) == 32 do
    Repo.one(
      from a in Profile, where: a.id == ^configured() and a.logo_key == ^key, select: a.logo_data
    )
  end

  def logo(_), do: nil

  def agent(agency_id, agent_id) do
    if agency_id == configured() and is_integer(agent_id) do
      Repo.one(
        from m in active_staff(agency_id),
          where: m.id == ^agent_id and not is_nil(m.ren),
          select: %{name: m.name, ren: m.ren, phone: m.public_phone}
      )
    end
  end

  defp active_staff(agency_id) do
    from m in Agent, where: m.agency_id == ^agency_id and m.status == "active"
  end

  defp manager?(%Scope{role: :manager, agency_id: agency, actor_id: id} = s)
       when is_integer(agency) and is_integer(id) do
    Scope.fetch(agency, id) == s
  end

  defp manager?(_), do: false

  def details(s) do
    if manager?(s) do
      %{
        profile: Repo.get!(Profile, s.agency_id),
        staff: Repo.all(from m in active_staff(s.agency_id), order_by: [m.name, m.id]),
        subscription: subscription(s),
        invoices:
          Repo.all(
            from i in Invoice, where: i.agency_id == ^s.agency_id, order_by: [desc: i.starts_on]
          )
      }
    end
  end

  def update_site(s, attrs, upload \\ nil) do
    manage(s, fn ->
      cs = Repo.get!(Profile, s.agency_id) |> Profile.change(attrs)

      with true <- cs.valid?,
           {:ok, changes} <- attach_logo(cs, upload),
           {:ok, profile} <- Repo.update(changes) do
        Activity.log(s, "agency", s.agency_id, "Updated public website", profile.name)
        {:ok, :saved}
      else
        false -> {:error, %{cs | action: :update}}
        other -> other
      end
    end)
  end

  defp attach_logo(cs, nil), do: {:ok, cs}

  defp attach_logo(cs, :remove),
    do: {:ok, cs |> force_change(:logo_data, nil) |> force_change(:logo_key, nil)}

  defp attach_logo(cs, path) do
    with {:ok, bytes} <- Logo.read(path) do
      key = Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
      {:ok, cs |> force_change(:logo_data, bytes) |> force_change(:logo_key, key)}
    end
  end

  def save_agent(s, id, params) do
    manage(s, fn ->
      with id when is_integer(id) <- Dashboard.id(id),
           %Agent{} = member <- Repo.get(active_staff(s.agency_id), id) do
        {changes, action} =
          case params do
            :hide -> {change(member, ren: nil, public_phone: nil), "Removed public profile"}
            _ -> {Agent.change(member, params), "Published agent profile"}
          end

        with {:ok, _} <- Repo.update(changes) do
          Activity.log(s, "staff", member.id, action, member.name)
          {:ok, :saved}
        end
      else
        _ -> {:error, t("Choose an active team member.")}
      end
    end)
  end

  defp subscription(s) do
    Repo.get(Subscription, s.agency_id) || %Subscription{agency_id: s.agency_id}
  end

  def start_trial(s) do
    manage(s, fn ->
      case subscription(s) do
        %Subscription{trial_until: nil, monthly_fee: nil} = sub ->
          if Repo.exists?(from i in Invoice, where: i.agency_id == ^s.agency_id) do
            {:error, t("A subscription has already started.")}
          else
            last = Date.add(Clock.today(s), 13)
            Repo.insert_or_update!(change(sub, trial_until: last))
            Activity.log(s, "agency", s.agency_id, "Started a 14-day trial", "Through #{last}")
            {:ok, :saved}
          end

        _ ->
          {:error, t("This agency has already started a trial or subscription.")}
      end
    end)
  end

  # An existing trial or previously invoiced period is always honoured.
  def next_start(s, sub, latest) do
    [
      Clock.today(s),
      sub.trial_until && Date.add(sub.trial_until, 1),
      latest && Date.add(latest.ends_on, 1)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.max(Date)
  end

  def start_subscription(s, amount) do
    manage(s, fn ->
      sub = subscription(s)

      with nil <- sub.monthly_fee,
           true <- is_binary(amount),
           {:ok, fee} when fee > 0 <- Money.parse(amount) do
        latest =
          Repo.one(
            from i in Invoice,
              where: i.agency_id == ^s.agency_id,
              order_by: [desc: i.starts_on],
              limit: 1
          )

        first = next_start(s, sub, latest)

        saved =
          Repo.insert_or_update!(
            change(sub, monthly_fee: fee, next_on: first, anchor_day: first.day)
          )

        Activity.log(
          s,
          "agency",
          s.agency_id,
          "Started subscription tracking",
          "#{Money.format(fee)} monthly from #{first}"
        )

        issue_due(s, saved)
      else
        n when is_integer(n) -> {:error, t("Monthly tracking is already active.")}
        _ -> {:error, t("Enter a positive monthly fee with up to two decimal places.")}
      end
    end)
  end

  def cancel_subscription(s) do
    manage(s, fn ->
      case subscription(s) do
        %Subscription{monthly_fee: nil} ->
          {:error, t("There is no monthly subscription to stop.")}

        sub ->
          Repo.update!(change(sub, next_on: nil, monthly_fee: nil, anchor_day: nil))
          Activity.log(s, "agency", s.agency_id, "Stopped subscription tracking")
          {:ok, :saved}
      end
    end)
  end

  def run(s), do: manage(s, fn -> issue_due(s, subscription(s)) end)

  defp issue_due(_s, %Subscription{next_on: nil}), do: {:ok, 0}

  defp issue_due(s, sub) do
    today = Clock.today(s)

    if Date.after?(sub.next_on, today) do
      {:ok, 0}
    else
      name = Repo.one!(from a in Profile, where: a.id == ^s.agency_id, select: a.name)
      {next_on, count} = issue_month(s, sub, name, sub.next_on, today, 0)
      Repo.update!(change(sub, next_on: next_on))
      {:ok, count}
    end
  end

  defp issue_month(s, sub, name, from, today, count) do
    if Date.after?(from, today) do
      {from, count}
    else
      # Restore the original billing day after short months, including February.
      month = Date.shift(from, month: 1)
      next = Date.new!(month.year, month.month, min(sub.anchor_day, Date.days_in_month(month)))

      invoice =
        Repo.insert!(%Invoice{
          agency_id: s.agency_id,
          bill_to: name,
          starts_on: from,
          ends_on: Date.add(next, -1),
          amount: sub.monthly_fee
        })

      Activity.log(
        s,
        "subscription",
        invoice.id,
        "Created subscription invoice",
        "#{from} · #{Money.format(sub.monthly_fee)}"
      )

      issue_month(s, sub, name, next, today, count + 1)
    end
  end

  def record_payment(s, id, params) do
    manage(s, fn ->
      with id when is_integer(id) <- Dashboard.id(id),
           %Invoice{paid_on: nil} = invoice <-
             Repo.get_by(Invoice, agency_id: s.agency_id, id: id) do
        with {:ok, _} <- Repo.update(Invoice.settle(invoice, params, Clock.today(s))) do
          Activity.log(
            s,
            "subscription",
            id,
            "Recorded subscription payment",
            Money.format(invoice.amount)
          )

          {:ok, :saved}
        end
      else
        _ -> {:error, t("Choose an unpaid invoice.")}
      end
    end)
  end

  def undo_payment(s, id, reference, reason) do
    manage(s, fn ->
      reason = if is_binary(reason), do: String.trim(reason), else: ""

      with true <- String.length(reason) in 1..200,
           id when is_integer(id) <- Dashboard.id(id),
           %Invoice{reference: ^reference} = invoice when is_binary(reference) <-
             Repo.get_by(Invoice, agency_id: s.agency_id, id: id) do
        Repo.update!(change(invoice, paid_on: nil, reference: nil))

        Activity.log(
          s,
          "subscription",
          invoice.id,
          "Reopened subscription invoice",
          "#{invoice.paid_on} · #{Money.format(invoice.amount)} · #{reference} · #{reason}"
        )

        {:ok, :saved}
      else
        false -> {:error, t("Enter a short reason for the correction.")}
        _ -> {:error, t("This payment has changed. Check the invoice again.")}
      end
    end)
  end

  defp manage(%Scope{role: :manager, agency_id: agency} = s, operation) when is_integer(agency) do
    outer? = !Repo.in_transaction?()

    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])
        if manager?(s), do: operation.(), else: {:error, :forbidden}
      end)

    if outer? and match?({:ok, _}, result) and result != {:ok, 0}, do: Activity.notify(s)
    result
  end

  defp manage(_, _), do: {:error, :forbidden}
end
