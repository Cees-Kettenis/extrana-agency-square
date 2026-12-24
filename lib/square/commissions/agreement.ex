defmodule Square.Commissions.Agreement do
  use Ecto.Schema
  import Square.I18n, only: [t: 1]
  alias Square.Money

  schema "commissions" do
    field :agency_id, :integer
    field :enquiry_id, :integer
    field :agent_id, :integer
    field :basis, :integer
    field :gross, :integer
    field :rate_bps, :integer
    field :agent_bps, :integer
    field :broker, :string
    field :broker_bps, :integer
    field :referrer, :string
    field :referral, :integer
    field :created_at, :utc_datetime
    field :voided_at, :utc_datetime
    field :void_reason, :string

    has_many :entries, Square.Commissions.Entry,
      foreign_key: :commission_id,
      preload_order: [desc: :id]
  end

  def defaults(%{transaction: transaction, basis: basis}) do
    %{
      "method" => if(transaction == "sale", do: "rate", else: "fixed"),
      "fixed" => if(transaction == "rent", do: Money.input(basis), else: ""),
      "agent_rate" => "100"
    }
  end

  def inputs(%__MODULE__{} = saved) do
    %{
      "method" => if(saved.rate_bps, do: "rate", else: "fixed"),
      "rate" => Money.input(saved.rate_bps),
      "fixed" => Money.input(saved.gross),
      "agent_rate" => Money.input(saved.agent_bps),
      "broker" => saved.broker,
      "broker_rate" => if(saved.broker, do: Money.input(saved.broker_bps)),
      "referrer" => saved.referrer,
      "referral" => if(saved.referrer, do: Money.input(saved.referral))
    }
  end

  def build(%{basis: basis} = deal, params) when is_integer(basis) and basis > 0 do
    with {:ok, gross, rate} <- fee(params, basis),
         {:ok, agent} <- percent(params["agent_rate"], "agent"),
         {:ok, broker_rate} <- percent(optional(params["broker_rate"]), "co-broker"),
         {:ok, broker} <- party(params["broker"], broker_rate, "co-broker"),
         {:ok, referral} <- money(optional(params["referral"]), "referral fee"),
         {:ok, referrer} <- party(params["referrer"], referral, "referrer"),
         :ok <- check_split(gross, broker_rate, referral) do
      {:ok,
       %__MODULE__{
         enquiry_id: deal.id,
         agent_id: deal.agent_id,
         basis: basis,
         gross: gross,
         rate_bps: rate,
         agent_bps: agent,
         broker: broker,
         broker_bps: broker_rate,
         referrer: referrer,
         referral: referral
       }}
    end
  end

  def build(_, _), do: {:error, t("Activate the tenancy before setting commission.")}

  # Rate in hundredths of a percent. Round each payout half-up to the nearest
  # sen and give the agency the exact remainder so the split always reconciles.
  def split(terms) do
    broker = portion(terms.gross, terms.broker_bps)
    net = terms.gross - broker - terms.referral
    agent = portion(net, terms.agent_bps)
    %{agent: agent, broker: broker, referrer: terms.referral, agency: net - agent}
  end

  defp portion(total, bps), do: div(total * bps + 5_000, 10_000)

  defp fee(%{"method" => "fixed"} = p, _) do
    with {:ok, cents} <- money(p["fixed"], "commission") do
      if cents > 0, do: {:ok, cents, nil}, else: {:error, t("Enter a positive commission.")}
    end
  end

  defp fee(%{"method" => "rate"} = p, basis) do
    with {:ok, rate} <- percent(p["rate"], "commission") do
      gross = portion(basis, rate)

      if gross > 0,
        do: {:ok, gross, rate},
        else: {:error, t("Commission must be at least one sen.")}
    end
  end

  defp fee(_, _), do: {:error, t("Choose a fixed amount or a percentage.")}

  defp optional(n) when n in [nil, ""], do: "0"
  defp optional(n), do: n

  defp percent(value, label) do
    case money(value, label) do
      {:ok, n} when n <= 10_000 ->
        {:ok, n}

      _ ->
        {:error,
         case label do
           "co-broker" ->
             t("Enter the co-broker percentage from 0 to 100, with up to two decimal places.")

           "agent" ->
             t("Enter the agent percentage from 0 to 100, with up to two decimal places.")

           "commission" ->
             t("Enter the commission percentage from 0 to 100, with up to two decimal places.")
         end}
    end
  end

  defp money(value, label) do
    case is_binary(value) && Money.parse(value) do
      {:ok, n} ->
        {:ok, n}

      _ ->
        {:error,
         if(label == "referral fee",
           do: t("Enter a valid referral fee with up to two decimal places."),
           else: t("Enter a valid commission with up to two decimal places.")
         )}
    end
  end

  defp party(value, amount, label) do
    name = if is_binary(value), do: String.trim(value), else: ""

    cond do
      name == "" and amount == 0 ->
        {:ok, nil}

      amount == 0 ->
        {:error,
         if(label == "co-broker",
           do: t("Enter the co-broker share or clear their name."),
           else: t("Enter the referrer share or clear their name.")
         )}

      String.length(name) in 1..90 ->
        {:ok, name}

      true ->
        {:error,
         if(label == "co-broker",
           do: t("Enter the co-broker name, up to 90 characters."),
           else: t("Enter the referrer name, up to 90 characters.")
         )}
    end
  end

  defp check_split(gross, bps, referral) do
    broker = portion(gross, bps)

    cond do
      bps > 0 and broker == 0 ->
        {:error, t("The co-broker share must be at least one sen.")}

      broker + referral > gross ->
        {:error, t("The co-broker and referral fees exceed the commission.")}

      true ->
        :ok
    end
  end
end
