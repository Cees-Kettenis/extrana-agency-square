defmodule Square.Money do
  def format(n) when is_integer(n) do
    whole =
      abs(n) |> div(100) |> Integer.to_string() |> String.replace(~r/\B(?=(\d{3})+(?!\d))/, ",")

    frac =
      if rem(n, 100) == 0,
        do: "",
        else: "." <> String.pad_leading(to_string(abs(rem(n, 100))), 2, "0")

    if(n < 0, do: "-", else: "") <> Application.get_env(:square, :currency, "RM") <> whole <> frac
  end

  def input(n) when is_integer(n),
    do: Decimal.new(n) |> Decimal.div(100) |> Decimal.to_string(:normal)

  def input(nil), do: ""

  def parse(value) do
    s = String.trim(to_string(value))

    if Regex.match?(~r/^\d{1,12}(\.\d{1,2})?$/, s),
      do: {:ok, Decimal.new(s) |> Decimal.mult(100) |> Decimal.to_integer()},
      else: {:error, :invalid_amount}
  end
end
