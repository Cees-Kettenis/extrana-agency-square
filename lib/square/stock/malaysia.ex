defmodule Square.Stock.Malaysia do
  @moduledoc """
  Malaysia's ISO 3166-2 region numbers, common address spellings and postal areas.
  Keep leading zeroes and multiple towns or states for shared postcodes.
  """
  @regions %{
    1 => ["Johor", "Johore", "JHR", "柔佛", "柔佛州"],
    2 => ["Kedah", "KDH", "吉打", "吉打州"],
    3 => ["Kelantan", "KTN", "吉兰丹", "吉兰丹州"],
    4 => ["Melaka", "Malacca", "MLK", "马六甲", "马六甲州"],
    5 => ["Negeri Sembilan", "N Sembilan", "N. Sembilan", "NSN", "森美兰", "森美兰州"],
    6 => ["Pahang", "PHG", "彭亨", "彭亨州"],
    7 => ["Pulau Pinang", "Penang", "P. Pinang", "PNG", "槟城", "槟城州", "槟州", "檳城"],
    8 => ["Perak", "PRK", "霹雳", "霹雳州"],
    9 => ["Perlis", "PLS", "玻璃市", "玻璃市州"],
    10 => ["Selangor", "Selangor Darul Ehsan", "SGR", "雪兰莪", "雪兰莪州", "雪州"],
    11 => ["Terengganu", "Trengganu", "TRG", "登嘉楼", "登嘉楼州", "登嘉樓州"],
    12 => ["Sabah", "SBH", "沙巴", "沙巴州"],
    13 => ["Sarawak", "SRW", "砂拉越", "砂拉越州", "砂州"],
    14 => ["Kuala Lumpur", "KL", "KUL", "吉隆坡"],
    15 => ["Labuan", "LBN", "纳闽"],
    16 => ["Putrajaya", "PJY", "布城"]
  }

  @aliases for {id, names} <- @regions, name <- names, into: %{}, do: {String.downcase(name), id}

  def name(id), do: hd(Map.fetch!(@regions, id))

  def region(key) do
    key =
      String.replace(key, ~r/^(?:wilayah persekutuan|w\.?\s?p\.?|federal territory of)\s+/u, "")

    @aliases[key]
  end

  @source Path.expand("../../../priv/maps/postcodes.tsv", __DIR__)
  @external_resource @source
  @postcodes @source
             |> File.stream!()
             |> Stream.drop(1)
             |> Enum.map(fn line ->
               [postcode, state, town] = String.split(String.trim(line), "\t")
               {postcode, {Map.fetch!(@aliases, String.downcase(state)), town}}
             end)
             |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

  def postal_areas(postcode), do: Map.get(@postcodes, postcode, [])
end
