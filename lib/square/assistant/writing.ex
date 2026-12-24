defmodule Square.Assistant.Writing do
  @moduledoc "Editable, local templates. Descriptions use only the public listing projection."
  alias Square.{Clock, Money}

  @features %{
    "private room" => {"Bilik persendirian", "独立房间"},
    "shared kitchen" => {"Dapur berkongsi", "共用厨房"},
    "en suite" => {"Bilik air peribadi", "独立卫浴"},
    "queen bed" => {"Katil saiz queen", "双人床"},
    "air conditioning" => {"Penyaman udara", "空调"},
    "pool" => {"Kolam renang", "游泳池"},
    "swimming pool" => {"Kolam renang", "游泳池"},
    "gym" => {"Gim", "健身房"},
    "covered parking" => {"Tempat letak kereta berbumbung", "有盖车位"},
    "balcony" => {"Balkoni", "阳台"},
    "fully furnished" => {"Lengkap berperabot", "家具齐全"},
    "partly furnished" => {"Separa berperabot", "部分家具"},
    "unfurnished" => {"Tanpa perabot", "无家具"},
    "furnished" => {"Berperabot", "有家具"},
    "private garden" => {"Taman persendirian", "私人花园"},
    "garden access" => {"Akses ke taman", "可使用花园"},
    "private courtyard" => {"Halaman persendirian", "私人庭院"},
    "freehold" => {"Pegangan bebas", "永久地契"},
    "leasehold" => {"Pajakan", "租赁地契"}
  }

  def description(home, language) do
    features =
      [home[:furnishing], home[:tenure] | home.features || []] ++
        for {n, noun} <- [
              {home[:bedrooms], "bedrooms"},
              {home[:bathrooms], "bathrooms"},
              {home[:parking], "parking spaces"}
            ],
            is_integer(n) and n > 0 do
          "#{n} #{if n == 1, do: String.trim_trailing(noun, "s"), else: noun}"
        end

    highlights =
      features
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.map(&translate(&1, language))
      |> Enum.uniq_by(&String.downcase/1)
      |> Enum.join(" · ")

    line =
      case language do
        "ms" ->
          "#{home.title} di #{home.area} #{if home.transaction == "rent", do: "untuk disewa", else: "untuk dijual"} pada harga #{price(home, language)}. Tersedia mulai #{home.available_from}."

        "zh" ->
          "#{home.title}，位于#{home.area}，#{if home.transaction == "rent", do: "出租", else: "出售"}，#{price(home, language)}。#{home.available_from} 起可入住。"

        _ ->
          "#{home.title} in #{home.area} is #{if home.transaction == "rent", do: "for rent", else: "for sale"} at #{price(home, language)}. Available from #{date(home.available_from)}."
      end

    join([line, highlights])
  end

  defp translate(feature, "en"), do: feature

  defp translate(feature, lang) do
    normalized = String.downcase(feature)
    choice = if lang == "ms", do: 0, else: 1

    case @features[normalized] do
      nil ->
        case Regex.run(~r/^(\d+) (bedroom|bathroom|parking space)s?$/, normalized) do
          [_, n, noun] ->
            words = %{
              "bedroom" => {"bilik tidur", "间卧室"},
              "bathroom" => {"bilik air", "间浴室"},
              "parking space" => {"tempat letak kereta", "个车位"}
            }

            n <> " " <> elem(words[noun], choice)

          _ ->
            feature
        end

      pair ->
        elem(pair, choice)
    end
  end

  def reply(e, home, lang, agent, upcoming) do
    customer = e.contact.name

    greeting =
      case lang do
        "ms" -> "Hai #{customer}, terima kasih kerana bertanya tentang #{e.listing_title}."
        "zh" -> "#{customer}，您好！感谢您咨询#{e.listing_title}。"
        _ -> "Hi #{customer}, thanks for asking about #{e.listing_title}."
      end

    text =
      case {lang, home, upcoming} do
        {"ms", nil, _} ->
          "Iklan ini sudah tidak aktif. Adakah anda berminat dengan pilihan lain?"

        {"zh", nil, _} ->
          "此房源已下架。您想看看其他选择吗？"

        {_, nil, _} ->
          "This listing is off the market. Would you like to see similar properties?"

        {_, _, %{} = booking} ->
          time = Calendar.strftime(Clock.local(booking.starts_at), "%Y-%m-%d %H:%M")
          visit(lang, booking.status, time)

        {"ms", h, _} ->
          "Harga yang ditawarkan ialah #{price(h, lang)}. Bilakah anda ingin melihatnya?"

        {"zh", h, _} ->
          "挂牌价为#{price(h, lang)}。您希望什么时候看房？"

        {_, h, _} ->
          "The asking price is #{price(h, lang)}. What day and time would suit you for a viewing?"
      end

    join([greeting, text, home && SquareWeb.Endpoint.url() <> "/homes/#{home.id}", agent])
  end

  defp visit("ms", "confirmed", time), do: "Lawatan anda disahkan pada #{time}. Jumpa nanti!"
  defp visit("zh", "confirmed", time), do: "您已确认在 #{time} 看房。到时见！"
  defp visit(_, "confirmed", time), do: "Your viewing is confirmed for #{time}. See you then!"
  defp visit("ms", _, time), do: "Bolehkah anda datang pada #{time}?"
  defp visit("zh", _, time), do: "您方便在 #{time} 看房吗？"
  defp visit(_, _, time), do: "Can you confirm that #{time} works for your viewing?"

  defp price(%{transaction: "sale", price: n}, _), do: Money.format(n)

  defp price(home, lang) do
    unit =
      case lang do
        "ms" ->
          %{"day" => "sehari", "week" => "seminggu", "month" => "sebulan", "year" => "setahun"}[
            home.period
          ]

        "zh" ->
          %{"day" => "/天", "week" => "/周", "month" => "/月", "year" => "/年"}[home.period]

        _ ->
          nil
      end

    Money.format(home.price) <> " " <> (unit || "per #{home.period}")
  end

  def handover(e, agent, history, bookings) do
    preferences =
      [
        e.areas,
        e.budget && "budget #{Money.format(e.budget)}",
        e.move_in && "move in #{date(e.move_in)}"
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" · ")

    last =
      Enum.find(
        history,
        &(&1.action not in ["handled", "#{e.source} enquiry"] and
            &1.detail not in ["", e.message, e.next_action])
      )

    viewing = Enum.max_by(bookings, & &1.id, fn -> nil end)

    join([
      "#{e.contact.name} · #{e.listing_title} · #{String.capitalize(e.status)}",
      preferences,
      e.message && "Requested · #{e.message}",
      last && "#{stamp(last.at)} · #{last.action} · #{last.detail}",
      viewing &&
        "Viewing · #{stamp(viewing.starts_at)} · #{String.replace(viewing.status, "_", " ")} #{viewing.feedback}",
      e.next_action &&
        "Next · #{agent} · #{e.next_action}#{if e.follow_up, do: " by #{date(e.follow_up)}"}"
    ])
  end

  @topics [
    ~r/\b(?:budget|deposit|offer|price|rent|sewa)\b|\b(?:RM|MYR)\s*\d|预算|租金/iu,
    ~r/\b(?:need|prefer|require|pets?|parking|bedrooms?|furnished|move[ -]?in)\b|入住/iu,
    ~r/\b(?:view|viewing|visit|appointment|available|cancel|reschedule|confirm|meet)\b|看房/iu,
    ~r/\?|？|\b(?:tomorrow|next|send|call|follow up|email|agreed)\b/iu
  ]

  @doc "Keep the most recent line per topic, in the speaker's own words and original order."
  def highlights(text) when is_binary(text) and byte_size(text) <= 48_000 do
    lines =
      text
      |> String.split(~r/[\r\n]+/, trim: true)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.with_index()
      |> Enum.reverse()

    @topics
    |> Enum.map(fn pattern ->
      Enum.find(lines, fn {line, _} -> Regex.match?(pattern, line) end)
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.sort_by(&elem(&1, 1))
    |> Enum.map_join("\n", fn {line, _} -> "• " <> line end)
  end

  def highlights(_), do: ""

  def agreement(t, space, owner, tenants) do
    """
    Tenancy agreement · draft for review

    Owner                 #{owner}
    Tenant(s)             #{Enum.join(tenants, ", ")}
    Property              #{space.property_name} · #{space.name}

    First day             #{t.start_date}
    Last day              #{t.end_date}
    Monthly rent          #{Money.format(t.rent)}
    Billing day           #{t.billing_day}
    Separate deposit      #{Money.format(t.deposit)}

    The tenant will pay monthly rent for the agreed term. If the billing day falls beyond the end of a month, use the last day of that month. The deposit is held separately from rent.

    Additional terms
    Record the agreed arrangements for utilities, repairs, notices and the return of the deposit here.

    Owner signature ____________________   Date ____________
    Tenant signature ___________________   Date ____________
    """
    |> String.trim()
  end

  defp join(lines), do: lines |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join("\n\n")
  defp date(date), do: Calendar.strftime(date, "%-d %B %Y")
  defp stamp(dt), do: Calendar.strftime(Clock.local(dt), "%-d %b %Y %H:%M")
end
